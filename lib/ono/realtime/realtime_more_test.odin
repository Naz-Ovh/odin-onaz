package realtime

import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// rt_deny refuses the upgrade like a login middleware would.
rt_deny :: proc(c: ^ono.Ctx(Rt_State)) -> ono.Res {
	return ono.text(401, "no")
}

// rt_rand_next advances the tiny generator of the random bytes test.
rt_rand_next :: proc(seed: ^u32) -> u32 {
	seed^ = seed^ * 1664525 + 1013904223
	return seed^ >> 24
}

// rt_head reads one HTTP answer head from a fresh connection. The caller deletes the result.
rt_head :: proc(t: ^testing.T, port: int, path: string) -> string {
	c, ok := rt_dial(t, port)
	if !ok {
		return ""
	}
	defer rt_close_cli(&c)
	req := strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n"})
	defer delete(req)
	testing.expect(t, rt_send_all(&c, transmute([]u8)req))
	for !strings.contains(string(c.inbuf[:]), "\r\n\r\n") {
		if !rt_fill(&c) {
			break
		}
	}
	end := strings.index(string(c.inbuf[:]), "\r\n\r\n")
	if end < 0 {
		return strings.clone(string(c.inbuf[:]))
	}
	return strings.clone(string(c.inbuf[:end + 4]))
}

@(test)
test_realtime_deferred_from_thread :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {ask("slow", rt_ask_slow_thread)},
		open = rt_open_default,
		close = rt_close_default,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":5,"event":"slow","data":{"name":"x","qty":1}}`)
	rt_expect_text(t, &c, `{"id":5,"data":{"name":"thread","qty":9}}`)
	testing.expect(t, sync.sema_wait_with_timeout(&app.state.done, 2 * time.Second), "worker finished")
	sync.mutex_lock(&app.state.mu)
	thread_ok := app.state.thread_ok
	th := app.state.thread
	sync.mutex_unlock(&app.state.mu)
	testing.expect(t, thread_ok, "thread answer returned true")
	if th != nil {
		thread.join(th)
		thread.destroy(th)
	}
	testing.expect_value(t, st_count(&app.state, .Slow), 1)
}

@(test)
test_realtime_deferred_stale_after_close :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {ask("slow", rt_ask_slow)},
		open = rt_open_default,
		close = rt_close_default,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":1,"event":"slow","data":{"name":"x","qty":1}}`)
	st_wait(t, &app.state, .Slow, 1)
	old := st_deferred(&app.state, 0)
	rt_close_cli(&c)
	st_wait(t, &app.state, .Closes, 1)
	testing.expect(t, !answer(old, Rt_Saved{name = "late", qty = 1}), "late answer is stale")
	testing.expect(t, !answer_error(old, "gone", "too late"), "late error is stale")
	// The pooled slot table serves the next connection, and the old handle stays stale.
	c2, cok2 := rt_open(t, rs.port, "/live/8")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	rt_send_text(t, &c2, `{"id":2,"event":"slow","data":{"name":"y","qty":1}}`)
	st_wait(t, &app.state, .Slow, 2)
	fresh := st_deferred(&app.state, 1)
	testing.expect(t, answer(fresh, Rt_Saved{name = "new", qty = 3}), "fresh answer works")
	rt_expect_text(t, &c2, `{"id":2,"data":{"name":"new","qty":3}}`)
	testing.expect(t, !answer(fresh, Rt_Saved{name = "new", qty = 3}), "second answer refused")
	testing.expect(t, !answer(old, Rt_Saved{name = "late", qty = 1}), "old handle still stale")
}

@(test)
test_realtime_too_many_questions :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {ask("slow", rt_ask_slow)},
		open = rt_open_default,
		close = rt_close_default,
		max_open_questions = 2,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":1,"event":"slow","data":{"name":"a","qty":1}}`)
	rt_send_text(t, &c, `{"id":2,"event":"slow","data":{"name":"b","qty":1}}`)
	st_wait(t, &app.state, .Slow, 2)
	rt_send_text(t, &c, `{"id":3,"event":"slow","data":{"name":"c","qty":1}}`)
	rt_expect_text(t, &c, `{"id":3,"error":{"code":"too_many_questions","message":"too many open questions on this connection"}}`)
	testing.expect_value(t, st_count(&app.state, .Slow), 2)
	first := st_deferred(&app.state, 0)
	second := st_deferred(&app.state, 1)
	testing.expect(t, answer(first, Rt_Saved{name = "a", qty = 10}), "first late answer")
	testing.expect(t, answer_error(second, "later", "no answer"), "second late error")
	rt_expect_text(t, &c, `{"id":1,"data":{"name":"a","qty":10}}`)
	rt_expect_text(t, &c, `{"id":2,"error":{"code":"later","message":"no answer"}}`)
	rt_send_text(t, &c, `{"id":4,"event":"slow","data":{"name":"d","qty":1}}`)
	st_wait(t, &app.state, .Slow, 3)
	third := st_deferred(&app.state, 2)
	testing.expect(t, answer(third, Rt_Saved{name = "d", qty = 40}), "slot was freed")
	rt_expect_text(t, &c, `{"id":4,"data":{"name":"d","qty":40}}`)
}

@(test)
test_realtime_rate_limit_close :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}
	cfg.limit = Limit{messages_per_second = 3, action = .Close}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	for _ in 0 ..< 5 {
		rt_send_text(t, &c, `{"event":"move","data":{"dx":1,"dy":1}}`)
	}
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":1}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":2}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":3}}`)
	testing.expect_value(t, rt_expect_close(t, &c), 1008)
	st_wait(t, &app.state, .Moves, 3)
	testing.expect_value(t, st_count(&app.state, .Moves), 3)
}

@(test)
test_realtime_rate_limit_drop_bytes :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}
	cfg.limit = Limit{bytes_per_second = 100, action = .Drop}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	for _ in 0 ..< 4 {
		rt_send_text(t, &c, `{"event":"move","data":{"dx":1,"dy":1}}`)
	}
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":1}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":2}}`)
	time.sleep(150 * time.Millisecond)
	testing.expect_value(t, st_count(&app.state, .Moves), 2)
	time.sleep(500 * time.Millisecond)
	rt_send_text(t, &c, `{"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":3}}`)
}

@(test)
test_realtime_publish_two_loops :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {
			on("move", rt_on_move),
			on("shout", rt_on_shout),
		},
		open = rt_open_default,
		close = rt_close_default,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c1, ok1 := rt_open(t, rs.port, "/live/1")
	defer rt_close_cli(&c1)
	c2, ok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !ok1 || !ok2 {
		return
	}
	st_wait(t, &app.state, .Opens, 2)
	// Per-connection data is separate on both loops.
	rt_send_text(t, &c1, `{"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c1, `{"event":"ack","data":{"count":1}}`)
	rt_send_text(t, &c2, `{"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c2, `{"event":"ack","data":{"count":1}}`)
	testing.expect(t, publish(&app, "live", "note", Rt_Note{text = "hi"}), "publish accepted")
	rt_expect_text(t, &c1, `{"event":"note","data":{"text":"hi"}}`)
	rt_expect_text(t, &c2, `{"event":"note","data":{"text":"hi"}}`)
	rt_send_text(t, &c1, `{"event":"shout","data":{"name":"yo","qty":1}}`)
	rt_expect_text(t, &c1, `{"event":"note","data":{"text":"yo"}}`)
	rt_expect_text(t, &c2, `{"event":"note","data":{"text":"yo"}}`)
}

@(test)
test_realtime_handler_closes :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	cfg := Events(Rt_State) {
		on = {on("move", rt_on_move), on("bye", rt_on_bye)},
		open = rt_open_default,
		close = rt_close_default,
	}
	rs, ok := rt_begin(t, &app, cfg, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"event":"bye","data":{"dx":0,"dy":0}}`)
	rt_expect_text(t, &c, `{"event":"ack","data":{"count":77}}`)
	testing.expect_value(t, rt_expect_close(t, &c), 4000)
	rt_send_frame(t, &c, 8, []u8{0x0f, 0xa0})
	st_wait(t, &app.state, .Closes, 1)
	sync.mutex_lock(&app.state.mu)
	code := app.state.last_close
	sync.mutex_unlock(&app.state.mu)
	testing.expect_value(t, code, u16(4000))
	// A client close handshake reports code 1000 to the close callback.
	c2, cok2 := rt_open(t, rs.port, "/live/8")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	rt_send_frame(t, &c2, 8, []u8{0x03, 0xe8})
	testing.expect_value(t, rt_expect_close(t, &c2), 1000)
	st_wait(t, &app.state, .Closes, 2)
}

@(test)
test_realtime_random_bytes :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	seed := u32(12345)
	for _ in 0 ..< 20 {
		payload := make([]u8, 24)
		defer delete(payload)
		for i in 0 ..< len(payload) {
			payload[i] = u8(rt_rand_next(&seed))
		}
		rt_send_frame(t, &c, 2, payload)
		rt_expect_contains(t, &c, `"code":"bad_json"`)
	}
	garbage := []u8{0xff, 0xfe, 0x00, 0x99, 0x42, 0x13, 0x37}
	rt_send_text(t, &c, string(garbage[:3]))
	// The framed garbage above is invalid UTF-8 text; the connection may be closed by the engine.
	// Either way the app itself must stay alive for the next connection.
	c2, cok2 := rt_open(t, rs.port, "/live/8")
	defer rt_close_cli(&c2)
	if !cok2 {
		return
	}
	rt_send_text(t, &c2, `{"event":"move","data":{"dx":1,"dy":1}}`)
	rt_expect_text(t, &c2, `{"event":"ack","data":{"count":1}}`)
}

@(test)
test_realtime_middleware_refuses :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	app.state.app = &app
	events(&app, "/live/:id", Events(Rt_State) {
		on = {on("move", rt_on_move), ask("save", rt_ask_save)},
		open = rt_open_default,
		close = rt_close_default,
	}, ono.Ws_Options{}, rt_deny)
	testing.expect_value(t, ono.app_error(&app), "")
	rs, err := ono.start(&app, "127.0.0.1", 0, 1)
	testing.expectf(t, err == .None, "start failed: %v", err)
	if err != .None {
		return
	}
	defer ono.stop(&rs)
	head := rt_head(t, rs.port, "/live/7")
	defer delete(head)
	testing.expectf(t, strings.contains(head, "HTTP/1.1 401 "), "denied head: %q", head)
	testing.expect_value(t, st_count(&app.state, .Opens), 0)
}

// rt_ask_close_inside closes the connection the way a failed send does, then still uses its data.
rt_ask_close_inside :: proc(ws: ^ono.Ws(Rt_State), m: Rt_Save_In) -> (Rt_Saved, Error) {
	own := data(ws, [64]u64)
	if own != nil {
		route_close(ws, 1006, "gone")
		for &v in own {
			v += 1
		}
	}
	return Rt_Saved{}, Error{}
}

@(test)
test_realtime_state_lives_until_the_handler_returns :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	rs, ok := rt_begin(t, &app, Events(Rt_State) {
		on = {ask("save", rt_ask_close_inside)},
		close = rt_close_default,
		limit = Limit{messages_per_second = 1000},
	}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/7")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_send_text(t, &c, `{"id":1,"event":"save","data":{}}`)
	st_wait(t, &app.state, .Closes, 1)
}
