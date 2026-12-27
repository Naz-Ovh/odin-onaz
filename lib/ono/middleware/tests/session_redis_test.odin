package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import rstore "onaz:ono/middleware/redis_store"
import redis "onaz:db/redis"
import "core:mem"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// A concurrent fake Redis for the session tests, adapted from the redis_store fake:
// one thread per connection, with GET/SET/DEL/EXPIRE/EVAL and failure modes.

@(private)
Srs_Mode :: enum u8 {
	Normal,
	Silent,
	Close_On_Command,
	Garbage_Once,
	Wrong_Type,
	Slow,
	Slow_Long,
}

@(private)
Srs_Kv :: struct {
	key:     [160]u8,
	key_len: int,
	val:     [1024]u8,
	val_len: int,
	ttl:     i64,
}

@(private)
Srs_Counts :: struct {
	gets, sets, dels, evals, expires, total: int,
}

@(private)
Srs_Conn_Arg :: struct {
	fake: ^Srs_Fake,
	sock: net.TCP_Socket,
}

@(private)
Srs_Fake :: struct {
	allocator:     mem.Allocator,
	listen:        net.TCP_Socket,
	port:          u16,
	accept_thread: ^thread.Thread,
	stop_flag:     i32,
	mode:          i32,
	mu:            sync.Mutex,
	counts:        Srs_Counts,
	kv:            [128]Srs_Kv,
	kv_count:      int,
	threads:       [64]^thread.Thread,
	thread_count:  int,
	args:          [64]^Srs_Conn_Arg,
	arg_count:     int,
}

// srs_fake_start listens on a free port and starts the accept thread.
@(private)
srs_fake_start :: proc(t: ^testing.T, f: ^Srs_Fake) -> bool {
	f^ = {}
	f.allocator = context.allocator
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if !testing.expect(t, lerr == nil, "fake listen") {
		return false
	}
	ep, berr := net.bound_endpoint(listen)
	if !testing.expect(t, berr == nil, "fake bound endpoint") {
		net.close(listen)
		return false
	}
	f.listen = listen
	f.port = u16(ep.port)
	f.accept_thread = thread.create_and_start_with_data(f, srs_fake_accept)
	return testing.expect(t, f.accept_thread != nil, "fake accept thread")
}

// srs_fake_stop stops every fake thread and closes the listener.
@(private)
srs_fake_stop :: proc(f: ^Srs_Fake) {
	if f.accept_thread == nil && f.port == 0 {
		return
	}
	sync.atomic_store(&f.stop_flag, 1)
	if f.port != 0 {
		if sock, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = int(f.port)}); derr == nil {
			net.close(sock)
		}
	}
	if f.accept_thread != nil {
		thread.join(f.accept_thread)
		thread.destroy(f.accept_thread)
		f.accept_thread = nil
	}
	sync.mutex_lock(&f.mu)
	threads := f.threads[:f.thread_count]
	args := f.args[:f.arg_count]
	f.thread_count = 0
	f.arg_count = 0
	sync.mutex_unlock(&f.mu)
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	for a in args {
		free(a, f.allocator)
	}
	net.close(f.listen)
	f.listen = {}
	f.port = 0
}

// srs_fake_set_mode switches the failure mode of the fake.
@(private)
srs_fake_set_mode :: proc(f: ^Srs_Fake, mode: Srs_Mode) {
	sync.atomic_store(&f.mode, i32(mode))
}

// srs_fake_counts reads the command counters.
@(private)
srs_fake_counts :: proc(f: ^Srs_Fake) -> Srs_Counts {
	sync.mutex_lock(&f.mu)
	defer sync.mutex_unlock(&f.mu)
	return f.counts
}

// srs_fake_kv_count reads how many keys the fake holds.
@(private)
srs_fake_kv_count :: proc(f: ^Srs_Fake) -> int {
	sync.mutex_lock(&f.mu)
	defer sync.mutex_unlock(&f.mu)
	return f.kv_count
}

// srs_fake_first_ttl reads the TTL of the first stored key, or -1.
@(private)
srs_fake_first_ttl :: proc(f: ^Srs_Fake) -> i64 {
	sync.mutex_lock(&f.mu)
	defer sync.mutex_unlock(&f.mu)
	if f.kv_count == 0 {
		return -1
	}
	return f.kv[0].ttl
}

// srs_fake_first_value copies the first stored value into dst.
@(private)
srs_fake_first_value :: proc(f: ^Srs_Fake, dst: []u8) -> int {
	sync.mutex_lock(&f.mu)
	defer sync.mutex_unlock(&f.mu)
	if f.kv_count == 0 {
		return 0
	}
	return copy(dst, f.kv[0].val[:f.kv[0].val_len])
}

// srs_fake_replace_value replaces the first stored value (broken-value tests).
@(private)
srs_fake_replace_value :: proc(f: ^Srs_Fake, val: []u8) -> bool {
	sync.mutex_lock(&f.mu)
	defer sync.mutex_unlock(&f.mu)
	if f.kv_count == 0 {
		return false
	}
	e := &f.kv[0]
	e.val_len = min(len(val), len(e.val))
	copy(e.val[:e.val_len], val[:e.val_len])
	return true
}

// srs_fake_wait_total waits until the fake saw at least target commands.
@(private)
srs_fake_wait_total :: proc(f: ^Srs_Fake, target: int) -> bool {
	for waited := 0; waited < 2000; waited += 1 {
		if srs_fake_counts(f).total >= target {
			return true
		}
		time.sleep(2 * time.Millisecond)
	}
	return false
}

// srs_fake_accept accepts connections and starts one thread per connection.
@(private)
srs_fake_accept :: proc(data: rawptr) {
	f := cast(^Srs_Fake)data
	for {
		if sync.atomic_load(&f.stop_flag) != 0 {
			return
		}
		client, _, aerr := net.accept_tcp(f.listen)
		if aerr != nil {
			if sync.atomic_load(&f.stop_flag) != 0 {
				return
			}
			continue
		}
		if sync.atomic_load(&f.stop_flag) != 0 {
			net.close(client)
			return
		}
		arg, aerr2 := new(Srs_Conn_Arg, f.allocator)
		if aerr2 != nil {
			net.close(client)
			continue
		}
		arg.fake = f
		arg.sock = client
		th := thread.create_and_start_with_data(arg, srs_fake_conn)
		sync.mutex_lock(&f.mu)
		if f.thread_count < len(f.threads) {
			f.threads[f.thread_count] = th
			f.thread_count += 1
		}
		if f.arg_count < len(f.args) {
			f.args[f.arg_count] = arg
			f.arg_count += 1
		}
		sync.mutex_unlock(&f.mu)
	}
}

// srs_fake_conn serves one connection until the peer or the fake stops.
@(private)
srs_fake_conn :: proc(data: rawptr) {
	arg := cast(^Srs_Conn_Arg)data
	f := arg.fake
	client := arg.sock
	defer net.close(client)
	_ = net.set_option(client, .Receive_Timeout, 100 * time.Millisecond)
	buf, berr := make([]u8, 16384)
	if berr != nil {
		return
	}
	defer delete(buf)
	buf_len := 0
	first_done := false
	for sync.atomic_load(&f.stop_flag) == 0 {
		if buf_len == len(buf) {
			return
		}
		n, rerr := net.recv_tcp(client, buf[buf_len:])
		if rerr == .Timeout || rerr == .Would_Block {
			continue
		}
		if rerr != nil || n <= 0 {
			return
		}
		buf_len += n
		for {
			parsed, consumed, status := srs_fake_parse(buf[:buf_len])
			if status != 0 {
				break
			}
			if !srs_fake_command(f, client, parsed, &first_done) {
				return
			}
			rem := buf_len - consumed
			if rem > 0 {
				copy(buf[:rem], buf[consumed:buf_len])
			}
			buf_len = rem
		}
	}
}

// srs_fake_command runs one parsed command. It returns false when the connection ends.
@(private)
srs_fake_command :: proc(f: ^Srs_Fake, client: net.TCP_Socket, p: Srs_Parsed, first_done: ^bool) -> bool {
	if p.argc == 0 {
		return srs_send_all(client, transmute([]u8)string("+OK\r\n"))
	}
	name := transmute(string)p.args[0]
	if eq_ci_test(name, "AUTH") || eq_ci_test(name, "HELLO") || eq_ci_test(name, "SELECT") {
		return srs_send_all(client, transmute([]u8)string("+OK\r\n"))
	}
	sync.mutex_lock(&f.mu)
	f.counts.total += 1
	switch {
	case eq_ci_test(name, "GET"):
		f.counts.gets += 1
	case eq_ci_test(name, "SET"):
		f.counts.sets += 1
	case eq_ci_test(name, "DEL"):
		f.counts.dels += 1
	case eq_ci_test(name, "EVAL"):
		f.counts.evals += 1
	case eq_ci_test(name, "EXPIRE"):
		f.counts.expires += 1
	}
	sync.mutex_unlock(&f.mu)
	mode := Srs_Mode(sync.atomic_load(&f.mode))
	out: [2048]u8
	switch mode {
	case .Normal:
	case .Slow:
		time.sleep(400 * time.Millisecond)
	case .Slow_Long:
		time.sleep(1500 * time.Millisecond)
	case .Silent:
		first_done^ = true
		return true
	case .Close_On_Command:
		return false
	case .Garbage_Once:
		if !first_done^ {
			_ = srs_send_all(client, transmute([]u8)string("garbage\r\n"))
			return false
		}
	case .Wrong_Type:
		first_done^ = true
		return srs_send_all(client, transmute([]u8)string(":7\r\n"))
	}
	reply_len := srs_fake_apply(f, p, out[:])
	first_done^ = true
	if reply_len <= 0 {
		return true
	}
	return srs_send_all(client, out[:reply_len])
}

// srs_fake_apply applies one command to the store and builds its reply.
@(private)
srs_fake_apply :: proc(f: ^Srs_Fake, p: Srs_Parsed, out: []u8) -> int {
	name := transmute(string)p.args[0]
	switch {
	case eq_ci_test(name, "PING"):
		return srs_put(out, 0, "+PONG\r\n")
	case eq_ci_test(name, "GET"):
		if p.argc < 2 {
			return srs_put(out, 0, "$-1\r\n")
		}
		sync.mutex_lock(&f.mu)
		defer sync.mutex_unlock(&f.mu)
		idx := srs_fake_find(f, p.args[1])
		if idx < 0 {
			return srs_put(out, 0, "$-1\r\n")
		}
		return srs_bulk(out, f.kv[idx].val[:f.kv[idx].val_len])
	case eq_ci_test(name, "SET"):
		if p.argc >= 3 {
			ttl: i64 = -1
			xx := false
			for i in 3 ..< p.argc {
				opt := transmute(string)p.args[i]
				if eq_ci_test(opt, "XX") {
					xx = true
				}
				if eq_ci_test(opt, "EX") && i + 1 < p.argc {
					if v, ok := srs_int(p.args[i + 1]); ok {
						ttl = i64(v)
					}
				}
			}
			sync.mutex_lock(&f.mu)
			defer sync.mutex_unlock(&f.mu)
			exists := srs_fake_find(f, p.args[1]) >= 0
			if xx && !exists {
				return srs_put(out, 0, "$-1\r\n")
			}
			srs_fake_set(f, p.args[1], p.args[2], ttl)
		}
		return srs_put(out, 0, "+OK\r\n")
	case eq_ci_test(name, "DEL"):
		removed := 0
		for i in 1 ..< p.argc {
			sync.mutex_lock(&f.mu)
			if srs_fake_del(f, p.args[i]) {
				removed += 1
			}
			sync.mutex_unlock(&f.mu)
		}
		return srs_int_reply(out, removed)
	case eq_ci_test(name, "EXPIRE"):
		if p.argc < 3 {
			return srs_int_reply(out, 0)
		}
		ttl: i64 = 0
		if v, ok := srs_int(p.args[2]); ok {
			ttl = i64(v)
		}
		sync.mutex_lock(&f.mu)
		defer sync.mutex_unlock(&f.mu)
		idx := srs_fake_find(f, p.args[1])
		if idx < 0 {
			return srs_int_reply(out, 0)
		}
		f.kv[idx].ttl = ttl
		return srs_int_reply(out, 1)
	case eq_ci_test(name, "EVAL"):
		// The one session script: set the new key, delete the old key, return 1.
		if p.argc >= 7 {
			ttl: i64 = -1
			if v, ok := srs_int(p.args[6]); ok {
				ttl = i64(v)
			}
			sync.mutex_lock(&f.mu)
			srs_fake_set(f, p.args[4], p.args[5], ttl)
			srs_fake_del(f, p.args[3])
			sync.mutex_unlock(&f.mu)
			return srs_int_reply(out, 1)
		}
		return srs_put(out, 0, "+OK\r\n")
	case:
		return srs_put(out, 0, "+OK\r\n")
	}
}

// srs_fake_find returns the index of a key, or -1. Caller holds f.mu.
@(private)
srs_fake_find :: proc(f: ^Srs_Fake, key: []u8) -> int {
	for i in 0 ..< f.kv_count {
		e := &f.kv[i]
		if e.key_len == len(key) && (len(key) == 0 || srs_bytes_eq(e.key[:e.key_len], key)) {
			return i
		}
	}
	return -1
}

// srs_fake_set stores one value. Caller holds f.mu.
@(private)
srs_fake_set :: proc(f: ^Srs_Fake, key, val: []u8, ttl: i64) {
	idx := srs_fake_find(f, key)
	if idx < 0 {
		if f.kv_count >= len(f.kv) {
			return
		}
		idx = f.kv_count
		f.kv_count += 1
		e := &f.kv[idx]
		e.key_len = min(len(key), len(e.key))
		copy(e.key[:e.key_len], key[:e.key_len])
	}
	e := &f.kv[idx]
	e.val_len = min(len(val), len(e.val))
	copy(e.val[:e.val_len], val[:e.val_len])
	e.ttl = ttl
}

// srs_fake_del removes one key. Caller holds f.mu.
@(private)
srs_fake_del :: proc(f: ^Srs_Fake, key: []u8) -> bool {
	idx := srs_fake_find(f, key)
	if idx < 0 {
		return false
	}
	last := f.kv_count - 1
	if idx != last {
		f.kv[idx] = f.kv[last]
	}
	f.kv_count = last
	return true
}

// srs_send_all sends every byte or reports failure.
@(private)
srs_send_all :: proc(client: net.TCP_Socket, data: []u8) -> bool {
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
Srs_Parsed :: struct {
	args: [8][]u8,
	argc: int,
}

// srs_fake_parse parses one RESP array from buf. Status 0 means a command is ready.
@(private)
srs_fake_parse :: proc(buf: []u8) -> (parsed: Srs_Parsed, consumed: int, status: int) {
	if len(buf) == 0 {
		return {}, 0, 1
	}
	if buf[0] != '*' {
		return {}, 0, 2
	}
	line, pos, st := srs_line(buf, 1)
	if st != .Ok {
		return {}, 0, 1
	}
	argc, ok := srs_int(line)
	if !ok || argc < 0 || argc > 8 {
		return {}, 0, 2
	}
	parsed.argc = argc
	for i in 0 ..< argc {
		if pos >= len(buf) {
			return {}, 0, 1
		}
		if buf[pos] != '$' {
			return {}, 0, 2
		}
		arg_line, data_pos, lst := srs_line(buf, pos + 1)
		if lst != .Ok {
			return {}, 0, 1
		}
		arg_len, aok := srs_int(arg_line)
		if !aok || arg_len < 0 || arg_len > 1_000_000 {
			return {}, 0, 2
		}
		end := data_pos + arg_len
		if end + 2 > len(buf) {
			return {}, 0, 1
		}
		parsed.args[i] = buf[data_pos:end]
		pos = end + 2
	}
	return parsed, pos, 0
}

// srs_client makes a Redis store settings value for one fake port.
@(private)
srs_store :: proc(f: ^Srs_Fake, failure: rstore.Failure, timeout_ms := 2000) -> rstore.Store {
	return rstore.Store{
		options    = redis.Connect_Options{host = "127.0.0.1", port = f.port},
		timeout_ms = timeout_ms,
		on_failure = failure,
	}
}

// srs_cookie_of returns the session cookie pair of a response into dst.
@(private)
srs_cookie_of :: proc(res: ^Test_Response, dst: []u8) -> string {
	return session_test_cookie(res, dst)
}

// srs_start starts an app with the given loop count.
@(private)
srs_start :: proc(t: ^testing.T, app: ^ono.App(Test_State), loops: int) -> (ono.Running_Server(Test_State), bool) {
	rs, err := ono.start(app, "127.0.0.1", 0, loops)
	testing.expect_value(t, err, .None)
	return rs, err == .None
}

// srs_secret returns the shared test secret.
@(private)
srs_secret :: proc() -> [32]u8 {
	secret: [32]u8
	secret[0], secret[1], secret[2] = 1, 2, 3
	return secret
}

@(test)
test_session_redis_two_servers_share_a_session :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store_a := srs_store(&fake, .Refuse)
	store_b := srs_store(&fake, .Refuse)
	app_a := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_a)
	ono.use(&app_a, middleware.Session{store = .Redis, redis = &store_a, secret = secret[:]})
	ono.get(&app_a, "/set", session_test_handler)
	ono.get(&app_a, "/get", session_test_handler)
	app_b := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_b)
	ono.use(&app_b, middleware.Session{store = .Redis, redis = &store_b, secret = secret[:]})
	ono.get(&app_b, "/set", session_test_handler)
	ono.get(&app_b, "/get", session_test_handler)
	rs_a, oka := srs_start(t, &app_a, 1)
	if !oka {
		return
	}
	defer ono.stop(&rs_a)
	rs_b, okb := srs_start(t, &app_b, 1)
	if !okb {
		return
	}
	defer ono.stop(&rs_b)
	res := cors_req(rs_a.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	testing.expect_value(t, srs_fake_counts(&fake).sets, 1)
	res = session_test_get(rs_b.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
	testing.expect_value(t, srs_fake_counts(&fake).gets, 1)
	before := srs_fake_counts(&fake)
	res = session_test_get(rs_b.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
	after := srs_fake_counts(&fake)
	testing.expect_value(t, after.sets, before.sets)
	testing.expect_value(t, after.evals, before.evals)
	testing.expect_value(t, after.expires, before.expires)
	testing.expect_value(t, after.gets, before.gets + 1)
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "unchanged session sets no cookie")
}

@(test)
test_session_redis_no_cookie_and_bad_cookie_never_ask :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/get", session_test_handler)
	ono.get(&app, "/set", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/get", "")
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", "session=!!!bad!!!")
	expect_ok(t, &res, 200, "empty")
	res = session_test_get(rs.port, "/get", "session=short")
	expect_ok(t, &res, 200, "empty")
	testing.expect_value(t, srs_fake_counts(&fake).total, 0)
	res = cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	testing.expect_value(t, srs_fake_counts(&fake).gets, 0)
	testing.expect_value(t, srs_fake_counts(&fake).sets, 1)
}

