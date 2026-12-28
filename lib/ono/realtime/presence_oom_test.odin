package realtime

import "core:mem"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// pr_ping_sync sends one move and reads until its ack, applying presence frames on the way.
pr_ping_sync :: proc(t: ^testing.T, c: ^Rt_Cli, m: ^Pr_Model) -> bool {
	rt_send_text(t, c, `{"event":"move","data":{"dx":1,"dy":1}}`)
	_ = net.set_option(c.sock, .Receive_Timeout, 3 * time.Second)
	for _ in 0 ..< 500 {
		opcode, payload, got := rt_read_frame(c)
		if !got {
			_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
			return false
		}
		if opcode != 1 {
			continue
		}
		text := string(payload)
		if strings.contains(text, `"event":"ack"`) {
			_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
			return true
		}
		pr_model_apply(t, m, text)
	}
	_ = net.set_option(c.sock, .Receive_Timeout, 15 * time.Second)
	return false
}

// pr_quiet_model drains one client until it stays quiet for a short while.
pr_quiet_model :: proc(t: ^testing.T, c: ^Rt_Cli, m: ^Pr_Model) {
	pr_drain_client(t, c, m, 150 * time.Millisecond)
}

// pr_state_matches tells whether one model equals the members of a topic right now.
pr_state_matches :: proc(t: ^testing.T, app: ^ono.App(Pres_State), m: ^Pr_Model) -> bool {
	list := members(app, "room/7", context.allocator)
	defer members_destroy(list, context.allocator)
	return pr_model_matches(m, list)
}

@(test)
test_realtime_presence_out_of_memory_each_step :: proc(t: ^testing.T) {
	fa := User_Fail_Alloc{backing = context.allocator, limit = max(int)}
	alloc := mem.Allocator{procedure = u_fail_alloc_proc, data = &fa}
	app := ono.app_init(Pres_State, Pres_State{}, ono.App_Options{}, alloc)
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 1)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	saw_fail := false
	saw_ok := false
	for n in 0 ..< 24 {
		c, cok := rt_open(t, rs.port, "/live/fast")
		if !cok {
			return
		}
		model := pr_model_make()
		u_arm_fail(&fa, n)
		pr_send_me(t, &c, "join_as", "room/7", 1, "oom")
		time.sleep(80 * time.Millisecond)
		u_disarm_fail(&fa)
		joined := pr_ping_sync(t, &c, &model)
		pr_quiet_model(t, &c, &model)
		matches := pr_state_matches(t, &app, &model)
		list := members(&app, "room/7", context.allocator)
		joined_now := len(list) > 0
		members_destroy(list, context.allocator)
		saw_fail = saw_fail || !joined_now
		saw_ok = saw_ok || joined_now
		testing.expectf(t, joined, "ping answered after oom step %d", n)
		testing.expectf(t, matches || (model.own_id == 0 && !joined_now), "clean state after oom step %d", n)
		if joined_now {
			testing.expectf(t, matches, "joined state equals members after oom step %d", n)
		}
		rt_leave_send(t, &c, "room/7")
		time.sleep(30 * time.Millisecond)
		rt_close_cli(&c)
		pr_model_destroy(&model)
		list = pr_wait_members(t, &app, "room/7", 0)
		members_destroy(list, context.allocator)
	}
	testing.expect(t, saw_fail, "a failing join step was exercised")
	testing.expect(t, saw_ok, "a successful join step was exercised")
	// The same honesty for set_me on a joined member.
	c, cok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&c)
	if !cok {
		return
	}
	model := pr_model_make()
	defer pr_model_destroy(&model)
	pr_send_me(t, &c, "join_as", "room/7", 1, "first")
	testing.expect(t, pr_ping_sync(t, &c, &model), "join sync")
	pr_quiet_model(t, &c, &model)
	for n in 0 ..< 16 {
		u_arm_fail(&fa, n)
		pr_send_me(t, &c, "set_me", "room/7", 2, "second")
		time.sleep(60 * time.Millisecond)
		u_disarm_fail(&fa)
		testing.expect(t, pr_ping_sync(t, &c, &model), "ping after set_me oom")
		pr_quiet_model(t, &c, &model)
		testing.expectf(t, pr_state_matches(t, &app, &model), "set_me oom step %d leaves a clean state", n)
	}
	pr_send_me(t, &c, "set_me", "room/7", 3, "third")
	pr_expect_me_ack(t, &c, true)
	pr_quiet_model(t, &c, &model)
	testing.expect(t, pr_state_matches(t, &app, &model), "set_me works after failures")
}
