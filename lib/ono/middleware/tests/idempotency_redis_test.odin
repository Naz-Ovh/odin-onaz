package ono_middleware_tests

import "onaz:ono"
import "onaz:ono/middleware"
import rstore "onaz:ono/middleware/redis_store"
import "core:strings"
import "core:testing"
import "core:time"

// Redis idempotency: replay, conflicts, failure rules, broken values and wrong settings.

@(private)
idem_binary_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	data := make([]u8, 6, c.arena)
	data[0], data[1], data[2], data[3], data[4], data[5] = 0, 1, 255, '\r', '\n', 'x'
	return ono.bytes(200, "application/octet-stream", data)
}

@(private)
idem_stream_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	if !ono.stream_begin(c, 200, "text/plain") {
		return ono.err(500, "begin failed")
	}
	_, _ = ono.write_str(c, "stream")
	_ = ono.end(c)
	return ono.streamed()
}

// idem_phase_req runs one /cached request on a fresh app under one fake mode and failure rule.
@(private)
idem_phase_req :: proc(t: ^testing.T, fake: ^Srs_Fake, mode: Srs_Mode, failure: rstore.Failure) -> (Test_Response, int, rstore.Stats) {
	srs_fake_set_mode(fake, mode)
	store := srs_store(fake, failure, 250)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return {}, 0, rstore.stats(&store)
	}
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: phase\r\n")
	hits := app.state.hits
	stats := rstore.stats(&store)
	ono.stop(&rs)
	srs_fake_set_mode(fake, .Normal)
	return res, hits, stats
}

@(test)
test_idempotency_redis_replay_and_no_key_never_asks :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/cached", idem_handler)
	ono.post(&app, "/binary", idem_binary_handler)
	ono.get(&app, "/cached", idem_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: k1\r\n")
	expect_ok(t, &res, 200, "answer")
	_, has_replayed := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has_replayed, "first answer is not marked replayed")
	testing.expect_value(t, srs_fake_counts(&fake).evals, 1)
	res = idem_req(rs.port, "POST", "/cached", "body", "Idempotency-Key: k1\r\n")
	expect_ok(t, &res, 200, "answer")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	custom, _ := resp_header(&res, "X-Custom")
	testing.expect_value(t, custom, "value")
	testing.expect_value(t, app.state.hits, 1)
	before := srs_fake_counts(&fake).total
	res = idem_req(rs.port, "POST", "/cached", "body", "")
	expect_ok(t, &res, 200, "answer")
	res = idem_req(rs.port, "GET", "/cached", "", "Idempotency-Key: k1\r\n")
	expect_ok(t, &res, 200, "answer")
	testing.expect_value(t, app.state.hits, 3)
	testing.expect_value(t, srs_fake_counts(&fake).total, before)
	res = idem_req(rs.port, "POST", "/binary", "", "Idempotency-Key: b1\r\n")
	testing.expect_value(t, res.status, 200)
	first: [6]u8
	copy(first[:], res.body[:res.body_len])
	res = idem_req(rs.port, "POST", "/binary", "", "Idempotency-Key: b1\r\n")
	testing.expect_value(t, res.body_len, 6)
	same := true
	for i in 0 ..< 6 {
		if res.body[i] != first[i] {
			same = false
		}
	}
	testing.expect(t, same, "binary replay is byte for byte equal")
	testing.expect_value(t, app.state.hits, 4)
}

@(test)
test_idempotency_redis_two_servers_replay_and_conflicts :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store_a := srs_store(&fake, .Refuse)
	store_b := srs_store(&fake, .Refuse)
	app_a := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_a)
	ono.use(&app_a, middleware.Idempotency{redis = &store_a})
	ono.post(&app_a, "/cached", idem_handler)
	ono.post(&app_a, "/second", idem_handler)
	app_b := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app_b)
	ono.use(&app_b, middleware.Idempotency{redis = &store_b})
	ono.post(&app_b, "/cached", idem_handler)
	ono.post(&app_b, "/second", idem_handler)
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
	res := idem_req(rs_a.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\n")
	expect_ok(t, &res, 200, "answer")
	testing.expect_value(t, app_a.state.hits, 1)
	res = idem_req(rs_b.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\n")
	expect_ok(t, &res, 200, "answer")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app_b.state.hits, 0)
	res = idem_req(rs_b.port, "POST", "/cached", "other", "Idempotency-Key: shared\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs_b.port, "POST", "/second", "body", "Idempotency-Key: shared\r\n")
	testing.expect_value(t, res.status, 422)
	res = idem_req(rs_b.port, "POST", "/cached", "body", "Idempotency-Key: shared\r\nAuthorization: Bearer b\r\n")
	testing.expect_value(t, res.status, 422)
	testing.expect_value(t, app_b.state.hits, 0)
	testing.expect_value(t, app_a.state.hits, 1)
}

@(test)
test_idempotency_redis_not_kept_stream_and_too_large :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/fail500", idem_handler)
	ono.post(&app, "/401", idem_status_handler)
	ono.post(&app, "/stream", idem_stream_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	testing.expect_value(t, res.status, 500)
	testing.expect(t, srs_fake_wait_kv(&fake, 0), "a 500 answer frees the key")
	res = idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	expect_ok(t, &res, 200, "recovered")
	res = idem_req(rs.port, "POST", "/fail500", "", "Idempotency-Key: f1\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 2)
	res = idem_req(rs.port, "POST", "/401", "", "Idempotency-Key: e1\r\n")
	testing.expect_value(t, res.status, 401)
	testing.expect(t, srs_fake_wait_kv(&fake, 1), "only the recovered answer stays")
	res = idem_req(rs.port, "POST", "/401", "", "Idempotency-Key: e1\r\n")
	testing.expect_value(t, res.status, 401)
	testing.expect_value(t, app.state.hits, 4)
	res = idem_req(rs.port, "POST", "/stream", "", "Idempotency-Key: s1\r\n")
	expect_ok(t, &res, 200, "stream")
	testing.expect(t, srs_fake_wait_kv(&fake, 1), "a stream frees its claim")
	res = idem_req(rs.port, "POST", "/stream", "", "Idempotency-Key: s1\r\n")
	expect_ok(t, &res, 200, "stream")
	testing.expect_value(t, app.state.hits, 6)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{redis = &store, max_bytes = 1024})
	ono.post(&app2, "/large", idem_handler)
	rs2, ok2 := srs_start(t, &app2, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/large", "", "Idempotency-Key: big\r\n")
	testing.expect_value(t, res.status, 200)
	res = idem_req(rs2.port, "POST", "/large", "", "Idempotency-Key: big\r\n")
	_, has := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has, "an answer over max_bytes is not kept")
	testing.expect_value(t, app2.state.hits, 2)
}

@(test)
test_idempotency_redis_scope_lifetime_and_key_shape :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	scope_user :: proc(r: ^ono.Request) -> string {
		return ono.req_header(r, "X-User")
	}
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store, scope = scope_user})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	_ = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: scope-key-1\r\nX-User: a\r\n")
	_ = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: scope-key-1\r\nX-User: b\r\n")
	testing.expect_value(t, app.state.hits, 2)
	testing.expect_value(t, srs_fake_kv_count(&fake), 2)
	key_buf: [256]u8
	kn := srs_fake_first_key(&fake, key_buf[:])
	redis_key := string(key_buf[:kn])
	testing.expect(t, strings.has_prefix(redis_key, "ono:idem:"), "redis key starts with the prefix and idem")
	testing.expect_value(t, kn, len("ono:idem:") + 64)
	testing.expect(t, !strings.contains(redis_key, "scope-key-1"), "the raw key never reaches redis")
	res := idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: scope-key-1\r\nX-User: a\r\n")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 2)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{redis = &store, lifetime_seconds = 1})
	ono.post(&app2, "/cached", idem_handler)
	rs2, ok2 := srs_start(t, &app2, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	_ = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: life\r\n")
	res = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: life\r\n")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	time.sleep(1150 * time.Millisecond)
	res = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: life\r\n")
	_, has := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has, "an expired redis answer runs again")
	testing.expect_value(t, app2.state.hits, 2)
}

@(test)
test_idempotency_redis_claim_failures :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	modes := [4]Srs_Mode{.Silent, .Close_On_Command, .Garbage_Once, .Wrong_Type}
	for mode in modes {
		res, hits, _ := idem_phase_req(t, &fake, mode, .Refuse)
		testing.expect_value(t, res.status, 503)
		testing.expect_value(t, hits, 0)
		res, hits, _ = idem_phase_req(t, &fake, mode, .Go_On)
		expect_ok(t, &res, 200, "answer")
		testing.expect_value(t, hits, 1)
	}
	_, hits, stats := idem_phase_req(t, &fake, .Silent, .Refuse)
	testing.expect_value(t, hits, 0)
	testing.expect(t, stats.timeouts >= 1, "a silent claim times out")
}

@(test)
test_idempotency_redis_store_failures_keep_the_claim :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	modes := [3]Srs_Mode{.Fail_Eval_Silent, .Fail_Eval_Wrong, .Fail_Eval_Close}
	for mode in modes {
		res, hits, _ := idem_phase_req(t, &fake, mode, .Refuse)
		testing.expect_value(t, res.status, 503)
		testing.expect_value(t, hits, 1)
		res, hits, _ = idem_phase_req(t, &fake, .Normal, .Refuse)
		testing.expect_value(t, res.status, 409)
		testing.expect_value(t, hits, 0)
		srs_fake_set_mode(&fake, .Normal)
		testing.expect(t, srs_fake_delete_first(&fake), "clear the kept claim")
		res, hits, _ = idem_phase_req(t, &fake, mode, .Go_On)
		expect_ok(t, &res, 200, "answer")
		testing.expect_value(t, hits, 1)
		res, hits, _ = idem_phase_req(t, &fake, .Normal, .Go_On)
		testing.expect_value(t, res.status, 409)
		testing.expect_value(t, hits, 0)
		srs_fake_set_mode(&fake, .Normal)
		testing.expect(t, srs_fake_delete_first(&fake), "clear the kept claim")
	}
}

@(test)
test_idempotency_redis_broken_values :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/cached", idem_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: broken\r\n")
	expect_ok(t, &res, 200, "answer")
	val_buf: [8192]u8
	good_n := srs_fake_first_value(&fake, val_buf[:])
	if !testing.expect(t, good_n > 20, "stored value") {
		return
	}
	good: [8192]u8
	copy(good[:], val_buf[:good_n])
	bads: [3][]u8
	bad_ver: [8192]u8
	copy(bad_ver[:], good[:good_n])
	bad_ver[0] = 9
	bads[0] = bad_ver[:good_n]
	bads[1] = good[:4]
	big: [8192]u8
	copy(big[:], good[:good_n])
	big[14], big[15], big[16], big[17] = 0xff, 0xff, 0xff, 0xff
	bads[2] = big[:good_n]
	for bad in bads {
		testing.expect(t, srs_fake_replace_value(&fake, bad), "corrupt value")
		res = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: broken\r\n")
		testing.expect_value(t, res.status, 503)
		testing.expect_value(t, app.state.hits, 1)
	}
	testing.expect(t, srs_fake_replace_value(&fake, good[:good_n]), "restore value")
	res = idem_req(rs.port, "POST", "/cached", "", "Idempotency-Key: broken\r\n")
	expect_ok(t, &res, 200, "answer")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 1)
	ono.stop(&rs)

	go_store := srs_store(&fake, .Go_On)
	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, middleware.Idempotency{redis = &go_store})
	ono.post(&app2, "/cached", idem_handler)
	rs2, ok2 := srs_start(t, &app2, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	testing.expect(t, srs_fake_replace_value(&fake, bad_ver[:good_n]), "corrupt value")
	res = idem_req(rs2.port, "POST", "/cached", "", "Idempotency-Key: broken\r\n")
	expect_ok(t, &res, 200, "answer")
	_, has := resp_header(&res, "Idempotency-Replayed")
	testing.expect(t, !has, "go on does not replay a broken value")
	testing.expect_value(t, app2.state.hits, 1)
}

@(test)
test_idempotency_redis_wrong_settings :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	bad := [2]ono.Middleware(Test_State){
		middleware.Idempotency{redis = &store, lifetime_seconds = -1},
		middleware.Idempotency{redis = &store, max_bytes = -1},
	}
	for mw, i in bad {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .Invalid && has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
	good := [2]ono.Middleware(Test_State){
		middleware.Idempotency{redis = &store},
		middleware.Idempotency{redis = &store, lifetime_seconds = 5, max_bytes = 1024},
	}
	for mw, i in good {
		err, has_text := core_bad_app(mw)
		testing.expectf(t, err == .None && !has_text, "case %d: error %v, has text %v", i, err, has_text)
	}
}

@(private)
idem_error_handler :: proc(c: ^ono.Ctx(Test_State), e: ono.Http_Error) -> ono.Res {
	_ = e
	return ono.text(200, "handled")
}

@(private)
idem_err_handler :: proc(c: ^ono.Ctx(Test_State)) -> ono.Res {
	c.app.hits += 1
	return ono.Http_Error{status = 418, message = "teapot"}
}

@(test)
test_idempotency_redis_error_handler_and_fresh_outer :: proc(t: ^testing.T) {
	fake: Srs_Fake
	if !srs_fake_start(t, &fake) {
		return
	}
	defer srs_fake_stop(&fake)
	store := srs_store(&fake, .Refuse)
	app := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app)
	ono.on_error(&app, idem_error_handler)
	ono.use(&app, middleware.Idempotency{redis = &store})
	ono.post(&app, "/err", idem_err_handler)
	rs, ok := srs_start(t, &app, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	res := idem_req(rs.port, "POST", "/err", "", "Idempotency-Key: eh\r\n")
	expect_ok(t, &res, 200, "handled")
	res = idem_req(rs.port, "POST", "/err", "", "Idempotency-Key: eh\r\n")
	expect_ok(t, &res, 200, "handled")
	replayed, _ := resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	testing.expect_value(t, app.state.hits, 1)
	ono.stop(&rs)

	app2 := ono.app_init(Test_State, Test_State{})
	defer ono.app_destroy(&app2)
	ono.use(&app2, idem_fresh_outer, middleware.Idempotency{redis = &store})
	ono.post(&app2, "/cached", idem_handler)
	rs2, ok2 := srs_start(t, &app2, 1)
	if !ok2 {
		return
	}
	defer ono.stop(&rs2)
	res = idem_req(rs2.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: one\r\n")
	expect_ok(t, &res, 200, "answer")
	value, _ := resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "one")
	res = idem_req(rs2.port, "POST", "/cached", "body", "Idempotency-Key: fresh\r\nX-Fresh: two\r\n")
	value, _ = resp_header(&res, "X-Fresh")
	testing.expect_value(t, value, "two")
	replayed, _ = resp_header(&res, "Idempotency-Replayed")
	testing.expect_value(t, replayed, "true")
	custom, _ := resp_header(&res, "X-Custom")
	testing.expect_value(t, custom, "value")
}
