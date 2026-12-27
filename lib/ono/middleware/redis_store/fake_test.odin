// A small fake Redis server on a blocking thread for the tests.
package redis_store

import "core:net"
import "core:strconv"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(private)
Fake_Mode :: enum u8 {
	Normal,
	Slow_First,
	Silent,
	Close_First_Two,
	Close_Mid,
	Nonsense,
	Unsolicited,
	Unreachable,
}

@(private)
Fake_Kv :: struct {
	key:    [128]u8,
	key_len: int,
	val:    [256]u8,
	val_len: int,
}

@(private)
Fake_Server :: struct {
	listen:    net.TCP_Socket,
	port:      u16,
	worker:    ^thread.Thread,
	mode:      Fake_Mode,
	stop_flag: i32,
	accepted:  i32,
	served:    i32,
	meta_lock: sync.Mutex,
	accept_ticks: [8]time.Tick,
	last_cmd:  [32]u8,
	last_cmd_len: int,
	last_key:  [160]u8,
	last_key_len: int,
	store_lock: sync.Mutex,
	kv:        [64]Fake_Kv,
	kv_count:  int,
}

@(private)
fake_start :: proc(t: ^testing.T, srv: ^Fake_Server, mode: Fake_Mode) -> bool {
	srv^ = {}
	srv.mode = mode
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "fake listen") {
		return false
	}
	ep, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "fake bound endpoint") {
		net.close(listen)
		return false
	}
	srv.listen = listen
	srv.port = u16(ep.port)
	if mode == .Unreachable {
		net.close(listen)
		srv.listen = {}
		return true
	}
	srv.worker = thread.create_and_start_with_data(srv, fake_run)
	return testing.expect(t, srv.worker != nil, "fake worker")
}

// fake_stop stops the fake thread by waking its accept with a dummy dial.
@(private)
fake_stop :: proc(srv: ^Fake_Server) {
	if srv.worker == nil {
		return
	}
	sync.atomic_store(&srv.stop_flag, 1)
	ep := net.Endpoint{address = net.IP4_Loopback, port = int(srv.port)}
	if sock, derr := net.dial_tcp(ep); derr == nil {
		net.close(sock)
	}
	thread.join(srv.worker)
	thread.destroy(srv.worker)
	srv.worker = nil
	net.close(srv.listen)
}

// fake_accepted reads how many connections the fake has taken.
@(private)
fake_accepted :: proc(srv: ^Fake_Server) -> int {
	return int(sync.atomic_load(&srv.accepted))
}

// fake_served reads how many non-startup commands the fake has parsed.
@(private)
fake_served :: proc(srv: ^Fake_Server) -> int {
	return int(sync.atomic_load(&srv.served))
}

// fake_last_key returns the last non-startup key argument the fake saw.
@(private)
fake_last_key :: proc(srv: ^Fake_Server) -> string {
	sync.mutex_lock(&srv.meta_lock)
	defer sync.mutex_unlock(&srv.meta_lock)
	return transmute(string)srv.last_key[:srv.last_key_len]
}

// fake_accept_delta_ms returns the pause between two accepts, in ms.
@(private)
fake_accept_delta_ms :: proc(srv: ^Fake_Server, first, second: int) -> i64 {
	sync.mutex_lock(&srv.meta_lock)
	defer sync.mutex_unlock(&srv.meta_lock)
	if first < 0 || second < 0 || first >= len(srv.accept_ticks) || second >= len(srv.accept_ticks) {
		return -1
	}
	return i64(time.tick_diff(srv.accept_ticks[first], srv.accept_ticks[second]) / time.Millisecond)
}

// fake_run accepts connections one at a time until stopped.
@(private)
fake_run :: proc(data: rawptr) {
	srv := cast(^Fake_Server)data
	for {
		if sync.atomic_load(&srv.stop_flag) != 0 {
			return
		}
		client, _, aerr := net.accept_tcp(srv.listen)
		if aerr != nil {
			if sync.atomic_load(&srv.stop_flag) != 0 {
				return
			}
			continue
		}
		if sync.atomic_load(&srv.stop_flag) != 0 {
			net.close(client)
			return
		}
		idx := int(sync.atomic_add_explicit(&srv.accepted, 1, .Relaxed))
		sync.mutex_lock(&srv.meta_lock)
		if idx >= 0 && idx < len(srv.accept_ticks) {
			srv.accept_ticks[idx] = time.tick_now()
		}
		sync.mutex_unlock(&srv.meta_lock)
		if net.set_option(client, .Receive_Timeout, 10 * time.Second) != nil {
			net.close(client)
			continue
		}
		fake_serve(srv, client, idx)
		net.close(client)
	}
}

// fake_serve serves one connection until the client goes away.
@(private)
fake_serve :: proc(srv: ^Fake_Server, client: net.TCP_Socket, conn_idx: int) {
	if srv.mode == .Close_First_Two && conn_idx < 2 {
		return
	}
	buf, berr := make([]u8, 16384)
	if berr != nil {
		return
	}
	defer delete(buf)
	buf_len := 0
	first_done := false
	extra_done := false
	for {
		if buf_len == len(buf) {
			nb, nerr := make([]u8, len(buf) * 2)
			if nerr != nil {
				return
			}
			copy(nb, buf[:buf_len])
			delete(buf)
			buf = nb
		}
		n, rerr := net.recv_tcp(client, buf[buf_len:])
		if rerr != nil || n <= 0 {
			return
		}
		buf_len += n
		more := true
		for more {
			parsed := fake_parse(buf[:buf_len])
			if parsed.status == .Need_More {
				more = false
				break
			}
			if parsed.status == .Bad {
				return
			}
			sent_garbage := false
			is_startup := fake_is_startup(parsed)
			if is_startup {
				if !fake_send_all(client, transmute([]u8)string("+OK\r\n")) {
					return
				}
			} else {
				_ = sync.atomic_add_explicit(&srv.served, 1, .Relaxed)
				fake_record_last(srv, parsed)
				switch srv.mode {
				case .Normal, .Close_First_Two, .Unreachable:
				case .Close_Mid:
					if conn_idx == 0 && !first_done {
						_ = fake_send_all(client, transmute([]u8)string("$5\r\nhe"))
						return
					}
				case .Nonsense:
					if conn_idx == 0 && !first_done {
						_ = fake_send_all(client, transmute([]u8)string("garbage\r\n"))
						sent_garbage = true
					}
				case .Silent:
					// Never answer. The command is consumed below.
				case .Slow_First:
					if conn_idx == 0 && !first_done {
						time.sleep(300 * time.Millisecond)
					}
				case .Unsolicited:
				}
				if srv.mode != .Silent && !sent_garbage {
					out: [1024]u8
					reply_len := fake_reply(srv, parsed, out[:])
					if reply_len > 0 && !fake_send_all(client, out[:reply_len]) {
						return
					}
					if srv.mode == .Unsolicited && conn_idx == 0 && !extra_done {
						extra_done = true
						if !fake_send_all(client, transmute([]u8)string("+EXTRA\r\n")) {
							return
						}
					}
				}
				first_done = true
			}
			rem := buf_len - parsed.consumed
			if rem > 0 {
				copy(buf[:rem], buf[parsed.consumed:buf_len])
			}
			buf_len = rem
		}
	}
}

// fake_is_startup tells whether a parsed command belongs to driver startup.
@(private)
fake_is_startup :: proc(p: Fake_Parsed) -> bool {
	if p.argc == 0 {
		return false
	}
	name := transmute(string)p.args[0]
	return eq_ci(name, "AUTH") || eq_ci(name, "HELLO") || eq_ci(name, "SELECT")
}

// fake_record_last copies the command name and first argument for tests.
@(private)
fake_record_last :: proc(srv: ^Fake_Server, p: Fake_Parsed) {
	sync.mutex_lock(&srv.meta_lock)
	defer sync.mutex_unlock(&srv.meta_lock)
	srv.last_cmd_len = 0
	srv.last_key_len = 0
	if p.argc > 0 {
		n := min(len(p.args[0]), len(srv.last_cmd))
		copy(srv.last_cmd[:n], p.args[0][:n])
		srv.last_cmd_len = n
	}
	if p.argc > 1 {
		n := min(len(p.args[1]), len(srv.last_key))
		copy(srv.last_key[:n], p.args[1][:n])
		srv.last_key_len = n
	}
}

// fake_send_all sends every byte or reports failure.
@(private)
fake_send_all :: proc(client: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(client, data[sent:])
		if err != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private)
Fake_Parse_Status :: enum u8 {
	Need_More,
	Ok,
	Bad,
}

@(private)
Fake_Parsed :: struct {
	args:     [8][]u8,
	argc:     int,
	consumed: int,
	status:   Fake_Parse_Status,
}

// fake_parse parses one RESP array of bulk strings from the front of buf.
@(private)
fake_parse :: proc(buf: []u8) -> Fake_Parsed {
	out := Fake_Parsed{status = .Need_More}
	if len(buf) == 0 {
		return out
	}
	if buf[0] != '*' {
		out.status = .Bad
		return out
	}
	line, pos, st := fake_line(buf, 1)
	if st != .Ok {
		out.status = st
		return out
	}
	argc, ok := fake_int(line)
	if !ok || argc < 0 || argc > 8 {
		out.status = .Bad
		return out
	}
	out.argc = argc
	for i in 0 ..< argc {
		if pos >= len(buf) {
			out.status = .Need_More
			return out
		}
		if buf[pos] != '$' {
			out.status = .Bad
			return out
		}
		arg_line, data_pos, lst := fake_line(buf, pos + 1)
		if lst != .Ok {
			out.status = lst
			return out
		}
		arg_len, aok := fake_int(arg_line)
		if !aok || arg_len < 0 || arg_len > 1_000_000 {
			out.status = .Bad
			return out
		}
		end := data_pos + arg_len
		if end + 2 > len(buf) {
			out.status = .Need_More
			return out
		}
		if buf[end] != '\r' || buf[end + 1] != '\n' {
			out.status = .Bad
			return out
		}
		out.args[i] = buf[data_pos:end]
		pos = end + 2
	}
	out.consumed = pos
	out.status = .Ok
	return out
}

// fake_line returns the bytes before the next CRLF and the position after it.
@(private)
fake_line :: proc(buf: []u8, pos: int) -> (line: []u8, next: int, status: Fake_Parse_Status) {
	for i := pos; i + 1 < len(buf); i += 1 {
		if buf[i] == '\r' && buf[i + 1] == '\n' {
			return buf[pos:i], i + 2, .Ok
		}
	}
	return nil, pos, .Need_More
}

// fake_int parses a short decimal integer.
@(private)
fake_int :: proc(s: []u8) -> (int, bool) {
	if len(s) == 0 || len(s) > 9 {
		return 0, false
	}
	v := 0
	neg := false
	start := 0
	if s[0] == '-' {
		neg = true
		start = 1
	}
	if start >= len(s) {
		return 0, false
	}
	for i := start; i < len(s); i += 1 {
		d := int(s[i]) - int('0')
		if d < 0 || d > 9 {
			return 0, false
		}
		v = v * 10 + d
	}
	if neg {
		v = -v
	}
	return v, true
}

// fake_reply builds the reply for one parsed command into out.
@(private)
fake_reply :: proc(srv: ^Fake_Server, p: Fake_Parsed, out: []u8) -> int {
	if p.argc == 0 {
		return fake_put(out, 0, "+OK\r\n")
	}
	name := transmute(string)p.args[0]
	switch {
	case eq_ci(name, "PING"):
		if p.argc > 1 {
			return fake_bulk(out, p.args[1])
		}
		return fake_put(out, 0, "+PONG\r\n")
	case eq_ci(name, "ECHO"):
		if p.argc > 1 {
			return fake_bulk(out, p.args[1])
		}
		return fake_put(out, 0, "$0\r\n\r\n")
	case eq_ci(name, "SET"):
		if p.argc > 2 {
			fake_set(srv, p.args[1], p.args[2])
		}
		return fake_put(out, 0, "+OK\r\n")
	case eq_ci(name, "GET"):
		if p.argc > 1 {
			return fake_get(srv, p.args[1], out)
		}
		return fake_put(out, 0, "$-1\r\n")
	case eq_ci(name, "INCR"):
		if p.argc > 1 {
			return fake_incr(srv, p.args[1], out)
		}
		return fake_put(out, 0, ":0\r\n")
	case eq_ci(name, "DEL"):
		removed := 0
		for i in 1 ..< p.argc {
			if fake_del(srv, p.args[i]) {
				removed += 1
			}
		}
		return fake_int_reply(out, removed)
	case eq_ci(name, "BOOM"):
		return fake_put(out, 0, "-ERR boom\r\n")
	case:
		return fake_put(out, 0, "+OK\r\n")
	}
}

// fake_put copies a literal reply into out.
@(private)
fake_put :: proc(out: []u8, pos: int, s: string) -> int {
	n := copy(out[pos:], transmute([]u8)s)
	return pos + n
}

// fake_bulk writes one bulk string reply into out.
@(private)
fake_bulk :: proc(out: []u8, data: []u8) -> int {
	pos := fake_put(out, 0, "$")
	tmp: [32]u8
	pos = fake_put(out, pos, strconv.write_int(tmp[:], i64(len(data)), 10))
	pos = fake_put(out, pos, "\r\n")
	n := copy(out[pos:], data)
	pos += n
	pos = fake_put(out, pos, "\r\n")
	return pos
}

// fake_int_reply writes one integer reply into out.
@(private)
fake_int_reply :: proc(out: []u8, v: int) -> int {
	pos := fake_put(out, 0, ":")
	tmp: [32]u8
	pos = fake_put(out, pos, strconv.write_int(tmp[:], i64(v), 10))
	pos = fake_put(out, pos, "\r\n")
	return pos
}

// fake_find returns the index of a key, or -1. Caller holds the store lock.
@(private)
fake_find :: proc(srv: ^Fake_Server, key: []u8) -> int {
	for i in 0 ..< srv.kv_count {
		e := &srv.kv[i]
		if e.key_len == len(key) && (len(key) == 0 || fake_bytes_eq(e.key[:e.key_len], key)) {
			return i
		}
	}
	return -1
}

// fake_bytes_eq compares two byte slices for equality.
@(private)
fake_bytes_eq :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// fake_set stores one string value.
@(private)
fake_set :: proc(srv: ^Fake_Server, key, val: []u8) {
	sync.mutex_lock(&srv.store_lock)
	defer sync.mutex_unlock(&srv.store_lock)
	idx := fake_find(srv, key)
	if idx < 0 {
		if srv.kv_count >= len(srv.kv) {
			return
		}
		idx = srv.kv_count
		srv.kv_count += 1
		e := &srv.kv[idx]
		e.key_len = min(len(key), len(e.key))
		copy(e.key[:e.key_len], key[:e.key_len])
	}
	e := &srv.kv[idx]
	e.val_len = min(len(val), len(e.val))
	copy(e.val[:e.val_len], val[:e.val_len])
}

// fake_get writes the value of a key, or a nil reply.
@(private)
fake_get :: proc(srv: ^Fake_Server, key: []u8, out: []u8) -> int {
	sync.mutex_lock(&srv.store_lock)
	defer sync.mutex_unlock(&srv.store_lock)
	idx := fake_find(srv, key)
	if idx < 0 {
		return fake_put(out, 0, "$-1\r\n")
	}
	e := &srv.kv[idx]
	return fake_bulk(out, e.val[:e.val_len])
}

// fake_incr adds one to a key and writes the integer reply.
@(private)
fake_incr :: proc(srv: ^Fake_Server, key: []u8, out: []u8) -> int {
	sync.mutex_lock(&srv.store_lock)
	defer sync.mutex_unlock(&srv.store_lock)
	idx := fake_find(srv, key)
	cur: i64 = 0
	if idx < 0 {
		if srv.kv_count >= len(srv.kv) {
			return fake_int_reply(out, 0)
		}
		idx = srv.kv_count
		srv.kv_count += 1
		e := &srv.kv[idx]
		e.key_len = min(len(key), len(e.key))
		copy(e.key[:e.key_len], key[:e.key_len])
		e.val_len = 0
	} else {
		e0 := &srv.kv[idx]
		if v, ok := fake_int(e0.val[:e0.val_len]); ok {
			cur = i64(v)
		}
	}
	cur += 1
	e := &srv.kv[idx]
	tmp: [32]u8
	s := strconv.write_int(tmp[:], cur, 10)
	e.val_len = min(len(s), len(e.val))
	copy(e.val[:e.val_len], transmute([]u8)s[:e.val_len])
	return fake_int_reply(out, int(cur))
}

// fake_del removes one key and tells whether it existed.
@(private)
fake_del :: proc(srv: ^Fake_Server, key: []u8) -> bool {
	sync.mutex_lock(&srv.store_lock)
	defer sync.mutex_unlock(&srv.store_lock)
	idx := fake_find(srv, key)
	if idx < 0 {
		return false
	}
	last := srv.kv_count - 1
	if idx != last {
		srv.kv[idx] = srv.kv[last]
	}
	srv.kv_count = last
	return true
}

