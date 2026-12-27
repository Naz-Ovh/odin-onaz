package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import session_core "onaz:ono/middleware/session"
import "core:fmt"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Gated, late and blocking handlers, leaves, stops, mounts and parallel load for Redis idempotency.

@(private)
Idem_Gate_State :: struct {
	mu:              sync.Mutex,
	hits:            int,
	ahits:           u64,
	gate:            sync.Sema,
	entered:         sync.Sema,
	finishes:        int,
	finish_statuses: [16]u16,
	body:            string,
	gate_on:         bool,
	fast:            bool,
	slow_late:       ono.Late(Idem_Gate_State),
	has_slow:        bool,
	cb:              proc(c: ^ono.Ctx(Idem_Gate_State), data: rawptr) -> ono.Res,
}

// idem_finish_add records one on_finish status.
@(private)
idem_finish_add :: proc(st: ^Idem_Gate_State, status: u16) {
	sync.mutex_lock(&st.mu)
	if st.finishes < len(st.finish_statuses) {
		st.finish_statuses[st.finishes] = status
	}
	st.finishes += 1
	sync.mutex_unlock(&st.mu)
}

// idem_finishes reads the finish count and one recorded status.
@(private)
idem_finishes :: proc(st: ^Idem_Gate_State, idx: int) -> (int, u16) {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	status: u16 = 0
	if idx >= 0 && idx < st.finishes && idx < len(st.finish_statuses) {
		status = st.finish_statuses[idx]
	}
	return st.finishes, status
}

// idem_wait_finish waits until at least target finishes were recorded.
@(private)
idem_wait_finish :: proc(st: ^Idem_Gate_State, target: int) -> bool {
	for waited := 0; waited < 600; waited += 1 {
		n, _ := idem_finishes(st, 0)
		if n >= target {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return false
}

// idem_finish_hook records the finish of a request.
@(private)
idem_finish_hook :: proc(r: ^ono.Request, status: u16, body_bytes: int, data: rawptr) {
	_ = r
	_ = body_bytes
	idem_finish_add(cast(^Idem_Gate_State)data, status)
}

// idem_finish_mw registers the finish recorder of one request.
@(private)
idem_finish_mw :: proc(c: ^ono.Ctx(Idem_Gate_State)) -> ono.Res {
	_ = ono.on_finish(c, idem_finish_hook, c.app)
	return ono.next(c)
}

// idem_gate_cb answers a gated request with the body of its app.
@(private)
idem_gate_cb :: proc(c: ^ono.Ctx(Idem_Gate_State), data: rawptr) -> ono.Res {
	_ = data
	return ono.text(200, c.app.body)
}

// idem_gate_cb500 answers a gated request with a 500 error.
@(private)
idem_gate_cb500 :: proc(c: ^ono.Ctx(Idem_Gate_State), data: rawptr) -> ono.Res {
	_ = data
	return ono.Http_Error{status = 500, message = "boom"}
}

// idem_late_cb answers a late request.
@(private)
idem_late_cb :: proc(c: ^ono.Ctx(Idem_Gate_State), data: rawptr) -> ono.Res {
	_ = data
	return ono.text(200, "late-ok")
}

// idem_gate_handler serves the gated paths of Idem_Gate_State apps.
@(private)
idem_gate_handler :: proc(c: ^ono.Ctx(Idem_Gate_State)) -> ono.Res {
	sync.mutex_lock(&c.app.mu)
	c.app.hits += 1
	gate_on := c.app.gate_on
	fast := c.app.fast
	sync.mutex_unlock(&c.app.mu)
	switch c.path {
	case "/slow", "/slow500":
		if !gate_on {
			return ono.text(200, c.app.body)
		}
		late, lok := ono.defer_reply(c, 10)
		if !lok {
			return ono.err(503, "busy")
		}
		cb := idem_gate_cb
		if c.path == "/slow500" {
			cb = idem_gate_cb500
		}
		sync.mutex_lock(&c.app.mu)
		c.app.slow_late = late
		c.app.has_slow = true
		c.app.cb = cb
		sync.mutex_unlock(&c.app.mu)
		sync.sema_post(&c.app.entered)
		return ono.later()
	case "/late":
		late, lok := ono.defer_reply(c, 10)
		if !lok {
			return ono.err(503, "busy")
		}
		if !ono.late_run_after(late, 20, idem_late_cb, nil) {
			return ono.err(503, "busy")
		}
		return ono.later()
	case "/late-slow":
		if fast {
			return ono.text(200, c.app.body)
		}
		late, lok := ono.defer_reply(c, 10)
		if !lok {
			return ono.err(503, "busy")
		}
		if !ono.late_run_after(late, 1500, idem_gate_cb, nil) {
			return ono.err(503, "busy")
		}
		return ono.later()
	case "/both":
		if !session_core.set(c, "name", "alice") {
			return ono.text(500, "set failed")
		}
		return ono.text(200, c.app.body)
	case "/who":
		v, ok := session_core.get(c, "name")
		return ono.text(200, v if ok else "empty")
	case "/stream":
		if !ono.stream_begin(c, 200, "text/plain") {
			return ono.err(500, "begin failed")
		}
		_, _ = ono.write_str(c, "stream")
		_ = ono.end(c)
		return ono.streamed()
	case:
		return ono.text(200, c.app.body)
	}
}

// idem_release_gate answers the gated request of one app through its late callback.
@(private)
idem_release_gate :: proc(st: ^Idem_Gate_State) -> bool {
	sync.mutex_lock(&st.mu)
	late := st.slow_late
	has := st.has_slow
	cb := st.cb
	sync.mutex_unlock(&st.mu)
	if !has || cb == nil {
		return false
	}
	return ono.late_run(late, cb, nil)
}

// idem_gate_hits reads the handler count of one gated app.
@(private)
idem_gate_hits :: proc(st: ^Idem_Gate_State) -> int {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.hits
}

// idem_gate_set toggles the gate and fast flags of one gated app.
@(private)
idem_gate_set :: proc(st: ^Idem_Gate_State, gate_on, fast: bool) {
	sync.mutex_lock(&st.mu)
	st.gate_on = gate_on
	st.fast = fast
	sync.mutex_unlock(&st.mu)
}

@(private)
Idem_Raw_Arg :: struct {
	port:     int,
	path:     [64]u8,
	path_len: int,
	key:      [128]u8,
	key_len:  int,
	body:     [128]u8,
	body_len: int,
	status:   int,
	ok:       bool,
	out:      [256]u8,
	out_len:  int,
	done:     sync.Sema,
}

// idem_raw_worker runs one raw POST request with one idempotency key.
@(private)
idem_raw_worker :: proc(data: rawptr) {
	a := cast(^Idem_Raw_Arg)data
	buf: [4096]u8
	raw := fmt.bprintf(buf[:], "POST %s HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\nIdempotency-Key: %s\r\nConnection: close\r\n\r\n%s",
		string(a.path[:a.path_len]), a.body_len, string(a.key[:a.key_len]), string(a.body[:a.body_len]))
	res := raw_request(a.port, raw)
	a.status = res.status
	a.ok = res.ok
	a.out_len = copy(a.out[:], res.body[:res.body_len])
	sync.sema_post(&a.done)
}

// idem_raw_start starts one raw request thread copying path, key and body.
@(private)
idem_raw_start :: proc(arg: ^Idem_Raw_Arg, port: int, path, key, body: string) -> ^thread.Thread {
	arg.port = port
	arg.path_len = copy(arg.path[:], transmute([]u8)path)
	arg.key_len = copy(arg.key[:], transmute([]u8)key)
	arg.body_len = copy(arg.body[:], transmute([]u8)body)
	arg.done = {}
	return thread.create_and_start_with_data(arg, idem_raw_worker)
}

// idem_send_raw dials and sends one raw POST request without reading the answer.
@(private)
idem_send_raw :: proc(port: int, path, key, body: string) -> (Socket_Client, bool) {
	c, ok := client_dial(port)
	if !ok {
		return c, false
	}
	buf: [4096]u8
	raw := fmt.bprintf(buf[:], "POST %s HTTP/1.1\r\nHost: x\r\nContent-Length: %d\r\nIdempotency-Key: %s\r\nConnection: close\r\n\r\n%s",
		path, len(body), key, body)
	if !client_send_str(&c, raw) {
		client_close(&c)
		return c, false
	}
	return c, true
}

// idem_leave closes a client socket at once, like a client that went away.
@(private)
idem_leave :: proc(c: ^Socket_Client) {
	_ = net.set_option(c.sock, .Linger, time.Duration(0))
	client_close(c)
}

@(test)
test_idempotency_redis_two_servers_run_once_while_running :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store_a := srs_store(&fake, .Refuse)
	store_b := srs_store(&fake, .Refuse)
	app_a := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run", gate_on = true})
	defer ono.app_destroy(&app_a)
	ono.use(&app_a, middleware.Idempotency{redis = &store_a})
	ono.post(&app_a, "/slow", idem_gate_handler)
	app_b := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "B-run"})
	defer ono.app_destroy(&app_b)
	ono.use(&app_b, middleware.Idempotency{redis = &store_b})
	ono.post(&app_b, "/slow", idem_gate_handler)
	rs_a, aerr := ono.start(&app_a, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, aerr, .None) {
		return
	}
	defer ono.stop(&rs_a)
	rs_b, berr := ono.start(&app_b, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, berr, .None) {
		return
	}
	defer ono.stop(&rs_b)
	arg: Idem_Raw_Arg
	th := idem_raw_start(&arg, rs_a.port, "/slow", "race1", "body")
	if !testing.expect(t, th != nil, "raw thread") {
		return
	}
	defer thread.destroy(th)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app_a.state.entered, 3 * time.Second), "first handler entered") {
		testing.expect(t, idem_release_gate(&app_a.state), "release first handler")
		thread.join(th)
		return
	}
	res := idem_req(rs_b.port, "POST", "/slow", "body", "Idempotency-Key: race1\r\n")
	testing.expect_value(t, res.status, 409)
	testing.expect_value(t, idem_gate_hits(&app_b.state), 0)
	res = idem_req(rs_b.port, "POST", "/slow", "other", "Idempotency-Key: race1\r\n")
	testing.expect_value(t, res.status, 422)
	testing.expect_value(t, idem_gate_hits(&app_b.state), 0)
	testing.expect(t, idem_release_gate(&app_a.state), "release first handler")
	thread.join(th)
	testing.expect(t, arg.ok && arg.status == 200, "first request answered")
	testing.expect_value(t, string(arg.out[:arg.out_len]), "A-run")
	res = idem_req(rs_b.port, "POST", "/slow", "body", "Idempotency-Key: race1\r\n")
	testing.expect_value(t, res.status, 200)
	testing.expect_value(t, string(res.body[:res.body_len]), "A-run")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app_a.state), 1)
	testing.expect_value(t, idem_gate_hits(&app_b.state), 0)
}

@(test)
test_idempotency_redis_owner_never_overwritten_or_deleted :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store_a := srs_store(&fake, .Refuse)
	store_b := srs_store(&fake, .Refuse)
	app_a := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run", gate_on = true})
	defer ono.app_destroy(&app_a)
	ono.use(&app_a, middleware.Idempotency{redis = &store_a})
	ono.post(&app_a, "/slow", idem_gate_handler)
	ono.post(&app_a, "/slow500", idem_gate_handler)
	app_b := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "B-run"})
	defer ono.app_destroy(&app_b)
	ono.use(&app_b, middleware.Idempotency{redis = &store_b})
	ono.post(&app_b, "/slow", idem_gate_handler)
	ono.post(&app_b, "/slow500", idem_gate_handler)
	rs_a, aerr := ono.start(&app_a, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, aerr, .None) {
		return
	}
	defer ono.stop(&rs_a)
	rs_b, berr := ono.start(&app_b, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, berr, .None) {
		return
	}
	defer ono.stop(&rs_b)
	arg: Idem_Raw_Arg
	th := idem_raw_start(&arg, rs_a.port, "/slow", "own1", "body")
	if !testing.expect(t, th != nil, "raw thread") {
		return
	}
	defer thread.destroy(th)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app_a.state.entered, 3 * time.Second), "first handler entered") {
		thread.join(th)
		return
	}
	testing.expect(t, srs_fake_delete_last(&fake), "drop the claim of the first request")
	res := idem_req(rs_b.port, "POST", "/slow", "body", "Idempotency-Key: own1\r\n")
	expect_ok(t, &res, 200, "B-run")
	testing.expect(t, idem_release_gate(&app_a.state), "release first handler")
	thread.join(th)
	testing.expect(t, arg.ok && arg.status == 503, "the first answer loses to the new owner")
	res = idem_req(rs_b.port, "POST", "/slow", "body", "Idempotency-Key: own1\r\n")
	expect_ok(t, &res, 200, "B-run")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app_b.state), 1)

	arg2: Idem_Raw_Arg
	th2 := idem_raw_start(&arg2, rs_a.port, "/slow500", "own2", "body")
	if !testing.expect(t, th2 != nil, "raw thread") {
		return
	}
	defer thread.destroy(th2)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app_a.state.entered, 3 * time.Second), "second handler entered") {
		thread.join(th2)
		return
	}
	testing.expect(t, srs_fake_delete_last(&fake), "drop the claim of the second request")
	res = idem_req(rs_b.port, "POST", "/slow500", "body", "Idempotency-Key: own2\r\n")
	expect_ok(t, &res, 200, "B-run")
	testing.expect(t, idem_release_gate(&app_a.state), "release second handler")
	thread.join(th2)
	testing.expect(t, arg2.ok && arg2.status == 500, "second request answered 500")
	res = idem_req(rs_b.port, "POST", "/slow500", "body", "Idempotency-Key: own2\r\n")
	expect_ok(t, &res, 200, "B-run")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app_b.state), 2)
}

// idem_block_handler runs on a blocking thread and counts its runs atomically.
@(private)
idem_block_handler :: proc(c: ^ono.Ctx(Idem_Gate_State)) -> ono.Res {
	_ = sync.atomic_add_explicit(&c.app.ahits, 1, .Relaxed)
	return ono.text(200, c.app.body)
}

@(test)
test_idempotency_redis_late_and_blocking_handlers :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "blocked-ok"})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/late", idem_gate_handler)
	ono.post_blocking(&app, "/blocked", idem_block_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/late", "", "Idempotency-Key: late1\r\n")
	expect_ok(t, &res, 200, "late-ok")
	res = idem_req(rs.port, "POST", "/late", "", "Idempotency-Key: late1\r\n")
	expect_ok(t, &res, 200, "late-ok")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app.state), 1)
	res = idem_req(rs.port, "POST", "/blocked", "", "Idempotency-Key: block1\r\n")
	expect_ok(t, &res, 200, "blocked-ok")
	res = idem_req(rs.port, "POST", "/blocked", "", "Idempotency-Key: block1\r\n")
	expect_ok(t, &res, 200, "blocked-ok")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, sync.atomic_load_explicit(&app.state.ahits, .Relaxed), u64(1))
}

@(test)
test_idempotency_redis_client_leaves_each_phase :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	// Leave while the claim is asked.
	srs_fake_set_mode(&fake, .Slow)
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run"})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer ono.stop(&rs)
		c, cok := idem_send_raw(rs.port, "/slow", "leave-claim", "body")
		if !testing.expect(t, cok, "dial claim leave") {
			return
		}
		testing.expect(t, srs_fake_wait_total(&fake, srs_fake_counts(&fake).total + 1), "claim command seen")
		idem_leave(&c)
		testing.expect(t, idem_wait_finish(&app.state, 1), "claim leave finishes once")
		_, st0 := idem_finishes(&app.state, 0)
		testing.expect_value(t, st0, u16(499))
		testing.expect_value(t, idem_gate_hits(&app.state), 0)
		srs_fake_set_mode(&fake, .Normal)
		time.sleep(500 * time.Millisecond)
		testing.expect_value(t, srs_fake_kv_count(&fake), 0) // The claim that nobody waits for was taken back.
		res := idem_req(rs.port, "POST", "/slow", "body", "Idempotency-Key: leave-claim\r\n")
		expect_ok(t, &res, 200, "A-run")
		testing.expect_value(t, idem_gate_hits(&app.state), 1)
	}
	srs_fake_set_mode(&fake, .Normal)
	// Leave while the handler runs.
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run", gate_on = true})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer ono.stop(&rs)
		c2, cok2 := idem_send_raw(rs.port, "/slow", "leave-handler", "body")
		if !testing.expect(t, cok2, "dial handler leave") {
			return
		}
		if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "handler entered") {
			idem_leave(&c2)
			return
		}
		idem_leave(&c2)
		testing.expect(t, idem_wait_finish(&app.state, 1), "handler leave finishes once")
		_, st1 := idem_finishes(&app.state, 0)
		testing.expect_value(t, st1, u16(499))
		testing.expect(t, srs_fake_wait_kv(&fake, 1), "handler leave deletes its claim")
		idem_gate_set(&app.state, false, false)
		res := idem_req(rs.port, "POST", "/slow", "body", "Idempotency-Key: leave-handler\r\n")
		expect_ok(t, &res, 200, "A-run")
		testing.expect_value(t, idem_gate_hits(&app.state), 2)
	}
	// Leave while the answer is held for the store.
	srs_fake_set_mode(&fake, .Slow_Eval)
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run"})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		defer ono.stop(&rs)
		before_evals := srs_fake_counts(&fake).evals
		c3, cok3 := idem_send_raw(rs.port, "/slow", "leave-store", "body")
		if !testing.expect(t, cok3, "dial store leave") {
			return
		}
		testing.expect(t, srs_fake_wait_evals(&fake, before_evals), "store command seen")
		idem_leave(&c3)
		testing.expect(t, idem_wait_finish(&app.state, 1), "store leave finishes once")
		_, st2 := idem_finishes(&app.state, 0)
		testing.expect_value(t, st2, u16(499))
		testing.expect_value(t, idem_gate_hits(&app.state), 1)
		srs_fake_set_mode(&fake, .Normal)
		time.sleep(600 * time.Millisecond)
		_ = srs_fake_delete_last(&fake)
		res := idem_req(rs.port, "POST", "/slow", "body", "Idempotency-Key: leave-store\r\n")
		expect_ok(t, &res, 200, "A-run")
		testing.expect_value(t, idem_gate_hits(&app.state), 2)
	}
	srs_fake_set_mode(&fake, .Normal)
}

@(test)
test_idempotency_redis_server_stops_each_phase :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	// Stop while the claim is asked.
	srs_fake_set_mode(&fake, .Slow_Long)
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run"})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		arg: Idem_Raw_Arg
		th := idem_raw_start(&arg, rs.port, "/slow", "stop-claim", "body")
		if !testing.expect(t, th != nil, "raw thread") {
			ono.stop(&rs)
			return
		}
		defer thread.destroy(th)
		sets := srs_fake_counts(&fake).sets
		for waited := 0; waited < 1000 && srs_fake_counts(&fake).sets <= sets; waited += 1 {
			time.sleep(2 * time.Millisecond)
		}
		ono.stop(&rs)
		thread.join(th)
		n, st := idem_finishes(&app.state, 0)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, st, u16(503))
		testing.expect_value(t, idem_gate_hits(&app.state), 0)
	}
	srs_fake_set_mode(&fake, .Normal)
	// Stop while the handler runs.
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run", gate_on = true})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		arg: Idem_Raw_Arg
		th := idem_raw_start(&arg, rs.port, "/slow", "stop-handler", "body")
		if !testing.expect(t, th != nil, "raw thread") {
			ono.stop(&rs)
			return
		}
		defer thread.destroy(th)
		if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "handler entered") {
			ono.stop(&rs)
			thread.join(th)
			return
		}
		ono.stop(&rs)
		thread.join(th)
		n, st := idem_finishes(&app.state, 0)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, st, u16(503))
	}
	// Stop while the answer is held for the store.
	srs_fake_set_mode(&fake, .Slow_Eval)
	{
		store := srs_store(&fake, .Refuse, 5000)
		app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "A-run"})
		defer ono.app_destroy(&app)
		ono.use(&app, idem_finish_mw)
		ono.use(&app, middleware.Idempotency{redis = &store})
		ono.post(&app, "/slow", idem_gate_handler)
		rs, err := ono.start(&app, "127.0.0.1", 0, 1)
		if !testing.expect_value(t, err, .None) {
			return
		}
		arg: Idem_Raw_Arg
		th := idem_raw_start(&arg, rs.port, "/slow", "stop-store", "body")
		if !testing.expect(t, th != nil, "raw thread") {
			ono.stop(&rs)
			return
		}
		defer thread.destroy(th)
		before := srs_fake_counts(&fake).evals
		testing.expect(t, srs_fake_wait_evals(&fake, before), "store command seen")
		ono.stop(&rs)
		thread.join(th)
		n, st := idem_finishes(&app.state, 0)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, st, u16(503))
		testing.expect_value(t, idem_gate_hits(&app.state), 1)
	}
	srs_fake_set_mode(&fake, .Normal)
}

// idem_block_gate_handler waits for the gate of its app on a blocking thread.
@(private)
idem_block_gate_handler :: proc(c: ^ono.Ctx(Idem_Gate_State)) -> ono.Res {
	sync.mutex_lock(&c.app.mu)
	c.app.hits += 1
	sync.mutex_unlock(&c.app.mu)
	sync.sema_post(&c.app.entered)
	_ = sync.sema_wait_with_timeout(&c.app.gate, 5 * time.Second)
	return ono.text(200, c.app.body)
}

@(test)
test_idempotency_redis_busy_blocking_pool :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Idem_Gate_State, Idem_Gate_State{body = "blocked-ok"}, ono.App_Options{blocking_threads = 1, blocking_waiting = 1})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post_blocking(&app, "/blocked", idem_block_gate_handler)
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	if !testing.expect_value(t, err, .None) {
		return
	}
	defer ono.stop(&rs)
	arg1: Idem_Raw_Arg
	th1 := idem_raw_start(&arg1, rs.port, "/blocked", "busy1", "")
	if !testing.expect(t, th1 != nil, "raw thread one") {
		return
	}
	defer thread.destroy(th1)
	if !testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "first blocking handler entered") {
		sync.sema_post(&app.state.gate)
		sync.sema_post(&app.state.gate)
		thread.join(th1)
		return
	}
	arg2: Idem_Raw_Arg
	th2 := idem_raw_start(&arg2, rs.port, "/blocked", "busy2", "")
	if !testing.expect(t, th2 != nil, "raw thread two") {
		sync.sema_post(&app.state.gate)
		thread.join(th1)
		return
	}
	defer thread.destroy(th2)
	testing.expect(t, srs_fake_wait_kv(&fake, 2), "second claim waits for the pool")
	res := idem_req(rs.port, "POST", "/blocked", "", "Idempotency-Key: busy3\r\n")
	testing.expect_value(t, res.status, 503)
	testing.expect(t, srs_fake_wait_kv(&fake, 2), "the busy answer deletes its claim")
	sync.sema_post(&app.state.gate)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.entered, 3 * time.Second), "second blocking handler entered")
	sync.sema_post(&app.state.gate)
	thread.join(th1)
	thread.join(th2)
	testing.expect(t, arg1.ok && arg1.status == 200, "first blocking request answered")
	testing.expect(t, arg2.ok && arg2.status == 200, "second blocking request answered")
	sync.sema_post(&app.state.gate)
	res = idem_req(rs.port, "POST", "/blocked", "", "Idempotency-Key: busy3\r\n")
	expect_ok(t, &res, 200, "blocked-ok")
	res = idem_req(rs.port, "POST", "/blocked", "", "Idempotency-Key: busy1\r\n")
	expect_ok(t, &res, 200, "blocked-ok")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, idem_gate_hits(&app.state), 3)
}

















