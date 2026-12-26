// Thin blocking Redis/Valkey driver over the sans-I/O RESP core and core:net.
package redis

import "core:mem"
import "core:net"
import "core:strconv"
import tls "onaz:crypto/tls"

@(private)
REDIS_DEFAULT_PORT :: 6379
@(private)
BLOCK_RECV_BASE :: 16 * 1024
@(private)
BLOCK_SEND_BASE :: 4 * 1024
@(private)
BLOCK_TLS_WIRE :: tls.MAX_CIPHERTEXT_RECORD * 2

// Connect_Options configures blocking and async Redis connections.
// timeout_ms (blocking driver only) bounds one socket read or write; 0 waits forever.
Connect_Options :: struct {
	host:       string,
	port:       u16,
	username:   string,
	password:   string,
	db:         int,
	resp3:      bool,
	use_tls:      bool,
	quantum_safe: bool,
	timeout_ms:   i64,
}

// Conn is one blocking connection with reusable 16 KiB read / 4 KiB write buffers.
Conn :: struct {
	socket:      net.TCP_Socket,
	socket_open: bool,
	allocator:   mem.Allocator,
	use_tls:     bool,
	tls_client:  tls.Client,
	tls_wire:    []u8,
	tls_wire_len: int,
	recv_buf:    []u8,
	recv_pos:    int,
	recv_len:    int,
	send_buf:    [dynamic]u8,
	nodes:       [dynamic]Node,
	pending:     int,
	pipe_active: bool,
	timeout_ms:  i64,
}

@(private, require_results)
_conn_alloc :: proc(c: ^Conn) -> mem.Allocator {
	if c.allocator.procedure != nil { return c.allocator }
	return context.allocator
}

@(private, require_results)
_fmt_i64 :: proc(buf: []u8, v: i64) -> string {
	return strconv.write_int(buf, v, 10)
}

@(private, require_results)
_fmt_f64 :: proc(buf: []u8, v: f64) -> string {
	return strconv.write_float(buf, v, 'g', -1, 64, {})
}

@(private, require_results)
_conn_replace_buf :: proc(
	old: []u8,
	used: int,
	new_len: int,
	alloc: mem.Allocator,
) -> ([]u8, Error) {
	if new_len < used { return nil, .Invalid_Argument }
	buf, aerr := make([]u8, new_len, alloc)
	if aerr != nil { return nil, .Out_Of_Memory }
	if used > 0 && old != nil { copy(buf[:used], old[:used]) }
	if raw_data(old) != nil { delete(old) }
	return buf, .None
}

@(private, require_results)
_conn_ensure_recv :: proc(c: ^Conn, need: int) -> Error {
	if len(c.recv_buf) >= need { return .None }
	new_len := max(len(c.recv_buf) * 2, need, BLOCK_RECV_BASE)
	buf, err := _conn_replace_buf(c.recv_buf, c.recv_len, new_len, _conn_alloc(c))
	if err != .None { return err }
	c.recv_buf = buf
	return .None
}

@(private, require_results)
_conn_read_more :: proc(c: ^Conn) -> Error {
	if c.recv_pos == c.recv_len {
		c.recv_pos = 0
		c.recv_len = 0
	} else if c.recv_pos > 0 {
		rem := c.recv_len - c.recv_pos
		copy(c.recv_buf[:rem], c.recv_buf[c.recv_pos:c.recv_len])
		c.recv_pos = 0
		c.recv_len = rem
	}
	need_free := tls.MAX_PLAINTEXT_LEN if c.use_tls else 4096
	if len(c.recv_buf) - c.recv_len < need_free {
		if err := _conn_ensure_recv(c, c.recv_len + need_free); err != .None { return err }
	}
	n: int
	err: Error
	if c.use_tls {
		n, err = _conn_tls_recv_some(c, c.recv_buf[c.recv_len:])
	} else {
		n, err = _conn_raw_recv_some(c, c.recv_buf[c.recv_len:])
	}
	if err != .None { return err }
	c.recv_len += n
	return .None
}

@(private)
_conn_shrink :: proc(c: ^Conn) {
	if c == nil { return }
	if len(c.recv_buf) > BLOCK_RECV_BASE * 2 && c.recv_len <= BLOCK_RECV_BASE {
		if buf, err := _conn_replace_buf(c.recv_buf, c.recv_len, BLOCK_RECV_BASE, _conn_alloc(c)); err == .None { c.recv_buf = buf }
	}
	if cap(c.send_buf) > BLOCK_SEND_BASE * 2 && len(c.send_buf) == 0 {
		alloc := _conn_alloc(c)
		if nb, nerr := make([dynamic]u8, 0, BLOCK_SEND_BASE, alloc); nerr == nil {
			old := c.send_buf
			c.send_buf = nb
			delete(old)
		}
	}
}

@(private)
_conn_cleanup :: proc(c: ^Conn) {
	if c == nil { return }
	alloc := _conn_alloc(c)
	if c.socket_open {
		net.close(c.socket)
		c.socket_open = false
	}
	tls.client_reset(&c.tls_client)
	if raw_data(c.recv_buf) != nil { delete(c.recv_buf, alloc) }
	if raw_data(c.tls_wire) != nil { delete(c.tls_wire, alloc) }
	if raw_data(c.send_buf) != nil { delete(c.send_buf) }
	if raw_data(c.nodes) != nil { delete(c.nodes) }
	c^ = {}
}

@(private, require_results)
_conn_read_reply :: proc(c: ^Conn, allocator: mem.Allocator) -> (Owned_Reply, Error) {
	for {
		if c.recv_pos < c.recv_len {
			old_pos := c.recv_pos
			wire := c.recv_buf[old_pos:c.recv_len]
			rep, consumed, perr := resp_parse(wire, &c.nodes, Limits{})
			if perr == .None {
				owned, cerr := reply_clone(rep, wire[:consumed], allocator)
				c.recv_pos = old_pos + consumed
				if c.recv_pos == c.recv_len {
					c.recv_pos = 0
					c.recv_len = 0
				}
				return owned, cerr
			}
			if perr != .Need_More {
				return {}, perr
			}
		}
		if rerr := _conn_read_more(c); rerr != .None {
			return {}, rerr
		}
	}
}

// connect dials TCP, optionally negotiates TLS, authenticates and selects db.
@(require_results)
connect :: proc(c: ^Conn, opts: Connect_Options, allocator := context.allocator) -> Error {
	if c == nil { return .Invalid_Argument }
	c^ = {}
	c.allocator = allocator
	if len(opts.host) == 0 || opts.db < 0 || opts.timeout_ms < 0 { return .Invalid_Argument }
	alloc := _conn_alloc(c)
	recv, rerr := make([]u8, BLOCK_RECV_BASE, alloc)
	if rerr != nil { return .Out_Of_Memory }
	c.recv_buf = recv
	sbuf, serr := make([dynamic]u8, 0, BLOCK_SEND_BASE, alloc)
	if serr != nil {
		_conn_cleanup(c)
		return .Out_Of_Memory
	}
	c.send_buf = sbuf
	if opts.use_tls {
		wire, werr := make([]u8, BLOCK_TLS_WIRE, alloc)
		if werr != nil {
			_conn_cleanup(c)
			return .Out_Of_Memory
		}
		c.tls_wire = wire
	}
	port := int(opts.port)
	if port == 0 { port = REDIS_DEFAULT_PORT }
	sock, derr := net.dial_tcp_from_hostname_with_port_override(opts.host, port)
	if derr != nil {
		_conn_cleanup(c)
		return .Io_Error
	}
	c.socket = sock
	c.socket_open = true
	c.timeout_ms = opts.timeout_ms
	if aerr := _conn_arm_timeouts(c, opts.timeout_ms); aerr != .None {
		_conn_cleanup(c)
		return aerr
	}
	if opts.use_tls {
		if terr := _conn_tls_handshake(c, opts); terr != .None {
			_conn_cleanup(c)
			return terr
		}
	}
	if perr := _conn_startup(c, opts); perr != .None {
		_conn_cleanup(c)
		return perr
	}
	return .None
}

@(private, require_results)
_conn_ok_cmd :: proc(c: ^Conn, args: ..string) -> Error {
	r, err := do_cmd(c, ..args)
	if err != .None { return err }
	defer reply_destroy(&r)
	return reply_status_error(r.reply)
}

@(private, require_results)
_conn_startup :: proc(c: ^Conn, opts: Connect_Options) -> Error {
	if len(opts.username) > 0 || len(opts.password) > 0 {
		err: Error
		if len(opts.username) > 0 {
			err = _conn_ok_cmd(c, "AUTH", opts.username, opts.password)
		} else {
			err = _conn_ok_cmd(c, "AUTH", opts.password)
		}
		if err == .Server_Error { return .Auth_Failed }
		if err != .None { return err }
	}
	if opts.resp3 {
		r, err := do_cmd(c, "HELLO", "3")
		if err != .None { return err }
		reply_destroy(&r)
	}
	if opts.db > 0 {
		tmp: [24]u8
		db_s := _fmt_i64(tmp[:], i64(opts.db))
		if err := _conn_ok_cmd(c, "SELECT", db_s); err != .None { return err }
	}
	return .None
}

// close optionally sends TLS close_notify, closes the socket and frees buffers.
@(require_results)
close :: proc(c: ^Conn) -> Error {
	if c == nil { return .Invalid_Argument }
	result: Error = .None
	if c.socket_open && c.use_tls && tls.client_state(&c.tls_client) == .Connected {
		out: [tls.MAX_CIPHERTEXT_RECORD]u8
		n, terr := tls.client_close_notify(&c.tls_client, out[:])
		if terr == .None && n > 0 {
			if serr := _conn_raw_send_all(c, out[:n]); serr != .None && result == .None { result = serr }
		}
	}
	_conn_cleanup(c)
	return result
}

@(private, require_results)
_do_cmd_parts :: proc(c: ^Conn, head: []string, tail: []string) -> (reply: Owned_Reply, err: Error) {
	if c == nil {
		return {}, .Invalid_Argument
	}
	if !c.socket_open {
		return {}, .Closed
	}
	if c.pipe_active || c.pending > 0 {
		return {}, .Invalid_Argument
	}
	clear(&c.send_buf)
	if eerr := _encode_parts(&c.send_buf, head, tail); eerr != .None {
		return {}, eerr
	}
	if serr := _conn_send_all(c, c.send_buf[:]); serr != .None {
		clear(&c.send_buf)
		return {}, serr
	}
	r, rerr := _conn_read_reply(c, _conn_alloc(c))
	clear(&c.send_buf)
	_conn_shrink(c)
	if rerr != .None {
		return {}, rerr
	}
	node, ok := reply_root(r.reply)
	if !ok {
		reply_destroy(&r)
		return {}, .Protocol_Error
	}
	if node.kind == .Simple_Error || node.kind == .Bulk_Error {
		reply_destroy(&r)
		return {}, .Server_Error
	}
	return r, .None
}

// do_cmd encodes one command, sends it and reads one owned reply.
@(require_results)
do_cmd :: proc(c: ^Conn, args: ..string) -> (reply: Owned_Reply, err: Error) {
	return _do_cmd_parts(c, args, nil)
}

@(private, require_results)
_do_cmd_head :: proc(c: ^Conn, cmd: string, tail: []string) -> (Owned_Reply, Error) {
	head := [1]string{cmd}
	return _do_cmd_parts(c, head[:], tail)
}

// pipeline_begin starts a batch whose commands are buffered until pipeline_exec.
@(require_results)
pipeline_begin :: proc(c: ^Conn) -> Error {
	if c == nil { return .Invalid_Argument }
	if !c.socket_open { return .Closed }
	if c.pipe_active || c.pending > 0 { return .Invalid_Argument }
	clear(&c.send_buf)
	c.pipe_active = true
	c.pending = 0
	return .None
}

// pipeline_cmd appends one command to the active pipeline batch.
@(require_results)
pipeline_cmd :: proc(c: ^Conn, args: ..string) -> Error {
	if c == nil || !c.socket_open { return .Invalid_Argument if c == nil else .Closed }
	if !c.pipe_active { return .Invalid_Argument }
	if eerr := encode_cmd(&c.send_buf, ..args); eerr != .None { return eerr }
	c.pending += 1
	return .None
}

@(private)
_pipeline_reset :: proc(c: ^Conn) {
	clear(&c.send_buf)
	c.pipe_active = false
	c.pending = 0
}

// pipeline_exec sends the buffered batch in one write and reads pending replies.
@(require_results)
pipeline_exec :: proc(c: ^Conn, allocator := context.allocator) -> (replies: []Owned_Reply, err: Error) {
	if c == nil { return nil, .Invalid_Argument }
	if !c.socket_open { return nil, .Closed }
	if !c.pipe_active { return nil, .Invalid_Argument }
	count := c.pending
	alloc := _reply_alloc(allocator)
	if len(c.send_buf) > 0 {
		if serr := _conn_send_all(c, c.send_buf[:]); serr != .None {
			_pipeline_reset(c)
			return nil, serr
		}
	}
	if count == 0 {
		_pipeline_reset(c)
		_conn_shrink(c)
		return nil, .None
	}
	made, merr := make([]Owned_Reply, count, alloc)
	if merr != nil {
		_pipeline_reset(c)
		return nil, .Out_Of_Memory
	}
	for i in 0 ..< count {
		r, rerr := _conn_read_reply(c, alloc)
		if rerr != .None {
			for j in 0 ..< i { reply_destroy(&made[j]) }
			delete(made, alloc)
			_pipeline_reset(c)
			return nil, rerr
		}
		made[i] = r
	}
	_pipeline_reset(c)
	_conn_shrink(c)
	return made, .None
}

// pipeline runs a list of commands as one batched pipeline.
@(require_results)
pipeline :: proc(
	c: ^Conn,
	cmds: [][]string,
	allocator := context.allocator,
) -> (replies: []Owned_Reply, err: Error) {
	if berr := pipeline_begin(c); berr != .None { return nil, berr }
	for cmd in cmds {
		if cerr := pipeline_cmd(c, ..cmd); cerr != .None {
			_pipeline_reset(c)
			return nil, cerr
		}
	}
	return pipeline_exec(c, allocator)
}

// --- typed helpers ---

@(private, require_results)
_cmd_int :: proc(c: ^Conn, args: ..string) -> (i64, Error) {
	r, err := do_cmd(c, ..args)
	if err != .None { return 0, err }
	defer reply_destroy(&r)
	return reply_integer(r.reply)
}

@(private, require_results)
_cmd_ok :: proc(c: ^Conn, args: ..string) -> Error {
	r, err := do_cmd(c, ..args)
	if err != .None { return err }
	defer reply_destroy(&r)
	return reply_status_error(r.reply)
}

@(private, require_results)
_cmd_nonnil :: proc(c: ^Conn, args: ..string) -> (Owned_Reply, Error) {
	r, err := do_cmd(c, ..args)
	if err != .None {
		return {}, err
	}
	node, ok := reply_root(r.reply)
	if !ok {
		reply_destroy(&r)
		return {}, .Protocol_Error
	}
	if node.kind == .Nil {
		reply_destroy(&r)
		return {}, .Nil_Reply
	}
	return r, .None
}

@(private, require_results)
_cmd_int_parts :: proc(c: ^Conn, head: []string, tail: []string) -> (i64, Error) {
	r, err := _do_cmd_parts(c, head, tail)
	if err != .None { return 0, err }
	defer reply_destroy(&r)
	return reply_integer(r.reply)
}

@(private, require_results)
_cmd_int_head :: proc(c: ^Conn, cmd: string, tail: []string) -> (i64, Error) {
	head := [1]string{cmd}
	return _cmd_int_parts(c, head[:], tail)
}

@(private, require_results)
_cmd_ok_parts :: proc(c: ^Conn, head: []string, tail: []string) -> Error {
	r, err := _do_cmd_parts(c, head, tail)
	if err != .None { return err }
	defer reply_destroy(&r)
	return reply_status_error(r.reply)
}

@(private, require_results)
_cmd_ok_head :: proc(c: ^Conn, cmd: string, tail: []string) -> Error {
	head := [1]string{cmd}
	return _cmd_ok_parts(c, head[:], tail)
}

// ping sends PING and expects a non-error status reply.
@(require_results)
ping :: proc(c: ^Conn) -> Error {
	return _cmd_ok(c, "PING")
}

// auth authenticates with a password; server errors map to Auth_Failed.
@(require_results)
auth :: proc(c: ^Conn, password: string) -> Error {
	err := _conn_ok_cmd(c, "AUTH", password)
	if err == .Server_Error { return .Auth_Failed }
	return err
}

// hello sends HELLO version and returns the server map reply.
@(require_results)
hello :: proc(c: ^Conn, version: int = 3) -> (Owned_Reply, Error) {
	tmp: [24]u8
	ver := _fmt_i64(tmp[:], i64(version))
	return do_cmd(c, "HELLO", ver)
}

// select_db sends SELECT db.
@(require_results)
select_db :: proc(c: ^Conn, db: int) -> Error {
	tmp: [24]u8
	num := _fmt_i64(tmp[:], i64(db))
	return _cmd_ok(c, "SELECT", num)
}

// get sends GET key and returns a non-nil owned reply.
@(require_results)
get :: proc(c: ^Conn, key: string) -> (Owned_Reply, Error) {
	return _cmd_nonnil(c, "GET", key)
}

// set sends SET key value.
@(require_results)
set :: proc(c: ^Conn, key, value: string) -> Error {
	return _cmd_ok(c, "SET", key, value)
}

// set_ex sends SET key value EX ttl_seconds.
@(require_results)
set_ex :: proc(c: ^Conn, key, value: string, ttl_seconds: int) -> Error {
	tmp: [24]u8
	ttl := _fmt_i64(tmp[:], i64(ttl_seconds))
	return _cmd_ok(c, "SET", key, value, "EX", ttl)
}

// del sends DEL keys... and returns the removed count.
@(require_results)
del :: proc(c: ^Conn, keys: ..string) -> (i64, Error) {
	if len(keys) == 0 { return 0, .Invalid_Argument }
	return _cmd_int_head(c, "DEL", keys)
}

// exists sends EXISTS keys... and returns the existing count.
@(require_results)
exists :: proc(c: ^Conn, keys: ..string) -> (i64, Error) {
	if len(keys) == 0 { return 0, .Invalid_Argument }
	return _cmd_int_head(c, "EXISTS", keys)
}

// incr sends INCR key and returns the new value.
@(require_results)
incr :: proc(c: ^Conn, key: string) -> (i64, Error) {
	return _cmd_int(c, "INCR", key)
}

// decr sends DECR key and returns the new value.
@(require_results)
decr :: proc(c: ^Conn, key: string) -> (i64, Error) {
	return _cmd_int(c, "DECR", key)
}

// expire sends EXPIRE key seconds and reports whether the key was updated.
@(require_results)
expire :: proc(c: ^Conn, key: string, seconds: i64) -> (updated: bool, err: Error) {
	tmp: [24]u8
	sec := _fmt_i64(tmp[:], seconds)
	v, ierr := _cmd_int(c, "EXPIRE", key, sec)
	if ierr != .None { return false, ierr }
	return v == 1, .None
}

// ttl sends TTL key and returns seconds or -1/-2.
@(require_results)
ttl :: proc(c: ^Conn, key: string) -> (i64, Error) {
	return _cmd_int(c, "TTL", key)
}

// mget sends MGET keys... and returns the array reply.
@(require_results)
mget :: proc(c: ^Conn, keys: ..string) -> (Owned_Reply, Error) {
	if len(keys) == 0 {
		return {}, .Invalid_Argument
	}
	return _do_cmd_head(c, "MGET", keys)
}

// mset sends MSET key value pairs...
@(require_results)
mset :: proc(c: ^Conn, pairs: ..string) -> Error {
	if len(pairs) == 0 || len(pairs) % 2 != 0 { return .Invalid_Argument }
	return _cmd_ok_head(c, "MSET", pairs)
}

// hget sends HGET key field and rejects a nil reply.
@(require_results)
hget :: proc(c: ^Conn, key, field: string) -> (Owned_Reply, Error) {
	return _cmd_nonnil(c, "HGET", key, field)
}

// hset sends HSET key field value and returns the added count.
@(require_results)
hset :: proc(c: ^Conn, key, field, value: string) -> (i64, Error) {
	return _cmd_int(c, "HSET", key, field, value)
}

// hgetall sends HGETALL key and returns the array/map reply.
@(require_results)
hgetall :: proc(c: ^Conn, key: string) -> (Owned_Reply, Error) {
	return do_cmd(c, "HGETALL", key)
}

// lpush sends LPUSH key values... and returns the list length.
@(require_results)
lpush :: proc(c: ^Conn, key: string, values: ..string) -> (i64, Error) {
	if len(values) == 0 { return 0, .Invalid_Argument }
	head := [2]string{"LPUSH", key}
	return _cmd_int_parts(c, head[:], values)
}

// rpush sends RPUSH key values... and returns the list length.
@(require_results)
rpush :: proc(c: ^Conn, key: string, values: ..string) -> (i64, Error) {
	if len(values) == 0 { return 0, .Invalid_Argument }
	head := [2]string{"RPUSH", key}
	return _cmd_int_parts(c, head[:], values)
}

// lpop sends LPOP key and rejects a nil reply.
@(require_results)
lpop :: proc(c: ^Conn, key: string) -> (Owned_Reply, Error) {
	return _cmd_nonnil(c, "LPOP", key)
}

// rpop sends RPOP key and rejects a nil reply.
@(require_results)
rpop :: proc(c: ^Conn, key: string) -> (Owned_Reply, Error) {
	return _cmd_nonnil(c, "RPOP", key)
}

// lrange sends LRANGE key start stop.
@(require_results)
lrange :: proc(c: ^Conn, key: string, start, stop: int) -> (Owned_Reply, Error) {
	b1: [24]u8
	b2: [24]u8
	a := _fmt_i64(b1[:], i64(start))
	b := _fmt_i64(b2[:], i64(stop))
	return do_cmd(c, "LRANGE", key, a, b)
}

// sadd sends SADD key members... and returns the added count.
@(require_results)
sadd :: proc(c: ^Conn, key: string, members: ..string) -> (i64, Error) {
	if len(members) == 0 { return 0, .Invalid_Argument }
	head := [2]string{"SADD", key}
	return _cmd_int_parts(c, head[:], members)
}

// smembers sends SMEMBERS key.
@(require_results)
smembers :: proc(c: ^Conn, key: string) -> (Owned_Reply, Error) {
	return do_cmd(c, "SMEMBERS", key)
}

// zadd sends ZADD key score member and returns the added count.
@(require_results)
zadd :: proc(c: ^Conn, key: string, score: f64, member: string) -> (i64, Error) {
	tmp: [64]u8
	score_s := _fmt_f64(tmp[:], score)
	return _cmd_int(c, "ZADD", key, score_s, member)
}

// zrange sends ZRANGE key start stop.
@(require_results)
zrange :: proc(c: ^Conn, key: string, start, stop: int) -> (Owned_Reply, Error) {
	b1: [24]u8
	b2: [24]u8
	a := _fmt_i64(b1[:], i64(start))
	b := _fmt_i64(b2[:], i64(stop))
	return do_cmd(c, "ZRANGE", key, a, b)
}

// publish sends PUBLISH channel message and returns the receiver count.
@(require_results)
publish :: proc(c: ^Conn, channel, message: string) -> (i64, Error) {
	return _cmd_int(c, "PUBLISH", channel, message)
}

// subscribe sends SUBSCRIBE channel and returns its confirmation reply.
@(require_results)
subscribe :: proc(c: ^Conn, channel: string) -> (Owned_Reply, Error) {
	return do_cmd(c, "SUBSCRIBE", channel)
}

// xadd sends XADD key id fields... and returns the generated id reply.
@(require_results)
xadd :: proc(c: ^Conn, key, id: string, fields: ..string) -> (Owned_Reply, Error) {
	if len(fields) == 0 || len(fields) % 2 != 0 {
		return {}, .Invalid_Argument
	}
	head := [3]string{"XADD", key, id}
	return _do_cmd_parts(c, head[:], fields)
}

// xread sends XREAD [COUNT n] STREAMS key id.
@(require_results)
xread :: proc(c: ^Conn, key, id: string, count := 0) -> (Owned_Reply, Error) {
	if count > 0 {
		tmp: [24]u8
		num := _fmt_i64(tmp[:], i64(count))
		args := [6]string{"XREAD", "COUNT", num, "STREAMS", key, id}
		return do_cmd(c, ..args[:])
	}
	args := [4]string{"XREAD", "STREAMS", key, id}
	return do_cmd(c, ..args[:])
}

// multi sends MULTI and expects an OK status.
@(require_results)
multi :: proc(c: ^Conn) -> Error {
	return _cmd_ok(c, "MULTI")
}

// exec sends EXEC and returns the transaction result array.
@(require_results)
exec :: proc(c: ^Conn) -> (Owned_Reply, Error) {
	return do_cmd(c, "EXEC")
}

// discard sends DISCARD.
@(require_results)
discard :: proc(c: ^Conn) -> Error {
	return _cmd_ok(c, "DISCARD")
}
