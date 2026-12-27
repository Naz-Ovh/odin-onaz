// Thin async Redis/Valkey driver over the RESP core and onaz:net/loop.
package redis

import "core:mem"
import "core:net"
import "core:strconv"
import nloop "onaz:net/loop"
import tls "onaz:crypto/tls"

@(private)
ASYNC_RECV_BASE :: 16 * 1024
@(private)
ASYNC_SEND_BASE :: 4 * 1024
@(private)
ASYNC_MAX_BACKPRESSURE :: 64 * 1024

// Async_Callbacks receives connection lifecycle and owned reply notifications.
// on_reply receives ownership of reply and must call reply_destroy.
Async_Callbacks :: struct {
	on_connect: proc(c: ^Async_Conn, user_data: rawptr),
	on_reply:   proc(c: ^Async_Conn, reply: Owned_Reply, user_data: rawptr),
	on_error:   proc(c: ^Async_Conn, err: Error, user_data: rawptr),
	on_close:   proc(c: ^Async_Conn, user_data: rawptr),
	user_data:  rawptr,
}

// Async_State is the async connection lifecycle state.
Async_State :: enum u8 {
	Uninitialized,
	Connecting,
	Startup,
	Ready,
	Closed,
	Failed,
}

// Async_Conn drives the RESP core directly over one onaz:net/loop socket.
Async_Conn :: struct {
	loop:                 ^nloop.Loop,
	socket:               nloop.Socket,
	ctx:                  nloop.Context,
	allocator:            mem.Allocator,
	cbs:                  Async_Callbacks,
	state:                Async_State,
	recv_buf:             []u8,
	recv_pos:             int,
	recv_len:             int,
	send_buf:             [dynamic]u8,
	pending:              [dynamic]u8,
	pending_off:          int,
	nodes:                [dynamic]Node,
	startup_pending:      int,
	startup_auth_pending: bool,
	error_notified:       bool,
	close_notified:       bool,
	destroying:           bool,
}

@(private)
_conn_tls_compact :: proc(c: ^Conn, consumed: int) {
	if consumed <= 0 { return }
	n := min(consumed, c.tls_wire_len)
	rem := c.tls_wire_len - n
	if rem > 0 { copy(c.tls_wire[:rem], c.tls_wire[n:c.tls_wire_len]) }
	c.tls_wire_len = rem
}

@(private, require_results)
_conn_send_all :: proc(c: ^Conn, data: []u8) -> Error {
	if !c.use_tls { return _conn_raw_send_all(c, data) }
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	sent := 0
	for sent < len(data) {
		end := min(sent + tls.MAX_PLAINTEXT_LEN, len(data))
		n, terr := tls.client_encrypt(&c.tls_client, out[:], data[sent:end])
		if terr != .None { return .Io_Error }
		if err := _conn_raw_send_all(c, out[:n]); err != .None { return err }
		sent = end
	}
	return .None
}

@(private, require_results)
_conn_tls_recv_some :: proc(c: ^Conn, dst: []u8) -> (int, Error) {
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	for {
		if c.tls_wire_len > 0 {
			consumed, written, ev, ferr := tls.client_feed(
				&c.tls_client,
				c.tls_wire[:c.tls_wire_len],
				out[:],
			)
			if written > 0 {
				if serr := _conn_raw_send_all(c, out[:written]); serr != .None { return 0, serr }
			}
			if consumed > 0 { _conn_tls_compact(c, consumed) }
			if ferr == .Need_More_Data {
				if consumed > 0 { continue }
			} else if ferr != .None {
				return 0, .Io_Error
			} else if ev.kind == .Application_Data {
				if len(ev.data) > len(dst) { return 0, .Protocol_Error }
				if len(ev.data) > 0 {
					copy(dst[:len(ev.data)], ev.data)
					return len(ev.data), .None
				}
				continue
			} else if ev.kind == .Alert || ev.kind == .Close_Notify {
				return 0, .Closed
			} else if consumed > 0 {
				continue
			}
		}
		if c.tls_wire_len >= len(c.tls_wire) { return 0, .Protocol_Error }
		n, rerr := _conn_raw_recv_some(c, c.tls_wire[c.tls_wire_len:])
		if rerr != .None { return 0, rerr }
		c.tls_wire_len += n
	}
}

@(private, require_results)
_conn_tls_handshake :: proc(c: ^Conn, opts: Connect_Options) -> Error {
	tcfg := tls.Client_Config{server_name = opts.host}
	state: ^tls.X25519MLKEM768_State = nil
	alloc := _conn_alloc(c)
	if opts.quantum_safe {
		allocated, aerr := tls.client_hybrid_state_alloc(alloc)
		if aerr != nil { return .Out_Of_Memory }
		state = allocated
		tcfg.hybrid = state
	}
	defer if state != nil {
		tls.client_hybrid_state_free(&c.tls_client, state, alloc)
	}
	if terr := tls.client_init(&c.tls_client, tcfg); terr != .None { return .Io_Error }
	out: [tls.MAX_CIPHERTEXT_RECORD]u8
	hn, herr := tls.client_start_handshake(&c.tls_client, out[:])
	if herr != .None { return .Io_Error }
	if serr := _conn_raw_send_all(c, out[:hn]); serr != .None { return serr }
	for tls.client_state(&c.tls_client) != .Connected {
		if c.tls_wire_len > 0 {
			consumed, written, ev, ferr := tls.client_feed(
				&c.tls_client,
				c.tls_wire[:c.tls_wire_len],
				out[:],
			)
			if written > 0 {
				if serr := _conn_raw_send_all(c, out[:written]); serr != .None { return serr }
			}
			if consumed > 0 { _conn_tls_compact(c, consumed) }
			if ferr != .None && ferr != .Need_More_Data { return .Io_Error }
			if ev.kind == .Alert || ev.kind == .Close_Notify { return .Io_Error }
			if tls.client_state(&c.tls_client) == .Connected { break }
			if consumed > 0 { continue }
		}
		if c.tls_wire_len >= len(c.tls_wire) { return .Protocol_Error }
		n, rerr := _conn_raw_recv_some(c, c.tls_wire[c.tls_wire_len:])
		if rerr != .None { return rerr }
		c.tls_wire_len += n
	}
	c.use_tls = true
	return .None
}

@(private, require_results)
_async_alloc :: proc(c: ^Async_Conn) -> mem.Allocator {
	if c.allocator.procedure != nil { return c.allocator }
	return context.allocator
}

@(private, require_results)
_async_map_loop_error :: proc(err: nloop.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Closed:
		return .Closed
	case .Invalid, .Unsupported, .Permission_Denied, .System, .Capacity, .Allocation,
	     .Backpressure:
		return .Io_Error
	}
	return .Io_Error
}

@(private, require_results)
_async_endpoint :: proc(host: string, port_in: u16) -> (ep: net.Endpoint, err: Error) {
	port := int(port_in)
	if port == 0 { port = REDIS_DEFAULT_PORT }
	if addr4, ok4 := net.parse_ip4_address(host); ok4 {
		return net.Endpoint{address = addr4, port = port}, .None
	}
	if addr6, ok6 := net.parse_ip6_address(host); ok6 {
		return net.Endpoint{address = addr6, port = port}, .None
	}
	ep4, derr := net.resolve_ip4(host)
	if derr != nil {
		return {}, .Io_Error
	}
	ep4.port = port
	return ep4, .None
}

@(private, require_results)
_async_encode_startup :: proc(c: ^Async_Conn, opts: Connect_Options) -> Error {
	if len(opts.username) > 0 || len(opts.password) > 0 {
		err: Error
		if len(opts.username) > 0 {
			err = encode_cmd(&c.send_buf, "AUTH", opts.username, opts.password)
		} else {
			err = encode_cmd(&c.send_buf, "AUTH", opts.password)
		}
		if err != .None { return err }
		c.startup_pending += 1
		c.startup_auth_pending = true
	}
	if opts.resp3 {
		if err := encode_cmd(&c.send_buf, "HELLO", "3"); err != .None { return err }
		c.startup_pending += 1
	}
	if opts.db > 0 {
		tmp: [24]u8
		db_s := strconv.write_int(tmp[:], i64(opts.db), 10)
		if err := encode_cmd(&c.send_buf, "SELECT", db_s); err != .None { return err }
		c.startup_pending += 1
	}
	return .None
}

@(private)
_async_release_buffers :: proc(c: ^Async_Conn) {
	if c == nil { return }
	alloc := _async_alloc(c)
	if raw_data(c.recv_buf) != nil { delete(c.recv_buf, alloc) }
	if raw_data(c.send_buf) != nil { delete(c.send_buf) }
	if raw_data(c.pending) != nil { delete(c.pending) }
	if raw_data(c.nodes) != nil { delete(c.nodes) }
	c.recv_buf = nil
	c.send_buf = {}
	c.pending = {}
	c.nodes = {}
	c.recv_pos = 0
	c.recv_len = 0
	c.pending_off = 0
}

@(private, require_results)
_async_ensure_recv :: proc(c: ^Async_Conn, need: int) -> Error {
	if len(c.recv_buf) >= need { return .None }
	alloc := _async_alloc(c)
	new_len := max(len(c.recv_buf) * 2, need, ASYNC_RECV_BASE)
	buf, aerr := make([]u8, new_len, alloc)
	if aerr != nil { return .Out_Of_Memory }
	if c.recv_len > 0 { copy(buf[:c.recv_len], c.recv_buf[:c.recv_len]) }
	if raw_data(c.recv_buf) != nil { delete(c.recv_buf, alloc) }
	c.recv_buf = buf
	return .None
}

@(private)
_async_shrink :: proc(c: ^Async_Conn) {
	if c == nil { return }
	alloc := _async_alloc(c)
	if len(c.recv_buf) > ASYNC_RECV_BASE * 2 && c.recv_len <= ASYNC_RECV_BASE {
		if buf, aerr := make([]u8, ASYNC_RECV_BASE, alloc); aerr == nil {
			if c.recv_len > 0 { copy(buf[:c.recv_len], c.recv_buf[:c.recv_len]) }
			old := c.recv_buf
			c.recv_buf = buf
			delete(old)
		}
	}
	if cap(c.send_buf) > ASYNC_SEND_BASE * 2 && len(c.send_buf) == 0 {
		if nb, aerr := make([dynamic]u8, 0, ASYNC_SEND_BASE, alloc); aerr == nil {
			old := c.send_buf
			c.send_buf = nb
			delete(old)
		}
	}
}

@(private, require_results)
_async_store_suffix :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if len(data) == 0 { return .None }
	start := len(c.pending)
	if c.pending_off > 0 {
		rem := start - c.pending_off
		if rem > 0 { copy(c.pending[:rem], c.pending[c.pending_off:]) }
		c.pending_off = 0
		start = rem
		if rerr := non_zero_resize(&c.pending, start + len(data)); rerr != nil { return .Out_Of_Memory }
	} else if rerr := non_zero_resize(&c.pending, start + len(data)); rerr != nil {
		return .Out_Of_Memory
	}
	copy(c.pending[start:start + len(data)], data)
	return .None
}

@(private, require_results)
_async_flush_pending :: proc(c: ^Async_Conn) -> Error {
	for c.pending_off < len(c.pending) {
		n, werr := nloop.write(c.loop, c.socket, c.pending[c.pending_off:])
		if n > 0 { c.pending_off += n }
		if werr != .None && werr != nloop.Error.Backpressure { return _async_map_loop_error(werr) }
		if werr == nloop.Error.Backpressure { return .None }
	}
	clear(&c.pending)
	c.pending_off = 0
	return .None
}

@(private, require_results)
_async_send_wire :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if len(data) == 0 { return .None }
	if c.pending_off < len(c.pending) { return _async_store_suffix(c, data) }
	n, werr := nloop.write(c.loop, c.socket, data)
	if werr == .None && n == len(data) { return .None }
	if n > 0 && n < len(data) {
		if serr := _async_store_suffix(c, data[n:]); serr != .None { return serr }
		if werr == .None || werr == nloop.Error.Backpressure { return .None }
	}
	if werr == nloop.Error.Backpressure {
		if serr := _async_store_suffix(c, data); serr != .None { return serr }
		return .None
	}
	if werr != .None { return _async_map_loop_error(werr) }
	if n < len(data) { return _async_store_suffix(c, data[n:]) }
	return .None
}

@(private)
_async_notify_close :: proc(c: ^Async_Conn) {
	c.state = .Closed
	if !c.close_notified {
		c.close_notified = true
		if c.cbs.on_close != nil { c.cbs.on_close(c, c.cbs.user_data) }
	}
}

@(private)
_async_fail :: proc(c: ^Async_Conn, err: Error) {
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed { return }
	c.state = .Failed
	if !c.error_notified {
		c.error_notified = true
		if c.cbs.on_error != nil { c.cbs.on_error(c, err, c.cbs.user_data) }
	}
	if c.destroying { return }
	sock := c.socket
	c.socket = 0
	if sock != 0 && c.loop != nil {
		nloop.close(c.loop, sock)
	} else {
		_async_notify_close(c)
	}
}

@(private)
_async_on_open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil || c.destroying || c.state != .Connecting { return }
	if len(c.send_buf) > 0 {
		err := _async_send_wire(c, c.send_buf[:])
		clear(&c.send_buf)
		if err != .None {
			_async_fail(c, err)
			return
		}
		c.state = .Startup
		if c.startup_pending == 0 {
			c.state = .Ready
			if c.cbs.on_connect != nil { c.cbs.on_connect(c, c.cbs.user_data) }
		}
		return
	}
	c.state = .Ready
	if c.cbs.on_connect != nil { c.cbs.on_connect(c, c.cbs.user_data) }
}

@(private)
_async_on_writable :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed { return }
	if err := _async_flush_pending(c); err != .None { _async_fail(c, err) }
}

@(private)
_async_on_connect_error :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil || c.destroying { return }
	_async_fail(c, .Io_Error)
}

@(private)
_async_on_end :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil || c.destroying || c.state == .Closed { return }
	_async_fail(c, .Io_Error)
}

@(private)
_async_on_close :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil { return }
	if c.socket == s { c.socket = 0 }
	if c.destroying { return }
	if c.state != .Closed && c.state != .Failed {
		c.state = .Failed
		if !c.error_notified {
			c.error_notified = true
			if c.cbs.on_error != nil { c.cbs.on_error(c, .Io_Error, c.cbs.user_data) }
		}
	}
	_async_notify_close(c)
}

@(private)
_async_on_data :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	c := (cast(^^Async_Conn)ext)^
	if c == nil || c.destroying || c.state == .Closed || c.state == .Failed { return }
	if c.recv_pos == c.recv_len {
		c.recv_pos = 0
		c.recv_len = 0
	} else if c.recv_pos > 0 {
		rem := c.recv_len - c.recv_pos
		copy(c.recv_buf[:rem], c.recv_buf[c.recv_pos:c.recv_len])
		c.recv_pos = 0
		c.recv_len = rem
	}
	need := c.recv_len + len(data)
	if err := _async_ensure_recv(c, need); err != .None {
		_async_fail(c, err)
		return
	}
	copy(c.recv_buf[c.recv_len:need], data)
	c.recv_len = need
	_async_process(c)
	if !c.destroying && c.state != .Closed && c.state != .Failed { _async_shrink(c) }
}

@(private, require_results)
_async_startup_reply :: proc(c: ^Async_Conn, owned: ^Owned_Reply) -> Error {
	node, ok := reply_root(owned.reply)
	if !ok { return .Protocol_Error }
	if node.kind == .Simple_Error || node.kind == .Bulk_Error {
		if c.startup_auth_pending { return .Auth_Failed }
		return .Server_Error
	}
	c.startup_auth_pending = false
	if c.startup_pending > 0 { c.startup_pending -= 1 }
	if c.startup_pending == 0 && c.state == .Startup {
		c.state = .Ready
		if c.cbs.on_connect != nil { c.cbs.on_connect(c, c.cbs.user_data) }
	}
	return .None
}

@(private)
_async_process :: proc(c: ^Async_Conn) {
	for c.recv_pos < c.recv_len && !c.destroying && c.state != .Closed && c.state != .Failed {
		old_pos := c.recv_pos
		wire := c.recv_buf[old_pos:c.recv_len]
		rep, consumed, perr := resp_parse(wire, &c.nodes, Limits{})
		if perr == .Need_More { break }
		if perr != .None {
			_async_fail(c, perr)
			return
		}
		owned, cerr := reply_clone(rep, wire[:consumed], _async_alloc(c))
		if cerr != .None {
			_async_fail(c, cerr)
			return
		}
		c.recv_pos = old_pos + consumed
		if c.recv_pos == c.recv_len {
			c.recv_pos = 0
			c.recv_len = 0
		}
		if c.state == .Startup {
			serr := _async_startup_reply(c, &owned)
			reply_destroy(&owned)
			if serr != .None {
				_async_fail(c, serr)
				return
			}
			continue
		}
		if c.cbs.on_reply != nil {
			c.cbs.on_reply(c, owned, c.cbs.user_data)
		} else {
			reply_destroy(&owned)
		}
	}
}

// async_connect resolves the endpoint and starts a nonblocking loop connection.
@(require_results)
async_connect :: proc(
	c: ^Async_Conn,
	l: ^nloop.Loop,
	opts: Connect_Options,
	cbs: Async_Callbacks,
	allocator := context.allocator,
) -> Error {
	if c == nil || l == nil || c.state != .Uninitialized { return .Invalid_Argument }
	if len(opts.host) == 0 || opts.db < 0 || opts.use_tls { return .Invalid_Argument }
	c^ = {}
	c.loop = l
	c.allocator = allocator
	c.cbs = cbs
	alloc := _async_alloc(c)
	recv, rerr := make([]u8, ASYNC_RECV_BASE, alloc)
	if rerr != nil {
		c^ = {}
		return .Out_Of_Memory
	}
	c.recv_buf = recv
	sbuf, serr := make([dynamic]u8, 0, ASYNC_SEND_BASE, alloc)
	if serr != nil {
		_async_release_buffers(c)
		c^ = {}
		return .Out_Of_Memory
	}
	c.send_buf = sbuf
	clear(&c.send_buf)
	if sen := _async_encode_startup(c, opts); sen != .None {
		_async_release_buffers(c)
		c^ = {}
		return sen
	}
	ep, eperr := _async_endpoint(opts.host, opts.port)
	if eperr != .None {
		_async_release_buffers(c)
		c^ = {}
		return eperr
	}
	c.ctx = nloop.Context{
		ext_size         = size_of(^Async_Conn),
		max_backpressure = ASYNC_MAX_BACKPRESSURE,
		on_open          = _async_on_open,
		on_writable      = _async_on_writable,
		on_connect_error = _async_on_connect_error,
		on_end           = _async_on_end,
		on_close         = _async_on_close,
		on_data          = _async_on_data,
	}
	s, lerr := nloop.connect(l, &c.ctx, ep)
	if lerr != .None {
		_async_release_buffers(c)
		c^ = {}
		return _async_map_loop_error(lerr)
	}
	ext := nloop.socket_ext(l, s)
	if ext == nil {
		nloop.close(l, s)
		_async_release_buffers(c)
		c^ = {}
		return .Invalid_Argument
	}
	(cast(^^Async_Conn)ext)^ = c
	c.socket = s
	c.state = .Connecting
	return .None
}

// async_send_cmd encodes and writes one command; replies arrive on on_reply.
@(require_results)
async_send_cmd :: proc(c: ^Async_Conn, args: ..string) -> Error {
	if c == nil { return .Invalid_Argument }
	if c.state != .Ready || c.socket == 0 || c.destroying { return .Closed }
	clear(&c.send_buf)
	if eerr := encode_cmd(&c.send_buf, ..args); eerr != .None { return eerr }
	err := _async_send_wire(c, c.send_buf[:])
	clear(&c.send_buf)
	if err != .None {
		_async_fail(c, err)
		return err
	}
	return .None
}

// async_send_encoded writes encoded RESP bytes for one or more commands in
// one loop write attempt; replies arrive in command order on on_reply.
@(require_results)
async_send_encoded :: proc(c: ^Async_Conn, data: []u8) -> Error {
	if c == nil { return .Invalid_Argument }
	if len(data) == 0 { return .None }
	if c.state != .Ready || c.socket == 0 || c.destroying { return .Closed }
	err := _async_send_wire(c, data)
	if err != .None {
		_async_fail(c, err)
		return err
	}
	return .None
}

// async_close closes the loop socket and fires on_close once.
async_close :: proc(c: ^Async_Conn) {
	if c == nil || c.destroying || c.state == .Uninitialized || c.state == .Closed { return }
	c.state = .Closed
	sock := c.socket
	c.socket = 0
	if sock != 0 && c.loop != nil {
		nloop.close(c.loop, sock)
	} else {
		_async_notify_close(c)
	}
}

// async_destroy closes any live socket and frees all buffers; call outside callbacks.
async_destroy :: proc(c: ^Async_Conn) {
	if c == nil || c.state == .Uninitialized { return }
	c.destroying = true
	if c.socket != 0 && c.loop != nil {
		sock := c.socket
		c.socket = 0
		nloop.close(c.loop, sock)
	}
	_async_release_buffers(c)
	c^ = {}
}
