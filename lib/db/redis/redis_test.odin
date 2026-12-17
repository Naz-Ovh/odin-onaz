// Offline RESP core, encoder, pool and loopback blocking/async driver tests.
package redis
import "core:mem"
import "core:net"
import "core:strconv"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import nloop "onaz:net/loop"
// --- core parse tests ---
@(private)
_ok_parse :: proc(t: ^testing.T, nodes: ^[dynamic]Node, text: string) -> (Reply, []u8) {
	raw := transmute([]u8)text
	rep, consumed, err := resp_parse(raw, nodes)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, consumed, len(raw))
	return rep, raw
}
@(test)
test_parse_resp2_resp3_types :: proc(t: ^testing.T) {
	nodes: [dynamic]Node
	defer delete(nodes)
	rep, _ := _ok_parse(t, &nodes, "+OK\r\n"); n, _ := reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Simple_String); testing.expect_value(t, n.str_val, "OK")
	rep, _ = _ok_parse(t, &nodes, "-ERR bad\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Simple_Error); testing.expect_value(t, n.str_val, "ERR bad")
	rep, _ = _ok_parse(t, &nodes, ":123456\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Integer); testing.expect_value(t, n.int_val, i64(123456))
	rep, _ = _ok_parse(t, &nodes, ":-9223372036854775808\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.int_val, min(i64))
	rep, _ = _ok_parse(t, &nodes, "$5\r\nhello\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Bulk_String); testing.expect_value(t, n.str_val, "hello")
	rep, _ = _ok_parse(t, &nodes, "$-1\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Nil)
	rep, _ = _ok_parse(t, &nodes, "!4\r\nboom\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Bulk_Error); testing.expect_value(t, n.str_val, "boom")
	rep, _ = _ok_parse(t, &nodes, "=15\r\ntxt:Some string\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Verbatim_String); testing.expect_value(t, n.str_val, "txt:Some string")
	rep, _ = _ok_parse(t, &nodes, "_\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Nil)
	rep, _ = _ok_parse(t, &nodes, "#t\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Boolean); testing.expect_value(t, n.bool_val, true)
	rep, _ = _ok_parse(t, &nodes, "#f\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.bool_val, false)
	rep, _ = _ok_parse(t, &nodes, ",3.25\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Double); testing.expect(t, abs(n.float_val - 3.25) < 1e-9, "double")
	rep, _ = _ok_parse(t, &nodes, ",1.5e2\r\n"); n, _ = reply_root(rep); testing.expect(t, abs(n.float_val - 150.0) < 1e-9, "double exp")
	rep, _ = _ok_parse(t, &nodes, "(123456789012345678901234567890\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Big_Number); testing.expect_value(t, n.str_val, "123456789012345678901234567890")
	rep, _ = _ok_parse(t, &nodes, "*2\r\n$3\r\nfoo\r\n:42\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Array); testing.expect_value(t, reply_len(rep, n), 2)
	c0, _ := reply_child(rep, n, 0); c1, _ := reply_child(rep, n, 1); testing.expect_value(t, c0.str_val, "foo"); testing.expect_value(t, c1.int_val, i64(42))
	rep, _ = _ok_parse(t, &nodes, "%2\r\n+k\r\n:1\r\n+o\r\n+v\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Map); testing.expect_value(t, reply_len(rep, n), 4)
	rep, _ = _ok_parse(t, &nodes, "~2\r\n+a\r\n+b\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Set); testing.expect_value(t, reply_len(rep, n), 2)
	rep, _ = _ok_parse(t, &nodes, ">3\r\n$7\r\nmessage\r\n$2\r\nch\r\n$5\r\nhello\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Push); testing.expect_value(t, reply_len(rep, n), 3)
	rep, _ = _ok_parse(t, &nodes, "|1\r\n+ttl\r\n:60\r\n"); n, _ = reply_root(rep); testing.expect_value(t, n.kind, Value_Kind.Attribute); testing.expect_value(t, reply_len(rep, n), 2)
	rep, _ = _ok_parse(t, &nodes, "*2\r\n*2\r\n:1\r\n:2\r\n%1\r\n+k\r\n*1\r\n+x\r\n"); n, _ = reply_root(rep)
	inner, _ := reply_child(rep, n, 0); m, _ := reply_child(rep, n, 1)
	testing.expect_value(t, inner.kind, Value_Kind.Array); testing.expect_value(t, inner.child_start, u32(3)); testing.expect_value(t, inner.child_count, u32(2))
	testing.expect_value(t, m.kind, Value_Kind.Map); testing.expect_value(t, m.child_count, u32(2))
	mv, _ := reply_child(rep, m, 1); leaf, _ := reply_child(rep, mv, 0); testing.expect_value(t, mv.kind, Value_Kind.Array); testing.expect_value(t, leaf.str_val, "x")
}
@(test)
test_parse_partial_and_pipeline_frames :: proc(t: ^testing.T) {
	nodes: [dynamic]Node
	defer delete(nodes)
	samples := [6]string{"+OK\r\n", "$5\r\nhello\r\n", "*2\r\n:1\r\n*2\r\n+a\r\n+b\r\n", "%2\r\n+k\r\n:1\r\n+o\r\n+v\r\n", "|1\r\n+ttl\r\n:60\r\n", ">2\r\n+msg\r\n+hi\r\n"}
	for sample in samples {
		raw := transmute([]u8)sample
		for cut in 0 ..< len(raw) {
			_, consumed, err := resp_parse(raw[:cut], &nodes)
			testing.expect_value(t, err, Error.Need_More)
			testing.expect_value(t, consumed, 0)
		}
		rep, consumed, err := resp_parse(raw, &nodes)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, consumed, len(raw))
		_, ok := reply_root(rep)
		testing.expect(t, ok, "root")
	}
	stream := "+OK\r\n:7\r\n$5\r\nhello\r\n*2\r\n+a\r\n+b\r\n%1\r\n+k\r\n:1\r\n"
	raw := transmute([]u8)stream
	off := 0
	lens := [5]int{5, 4, 11, 12, 12}
	kinds := [5]Value_Kind{.Simple_String, .Integer, .Bulk_String, .Array, .Map}
	for idx in 0 ..< 5 {
		rep, consumed, err := resp_parse(raw[off:], &nodes)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, consumed, lens[idx])
		node, _ := reply_root(rep)
		testing.expect_value(t, node.kind, kinds[idx])
		off += consumed
	}
	testing.expect_value(t, off, len(raw))
}
@(test)
test_parse_limits_and_protocol_errors :: proc(t: ^testing.T) {
	nodes: [dynamic]Node
	defer delete(nodes)
	check :: proc(t: ^testing.T, nodes: ^[dynamic]Node, s: string, want: Error, lim := Limits{}) {
		_, consumed, err := resp_parse(transmute([]u8)s, nodes, lim)
		testing.expect_value(t, err, want)
		if want != .None { testing.expect_value(t, consumed, 0) }
	}
	check(t, &nodes, "+OK\r", .Need_More)
	check(t, &nodes, "+OK\rX", .Protocol_Error)
	check(t, &nodes, ":12x\r\n", .Protocol_Error)
	check(t, &nodes, ":-9223372036854775809\r\n", .Protocol_Error)
	check(t, &nodes, "$-2\r\n", .Protocol_Error)
	check(t, &nodes, "$3\r\nab\r\n", .Need_More)
	check(t, &nodes, "$3\r\nabcd\r\n", .Protocol_Error)
	check(t, &nodes, "?bad\r\n", .Protocol_Error)
	check(t, &nodes, "#x\r\n", .Protocol_Error)
	check(t, &nodes, "*1\r\n*1\r\n*1\r\n:1\r\n", .Limit_Exceeded, Limits{max_depth = 1})
	check(t, &nodes, "*2\r\n+a\r\n+b\r\n", .Limit_Exceeded, Limits{max_nodes = 2})
	check(t, &nodes, "$5\r\nhello\r\n", .Limit_Exceeded, Limits{max_bulk_len = 4})
	check(t, &nodes, "*2\r\n:1\r\n:2\r\n", .Limit_Exceeded, Limits{max_agg_len = 1})
}
@(test)
test_owned_reply_and_helpers :: proc(t: ^testing.T) {
	nodes: [dynamic]Node
	defer delete(nodes)
	wire_buf: [11]u8
	copy(wire_buf[:], "$5\r\nhello\r\n")
	wire := wire_buf[:]
	rep, consumed, err := resp_parse(wire, &nodes)
	testing.expect_value(t, err, Error.None)
	owned, cerr := reply_clone(rep, wire[:consumed])
	testing.expect_value(t, cerr, Error.None)
	wire_buf[2] = 'X'
	wire_buf[3] = 'Y'
	testing.expect_value(t, owned.reply.nodes[0].str_val, "hello")
	got, gerr := reply_string(owned.reply)
	testing.expect_value(t, gerr, Error.None)
	testing.expect_value(t, got, "hello")
	reply_destroy(&owned)
	raw := transmute([]u8)string(":99\r\n")
	rep, _, _ = resp_parse(raw, &nodes)
	v, ierr := reply_integer(rep)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, v, i64(99))
	raw = transmute([]u8)string("-ERR x\r\n")
	rep, _, _ = resp_parse(raw, &nodes)
	testing.expect_value(t, reply_status_error(rep), Error.Server_Error)
	raw = transmute([]u8)string("$-1\r\n")
	rep, _, _ = resp_parse(raw, &nodes)
	_, nerr := reply_string(rep)
	testing.expect_value(t, nerr, Error.Nil_Reply)
}
@(test)
test_encoder_commands_and_bytes :: proc(t: ^testing.T) {
	dst: [dynamic]u8
	defer delete(dst)
	testing.expect_value(t, encode_cmd(&dst, "SET", "key", "value"), Error.None)
	testing.expect_value(t, string(dst[:]), "*3\r\n$3\r\nSET\r\n$3\r\nkey\r\n$5\r\nvalue\r\n")
	testing.expect_value(t, encode_cmd(&dst, "PING"), Error.None)
	testing.expect_value(t, string(dst[:]), "*3\r\n$3\r\nSET\r\n$3\r\nkey\r\n$5\r\nvalue\r\n*1\r\n$4\r\nPING\r\n")
	before := len(dst)
	testing.expect_value(t, encode_cmd(&dst, "ECHO", ""), Error.None)
	testing.expect_value(t, string(dst[before:]), "*2\r\n$4\r\nECHO\r\n$0\r\n\r\n")
	before = len(dst)
	testing.expect_value(t, encode_cmd(&dst), Error.Invalid_Argument)
	testing.expect_value(t, len(dst), before)
	bd: [dynamic]u8
	defer delete(bd)
	bin := []u8{'a', '\r', '\n', 0, 255}
	args := [][]u8{transmute([]u8)string("SET"), transmute([]u8)string("k"), bin}
	testing.expect_value(t, encode_cmd_bytes(&bd, args), Error.None)
	testing.expect_value(t, string(bd[:]), "*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$5\r\na\r\n\x00\xff\r\n")
	long := make([]u8, 123)
	defer delete(long)
	for &b in long { b = 'x' }
	before = len(bd)
	ba := [][]u8{transmute([]u8)string("ECHO"), long[:]}
	testing.expect_value(t, encode_cmd_bytes(&bd, ba), Error.None)
	prefix := "*2\r\n$4\r\nECHO\r\n$123\r\n"
	testing.expect(t, string(bd[before:before + len(prefix)]) == prefix, "123 len")
	testing.expect_value(t, len(bd) - before, len(prefix) + 123 + 2)
}
// --- pool tests ---
@(test)
test_pool_policy :: proc(t: ^testing.T) {
	p: Pool
	cfg := DEFAULT_POOL_CONFIG
	cfg.max_size = 1
	cfg.wait_timeout_ms = 1_000
	cfg.reserve_timeout_ms = 50
	cfg.reserve_size = 1
	cfg.max_lifetime_ms = 100_000
	cfg.idle_timeout_ms = 1_000
	cfg.lifetime_jitter_pct = 25
	cfg.jitter_seed = 3
	testing.expect_value(t, pool_init(&p, cfg), Error.None)
	c1 := rawptr(uintptr(0x1001))
	c2 := rawptr(uintptr(0x1002))
	r1, e1 := pool_acquire(&p, 100)
	testing.expect(t, e1 == .None && r1.action == .Connect, "connect 1")
	testing.expect_value(t, pool_attach(&p, r1.handle, c1, 100), Error.None)
	w2, e2 := pool_acquire(&p, 110)
	testing.expect(t, e2 == .None && w2.action == .Wait, "waiter 2")
	w3, e3 := pool_acquire(&p, 120)
	testing.expect(t, e3 == .None && w3.action == .Wait, "waiter 3")
	_, _ = pool_release(&p, r1.handle, 130)
	w2b, ew2 := pool_acquire(&p, 140, w2.waiter)
	testing.expect(t, ew2 == .None && w2b.action == .Acquired && w2b.connection == c1, "fifo front")
	_, _ = pool_release(&p, w2b.handle, 150)
	w3b, ew3 := pool_acquire(&p, 160, w3.waiter)
	testing.expect(t, ew3 == .None && w3b.action == .Acquired && w3b.connection == c1, "fifo next")
	_, _ = pool_release(&p, w3b.handle, 170)
	rb, eb := pool_acquire(&p, 1_000)
	testing.expect(t, eb == .None && rb.action == .Acquired, "reuse idle")
	wt, ewt := pool_acquire(&p, 1_010)
	testing.expect(t, ewt == .None && wt.action == .Wait, "timeout waiter")
	_, tex := pool_acquire(&p, 2_100, wt.waiter)
	testing.expect_value(t, tex, Error.Timeout)
	wr, ewr := pool_acquire(&p, 3_000)
	testing.expect(t, ewr == .None && wr.action == .Wait, "reserve waiter")
	wr3, ewr3 := pool_acquire(&p, 3_060, wr.waiter)
	testing.expect(t, ewr3 == .None && wr3.action == .Connect, "reserve connect")
	testing.expect_value(t, pool_attach(&p, wr3.handle, c2, 3_060), Error.None)
	testing.expect_value(t, pool_stats(&p).checked_out, 2)
	idx := int(u32(u64(wr3.handle)))
	d := p.slots[idx].deadline_ms - p.slots[idx].created_ms
	testing.expect(t, d >= 100_000 && d <= 125_000, "jitter")
	_, _ = pool_release(&p, rb.handle, 3_070)
	_, _ = pool_release(&p, wr3.handle, 3_070)
	testing.expect_value(t, len(pool_sweep(&p, 3_080)), 0)
	_, stale := pool_release(&p, r1.handle, 3_100)
	testing.expect_value(t, stale, Error.Invalid_Argument)
	ev2 := pool_destroy(&p)
	testing.expect_value(t, len(ev2), 2)
	_, derr := pool_discard(&p, wr3.handle)
	testing.expect_value(t, derr, Error.Invalid_Argument)
	bad := DEFAULT_POOL_CONFIG
	bad.max_size = 0
	testing.expect_value(t, pool_init(&p, bad), Error.Invalid_Argument)
}
// --- mock Redis loop server ---
@(private)
Mock_Reply :: struct {
	cmd:   string,
	reply: string,
}
@(private, rodata)
MOCK_REPLIES := [?]Mock_Reply{
	{"PING", "+PONG\r\n"},
	{"DECR", ":0\r\n"},
	{"INCR", ":1\r\n"},
	{"DEL", ":1\r\n"},
	{"EXISTS", ":1\r\n"},
	{"EXPIRE", ":1\r\n"},
	{"HSET", ":1\r\n"},
	{"ZADD", ":1\r\n"},
	{"TTL", ":42\r\n"},
	{"MGET", "*3\r\n$1\r\n1\r\n$1\r\n2\r\n$-1\r\n"},
	{"MSET", "+OK\r\n"},
	{"HGET", "$1\r\nv\r\n"},
	{"HGETALL", "*2\r\n$1\r\nf\r\n$1\r\nv\r\n"},
	{"LPUSH", ":2\r\n"},
	{"RPUSH", ":3\r\n"},
	{"LPOP", "$1\r\nb\r\n"},
	{"RPOP", "$1\r\nc\r\n"},
	{"LRANGE", "*1\r\n$1\r\na\r\n"},
	{"SADD", ":2\r\n"},
	{"SMEMBERS", "*2\r\n$1\r\nx\r\n$1\r\ny\r\n"},
	{"ZRANGE", "*2\r\n$1\r\n1\r\n$1\r\nm\r\n"},
	{"SUBSCRIBE", "*3\r\n$9\r\nsubscribe\r\n$2\r\nch\r\n:1\r\n"},
	{"XADD", "$3\r\n1-0\r\n"},
	{"XREAD", "*0\r\n"},
}
@(private)
Mock_Out :: struct {
	buf: [4096]u8,
	len: int,
}
@(private)
Mock_Conn :: struct {
	srv:         ^Mock_Server,
	recv:        [8192]u8,
	recv_len:    int,
	nodes:       [dynamic]Node,
	multi:       bool,
	multi_count: int,
}
@(private)
Mock_Server :: struct {
	sock:        nloop.Socket,
	ctx:         nloop.Context,
	accepted:    int,
	closed:      int,
	queries:     int,
	published:   int,
	multi_execs: int,
	auth_ok:     bool,
	hello3:      bool,
	selected_db: int,
	last_key:    [64]u8,
	key_len:     int,
	last_val:    [64]u8,
	val_len:     int,
}
@(private)
_mo_put :: proc(o: ^Mock_Out, s: string) -> bool {
	if len(s) == 0 { return true }
	if o.len + len(s) > len(o.buf) { return false }
	copy(o.buf[o.len:o.len + len(s)], transmute([]u8)s)
	o.len += len(s)
	return true
}
@(private)
_mo_num :: proc(o: ^Mock_Out, v: i64) -> bool {
	tmp: [24]u8
	return _mo_put(o, strconv.write_int(tmp[:], v, 10))
}
@(private)
_mo_bulk :: proc(o: ^Mock_Out, s: string) -> bool {
	if !_mo_put(o, "$") || !_mo_num(o, i64(len(s))) || !_mo_put(o, "\r\n") { return false }
	return _mo_put(o, s) && _mo_put(o, "\r\n")
}
@(private)
_m_chunk :: proc(rep: Reply, idx: int) -> (string, bool) {
	root, ok := reply_root(rep)
	if !ok { return "", false }
	node, cok := reply_child(rep, root, idx)
	if !cok { return "", false }
	switch node.kind {
	case .Simple_String, .Bulk_String, .Simple_Error, .Bulk_Error, .Verbatim_String, .Big_Number:
		return node.str_val, true
	case .Nil, .Integer, .Boolean, .Double, .Array, .Map, .Set, .Push, .Attribute:
		return "", false
	}
	return "", false
}
@(private)
_m_count :: proc(rep: Reply) -> int {
	root, ok := reply_root(rep)
	if !ok || root.kind != .Array { return -1 }
	return reply_len(rep, root)
}
@(private)
_m_reply :: proc(srv: ^Mock_Server, mc: ^Mock_Conn, rep: Reply, o: ^Mock_Out) -> bool {
	argc := _m_count(rep)
	cmd, ok := _m_chunk(rep, 0)
	if argc <= 0 || !ok { return _mo_put(o, "-ERR protocol\r\n") }
	if mc.multi && cmd != "EXEC" && cmd != "DISCARD" && cmd != "MULTI" {
		mc.multi_count += 1
		return _mo_put(o, "+QUEUED\r\n")
	}
	switch cmd {
	case "AUTH":
		pw, _ := _m_chunk(rep, argc - 1)
		if argc == 3 {
			user, _ := _m_chunk(rep, 1)
			if user != "user" || pw != "secret" { return _mo_put(o, "-WRONGPASS bad\r\n") }
		} else if pw != "secret" { return _mo_put(o, "-WRONGPASS bad\r\n") }
		srv.auth_ok = true
		return _mo_put(o, "+OK\r\n")
	case "HELLO":
		v, _ := _m_chunk(rep, 1)
		if v == "3" { srv.hello3 = true }
		return _mo_put(o, "%2\r\n$6\r\nserver\r\n$5\r\nredis\r\n$5\r\nproto\r\n:3\r\n")
	case "SELECT":
		a, _ := _m_chunk(rep, 1)
		if v, vok := _parse_i64(transmute([]u8)a); vok { srv.selected_db = int(v) }
		return _mo_put(o, "+OK\r\n")
	case "SET":
		k, _ := _m_chunk(rep, 1)
		v, _ := _m_chunk(rep, 2)
		n := min(len(k), len(srv.last_key))
		copy(srv.last_key[:n], transmute([]u8)k[:n])
		srv.key_len = n
		n = min(len(v), len(srv.last_val))
		copy(srv.last_val[:n], transmute([]u8)v[:n])
		srv.val_len = n
		return _mo_put(o, "+OK\r\n")
	case "GET":
		k, _ := _m_chunk(rep, 1)
		if string(srv.last_key[:srv.key_len]) != k { return _mo_put(o, "$-1\r\n") }
		return _mo_bulk(o, string(srv.last_val[:srv.val_len]))
	case "PUBLISH":
		srv.published += 1
		return _mo_put(o, ":1\r\n")
	case "MULTI":
		mc.multi = true
		mc.multi_count = 0
		return _mo_put(o, "+OK\r\n")
	case "EXEC":
		if !mc.multi { return _mo_put(o, "-ERR EXEC without MULTI\r\n") }
		if !_mo_put(o, "*") || !_mo_num(o, i64(mc.multi_count)) || !_mo_put(o, "\r\n") { return false }
		for _ in 0 ..< mc.multi_count {
			if !_mo_put(o, "+OK\r\n") { return false }
		}
		mc.multi = false
		mc.multi_count = 0
		srv.multi_execs += 1
		return true
	case "DISCARD":
		mc.multi = false
		mc.multi_count = 0
		return _mo_put(o, "+OK\r\n")
	case:
		for e in MOCK_REPLIES {
			if e.cmd == cmd { return _mo_put(o, e.reply) }
		}
		return _mo_put(o, "-ERR unknown\r\n")
	}
}
@(private)
_mock_open :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	srv := cast(^Mock_Server)l.user_data
	if srv == nil { return }
	mc := new(Mock_Conn, context.allocator)
	mc.srv = srv
	ext := nloop.socket_ext(l, s)
	if ext != nil { (cast(^^Mock_Conn)ext)^ = mc }
	srv.accepted += 1
}
@(private)
_mock_data :: proc(l: ^nloop.Loop, s: nloop.Socket, data: []u8) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	mc := (cast(^^Mock_Conn)ext)^
	if mc == nil || mc.recv_len + len(data) > len(mc.recv) {
		nloop.close(l, s)
		return
	}
	copy(mc.recv[mc.recv_len:mc.recv_len + len(data)], data)
	mc.recv_len += len(data)
	for mc.recv_len > 0 {
		rep, consumed, perr := resp_parse(mc.recv[:mc.recv_len], &mc.nodes, Limits{})
		if perr == .Need_More { break }
		if perr != .None {
			nloop.close(l, s)
			return
		}
		out: Mock_Out
		if !_m_reply(mc.srv, mc, rep, &out) {
			nloop.close(l, s)
			return
		}
		if out.len > 0 {
			n, werr := nloop.write(l, s, out.buf[:out.len])
			if werr != .None || n != out.len {
				nloop.close(l, s)
				return
			}
		}
		mc.srv.queries += 1
		rem := mc.recv_len - consumed
		if rem > 0 { copy(mc.recv[:rem], mc.recv[consumed:mc.recv_len]) }
		mc.recv_len = rem
	}
}
@(private)
_mock_end :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	nloop.close(l, s)
}
@(private)
_mock_close :: proc(l: ^nloop.Loop, s: nloop.Socket) {
	ext := nloop.socket_ext(l, s)
	if ext == nil { return }
	mc := (cast(^^Mock_Conn)ext)^
	if mc != nil {
		srv := mc.srv
		if raw_data(mc.nodes) != nil { delete(mc.nodes) }
		free(mc, context.allocator)
		(cast(^^Mock_Conn)ext)^ = nil
		if srv != nil { srv.closed += 1 }
	}
}
@(private)
_mock_start :: proc(srv: ^Mock_Server, l: ^nloop.Loop) -> (u16, bool) {
	l.user_data = srv
	srv.ctx = nloop.Context{
		ext_size         = size_of(^Mock_Conn),
		max_backpressure = 64 * 1024,
		on_open          = _mock_open,
		on_data          = _mock_data,
		on_end           = _mock_end,
		on_close         = _mock_close,
	}
	sock, lerr := nloop.listen(l, &srv.ctx, net.Endpoint{address = net.IP4_Loopback, port = 0})
	if lerr != .None { return 0, false }
	srv.sock = sock
	port, perr := nloop.local_port(l, sock)
	if perr != .None { return 0, false }
	return u16(port), true
}
@(private)
_pump_until :: proc(t: ^testing.T, l: ^nloop.Loop, cond: proc(ud: rawptr) -> bool, ud: rawptr) -> bool {
	start := time.tick_now()
	for !cond(ud) {
		if time.tick_diff(start, time.tick_now()) >= 5 * time.Second {
			testing.expectf(t, false, "loop pump timed out")
			return false
		}
		if err := nloop.loop_run_once(l, 10); err != .None {
			testing.expect_value(t, err, nloop.Error.None)
			return false
		}
	}
	return true
}
@(private)
_track_setup :: proc(t: ^testing.T, l: ^nloop.Loop) -> mem.Allocator {
	track := new(mem.Tracking_Allocator, context.allocator)
	mem.tracking_allocator_init(track, context.allocator)
	alloc := mem.tracking_allocator(track)
	testing.expect_value(t, nloop.loop_init(l, 64, 64, alloc), nloop.Error.None)
	return alloc
}
@(private)
_track_teardown :: proc(t: ^testing.T, l: ^nloop.Loop, alloc: mem.Allocator) {
	nloop.loop_destroy(l)
	track := cast(^mem.Tracking_Allocator)alloc.data
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(track)
	free(track, context.allocator)
}
// --- blocking driver test ---
@(private)
Block_Ctx :: struct {
	port:    u16,
	done:    i32,
	failure: int,
}
@(private)
_blk_fail :: proc(ctx: ^Block_Ctx, code: int) -> bool {
	if ctx.failure == 0 { ctx.failure = code }
	return false
}
@(private)
_chk_str :: proc(ctx: ^Block_Ctx, r: Owned_Reply, want: string, code: int) -> bool {
	owned := r
	s, err := reply_string(owned.reply)
	ok := err == .None && s == want
	reply_destroy(&owned)
	if !ok { return _blk_fail(ctx, code) }
	return true
}
@(private)
_blk_typed :: proc(ctx: ^Block_Ctx, c: ^Conn) -> bool {
	if err := set(c, "k", "hello"); err != .None { return _blk_fail(ctx, 10) }
	r, err := get(c, "k")
	if err != .None { return _blk_fail(ctx, 11) }
	if !_chk_str(ctx, r, "hello", 12) { return false }
	if serr := set_ex(c, "k2", "v2", 60); serr != .None { return _blk_fail(ctx, 13) }
	if _, nerr := get(c, "missing"); nerr != .Nil_Reply { return _blk_fail(ctx, 14) }
	if v, ierr := incr(c, "n"); ierr != .None || v != 1 { return _blk_fail(ctx, 15) }
	if v, derr := decr(c, "n"); derr != .None || v != 0 { return _blk_fail(ctx, 16) }
	if v, de := del(c, "k2"); de != .None || v != 1 { return _blk_fail(ctx, 17) }
	if v, ee := exists(c, "k"); ee != .None || v != 1 { return _blk_fail(ctx, 18) }
	if ok, xe := expire(c, "k", 100); xe != .None || !ok { return _blk_fail(ctx, 19) }
	if v, te := ttl(c, "k"); te != .None || v != 42 { return _blk_fail(ctx, 20) }
	if merr := mset(c, "a", "1", "b", "2"); merr != .None { return _blk_fail(ctx, 21) }
	r, err = mget(c, "a", "b", "z")
	if err != .None { return _blk_fail(ctx, 22) }
	root, _ := reply_root(r.reply)
	mok := root.kind == .Array && reply_len(r.reply, root) == 3
	reply_destroy(&r)
	if !mok { return _blk_fail(ctx, 22) }
	if v, herr := hset(c, "h", "f", "v"); herr != .None || v != 1 { return _blk_fail(ctx, 23) }
	r, err = hget(c, "h", "f")
	if err != .None || !_chk_str(ctx, r, "v", 24) { return _blk_fail(ctx, 24) }
	r, err = hgetall(c, "h")
	if err != .None { return _blk_fail(ctx, 25) }
	hn, _ := reply_root(r.reply)
	hok := hn.kind == .Array && reply_len(r.reply, hn) == 2
	reply_destroy(&r)
	if !hok { return _blk_fail(ctx, 26) }
	return true
}
@(private)
_blk_more :: proc(ctx: ^Block_Ctx, c: ^Conn) -> bool {
	if v, e := lpush(c, "l", "a", "b"); e != .None || v != 2 { return _blk_fail(ctx, 30) }
	if v, e := rpush(c, "l", "c"); e != .None || v != 3 { return _blk_fail(ctx, 31) }
	r, e := lpop(c, "l")
	if e != .None || !_chk_str(ctx, r, "b", 32) { return _blk_fail(ctx, 32) }
	r, e = rpop(c, "l")
	if e != .None || !_chk_str(ctx, r, "c", 33) { return _blk_fail(ctx, 33) }
	r, e = lrange(c, "l", 0, 3)
	if e != .None { return _blk_fail(ctx, 34) }
	reply_destroy(&r)
	if v, se := sadd(c, "s", "x", "y"); se != .None || v != 2 { return _blk_fail(ctx, 35) }
	r, e = smembers(c, "s")
	if e != .None { return _blk_fail(ctx, 36) }
	reply_destroy(&r)
	if v, ze := zadd(c, "z", 1.5, "m"); ze != .None || v != 1 { return _blk_fail(ctx, 37) }
	r, e = zrange(c, "z", 0, 1)
	if e != .None { return _blk_fail(ctx, 38) }
	reply_destroy(&r)
	if v, pe := publish(c, "ch", "msg"); pe != .None || v != 1 { return _blk_fail(ctx, 39) }
	r, e = subscribe(c, "ch")
	if e != .None { return _blk_fail(ctx, 40) }
	sn, _ := reply_root(r.reply)
	sok := sn.kind == .Array && reply_len(r.reply, sn) == 3
	reply_destroy(&r)
	if !sok { return _blk_fail(ctx, 41) }
	r, e = xadd(c, "st", "*", "f", "v")
	if e != .None || !_chk_str(ctx, r, "1-0", 42) { return _blk_fail(ctx, 42) }
	r, e = xread(c, "st", "0-0", 1)
	if e != .None { return _blk_fail(ctx, 43) }
	reply_destroy(&r)
	if pe := ping(c); pe != .None { return _blk_fail(ctx, 44) }
	if se := select_db(c, 4); se != .None { return _blk_fail(ctx, 45) }
	if ae := auth(c, "secret"); ae != .None { return _blk_fail(ctx, 46) }
	r, e = hello(c, 3)
	if e != .None { return _blk_fail(ctx, 47) }
	hon, _ := reply_root(r.reply)
	hok := hon.kind == .Map
	reply_destroy(&r)
	return hok || _blk_fail(ctx, 48)
}
@(private)
_blk_pipe :: proc(ctx: ^Block_Ctx, c: ^Conn, alloc: mem.Allocator) -> bool {
	if e := pipeline_begin(c); e != .None { return _blk_fail(ctx, 60) }
	if e := pipeline_cmd(c, "SET", "p1", "1"); e != .None { return _blk_fail(ctx, 61) }
	if e := pipeline_cmd(c, "GET", "p1"); e != .None { return _blk_fail(ctx, 62) }
	if e := pipeline_cmd(c, "INCR", "p2"); e != .None { return _blk_fail(ctx, 63) }
	reps, e := pipeline_exec(c, alloc)
	if e != .None || len(reps) != 3 { return _blk_fail(ctx, 64) }
	vs, _ := reply_string(reps[1].reply)
	nv, _ := reply_integer(reps[2].reply)
	ok := vs == "1" && nv == 1
	replies_destroy(reps)
	if !ok { return _blk_fail(ctx, 65) }
	cmds := [][]string{{"SET", "p3", "3"}, {"GET", "p3"}}
	reps, e = pipeline(c, cmds, alloc)
	if e != .None || len(reps) != 2 { return _blk_fail(ctx, 66) }
	replies_destroy(reps)
	if e = multi(c); e != .None { return _blk_fail(ctx, 67) }
	queued := [][]string{{"SET", "m1", "v"}, {"INCR", "m2"}}
	reps, e = pipeline(c, queued, alloc)
	if e != .None || len(reps) != 2 { return _blk_fail(ctx, 68) }
	replies_destroy(reps)
	r, xe := exec(c)
	if xe != .None { return _blk_fail(ctx, 69) }
	xn, _ := reply_root(r.reply)
	xok := xn.kind == .Array && reply_len(r.reply, xn) == 2
	reply_destroy(&r)
	if !xok { return _blk_fail(ctx, 70) }
	if e = multi(c); e != .None { return _blk_fail(ctx, 71) }
	q, qe := do_cmd(c, "PING")
	if qe != .None { return _blk_fail(ctx, 72) }
	reply_destroy(&q)
	return discard(c) == .None || _blk_fail(ctx, 73)
}
@(private)
_block_client_thread :: proc(data: rawptr) {
	ctx := cast(^Block_Ctx)data
	track := new(mem.Tracking_Allocator, context.allocator)
	mem.tracking_allocator_init(track, context.allocator)
	alloc := mem.tracking_allocator(track)
	defer {
		if track.current_memory_allocated != 0 || len(track.bad_free_array) != 0 { _blk_fail(ctx, 900) }
		mem.tracking_allocator_destroy(track)
		free(track, context.allocator)
		sync.atomic_store(&ctx.done, i32(1))
	}
	c: Conn
	opts := Connect_Options{host = "127.0.0.1", port = ctx.port, username = "user", password = "secret", db = 3, resp3 = true}
	if err := connect(&c, opts, alloc); err != .None {
		_blk_fail(ctx, 1)
		return
	}
	if _blk_typed(ctx, &c) && _blk_more(ctx, &c) && _blk_pipe(ctx, &c, alloc) {
		if close(&c) != .None { _blk_fail(ctx, 900) }
		return
	}
	_ = close(&c)
}
@(test)
test_blocking_driver_loopback :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := _track_setup(t, &l)
	defer _track_teardown(t, &l, alloc)
	srv: Mock_Server
	port, ok := _mock_start(&srv, &l)
	testing.expect(t, ok, "mock listen")
	ctx := Block_Ctx{port = port}
	th := thread.create_and_start_with_data(rawptr(&ctx), _block_client_thread)
	// done is published after all thread work; main loads it with sequential consistency before joining.
	start := time.tick_now()
	for sync.atomic_load(&ctx.done) == 0 {
		if time.tick_diff(start, time.tick_now()) >= 10 * time.Second {
			testing.expect(t, false, "blocking client timed out")
			break
		}
		testing.expect_value(t, nloop.loop_run_once(&l, 10), nloop.Error.None)
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, sync.atomic_load(&ctx.done), i32(1))
	testing.expect_value(t, ctx.failure, 0)
	start = time.tick_now()
	for srv.closed < srv.accepted && time.tick_diff(start, time.tick_now()) < 2 * time.Second { _ = nloop.loop_run_once(&l, 10) }
	testing.expect(t, srv.auth_ok && srv.hello3 && srv.selected_db == 4, "startup state")
	testing.expect(t, srv.multi_execs >= 1 && srv.published >= 1 && srv.queries > 20, "server activity")
	nloop.close(&l, srv.sock)
}
// --- async loop driver test ---
@(private)
Async_Test :: struct {
	connected:   bool,
	errors:      int,
	closed:      bool,
	close_count: int,
	replies:     int,
	kinds:       [12]Value_Kind,
	strbuf:      [12][16]u8,
	strlen:      [12]int,
	ints:        [12]i64,
}
@(private)
_at_str :: proc(st: ^Async_Test, i: int) -> string {
	return transmute(string)st.strbuf[i][:st.strlen[i]]
}
@(private)
_at_connect :: proc(c: ^Async_Conn, ud: rawptr) {
	(cast(^Async_Test)ud).connected = true
}
@(private)
_at_reply :: proc(c: ^Async_Conn, reply: Owned_Reply, ud: rawptr) {
	st := cast(^Async_Test)ud
	owned := reply
	defer reply_destroy(&owned)
	idx := st.replies
	if idx < len(st.kinds) {
		node, _ := reply_root(owned.reply)
		st.kinds[idx] = node.kind
		if node.kind == .Simple_String || node.kind == .Bulk_String || node.kind == .Simple_Error || node.kind == .Bulk_Error {
			n := min(len(node.str_val), len(st.strbuf[idx]))
			copy(st.strbuf[idx][:n], transmute([]u8)node.str_val[:n])
			st.strlen[idx] = n
		}
		if node.kind == .Integer { st.ints[idx] = node.int_val }
	}
	st.replies += 1
}
@(private)
_at_error :: proc(c: ^Async_Conn, err: Error, ud: rawptr) {
	st := cast(^Async_Test)ud
	st.errors += 1
}
@(private)
_at_close :: proc(c: ^Async_Conn, ud: rawptr) {
	st := cast(^Async_Test)ud
	st.closed = true
	st.close_count += 1
}
@(private)
_cond_connected :: proc(ud: rawptr) -> bool {
	return (cast(^Async_Test)ud).connected
}
@(private)
_cond_replies :: proc(ud: rawptr) -> bool {
	return (cast(^Async_Test)ud).replies >= 7
}
@(test)
test_async_loop_driver_loopback :: proc(t: ^testing.T) {
	l: nloop.Loop
	alloc := _track_setup(t, &l)
	defer _track_teardown(t, &l, alloc)
	srv: Mock_Server
	port, ok := _mock_start(&srv, &l)
	testing.expect(t, ok, "mock listen")
	st: Async_Test
	c: Async_Conn
	cbs := Async_Callbacks{on_connect = _at_connect, on_reply = _at_reply, on_error = _at_error, on_close = _at_close, user_data = &st}
	opts := Connect_Options{host = "127.0.0.1", port = port, username = "user", password = "secret", db = 2, resp3 = true}
	testing.expect_value(t, async_connect(&c, &l, opts, cbs, alloc), Error.None)
	testing.expect(t, _pump_until(t, &l, _cond_connected, &st), "async connected")
	testing.expect(t, srv.auth_ok && srv.hello3 && srv.selected_db == 2, "async startup")
	testing.expect_value(t, async_send_cmd(&c, "PING"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "SET", "k", "hello"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "GET", "k"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "INCR", "n"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "MULTI"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "INCR", "n"), Error.None)
	testing.expect_value(t, async_send_cmd(&c, "EXEC"), Error.None)
	testing.expect(t, _pump_until(t, &l, _cond_replies, &st), "async replies")
	testing.expect_value(t, st.errors, 0)
	testing.expect_value(t, st.replies, 7)
	testing.expect_value(t, st.kinds[0], Value_Kind.Simple_String)
	testing.expect_value(t, _at_str(&st, 0), "PONG")
	testing.expect_value(t, _at_str(&st, 1), "OK")
	testing.expect_value(t, st.kinds[2], Value_Kind.Bulk_String)
	testing.expect_value(t, _at_str(&st, 2), "hello")
	testing.expect_value(t, st.kinds[3], Value_Kind.Integer)
	testing.expect_value(t, st.ints[3], i64(1))
	testing.expect_value(t, _at_str(&st, 5), "QUEUED")
	testing.expect_value(t, st.kinds[6], Value_Kind.Array)
	testing.expect(t, srv.multi_execs >= 1, "async server multi")
	async_close(&c)
	testing.expect(t, st.closed, "async close callback")
	testing.expect_value(t, st.close_count, 1)
	async_destroy(&c)
	testing.expect_value(t, st.errors, 0)
	nloop.close(&l, srv.sock)
	start := time.tick_now()
	for srv.closed < srv.accepted && time.tick_diff(start, time.tick_now()) < 2 * time.Second { _ = nloop.loop_run_once(&l, 10) }
	testing.expect_value(t, srv.closed, srv.accepted)
}
