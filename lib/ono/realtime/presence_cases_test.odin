package realtime

import "core:mem"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// pr_expect_me_ack reads one set_me acknowledgement and compares it exactly.
pr_expect_me_ack :: proc(t: ^testing.T, c: ^Rt_Cli, ok: bool) {
	want := `{"event":"me","data":{"ok":false}}`
	if ok {
		want = `{"event":"me","data":{"ok":true}}`
	}
	rt_expect_text(t, c, want)
}

// pr_wait_members waits until members of topic has want entries and returns it. The caller destroys it.
pr_wait_members :: proc(t: ^testing.T, app: ^ono.App(Pres_State), topic: string, want: int) -> []Member {
	for _ in 0 ..< 400 {
		list := members(app, topic, context.allocator)
		if len(list) == want {
			return list
		}
		members_destroy(list, context.allocator)
		time.sleep(5 * time.Millisecond)
	}
	list := members(app, topic, context.allocator)
	testing.expect_value(t, len(list), want)
	return list
}

@(test)
test_realtime_presence_basic_frames :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 20}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	pr_send_identify(t, &a, "alice")
	rt_expect_text(t, &a, `{"event":"identified","data":{"ok":true,"user":"alice"}}`)
	pr_send_me(t, &a, "join_as", "room/7", 1, "a")
	rt_expect_text(t, &a, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	rt_expect_text(t, &a, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_text(t, &a, `{"event":"members","topic":"room/7","data":[{"id":1,"user":"alice","me":{"v":1,"tag":"a"}}]}`)
	pr_send_identify(t, &b, "bob")
	rt_expect_text(t, &b, `{"event":"identified","data":{"ok":true,"user":"bob"}}`)
	pr_send_me(t, &b, "join_as", "room/7", 2, "b")
	rt_expect_text(t, &b, `{"event":"you","topic":"room/7","data":{"id":2}}`)
	rt_expect_text(t, &b, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_text(t, &b, `{"event":"members","topic":"room/7","data":[{"id":1,"user":"alice","me":{"v":1,"tag":"a"}},{"id":2,"user":"bob","me":{"v":2,"tag":"b"}}]}`)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[{"id":2,"user":"bob","me":{"v":2,"tag":"b"}}],"changed":[],"left":[]}}`)
	pr_send_me(t, &a, "set_me", "room/7", 3, "a2")
	pr_expect_me_ack(t, &a, true)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[{"id":1,"user":"alice","me":{"v":3,"tag":"a2"}}],"left":[]}}`)
	rt_expect_text(t, &b, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[{"id":1,"user":"alice","me":{"v":3,"tag":"a2"}}],"left":[]}}`)
	pr_send_identify(t, &b, "bobby")
	rt_expect_text(t, &b, `{"event":"identified","data":{"ok":true,"user":"bobby"}}`)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[{"id":2,"user":"bobby","me":{"v":2,"tag":"b"}}],"left":[]}}`)
	rt_expect_text(t, &b, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[{"id":2,"user":"bobby","me":{"v":2,"tag":"b"}}],"left":[]}}`)
	rt_leave_send(t, &b, "room/7")
	rt_expect_text(t, &b, `{"event":"left","data":{"result":"yes"}}`)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[],"left":[2]}}`)
	pr_send_me(t, &b, "join", "room/7", 0, "")
	rt_expect_text(t, &b, `{"event":"you","topic":"room/7","data":{"id":3}}`)
	rt_expect_text(t, &b, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_text(t, &b, `{"event":"members","topic":"room/7","data":[{"id":1,"user":"alice","me":{"v":3,"tag":"a2"}},{"id":3,"user":"bobby","me":null}]}`)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[{"id":3,"user":"bobby","me":null}],"changed":[],"left":[]}}`)
	list := members(&app, "room/7", context.allocator)
	testing.expect_value(t, len(list), 2)
	if len(list) == 2 {
		testing.expect_value(t, list[0].id, u64(1))
		testing.expect_value(t, list[0].user, "alice")
		testing.expect_value(t, list[0].me, `{"v":3,"tag":"a2"}`)
		testing.expect_value(t, list[1].id, u64(3))
		testing.expect_value(t, list[1].user, "bobby")
		testing.expect_value(t, list[1].me, "null")
	}
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_max_switch :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10, presence_max = 3}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	clients: [5]Rt_Cli
	models: [5]Pr_Model
	for i in 0 ..< 5 {
		models[i] = pr_model_make()
	}
	opened := 0
	defer {
		for i in 0 ..< 5 {
			pr_model_destroy(&models[i])
		}
		for i in 0 ..< opened {
			rt_close_cli(&clients[i])
		}
	}
	for opened < 3 {
		c, cok := rt_open(t, rs.port, "/live/fast")
		if !cok {
			return
		}
		clients[opened] = c
		opened += 1
		pr_send_me(t, &clients[opened - 1], "join_as", "room/7", i64(opened), "x")
		id_text := rt_u64_text(u64(opened))
		defer delete(id_text)
		want_you := strings.concatenate({`{"event":"you","topic":"room/7","data":{"id":`, id_text, `}}`})
		defer delete(want_you)
		rt_expect_text(t, &clients[opened - 1], want_you)
		rt_expect_text(t, &clients[opened - 1], `{"event":"joined","data":{"result":"joined"}}`)
		{
			frame := rt_next_text(t, &clients[opened - 1])
			testing.expect(t, strings.contains(frame, `"event":"members"`), "list while small")
			pr_model_apply(t, &models[opened - 1], frame)
		}
		for j in 0 ..< opened - 1 {
			frame := rt_next_text(t, &clients[j])
			testing.expect(t, strings.contains(frame, `"event":"presence"`), "joined notice while small")
			pr_model_apply(t, &models[j], frame)
		}
	}
	for opened < 5 {
		c, cok := rt_open(t, rs.port, "/live/fast")
		if !cok {
			return
		}
		clients[opened] = c
		opened += 1
		pr_send_me(t, &clients[opened - 1], "join_as", "room/7", i64(opened), "x")
		id_text := rt_u64_text(u64(opened))
		defer delete(id_text)
		want_you := strings.concatenate({`{"event":"you","topic":"room/7","data":{"id":`, id_text, `}}`})
		defer delete(want_you)
		rt_expect_text(t, &clients[opened - 1], want_you)
		rt_expect_text(t, &clients[opened - 1], `{"event":"joined","data":{"result":"joined"}}`)
		count_text := rt_u64_text(u64(opened))
		defer delete(count_text)
		want_count := strings.concatenate({`{"event":"presence","topic":"room/7","data":{"count":`, count_text, `}}`})
		defer delete(want_count)
		rt_expect_text(t, &clients[opened - 1], want_count)
		for j in 0 ..< opened - 1 {
			rt_expect_text(t, &clients[j], want_count)
		}
	}
	// Two leaves: first only the count drops, then everybody gets the list again.
	rt_leave_send(t, &clients[4], "room/7")
	rt_expect_text(t, &clients[4], `{"event":"left","data":{"result":"yes"}}`)
	for j in 0 ..< 4 {
		rt_expect_text(t, &clients[j], `{"event":"presence","topic":"room/7","data":{"count":4}}`)
	}
	rt_leave_send(t, &clients[3], "room/7")
	rt_expect_text(t, &clients[3], `{"event":"left","data":{"result":"yes"}}`)
	want_list := `{"event":"members","topic":"room/7","data":[{"id":1,"user":"","me":{"v":1,"tag":"x"}},{"id":2,"user":"","me":{"v":2,"tag":"x"}},{"id":3,"user":"","me":{"v":3,"tag":"x"}}]}`
	for j in 0 ..< 3 {
		rt_expect_text(t, &clients[j], want_list)
	}
	list := pr_wait_members(t, &app, "room/7", 3)
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_join_leave_one_period :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 400}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&a)
	if !aok {
		return
	}
	pr_send_me(t, &a, "join_as", "room/7", 1, "a")
	rt_expect_text(t, &a, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	rt_expect_text(t, &a, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_text(t, &a, `{"event":"members","topic":"room/7","data":[{"id":1,"user":"","me":{"v":1,"tag":"a"}}]}`)
	b, bok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&b)
	if !bok {
		return
	}
	pr_send_me(t, &b, "join_as", "room/7", 2, "b")
	rt_expect_text(t, &b, `{"event":"you","topic":"room/7","data":{"id":2}}`)
	rt_expect_text(t, &b, `{"event":"joined","data":{"result":"joined"}}`)
	rt_leave_send(t, &b, "room/7")
	rt_expect_text(t, &b, `{"event":"left","data":{"result":"yes"}}`)
	// The joined and left of b fall in one period: the observer hears nothing about id 2.
	rt_expect_none(t, &a)
	list := pr_wait_members(t, &app, "room/7", 1)
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_me_size_limit :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10, max_me_bytes = 20}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&b)
	if !aok || !bok {
		return
	}
	// {"v":1,"tag":"1234"} is exactly 20 bytes; one more byte is over.
	pr_send_me(t, &a, "join_as", "room/7", 1, "1234")
	rt_expect_text(t, &a, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	rt_expect_text(t, &a, `{"event":"joined","data":{"result":"joined"}}`)
	_ = rt_next_text(t, &a)
	pr_send_me(t, &a, "set_me", "room/7", 1, "12345")
	pr_expect_me_ack(t, &a, false)
	list := pr_wait_members(t, &app, "room/7", 1)
	if len(list) == 1 {
		testing.expect_value(t, list[0].me, `{"v":1,"tag":"1234"}`)
	}
	members_destroy(list, context.allocator)
	pr_send_me(t, &a, "set_me", "room/7", 1, "")
	pr_expect_me_ack(t, &a, true)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"joined":[],"changed":[{"id":1,"user":"","me":{"v":1,"tag":""}}],"left":[]}}`)
	pr_send_me(t, &b, "set_me", "room/7", 9, "z")
	pr_expect_me_ack(t, &b, false)
	pr_send_me(t, &b, "join_as", "room/7", 1, "12345")
	rt_expect_text(t, &b, `{"event":"joined","data":{"result":"invalid"}}`)
	pr_send_identify(t, &b, "bob")
	rt_expect_text(t, &b, `{"event":"identified","data":{"ok":true,"user":"bob"}}`)
	list = pr_wait_members(t, &app, "room/7", 1)
	if len(list) == 1 {
		testing.expect_value(t, list[0].me, `{"v":1,"tag":""}`)
	}
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_close_in_open :: proc(t: ^testing.T) {
	st := Pres_State{join_in_open = true, close_in_open = true, auto_topic = "room/7"}
	app := ono.app_init(Pres_State, st)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 2000}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_expect_text(t, &c, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	code := rt_expect_close(t, &c)
	testing.expect_value(t, code, 4000)
	u_client_close_now(&c)
	list := pr_wait_members(t, &app, "room/7", 0)
	members_destroy(list, context.allocator)
	testing.expect(t, pr_count(&app.state, "close") >= 1, "close callback ran")
}

@(test)
test_realtime_presence_stop_with_flush_pending :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 5000}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	a, aok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&b)
	if !(aok && bok) {
		ono.stop(&rs)
		return
	}
	pr_send_me(t, &a, "join_as", "room/7", 1, "a")
	rt_expect_text(t, &a, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	pr_send_me(t, &b, "join_as", "room/7", 2, "b")
	rt_expect_text(t, &b, `{"event":"you","topic":"room/7","data":{"id":2}}`)
	// A timer flush is armed for five seconds; stopping now must end cleanly.
	ono.stop(&rs)
}

@(test)
test_realtime_topic_without_presence_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	app := ono.app_init(Pres_State, Pres_State{}, ono.App_Options{}, alloc)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{history = 10, presence_ms = 10}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	cycle :: proc(t: ^testing.T, port: int) {
		c, cok := rt_open(t, port, "/live/fast")
		defer rt_close_cli(&c)
		if !cok {
			return
		}
		pr_send_me(t, &c, "join", "room/7", 0, "")
		rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
		rt_leave_send(t, &c, "room/7")
		rt_expect_text(t, &c, `{"event":"left","data":{"result":"yes"}}`)
	}
	cycle(t, rs.port)
	time.sleep(150 * time.Millisecond)
	first := rt_track_current(&track)
	cycle(t, rs.port)
	time.sleep(150 * time.Millisecond)
	second := rt_track_current(&track)
	testing.expectf(t, second <= first + 4096, "no-presence cycles grew by %d bytes", second - first)
	list := members(&app, "room/7", context.allocator)
	testing.expect_value(t, len(list), 0)
	members_destroy(list, context.allocator)
	list2 := members(&app, "room/never", context.allocator)
	testing.expect_value(t, len(list2), 0)
	members_destroy(list2, context.allocator)
}

@(test)
test_realtime_presence_five_hundred_joins_coalesce :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{join_in_open = true, auto_topic = "room/7"})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 400}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	N :: 500
	clients := make([]Rt_Cli, N)
	defer {
		for i in 0 ..< N {
			rt_close_cli(&clients[i])
		}
		delete(clients)
	}
	model := pr_model_make()
	defer pr_model_destroy(&model)
	opened := 0
	for opened < N {
		c, cok := rt_open(t, rs.port, "/live/fast")
		if !cok {
			return
		}
		clients[opened] = c
		opened += 1
	}
	deadline := time.tick_now()
	for len(model.entries) < N && time.tick_since(deadline) < 15 * time.Second {
		pr_drain_client(t, &clients[0], &model, 300 * time.Millisecond)
	}
	testing.expect_value(t, len(model.entries), N)
	testing.expectf(t, model.frames <= 5, "500 joins took %d flushes", model.frames)
	testing.expectf(t, !model.bad, "observer model stayed consistent")
	list := pr_wait_members(t, &app, "room/7", N)
	testing.expect(t, pr_model_matches(&model, list), "observer state equals members")
	members_destroy(list, context.allocator)
}
