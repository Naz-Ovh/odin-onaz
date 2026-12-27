package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import rstore "onaz:ono/middleware/redis_store"
import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Failure rules, slow writers, leaves, stops, blocking and late handlers for Redis sessions.

@(private)
Srs_State :: struct {
	mu:              sync.Mutex,
	finishes:        int,
	finish_statuses: [16]u16,
	gate:            sync.Sema,
	entered:         sync.Sema,
	slow_late:       ono.Late(Srs_State),
	has_slow_late:   bool,
}

// srs_finish_add records one on_finish status.
@(private)
srs_finish_add :: proc(st: ^Srs_State, status: u16) {
	sync.mutex_lock(&st.mu)
	if st.finishes < len(st.finish_statuses) {
		st.finish_statuses[st.finishes] = status
	}
	st.finishes += 1
	sync.mutex_unlock(&st.mu)
}

// srs_finishes reads the finish count and one recorded status.
@(private)
srs_finishes :: proc(st: ^Srs_State, idx: int) -> (int, u16) {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	status: u16 = 0
	if idx >= 0 && idx < st.finishes && idx < len(st.finish_statuses) {
		status = st.finish_statuses[idx]
	}
	return st.finishes, status
}

// srs_finish_hook records the finish of a request.
@(private)
srs_finish_hook :: proc(r: ^ono.Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = body_bytes
	srs_finish_add(cast(^Srs_State)data, status)
}

// srs_finish_mw registers the finish recorder of one request.
@(private)
srs_finish_mw :: proc(c: ^ono.Ctx(Srs_State)) -> ono.Res {
	_ = ono.on_finish(c, srs_finish_hook, c.app)
	return ono.next(c)
}

// srs_handler serves the session paths for Srs_State apps.
@(private)
srs_handler :: proc(c: ^ono.Ctx(Srs_State)) -> ono.Res {
	switch c.path {
	case "/set":
		if !session_core.set(c, "name", "alice") {
			return ono.text(500, "set failed")
		}
		return ono.text(200, "set")
	case "/get":
		v, ok := session_core.get(c, "name")
		return ono.text(200, v if ok else "empty")
	case "/slow-set":
		late, lok := ono.defer_reply(c, 10)
		if !lok {
			return ono.err(503, "busy")
		}
		sync.mutex_lock(&c.app.mu)
		c.app.slow_late = late
		c.app.has_slow_late = true
		sync.mutex_unlock(&c.app.mu)
		sync.sema_post(&c.app.entered)
		return ono.later()
	case "/destroy":
		session_core.destroy(c)
		return ono.text(200, "destroyed")
	case "/late":
		return srs_late_handler(c)
	case:
		return ono.text(404, "missing")
	}
}

// srs_late_handler defers the answer and uses the session in the late callback.
@(private)
srs_late_handler :: proc(c: ^ono.Ctx(Srs_State)) -> ono.Res {
	late, ok := ono.defer_reply(c, 5)
	if !ok {
		return ono.err(503, "busy")
	}
	cb := proc(c2: ^ono.Ctx(Srs_State), data: rawptr) -> ono.Res {
		_ = data
		old, found := session_core.get(c2, "name")
		if !found {
			old = "empty"
		}
		old_buf, oerr := make([]u8, len(old), c2.arena)
		if oerr != nil {
			return ono.text(500, "out of memory")
		}
		copy(old_buf, transmute([]u8)old)
		old = string(old_buf)
		if !session_core.set(c2, "name", "lateval") {
			return ono.text(500, "set failed")
		}
		return ono.text(200, old)
	}
	if !ono.late_run_after(late, 20, cb, nil) {
		return ono.err(503, "busy")
	}
	return ono.later()
}

// srs_slow_cb writes the session in the late callback of the slow request.
@(private)
srs_slow_cb :: proc(c: ^ono.Ctx(Srs_State), data: rawptr) -> ono.Res {
	_ = data
	if !session_core.set(c, "name", "slow") {
		return ono.text(500, "set failed")
	}
	return ono.text(200, "slow")
}

// srs_gate_worker waits for the gate and then answers the slow request.
@(private)
srs_gate_worker :: proc(data: rawptr) {
	st := cast(^Srs_State)data
	_ = sync.sema_wait_with_timeout(&st.gate, 5 * time.Second)
	sync.mutex_lock(&st.mu)
	late := st.slow_late
	has := st.has_slow_late
	sync.mutex_unlock(&st.mu)
	if has {
		_ = ono.late_run(late, srs_slow_cb, nil)
	}
}

// srs_block_get reads the session on a blocking thread.
@(private)
srs_block_get :: proc(c: ^ono.Ctx(Srs_State)) -> ono.Res {
	v, ok := session_core.get(c, "name")
	if !ok {
		return ono.text(401, "empty")
	}
	return ono.text(200, v)
}

// srs_block_set writes the session on a blocking thread.
@(private)
srs_block_set :: proc(c: ^ono.Ctx(Srs_State)) -> ono.Res {
	if !session_core.set(c, "name", "bob") {
		return ono.text(500, "set failed")
	}
	return ono.text(200, "bset")
}

// srs_raw_arg is one raw request on its own thread.
@(private)
Srs_Raw_Arg :: struct {
	port:      int,
	cookie:    [4096]u8,
	cookie_len: int,
	path:      [128]u8,
	path_len:  int,
	status:    int,
	ok:        bool,
	body:      [128]u8,
	body_len:  int,
	done:      sync.Sema,
}

// srs_raw_worker runs one raw request and reports status and body.
@(private)
srs_raw_worker :: proc(data: rawptr) {
	a := cast(^Srs_Raw_Arg)data
	req_buf: [8192]u8 = ---
	line := string(a.path[:a.path_len])
	cookie := string(a.cookie[:a.cookie_len])
	raw := ""
	if len(cookie) > 0 {
		raw = fmt.bprintf(req_buf[:], "GET %s HTTP/1.1\r\nHost: x\r\nCookie: %s\r\nConnection: close\r\n\r\n", line, cookie)
	} else {
		raw = fmt.bprintf(req_buf[:], "GET %s HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n", line)
	}
	res := raw_request(a.port, raw)
	a.status = res.status
	a.ok = res.ok
	a.body_len = copy(a.body[:], res.body[:res.body_len])
	sync.sema_post(&a.done)
}

// srs_raw_start starts one raw request thread copying path and cookie.
@(private)
srs_raw_start :: proc(arg: ^Srs_Raw_Arg, port: int, path, cookie: string) -> ^thread.Thread {
	arg.port = port
	arg.path_len = copy(arg.path[:], transmute([]u8)path)
	arg.cookie_len = copy(arg.cookie[:], transmute([]u8)cookie)
	arg.done = {}
	return thread.create_and_start_with_data(arg, srs_raw_worker)
}

// srs_app_req sends one cookie request to an Srs_State app.
@(private)
srs_app_req :: proc(port: int, path, ck: string) -> Test_Response {
	return session_test_get(port, path, ck)
}

// srs_phase_get runs one cookie /get on a fresh app whose store uses failure, under mode,
// and returns its response and store counters. A fresh app per phase matters: a silent or
// desynced server poisons its connection for the discard queue of redis_store.
@(private)
srs_phase_get :: proc(t: ^testing.T, fake: ^Srs_Fake, secret: [32]u8, ck: string, mode: Srs_Mode, failure: rstore.Failure) -> (Test_Response, rstore.Stats) {
	srs_fake_set_mode(fake, mode)
	store := srs_store(fake, failure, 250)
	key := secret
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = key[:]})
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return {}, rstore.stats(&store)
	}
	defer ono.stop(&rs)
	res := session_test_get(rs.port, "/get", ck)
	return res, rstore.stats(&store)
}

// srs_phase_set runs one cookieless /set on a fresh app under mode and failure.
@(private)
srs_phase_set :: proc(t: ^testing.T, fake: ^Srs_Fake, secret: [32]u8, mode: Srs_Mode, failure: rstore.Failure) -> (Test_Response, rstore.Stats) {
	srs_fake_set_mode(fake, mode)
	store := srs_store(fake, failure, 250)
	key := secret
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = key[:]})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return {}, rstore.stats(&store)
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	return res, rstore.stats(&store)
}

@(test)
test_session_redis_refuse_load_failures :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	res, _ := srs_phase_set(t, &fake, secret, .Normal, .Refuse)
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	stats: rstore.Stats
	res, stats = srs_phase_get(t, &fake, secret, ck, .Silent, .Refuse)
	testing.expect_value(t, res.status, 503)
	testing.expect(t, stats.timeouts >= 1, "timeout counted")
	res, _ = srs_phase_get(t, &fake, secret, ck, .Close_On_Command, .Refuse)
	testing.expect_value(t, res.status, 503)
	res, _ = srs_phase_get(t, &fake, secret, ck, .Garbage_Once, .Refuse)
	testing.expect_value(t, res.status, 503)
	res, _ = srs_phase_get(t, &fake, secret, ck, .Wrong_Type, .Refuse)
	testing.expect_value(t, res.status, 503)
	res, _ = srs_phase_get(t, &fake, secret, ck, .Normal, .Refuse)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_redis_go_on_load_failures :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	res, _ := srs_phase_set(t, &fake, secret, .Normal, .Refuse)
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	stats: rstore.Stats
	res, stats = srs_phase_get(t, &fake, secret, ck, .Silent, .Go_On)
	expect_ok(t, &res, 200, "empty")
	testing.expect(t, stats.timeouts >= 1, "timeout counted")
	res, _ = srs_phase_get(t, &fake, secret, ck, .Wrong_Type, .Go_On)
	expect_ok(t, &res, 200, "empty")
	res, _ = srs_phase_get(t, &fake, secret, ck, .Normal, .Go_On)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_redis_store_failures :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	res, _ := srs_phase_set(t, &fake, secret, .Silent, .Refuse)
	testing.expect_value(t, res.status, 503)
	res, _ = srs_phase_set(t, &fake, secret, .Wrong_Type, .Refuse)
	testing.expect_value(t, res.status, 503)
	stats: rstore.Stats
	res, stats = srs_phase_set(t, &fake, secret, .Silent, .Go_On)
	expect_ok(t, &res, 200, "set")
	_, has := resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "a failed store sends no session cookie")
	testing.expect(t, stats.timeouts >= 1, "timeout counted")
	testing.expect_value(t, srs_fake_kv_count(&fake), 0)
	res, _ = srs_phase_set(t, &fake, secret, .Wrong_Type, .Go_On)
	expect_ok(t, &res, 200, "set")
	_, has = resp_header(&res, "Set-Cookie")
	testing.expect(t, !has, "a wrong store reply sends no session cookie")
	res, _ = srs_phase_set(t, &fake, secret, .Normal, .Go_On)
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	testing.expect(t, ck != "", "stored session cookie after recovery")
	res, _ = srs_phase_get(t, &fake, secret, ck, .Normal, .Go_On)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_redis_slow_writer_after_destroy_stays_gone :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Srs_State, Srs_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, srs_finish_mw)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/set", srs_handler)
	ono.get(&app, "/get", srs_handler)
	ono.get(&app, "/destroy", srs_handler)
	ono.get(&app, "/slow-set", srs_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	arg: Srs_Raw_Arg
	th := srs_raw_start(&arg, rs.port, "/slow-set", ck)
	if !testing.expect(t, th != nil, "raw thread") {
		return
	}
	defer thread.destroy(th)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "slow handler entered") {
		sync.sema_post(&app.state.gate)
		thread.join(th)
		return
	}
	res = session_test_get(rs.port, "/destroy", ck)
	expect_ok(t, &res, 200, "destroyed")
	gate_th := thread.create_and_start_with_data(&app.state, srs_gate_worker)
	sync.sema_post(&app.state.gate)
	if gate_th != nil {
		thread.join(gate_th)
		thread.destroy(gate_th)
	}
	thread.join(th)
	testing.expect(t, arg.ok && arg.status == 200, "slow request answered")
	testing.expect_value(t, string(arg.body[:arg.body_len]), "slow")
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "empty")
	testing.expect_value(t, srs_fake_kv_count(&fake), 0)
}

@(test)
test_session_redis_client_leaves_during_load_and_store :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse, 5000)
	app := ono.app_init(Srs_State, Srs_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, srs_finish_mw)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/set", srs_handler)
	ono.get(&app, "/get", srs_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	srs_fake_set_mode(&fake, .Slow)
	c, cok := client_dial(rs.port)
	if !testing.expect(t, cok, "dial") {
		return
	}
	req := strings.concatenate({"GET /get HTTP/1.1\r\nHost: x\r\nCookie: ", ck, "\r\n\r\n"})
	defer delete(req)
	testing.expect(t, client_send_str(&c, req), "send load request")
	testing.expect(t, srs_fake_wait_total(&fake, srs_fake_counts(&fake).total + 1), "load command seen")
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(&c)
	finishes := 0
	for waited := 0; waited < 400 && finishes < 2; waited += 1 {
		time.sleep(5 * time.Millisecond)
		finishes, _ = srs_finishes(&app.state, 1)
	}
	_, st1 := srs_finishes(&app.state, 1)
	testing.expect_value(t, finishes, 2)
	testing.expect_value(t, st1, u16(499))
	srs_fake_set_mode(&fake, .Slow)
	before_sets := srs_fake_counts(&fake).sets
	c2, cok2 := client_dial(rs.port)
	if !testing.expect(t, cok2, "dial store") {
		return
	}
	testing.expect(t, client_send_str(&c2, "GET /set HTTP/1.1\r\nHost: x\r\n\r\n"), "send store request")
	for waited := 0; waited < 1000 && srs_fake_counts(&fake).sets <= before_sets; waited += 1 {
		time.sleep(2 * time.Millisecond)
	}
	_ = net.set_option(c2.sock, .Linger, time.Duration(0))
	client_close(&c2)
	finishes = 0
	for waited := 0; waited < 400 && finishes < 3; waited += 1 {
		time.sleep(5 * time.Millisecond)
		finishes, _ = srs_finishes(&app.state, 2)
	}
	_, st2 := srs_finishes(&app.state, 2)
	testing.expect_value(t, finishes, 3)
	testing.expect_value(t, st2, u16(499))
	srs_fake_set_mode(&fake, .Normal)
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}

@(test)
test_session_redis_server_stops_during_load_and_store :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	seed_store := srs_store(&fake, .Refuse)
	seed_app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&seed_app)
	ono.use(&seed_app, middleware.Session{store = .Redis, redis = &seed_store, secret = secret[:]})
	ono.get(&seed_app, "/set", session_test_handler)
	seed_rs, sok := srs_start(t, &seed_app, 1)
	if !sok {
		return
	}
	res := cors_req(seed_rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	ono.stop(&seed_rs)
	srs_fake_set_mode(&fake, .Slow_Long)
	load_store := srs_store(&fake, .Refuse, 5000)
	load_app := ono.app_init(Srs_State, Srs_State{})
	defer ono.app_destroy(&load_app)
	ono.use(&load_app, srs_finish_mw)
	ono.use(&load_app, middleware.Session{store = .Redis, redis = &load_store, secret = secret[:]})
	ono.get(&load_app, "/get", srs_handler)
	load_rs, lerr := ono.start(&load_app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, lerr, .None) {
		return
	}
	arg: Srs_Raw_Arg
	th := srs_raw_start(&arg, load_rs.port, "/get", ck)
	if !testing.expect(t, th != nil, "load thread") {
		return
	}
	defer thread.destroy(th)
	load_gets := srs_fake_counts(&fake).gets
	for waited := 0; waited < 1000 && srs_fake_counts(&fake).gets <= load_gets; waited += 1 {
		time.sleep(2 * time.Millisecond)
	}
	ono.stop(&load_rs)
	thread.join(th)
	n, st := srs_finishes(&load_app.state, 0)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, st, u16(503))
	store_app := ono.app_init(Srs_State, Srs_State{})
	defer ono.app_destroy(&store_app)
	ono.use(&store_app, srs_finish_mw)
	ono.use(&store_app, middleware.Session{store = .Redis, redis = &load_store, secret = secret[:]})
	ono.get(&store_app, "/set", srs_handler)
	store_rs, serr := ono.start(&store_app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, serr, .None) {
		return
	}
	arg2: Srs_Raw_Arg
	th2 := srs_raw_start(&arg2, store_rs.port, "/set", "")
	if !testing.expect(t, th2 != nil, "store thread") {
		return
	}
	defer thread.destroy(th2)
	store_sets := srs_fake_counts(&fake).sets
	for waited := 0; waited < 1000 && srs_fake_counts(&fake).sets <= store_sets; waited += 1 {
		time.sleep(2 * time.Millisecond)
	}
	ono.stop(&store_rs)
	thread.join(th2)
	n2, st2 := srs_finishes(&store_app.state, 0)
	testing.expect_value(t, n2, 1)
	testing.expect_value(t, st2, u16(503))
}

@(test)
test_session_redis_blocking_and_late_handlers :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Srs_State, Srs_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, srs_finish_mw)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.use(&app, middleware.Timeout{seconds = 5, message = "slow"})
	ono.get(&app, "/set", srs_handler)
	ono.get(&app, "/get", srs_handler)
	ono.get(&app, "/late", srs_handler)
	ono.get_blocking(&app, "/bget", srs_block_get)
	ono.get_blocking(&app, "/bset", srs_block_set)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	res = session_test_get(rs.port, "/bget", ck)
	expect_ok(t, &res, 200, "alice")
	res = session_test_get(rs.port, "/bset", ck)
	expect_ok(t, &res, 200, "bset")
	bob_buf: [4096]u8
	bob_ck := srs_cookie_of(&res, bob_buf[:])
	testing.expect(t, bob_ck != "", "blocking set cookie")
	res = session_test_get(rs.port, "/get", bob_ck)
	expect_ok(t, &res, 200, "bob")
	res = cors_req(rs.port, "GET", "/bset", "")
	expect_ok(t, &res, 200, "bset")
	fresh_buf: [4096]u8
	fresh_ck := srs_cookie_of(&res, fresh_buf[:])
	res = session_test_get(rs.port, "/get", fresh_ck)
	expect_ok(t, &res, 200, "bob")
	res = session_test_get(rs.port, "/late", fresh_ck)
	expect_ok(t, &res, 200, "bob")
	late_buf: [4096]u8
	late_ck := srs_cookie_of(&res, late_buf[:])
	testing.expect(t, late_ck != "", "late set cookie")
	res = session_test_get(rs.port, "/get", late_ck)
	expect_ok(t, &res, 200, "lateval")
}

@(private)
Srs_Par_Arg :: struct {
	port:     int,
	cookie:   [4096]u8,
	cookie_len: int,
	failures: int,
	done:     sync.Sema,
}

// srs_par_worker reads one session many times and counts failures.
@(private)
srs_par_worker :: proc(data: rawptr) {
	a := cast(^Srs_Par_Arg)data
	line_buf: [8192]u8
	line := fmt.bprintf(line_buf[:], "Cookie: %s\r\n", string(a.cookie[:a.cookie_len]))
	for _ in 0 ..< 25 {
		res := cors_req(a.port, "GET", "/get", line)
		body := string(res.body[:res.body_len])
		if !res.ok || res.status != 200 || body != "alice" {
			a.failures += 1
		}
	}
	sync.sema_post(&a.done)
}

@(test)
test_session_redis_parallel_200_on_two_loops :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse, 5000)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
	ono.get(&app, "/set", session_test_handler)
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	if !testing.expect(t, ck != "", "session cookie") {
		return
	}
	args: [8]Srs_Par_Arg
	threads: [8]^thread.Thread
	for i in 0 ..< 8 {
		args[i].port = rs.port
		args[i].cookie_len = copy(args[i].cookie[:], transmute([]u8)ck)
		args[i].done = {}
		threads[i] = thread.create_and_start_with_data(&args[i], srs_par_worker)
		if !testing.expect(t, threads[i] != nil, "parallel worker") {
			return
		}
	}
	failures := 0
	for i in 0 ..< 8 {
		thread.join(threads[i])
		thread.destroy(threads[i])
		failures += args[i].failures
	}
	testing.expect_value(t, failures, 0)
	testing.expect(t, srs_fake_counts(&fake).gets >= 200, "every parallel read asked redis")
}

@(private)
srs_skip_health :: proc(r: ^ono.Request) -> bool {
	return r.path == "/health"
}

@(test)
test_session_redis_in_except_and_every :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, ono.except(&app, srs_skip_health, middleware.Session{store = .Redis, redis = &store, secret = secret[:]}))
	ono.get(&app, "/health", core_ok)
	ono.get(&app, "/set", session_test_handler, ono.every(&app, middleware.Request_Id{}))
	ono.get(&app, "/get", session_test_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := cors_req(rs.port, "GET", "/set", "")
	expect_ok(t, &res, 200, "set")
	ck_buf: [4096]u8
	ck := srs_cookie_of(&res, ck_buf[:])
	before := srs_fake_counts(&fake).total
	res = session_test_get(rs.port, "/health", ck)
	expect_ok(t, &res, 200, "ok")
	testing.expect_value(t, srs_fake_counts(&fake).total, before)
	res = session_test_get(rs.port, "/get", ck)
	expect_ok(t, &res, 200, "alice")
}
