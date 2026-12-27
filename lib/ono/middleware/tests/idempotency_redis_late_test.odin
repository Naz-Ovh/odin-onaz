package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import "core:fmt"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Mounted apps, middleware combinations, Redis sessions, parallel load and time limits.

@(private)
Idem_Wide_State :: struct {
	filler: [40]u64,
	hits:   int,
}

// idem_wide_handler serves the outer route of the mounted test.
@(private)
idem_wide_handler :: proc(c: ^ono.Ctx(Idem_Wide_State)) -> ono.Res {
	c.app.hits += 1
	return ono.text(200, "own")
}

@(test)
test_idempotency_redis_mounted_different_states :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	inner := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&inner)
	ono.use(&inner, middleware.Idempotency{redis = &store})
	ono.post(&inner, "/x", idem_handler)
	outer := ono.app_init(Idem_Wide_State, Idem_Wide_State{})
	defer ono.app_destroy(&outer)
	if !testing.expect(t, ono.mount(&outer, "/sub", &inner), "mount") {
		return
	}
	ono.post(&outer, "/own", idem_wide_handler)
	rs, err := ono.start(&outer, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/sub/x", "body", "Idempotency-Key: m1\r\n")
	expect_ok(t, &res, 200, "ok")
	res = idem_req(rs.port, "POST", "/sub/x", "body", "Idempotency-Key: m1\r\n")
	expect_ok(t, &res, 200, "ok")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, inner.state.hits, 1)
	res = idem_req(rs.port, "POST", "/own", "", "")
	expect_ok(t, &res, 200, "own")
	testing.expect_value(t, outer.state.hits, 1)
}

// idem_some_first refuses at once, so some tries the next part.
@(private)
idem_some_first :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	_ = c
	return ono.err(401, "no")
}

// idem_skip_health skips the except guard of /health.
@(private)
idem_skip_health :: proc(r: ^ono.Request) -> bool {
	return r.path == "/health"
}

@(test)
test_idempotency_redis_in_except_every_some :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, ono.except(&app, idem_skip_health, middleware.Idempotency{redis = &store}))
	ono.post(&app, "/health", idem_handler)
	ono.post(&app, "/x", idem_handler)
	ono.use(&app, middleware.Request_Id{})
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	before := srs_fake_counts(&fake).total
	_ = idem_req(rs.port, "POST", "/health", "", "Idempotency-Key: h1\r\n")
	_ = idem_req(rs.port, "POST", "/health", "", "Idempotency-Key: h1\r\n")
	testing.expect_value(t, app.state.hits, 2)
	testing.expect_value(t, srs_fake_counts(&fake).total, before)
	res := idem_req(rs.port, "POST", "/x", "", "Idempotency-Key: x1\r\n")
	expect_ok(t, &res, 200, "ok")
	res = idem_req(rs.port, "POST", "/x", "", "Idempotency-Key: x1\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 3)
	ono.stop(&rs)

	app_every := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_every)
	ono.post(&app_every, "/y", idem_handler, ono.every(&app_every, middleware.Idempotency{redis = &store}))
	rs_every, ok_every := srs_start(t, &app_every, 1)
	if !ok_every {
		return
	}
	defer ono.stop(&rs_every)
	res = idem_req(rs_every.port, "POST", "/y", "", "Idempotency-Key: y1\r\n")
	expect_ok(t, &res, 200, "ok")
	res = idem_req(rs_every.port, "POST", "/y", "", "Idempotency-Key: y1\r\n")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app_every.state.hits, 1)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, ono.some(&app2, idem_some_first, middleware.Idempotency{redis = &store}))
	ono.post(&app2, "/z", idem_handler)
	rs2, ok2 := srs_start(t, &app2, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/z", "", "Idempotency-Key: z1\r\n")
	expect_ok(t, &res, 200, "ok")
	res = idem_req(rs2.port, "POST", "/z", "", "Idempotency-Key: z1\r\n")
	expect_ok(t, &res, 200, "ok")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app2.state.hits, 1)
}

@(test)
test_idempotency_redis_with_redis_session_same_request :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	secret := srs_secret()
	store := srs_store(&fake, .Refuse)
	// Session outside idempotency: the stored answer has no session cookie yet.
	{
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "both"})
		defer ono.app_destroy(&app)
		ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/both", idem_gate_handler)
		ono.get(&app, "/who", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer ono.stop(&rs)
		res := idem_req(rs.port, "POST", "/both", "", "Idempotency-Key: sb1\r\n")
		expect_ok(t, &res, 200, "both")
		ck_buf: [4096]u8
		ck := srs_cookie_of(&res, ck_buf[:])
		if !testing.expect(t, ck != "", "session cookie") {
			return
		}
		cookie_line := fmt.tprintf("Idempotency-Key: sb1\r\nCookie: %s\r\n", ck)
		// The fingerprint without a scope holds the cookie, so send it again for a replay.
		res = idem_req(rs.port, "POST", "/both", "", cookie_line)
		testing.expect_value(t, res.status, 422)
		res = idem_req(rs.port, "POST", "/both", "", "Idempotency-Key: sb1\r\n")
		expect_ok(t, &res, 200, "both")
		replayed, _ := resp_header(&res, "Idempotency-Replayed")
		testing.expect_value(t, replayed, "true")
		testing.expect_value(t, idem_gate_hits(&app.state), 1)
		res = session_test_get(rs.port, "/who", ck)
		expect_ok(t, &res, 200, "alice")
	}
	// Idempotency outside the session: the stored answer holds the session cookie.
	{
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "both"})
		defer ono.app_destroy(&app)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.use(&app, middleware.Session{store = .Redis, redis = &store, secret = secret[:]})
		ono.post(&app, "/both", idem_gate_handler)
		ono.get(&app, "/who", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer ono.stop(&rs)
		res := idem_req(rs.port, "POST", "/both", "", "Idempotency-Key: sb2\r\n")
		expect_ok(t, &res, 200, "both")
		ck_buf: [4096]u8
		ck := srs_cookie_of(&res, ck_buf[:])
		if !testing.expect(t, ck != "", "session cookie") {
			return
		}
		res = idem_req(rs.port, "POST", "/both", "", "Idempotency-Key: sb2\r\n")
		expect_ok(t, &res, 200, "both")
		replayed, _ := resp_header(&res, "Idempotency-Replayed")
		testing.expect_value(t, replayed, "true")
		_, has_cookie := resp_header(&res, "Set-Cookie")
		testing.expect(t, has_cookie, "the stored answer holds the session cookie")
		testing.expect_value(t, idem_gate_hits(&app.state), 1)
		res = session_test_get(rs.port, "/who", ck)
		expect_ok(t, &res, 200, "alice")
	}
}

@(private)
Idem_Par_Arg :: struct {
	port:     int,
	worker:   int,
	failures: int,
	done:     sync.Sema,
}

// idem_par_worker runs 25 distinct keys twice and counts failures.
@(private)
idem_par_worker :: proc(data: rawptr) {
	a := cast(^Idem_Par_Arg)data
	for i in 0 ..< 25 {
		idx := a.worker * 25 + i
		key := fmt.tprintf("Idempotency-Key: par-%d\r\n", idx)
		res := idem_req(a.port, "POST", "/cached", "body", key)
		if !res.ok || res.status != 200 {
			a.failures += 1
			continue
		}
		if _, has := resp_header(&res, "Idempotency-Replayed"); has {
			a.failures += 1
		}
		res = idem_req(a.port, "POST", "/cached", "body", key)
		if !res.ok || res.status != 200 {
			a.failures += 1
			continue
		}
		if _, has := resp_header(&res, "Idempotency-Replayed"); !has {
			a.failures += 1
		}
	}
	sync.sema_post(&a.done)
}

@(test)
test_idempotency_redis_parallel_200_on_two_loops :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse, 5000)
	app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "answer"})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/cached", idem_block_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 2)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	args: [8]Idem_Par_Arg
	threads: [8]^thread.Thread
	for i in 0 ..< 8 {
		args[i].port = rs.port
		args[i].worker = i
		args[i].done = {}
		threads[i] = thread.create_and_start_with_data(&args[i], idem_par_worker)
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
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.ahits, .Relaxed), u64(200))
}

@(test)
test_idempotency_redis_time_limit_and_claim_ttl :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse, 5000)
	app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run", gate_on = true})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Timeout{seconds = 5, message = "slow"})
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/slow", idem_gate_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	arg: Idem_Raw_Arg
	th := idem_raw_start(&arg, rs.port, "/slow", "ttl1", "body")
	if !testing.expect(t, th != nil, "raw thread") {
		return
	}
	defer thread.destroy(th)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "handler entered") {
		testing.expect(t, idem_release_gate(&app.state), "release handler")
		thread.join(th)
		return
	}
	testing.expect_value(t, srs_fake_first_ttl(&fake), i64(65))
	testing.expect(t, idem_release_gate(&app.state), "release handler")
	thread.join(th)
	testing.expect(t, arg.ok && arg.status == 200, "gated request answered")
	res := idem_req(rs.port, "POST", "/slow", "body", "Idempotency-Key: ttl1\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app.state), 1)

	app2 := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run"})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Timeout{seconds = 1, message = "slow"})
	ono.use(&app2, middleware.Idempotency{redis = &store})
	ono.post(&app2, "/late-slow", idem_gate_handler)
	rs2, err2 := ono.start(&app2, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err2, .None) {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/late-slow", "", "Idempotency-Key: ttl2\r\n")
	testing.expect_value(t, res.status, 504)
	testing.expect(t, srs_fake_wait_kv(&fake, 1), "the timed out answer frees its claim")
	idem_gate_set(&app2.state, false, true)
	res = idem_req(rs2.port, "POST", "/late-slow", "", "Idempotency-Key: ttl2\r\n")
	expect_ok(t, &res, 200, "A-run")
	res = idem_req(rs2.port, "POST", "/late-slow", "", "Idempotency-Key: ttl2\r\n")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app2.state), 2)
}
