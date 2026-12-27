// Reconnect, failure, destroy, and callback reentrancy tests.
package redis_store

import "core:testing"
import redis "onaz:db/redis"

@(test)
test_redis_store_reconnect_with_growing_pause :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Close_First_Two, 4000, 4096, 6, 6) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	fcond := Cond_Failures{store = &h.store, target = 1}
	if !pump_until(t, &h, cond_failures_n, &fcond) {
		return
	}
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	acond := Cond_Accepted{srv = &h.srv, target = 3}
	if !pump_until(t, &h, cond_accepted_n, &acond) {
		return
	}
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect(t, fake_accept_delta_ms(&h.srv, 0, 1) >= 80, "first pause too short")
	testing.expect(t, fake_accept_delta_ms(&h.srv, 1, 2) >= 150, "second pause did not grow")
	st := stats(&h.store)
	testing.expect(t, st.failures >= 2, "failures counted")
	testing.expect(t, st.reconnects >= 2, "reconnects counted")
}

@(test)
test_redis_store_destroy_with_waiting_commands :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Silent, 5000, 4096, 8, 8) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	for i in 0 ..< 3 {
		send_rec(&h, i, []string{"PING"}, 1, 0)
	}
	scond := Cond_Served{srv = &h.srv, target = 1}
	if !pump_until(t, &h, cond_served_n, &scond) {
		return
	}
	client_destroy(h.client)
	h.client = nil
	testing.expect_value(t, h.rec.n, 3)
	for i in 0 ..< 3 {
		testing.expect_value(t, h.rec.results[i], Result.Closed)
	}
	second, ok := client_create(&h.store, &h.l, h.alloc)
	if !testing.expect(t, ok, "second client") {
		return
	}
	accepted_before := fake_accepted(&h.srv)
	taken := command_send(second, &h.cmds[3], []string{"PING"}, record_done, &h.rec, 1, 0)
	testing.expect(t, taken, "send on destroying client taken")
	client_destroy(second)
	testing.expect_value(t, h.rec.n, 4)
	testing.expect_value(t, h.rec.results[3], Result.Closed)
	pump_a_few(&h, 3)
	testing.expect_value(t, fake_accepted(&h.srv), accepted_before)
}

@(test)
test_redis_store_silent_times_out :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Silent, 150, 4096, 6, 6) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Timeout)
	testing.expect_value(t, h.rec.results[1], Result.Timeout)
	send_rec(&h, 2, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 3) {
		return
	}
	testing.expect_value(t, h.rec.results[2], Result.Timeout)
	st := stats(&h.store)
	testing.expect_value(t, st.timeouts, u64(3))
	testing.expect_value(t, st.commands, u64(3))
}

@(test)
test_redis_store_close_mid_reply :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Close_Mid, 4000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"GET", "k"})
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Closed)
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 1), "PONG")
}

@(test)
test_redis_store_nonsense_closes_and_recovers :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Nonsense, 4000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Closed)
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 1), "PONG")
}

@(test)
test_redis_store_unsolicited_reply_closes :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Unsolicited, 4000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 0), "PONG")
	fcond := Cond_Failures{store = &h.store, target = 1}
	if !pump_until(t, &h, cond_failures_n, &fcond) {
		return
	}
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect(t, fake_accepted(&h.srv) >= 2, "reconnected after extra reply")
}

@(test)
test_redis_store_errorreply_is_bad_reply :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 2000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"BOOM"}, 1, 0)
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Bad_Reply)
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, fake_accepted(&h.srv), 1)
}

@(private)
Send_Cancel_Ctx :: struct {
	rec:         ^Record,
	client:      ^Client,
	next_cmd:    ^Command,
	cancel_cmd:  ^Command,
	next_args:   []string,
}

// done_send_cancel records one reply, sends a new command, and cancels one.
@(private)
done_send_cancel :: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	ctx := cast(^Send_Cancel_Ctx)user_data
	record_one(ctx.rec, result, reply)
	if !command_send(ctx.client, ctx.next_cmd, ctx.next_args, record_done, ctx.rec) {
		zero: redis.Owned_Reply
		record_one(ctx.rec, .Bad_Reply, &zero)
	}
	command_cancel(ctx.cancel_cmd)
}

@(test)
test_redis_store_done_may_send_and_cancel :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Slow_First, 3000, 4096, 6, 6) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	ctx := Send_Cancel_Ctx{
		rec        = &h.rec,
		client     = h.client,
		next_cmd   = &h.cmds[2],
		cancel_cmd = &h.cmds[1],
		next_args  = []string{"INCR", "counter"},
	}
	taken := command_send(h.client, &h.cmds[0], []string{"INCR", "counter"}, done_send_cancel, &ctx)
	testing.expect(t, taken, "send in reentrancy test taken")
	send_rec(&h, 1, []string{"INCR", "counter"})
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	testing.expect_value(t, h.rec.ints[0], i64(1))
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, h.rec.ints[1], i64(3))
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 2)
}

@(test)
test_redis_store_down_server_buffer_stays_bounded :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Unreachable, 10, 4096, 128, 128) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	for r in 0 ..< 50 {
		for i in 0 ..< 100 {
			send_rec(&h, i, []string{"GET", "alpha"})
		}
		if !pump_rec(t, &h, (r + 1) * 100) {
			return
		}
	}
	slot := &h.client.slots[0]
	testing.expect_value(t, len(slot.out_buf), 0)
	testing.expect(t, cap(slot.out_buf) <= 16384, "out_buf grew while server down")
	for i in 0 ..< 100 {
		if h.rec.results[i] != .Timeout {
			testing.expectf(t, false, "command %d result %v, want Timeout", i, h.rec.results[i])
			break
		}
	}
	for _ in 0 ..< 50 {
		for i in 0 ..< 100 {
			send_rec(&h, i, []string{"GET", "alpha"})
		}
		for i in 0 ..< 100 {
			command_cancel(&h.cmds[i])
		}
	}
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 5000)
	testing.expect_value(t, len(slot.out_buf), 0)
	testing.expect(t, cap(slot.out_buf) <= 16384, "out_buf grew on cancels while server down")
}

@(test)
test_redis_store_key_range_outside_args_is_bad_reply :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 2000, 4096, 8, 8) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	served_before := fake_served(&h.srv)
	send_rec(&h, 1, []string{"GET", "k"}, 2, 1)
	send_rec(&h, 2, []string{"GET", "k"}, 1, 2)
	send_rec(&h, 3, []string{"GET", "k"}, -1, 1)
	send_rec(&h, 4, []string{"PING"})
	if !pump_rec(t, &h, 5) {
		return
	}
	for i in 1 ..< 5 {
		testing.expect_value(t, h.rec.results[i], Result.Bad_Reply)
	}
	testing.expect_value(t, fake_served(&h.srv), served_before)
	send_rec(&h, 5, []string{"GET", "ono:k"})
	if !pump_rec(t, &h, 6) {
		return
	}
	testing.expect_value(t, h.rec.results[5], Result.Ok)
	testing.expect_value(t, fake_last_key(&h.srv), "ono:ono:k")
}

@(test)
test_redis_store_send_false_when_timer_cannot_start :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 2000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	saved_home := h.client.home
	h.client.home = nil
	taken_waiting := command_send(h.client, &h.cmds[0], []string{"GET", "k"}, record_done, &h.rec)
	taken_deferred := command_send(h.client, &h.cmds[1], []string{}, record_done, &h.rec)
	h.client.home = saved_home
	testing.expect(t, !taken_waiting, "waiting send must report not taken")
	testing.expect(t, !taken_deferred, "deferred send must report not taken")
	testing.expect_value(t, h.cmds[0].state, Cmd_State.Idle)
	testing.expect_value(t, h.cmds[1].state, Cmd_State.Idle)
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 0)
	testing.expect(t, !command_send(nil, &h.cmds[1], []string{"PING"}, record_done, &h.rec, 1, 0), "nil client not taken")
	testing.expect(t, !command_send(h.client, &h.cmds[1], []string{"PING"}, nil, &h.rec, 1, 0), "nil done not taken")
	taken := command_send(h.client, &h.cmds[0], []string{"PING"}, record_done, &h.rec, 1, 0)
	testing.expect(t, taken, "send after restore taken")
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 0), "PONG")
}

