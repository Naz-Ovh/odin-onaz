package realtime

import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// pr_event_name_at returns the event value of one frame, or "" without one.
pr_event_name_at :: proc(frame: string) -> string {
	key := `"event":"`
	idx := strings.index(frame, key)
	if idx < 0 {
		return ""
	}
	start := idx + len(key)
	end := strings.index(frame[start:], `"`)
	if end < 0 {
		return ""
	}
	return frame[start:start + end]
}

@(test)
test_realtime_presence_you_refused_then_before_list :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 20}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	if !sok {
		return
	}
	pr_send_me(t, &slow, "join", "flood", 0, "")
	rt_expect_text(t, &slow, `{"event":"joined","data":{"result":"joined"}}`)
	pad := rt_pad_text(512)
	defer delete(pad)
	for i in 0 ..< 400 {
		_ = publish(&app, "flood", "tick", Rt_Price{v = i64(i), pad = pad})
	}
	time.sleep(400 * time.Millisecond)
	// The you frame of this join is refused as slow; it must arrive before the first list.
	pr_send_me(t, &slow, "join_as", "room/7", 7, "slow")
	model := pr_model_make()
	defer pr_model_destroy(&model)
	you_at := -1
	members_at := -1
	seen := 0
	deadline := time.tick_now()
	for time.tick_since(deadline) < 10 * time.Second && members_at < 0 {
		_ = net.set_option(slow.sock, .Receive_Timeout, 3 * time.Second)
		opcode, payload, got := rt_read_frame(&slow)
		if !got {
			break
		}
		if opcode != 1 {
			continue
		}
		frame := string(payload)
		name := pr_event_name_at(frame)
		if name == "you" && you_at < 0 {
			you_at = seen
		}
		if name == "members" && members_at < 0 {
			members_at = seen
		}
		pr_model_apply(t, &model, frame)
		seen += 1
	}
	_ = net.set_option(slow.sock, .Receive_Timeout, 15 * time.Second)
	testing.expectf(t, you_at >= 0, "you frame arrived")
	testing.expectf(t, members_at >= 0, "list frame arrived")
	testing.expectf(t, you_at >= 0 && members_at > you_at, "you at %d before list at %d", you_at, members_at)
	list := pr_wait_members(t, &app, "room/7", 1)
	testing.expect(t, pr_model_matches(&model, list), "state equals members after refused you")
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_timer_alloc_failure_still_arrives :: proc(t: ^testing.T) {
	fa := User_Fail_Alloc{backing = context.allocator, limit = max(int)}
	alloc := mem.Allocator{procedure = u_fail_alloc_proc, data = &fa}
	app := ono.app_init(Pres_State, Pres_State{}, ono.App_Options{}, alloc)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 600}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	model := pr_model_make()
	defer pr_model_destroy(&model)
	pr_send_me(t, &c, "join_as", "room/7", 1, "first")
	testing.expect(t, pr_ping_sync(t, &c, &model), "join sync")
	pr_drain_client(t, &c, &model, 150 * time.Millisecond)
	prev_v := i64(1)
	for n in 0 ..< 12 {
		want_v := i64(100 + n)
		u_arm_fail(&fa, n)
		pr_send_me(t, &c, "set_me", "room/7", want_v, "tick")
		time.sleep(60 * time.Millisecond)
		u_disarm_fail(&fa)
		arrived := false
		deadline := time.tick_now()
		for time.tick_since(deadline) < 3 * time.Second {
			pr_drain_client(t, &c, &model, 150 * time.Millisecond)
			list := members(&app, "room/7", context.allocator)
			if len(list) == 1 && strings.contains(list[0].me, `"tag":"tick"`) {
				v, vok := rt_field_i64(list[0].me, "v")
				arrived = vok && v == want_v && pr_model_matches(&model, list)
			}
			members_destroy(list, context.allocator)
			if arrived {
				break
			}
			time.sleep(20 * time.Millisecond)
		}
		if arrived {
			prev_v = want_v
			continue
		}
		// A step may refuse the set itself; then the old value must stand cleanly instead.
		list := members(&app, "room/7", context.allocator)
		clean := len(list) == 1 && pr_model_matches(&model, list)
		if clean {
			v, vok := rt_field_i64(list[0].me, "v")
			clean = vok && v == prev_v
		}
		members_destroy(list, context.allocator)
		testing.expectf(t, clean, "change arrived or refused cleanly after timer step %d", n)
	}
}

@(test)
test_realtime_presence_invalid_utf8_user :: proc(t: ^testing.T) {
	st := Pres_State{identify_open = true, join_in_open = true, auto_topic = "room/7"}
	app := ono.app_init(Pres_State, st)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 20}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	c, cok := rt_open(t, rs.port, "/live/%FFuser")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	rt_expect_text(t, &c, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	frame := rt_next_text(t, &c)
	good := [6]u8{0xef, 0xbf, 0xbd, 'u', 's', 'e'}
	testing.expectf(t, strings.contains(frame, string(good[:])), "replacement char in list frame %q", frame)
	bad := [2]u8{0xff, 'u'}
	testing.expectf(t, !strings.contains(frame, string(bad[:])), "no raw invalid byte in list frame")
}

@(test)
test_realtime_presence_over_max_set_me_sends_nothing :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10, presence_max = 2}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	a, aok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&a)
	b, bok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&b)
	c3, cok3 := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&c3)
	if !(aok && bok && cok3) {
		return
	}
	pr_send_me(t, &a, "join_as", "room/7", 1, "a")
	rt_expect_text(t, &a, `{"event":"you","topic":"room/7","data":{"id":1}}`)
	rt_expect_text(t, &a, `{"event":"joined","data":{"result":"joined"}}`)
	_ = rt_next_text(t, &a)
	pr_send_me(t, &b, "join_as", "room/7", 2, "b")
	rt_expect_text(t, &b, `{"event":"you","topic":"room/7","data":{"id":2}}`)
	rt_expect_text(t, &b, `{"event":"joined","data":{"result":"joined"}}`)
	_ = rt_next_text(t, &b)
	_ = rt_next_text(t, &a)
	pr_send_me(t, &c3, "join_as", "room/7", 3, "c")
	rt_expect_text(t, &c3, `{"event":"you","topic":"room/7","data":{"id":3}}`)
	rt_expect_text(t, &c3, `{"event":"joined","data":{"result":"joined"}}`)
	rt_expect_text(t, &c3, `{"event":"presence","topic":"room/7","data":{"count":3}}`)
	rt_expect_text(t, &a, `{"event":"presence","topic":"room/7","data":{"count":3}}`)
	rt_expect_text(t, &b, `{"event":"presence","topic":"room/7","data":{"count":3}}`)
	pr_send_me(t, &a, "set_me", "room/7", 9, "new")
	pr_expect_me_ack(t, &a, true)
	rt_expect_none(t, &b)
	rt_expect_none(t, &c3)
	rt_leave_send(t, &a, "room/7")
	rt_expect_text(t, &a, `{"event":"left","data":{"result":"yes"}}`)
	// Shrinking to the limit sends everybody the list again.
	want_list := `{"event":"members","topic":"room/7","data":[{"id":2,"user":"","me":{"v":2,"tag":"b"}},{"id":3,"user":"","me":{"v":3,"tag":"c"}}]}`
	rt_expect_text(t, &b, want_list)
	rt_expect_text(t, &c3, want_list)
}

@(test)
test_realtime_presence_over_limit_churn_left :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10, presence_max = 3}, ono.Ws_Options{}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	observer, ook := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&observer)
	if !ook {
		return
	}
	model := pr_model_make()
	defer pr_model_destroy(&model)
	pr_send_me(t, &observer, "join_as", "room/7", 1, "obs")
	pr_drain_client(t, &observer, &model, 300 * time.Millisecond)
	testing.expect_value(t, len(model.entries), 1)
	// Members come and go over the limit; the observer only ever sees counts there.
	for round in 0 ..< 6 {
		extras: [3]Rt_Cli
		opened_extras := 0
		for i in 0 ..< 3 {
			c, cok := rt_open(t, rs.port, "/live/fast")
			if !cok {
				for j in 0 ..< opened_extras {
					rt_close_cli(&extras[j])
				}
				return
			}
			extras[i] = c
			opened_extras += 1
			pr_send_me(t, &extras[i], "join_as", "room/7", i64(10 + round * 3 + i), "x")
		}
		time.sleep(120 * time.Millisecond)
		for i in 0 ..< 3 {
			rt_leave_send(t, &extras[i], "room/7")
		}
		time.sleep(60 * time.Millisecond)
		pr_drain_client(t, &observer, &model, 200 * time.Millisecond)
		testing.expectf(t, !model.bad, "no unknown left in churn round %d", round)
		for i in 0 ..< 3 {
			rt_close_cli(&extras[i])
		}
	}
	// Back under the limit the observer state is whole and matches the server.
	list := pr_wait_members(t, &app, "room/7", 1)
	testing.expect(t, pr_model_matches(&model, list), "observer whole after churn")
	members_destroy(list, context.allocator)
}

@(test)
test_realtime_presence_simultaneous_leaves_sweep :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 20, keep_seconds = 1}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	for round in 0 ..< 25 {
		a, aok := rt_open(t, rs.port, "/live/fast")
		b, bok := rt_open(t, rs.port, "/live/fast")
		if !aok || !bok {
			rt_close_cli(&a)
			rt_close_cli(&b)
			return
		}
		pr_send_me(t, &a, "join_as", "room/7", 1, "a")
		pr_send_me(t, &b, "join_as", "room/7", 2, "b")
		list := pr_wait_members(t, &app, "room/7", 2)
		members_destroy(list, context.allocator)
		u_client_close_now(&a)
		u_client_close_now(&b)
		list = pr_wait_members(t, &app, "room/7", 0)
		members_destroy(list, context.allocator)
		rt_close_cli(&a)
		rt_close_cli(&b)
		_ = round
	}
	// Let at least one sweep pass over the empty topic, which expires after one second. A new topic counts
	// its ids from 1 again; a topic that was kept would go on after 50.
	time.sleep(5 * time.Second)
	c, cok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	pr_send_me(t, &c, "join_as", "room/7", 1, "again")
	rt_expect_text(t, &c, `{"event":"you","topic":"room/7","data":{"id":1}}`)
}

@(test)
test_realtime_presence_list_bigger_than_waiting :: proc(t: ^testing.T) {
	st := Pres_State{join_in_open = true, big_me = true, auto_topic = "room/7"}
	app := ono.app_init(Pres_State, st)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 1500, presence_max = 2000, max_me_bytes = 2048}, ono.Ws_Options{max_waiting = 64 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	N :: 200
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
	for opened < N - 1 {
		num := rt_u64_text(u64(opened + 1))
		path := strings.concatenate({"/live/", num})
		delete(num)
		c, cok := rt_open(t, rs.port, path)
		delete(path)
		if !cok {
			return
		}
		clients[opened] = c
		opened += 1
	}
	// Let the first flush period pass, then join the observer last: its first list is the
	// whole room, far over its 64 KiB waiting limit, with nothing waiting on its connection.
	time.sleep(1800 * time.Millisecond)
	{
		c, cok := rt_open(t, rs.port, "/live/999")
		if !cok {
			return
		}
		clients[N - 1] = c
		opened += 1
	}
	deadline := time.tick_now()
	for len(model.entries) < N && time.tick_since(deadline) < 15 * time.Second {
		pr_drain_client(t, &clients[N - 1], &model, 300 * time.Millisecond)
	}
	testing.expect_value(t, len(model.entries), N)
	testing.expectf(t, model.biggest > 64 * 1024, "biggest list was %d bytes", model.biggest)
	testing.expect_value(t, model.members_frames, 1)
	pr_drain_client(t, &clients[N - 1], &model, 400 * time.Millisecond)
	testing.expect_value(t, model.members_frames, 1)
	list := pr_wait_members(t, &app, "room/7", N)
	testing.expect(t, pr_model_matches(&model, list), "observer reached the big list state")
	members_destroy(list, context.allocator)
}
