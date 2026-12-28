package realtime

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "onaz:ono"

// pr_rand_next advances one xorshift generator of the random presence test.
pr_rand_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

// pr_check_member_models compares every still-connected member client model with members.
pr_check_member_models :: proc(t: ^testing.T, app: ^ono.App(Pres_State), clients: []Rt_Cli, models: []Pr_Model, open_flags: []bool) {
	list := members(app, "room/7", context.allocator)
	defer members_destroy(list, context.allocator)
	for member in list {
		found := false
		for i in 0 ..< len(clients) {
			if open_flags[i] && models[i].own_id == member.id {
				found = true
				testing.expectf(t, pr_model_matches(&models[i], list), "client %d state differs at id %d", i, member.id)
				testing.expectf(t, !models[i].bad, "client %d saw a bad presence step", i)
			}
		}
		testing.expectf(t, found, "member %d has a checking client", member.id)
	}
}

// pr_reopen_client opens one fresh client in a random test slot.
pr_reopen_client :: proc(t: ^testing.T, port: int, clients: []Rt_Cli, models: []Pr_Model, open_flags: []bool, idx: int, slow: bool) {
	if open_flags[idx] {
		return
	}
	rt_close_cli(&clients[idx])
	c: Rt_Cli
	ok: bool
	if slow {
		c, ok = rt_open_tiny(t, port, "/live/slow")
	} else {
		c, ok = rt_open(t, port, "/live/fast")
	}
	if !ok {
		return
	}
	clients[idx] = c
	pr_model_clear(&models[idx])
	models[idx].own_id = 0
	models[idx].bad = false
	open_flags[idx] = true
}

// pr_random_run drives the 200-step randomized presence test. slow_idx is -1, or the client
// that stops reading in the middle of the run.
pr_random_run :: proc(t: ^testing.T, slow_idx: int) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 15}, ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	N :: 8
	clients := make([]Rt_Cli, N)
	models := make([]Pr_Model, N)
	open_flags := make([]bool, N)
	defer {
		for i in 0 ..< N {
			pr_model_destroy(&models[i])
		}
		delete(clients)
		delete(models)
		delete(open_flags)
	}
	for i in 0 ..< N {
		models[i] = pr_model_make()
		if i == slow_idx {
			c, cok := rt_open_tiny(t, rs.port, "/live/slow")
			if !cok {
				return
			}
			clients[i] = c
		} else {
			c, cok := rt_open(t, rs.port, "/live/fast")
			if !cok {
				return
			}
			clients[i] = c
		}
		open_flags[i] = true
	}
	defer for i in 0 ..< N {
		rt_close_cli(&clients[i])
	}
	rng: u64 = 0x9e3779b97f4a7c15
	buf: [256]u8
	for step in 0 ..< 200 {
		idx := int(pr_rand_next(&rng) % N)
		op := int(pr_rand_next(&rng) % 100)
		pr_reopen_client(t, rs.port, clients, models, open_flags, idx, idx == slow_idx)
		if !open_flags[idx] {
			continue
		}
		c := &clients[idx]
		tag := fmt.bprintf(buf[:], "s%d", step)
		switch {
		case op < 35:
			pr_send_me(t, c, "join_as", "room/7", i64(step), string(tag))
		case op < 55:
			pr_send_me(t, c, "set_me", "room/7", i64(step), string(tag))
		case op < 70:
			user_text := fmt.bprintf(buf[:], "u%d", pr_rand_next(&rng) % 4)
			pr_send_identify(t, c, string(user_text))
		case op < 85:
			rt_leave_send(t, c, "room/7")
		case:
			u_client_close_now(c)
			open_flags[idx] = false
			pr_model_clear(&models[idx])
			models[idx].own_id = 0
		}
		if step % 10 == 9 {
			for i in 0 ..< N {
				if !open_flags[i] {
					continue
				}
				if i == slow_idx && step >= 50 && step < 150 {
					continue
				}
				pr_drain_client(t, &clients[i], &models[i], 3 * time.Millisecond)
			}
		}
	}
	time.sleep(200 * time.Millisecond)
	for i in 0 ..< N {
		if open_flags[i] {
			pr_drain_client(t, &clients[i], &models[i], 250 * time.Millisecond)
		}
	}
	pr_check_member_models(t, &app, clients, models, open_flags)
}

@(test)
test_realtime_presence_random_steps :: proc(t: ^testing.T) {
	pr_random_run(t, -1)
}

@(test)
test_realtime_presence_random_slow_reader_resumes :: proc(t: ^testing.T) {
	pr_random_run(t, 0)
}

@(test)
test_realtime_presence_stopped_reader_gets_list_again :: proc(t: ^testing.T) {
	app := ono.app_init(Pres_State, Pres_State{})
	defer ono.app_destroy(&app)
	rs, ok := pr_begin(t, &app, Topic{presence = true, presence_ms = 10}, ono.Ws_Options{}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	slow, sok := rt_open_tiny(t, rs.port, "/live/slow")
	defer rt_close_cli(&slow)
	fast, fok := rt_open(t, rs.port, "/live/fast")
	defer rt_close_cli(&fast)
	if !sok || !fok {
		return
	}
	slow_model := pr_model_make()
	defer pr_model_destroy(&slow_model)
	pr_send_me(t, &fast, "join_as", "room/7", 1, "f")
	_ = rt_next_text(t, &fast)
	_ = rt_next_text(t, &fast)
	_ = rt_next_text(t, &fast)
	pr_send_me(t, &slow, "join_as", "room/7", 2, "s")
	pr_drain_client(t, &slow, &slow_model, 300 * time.Millisecond)
	testing.expect_value(t, len(slow_model.entries), 2)
	// The slow client stops reading while the fast one changes its value again and again.
	for i in 0 ..< 400 {
		pr_send_me(t, &fast, "set_me", "room/7", i64(100 + i), "burst")
		time.sleep(2 * time.Millisecond)
	}
	// Resuming must end at the server state, by a fresh list at the latest.
	deadline := time.tick_now()
	for time.tick_since(deadline) < 10 * time.Second {
		pr_drain_client(t, &slow, &slow_model, 250 * time.Millisecond)
		list := members(&app, "room/7", context.allocator)
		matches := pr_model_matches(&slow_model, list)
		members_destroy(list, context.allocator)
		if matches {
			break
		}
		time.sleep(20 * time.Millisecond)
	}
	list := members(&app, "room/7", context.allocator)
	defer members_destroy(list, context.allocator)
	testing.expect(t, pr_model_matches(&slow_model, list), "resumed reader reached the server state")
	testing.expectf(t, !slow_model.bad, "resumed reader saw no bad step")
	testing.expectf(t, slow_model.members_frames <= 2, "slow reader got %d lists", slow_model.members_frames)
	for member in list {
		if member.id == 1 {
			testing.expectf(t, strings.contains(member.me, `"v":499`), "final burst value kept")
		}
	}
}
