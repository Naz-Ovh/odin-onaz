// Loop harness and the first connection tests.
package redis_store

import "core:mem"
import "core:testing"
import "core:time"
import redis "onaz:db/redis"
import "onaz:net/loop"

@(private)
Record :: struct {
	n:        int,
	results:  []Result,
	ints:     []i64,
	strs:     [][64]u8,
	str_lens: []int,
}

@(private)
Harness :: struct {
	l:           loop.Loop,
	loop_inited: bool,
	track:       ^mem.Tracking_Allocator,
	alloc:       mem.Allocator,
	srv:         Fake_Server,
	store:       Store,
	client:      ^Client,
	rec:         Record,
	cmds:        []Command,
}

// record_init allocates the fixed recorder arrays.
@(private)
record_init :: proc(rec: ^Record, count: int) -> bool {
	results, e1 := make([]Result, count)
	if e1 != nil {
		return false
	}
	ints, e2 := make([]i64, count)
	if e2 != nil {
		delete(results)
		return false
	}
	strs, e3 := make([][64]u8, count)
	if e3 != nil {
		delete(results)
		delete(ints)
		return false
	}
	lens, e4 := make([]int, count)
	if e4 != nil {
		delete(results)
		delete(ints)
		delete(strs)
		return false
	}
	rec^ = Record{results = results, ints = ints, strs = strs, str_lens = lens}
	return true
}

// record_free frees the recorder arrays.
@(private)
record_free :: proc(rec: ^Record) {
	if raw_data(rec.results) != nil {
		delete(rec.results)
	}
	if raw_data(rec.ints) != nil {
		delete(rec.ints)
	}
	if raw_data(rec.strs) != nil {
		delete(rec.strs)
	}
	if raw_data(rec.str_lens) != nil {
		delete(rec.str_lens)
	}
	rec^ = {}
}

// record_one stores one completion and destroys its reply.
@(private)
record_one :: proc(rec: ^Record, result: Result, reply: ^redis.Owned_Reply) {
	idx := rec.n
	if idx >= 0 && idx < len(rec.results) {
		rec.results[idx] = result
		if result == .Ok && reply != nil {
			if v, err := redis.reply_integer(reply.reply); err == .None {
				rec.ints[idx] = v
			}
			if s, serr := redis.reply_string(reply.reply); serr == .None {
				n := min(len(s), len(rec.strs[idx]))
				copy(rec.strs[idx][:n], transmute([]u8)s[:n])
				rec.str_lens[idx] = n
			}
		}
	}
	rec.n += 1
	if reply != nil {
		redis.reply_destroy(reply)
	}
}

// record_done is the plain recording command callback.
@(private)
record_done :: proc(cmd: ^Command, result: Result, reply: ^redis.Owned_Reply, user_data: rawptr) {
	record_one(cast(^Record)user_data, result, reply)
}

// rec_str returns one recorded reply string.
@(private)
rec_str :: proc(rec: ^Record, idx: int) -> string {
	return transmute(string)rec.strs[idx][:rec.str_lens[idx]]
}

// harness_init builds a loop, a fake server, and a client with tracking.
@(private)
harness_init :: proc(t: ^testing.T, h: ^Harness, mode: Fake_Mode, timeout_ms, max_waiting, rec_cap, cmd_cap: int) -> bool {
	h^ = {}
	track := new(mem.Tracking_Allocator, context.allocator)
	if track == nil {
		return false
	}
	mem.tracking_allocator_init(track, context.allocator)
	h.track = track
	h.alloc = mem.tracking_allocator(track)
	if err := loop.loop_init(&h.l, 64, 64, h.alloc); err != .None {
		testing.expect_value(t, err, loop.Error.None)
		return false
	}
	h.loop_inited = true
	if !record_init(&h.rec, rec_cap) {
		return false
	}
	cmds, cerr := make([]Command, cmd_cap)
	if cerr != nil {
		return false
	}
	h.cmds = cmds
	if !fake_start(t, &h.srv, mode) {
		return false
	}
	h.store = Store{
		options    = redis.Connect_Options{host = "127.0.0.1", port = h.srv.port},
		timeout_ms = timeout_ms,
		max_waiting = max_waiting,
	}
	client, ok := client_create(&h.store, &h.l, h.alloc)
	if !testing.expect(t, ok, "client create") {
		return false
	}
	h.client = client
	return true
}

// harness_done tears down client, fake, loop, and checks for leaked memory.
@(private)
harness_done :: proc(t: ^testing.T, h: ^Harness) {
	if h.client != nil {
		client_destroy(h.client)
		h.client = nil
	}
	if h.srv.worker != nil {
		fake_stop(&h.srv)
	}
	if h.loop_inited {
		loop.loop_destroy(&h.l)
		h.loop_inited = false
	}
	record_free(&h.rec)
	if raw_data(h.cmds) != nil {
		delete(h.cmds)
		h.cmds = nil
	}
	if h.track != nil {
		testing.expect_value(t, len(h.track.bad_free_array), 0)
		testing.expect_value(t, h.track.current_memory_allocated, i64(0))
		mem.tracking_allocator_destroy(h.track)
		free(h.track, context.allocator)
		h.track = nil
	}
}

@(private)
Cond_Rec :: struct {
	rec:    ^Record,
	target: int,
}

@(private)
Cond_Accepted :: struct {
	srv:    ^Fake_Server,
	target: int,
}

@(private)
Cond_Served :: struct {
	srv:    ^Fake_Server,
	target: int,
}

@(private)
Cond_Failures :: struct {
	store:  ^Store,
	target: u64,
}

// cond_rec_n tells whether enough completions were recorded.
@(private)
cond_rec_n :: proc(ud: rawptr) -> bool {
	c := cast(^Cond_Rec)ud
	return c.rec.n >= c.target
}

// cond_accepted_n tells whether enough connections were accepted.
@(private)
cond_accepted_n :: proc(ud: rawptr) -> bool {
	c := cast(^Cond_Accepted)ud
	return fake_accepted(c.srv) >= c.target
}

// cond_served_n tells whether enough commands reached the fake.
@(private)
cond_served_n :: proc(ud: rawptr) -> bool {
	c := cast(^Cond_Served)ud
	return fake_served(c.srv) >= c.target
}

// cond_failures_n tells whether the store counted enough failures.
@(private)
cond_failures_n :: proc(ud: rawptr) -> bool {
	c := cast(^Cond_Failures)ud
	return stats(c.store).failures >= c.target
}

// pump_until runs the loop until a condition holds or the test times out.
@(private)
pump_until :: proc(t: ^testing.T, h: ^Harness, cond: proc(ud: rawptr) -> bool, ud: rawptr) -> bool {
	start := time.tick_now()
	for !cond(ud) {
		if time.tick_since(start) >= 7 * time.Second {
			testing.expect(t, false, "pump timed out")
			return false
		}
		if err := loop.loop_run_once(&h.l, 5); err != .None {
			testing.expect_value(t, err, loop.Error.None)
			return false
		}
	}
	return true
}

// pump_rec runs the loop until the recorder reaches a count.
@(private)
pump_rec :: proc(t: ^testing.T, h: ^Harness, target: int) -> bool {
	cond := Cond_Rec{rec = &h.rec, target = target}
	return pump_until(t, h, cond_rec_n, &cond)
}

// send_rec sends one recorded command by index and returns whether taken.
@(private)
send_rec :: proc(h: ^Harness, idx: int, args: []string, first_key := 1, key_count := 1) -> bool {
	return command_send(h.client, &h.cmds[idx], args, record_done, &h.rec, first_key, key_count)
}

// pump_a_few runs a few short loop turns.
@(private)
pump_a_few :: proc(h: ^Harness, count: int) {
	for _ in 0 ..< count {
		_ = loop.loop_run_once(&h.l, 2)
	}
}

@(test)
test_redis_store_no_connection_before_first_command :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 2000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	pump_a_few(&h, 5)
	testing.expect_value(t, fake_accepted(&h.srv), 0)
	testing.expect_value(t, loop.timer_active(&h.client.kick_timer), false)
	testing.expect_value(t, stats(&h.store), Stats{})
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	testing.expect_value(t, h.rec.n, 0)
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 0), "PONG")
	testing.expect_value(t, fake_accepted(&h.srv), 1)
}

@(test)
test_redis_store_1000_in_order :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 5000, 4096, 1000, 1000) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	for i in 0 ..< 1000 {
		send_rec(&h, i, []string{"INCR", "counter"})
	}
	testing.expect_value(t, h.rec.n, 0)
	if !pump_rec(t, &h, 1000) {
		return
	}
	for i in 0 ..< 1000 {
		if h.rec.results[i] != .Ok || h.rec.ints[i] != i64(i + 1) {
			testing.expectf(t, false, "command %d out of order: result %v int %d", i, h.rec.results[i], h.rec.ints[i])
			break
		}
	}
	testing.expect_value(t, stats(&h.store).commands, u64(1000))
}

@(test)
test_redis_store_prefix_default_and_ping :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Normal, 2000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"SET", "alpha", "one"})
	send_rec(&h, 1, []string{"GET", "alpha"})
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, rec_str(&h.rec, 1), "one")
	testing.expect_value(t, fake_last_key(&h.srv), "ono:alpha")
	send_rec(&h, 2, []string{"PING"}, 1, 0)
	if !pump_rec(t, &h, 3) {
		return
	}
	testing.expect_value(t, rec_str(&h.rec, 2), "PONG")
	testing.expect_value(t, fake_accepted(&h.srv), 1)
}

@(test)
test_redis_store_encode_prefix_rules :: proc(t: ^testing.T) {
	store: Store
	client := Client{store = &store, allocator = context.allocator}
	cases := [?]struct {
		prefix:    string,
		args:      []string,
		first_key: int,
		key_count: int,
		want:      string,
	}{
		{"", []string{"SET", "alpha", "1"}, 1, 1, "*3\r\n$3\r\nSET\r\n$9\r\nono:alpha\r\n$1\r\n1\r\n"},
		{"", []string{"GET", "ono:alpha"}, 1, 1, "*2\r\n$3\r\nGET\r\n$13\r\nono:ono:alpha\r\n"},
		{"", []string{"DEL", "a", "b"}, 1, 2, "*3\r\n$3\r\nDEL\r\n$5\r\nono:a\r\n$5\r\nono:b\r\n"},
		{"", []string{"EVAL", "script", "1", "k1", "arg"}, 3, 1, "*5\r\n$4\r\nEVAL\r\n$6\r\nscript\r\n$1\r\n1\r\n$6\r\nono:k1\r\n$3\r\narg\r\n"},
		{"", []string{"PING", "hello"}, 1, 0, "*2\r\n$4\r\nPING\r\n$5\r\nhello\r\n"},
		{"", []string{"AUTH", "pwtest"}, 1, 0, "*2\r\n$4\r\nAUTH\r\n$6\r\npwtest\r\n"},
		{"app:", []string{"SET", "alpha", "1"}, 1, 1, "*3\r\n$3\r\nSET\r\n$9\r\napp:alpha\r\n$1\r\n1\r\n"},
	}
	for tc in cases {
		store.prefix = tc.prefix
		slot: Slot
		slot.client = &client
		buf, berr := make([dynamic]u8, 0, 64, context.allocator)
		if !testing.expect_value(t, berr, mem.Allocator_Error.None) {
			continue
		}
		slot.out_buf = buf
		off, length, ok := encode_command(&client, &slot, tc.args, tc.first_key, tc.key_count)
		got := string(slot.out_buf[off:off + length])
		testing.expect(t, ok, "encode ok")
		testing.expect_value(t, got, tc.want)
		delete(slot.out_buf)
	}
}

@(test)
test_redis_store_timeout_then_next_gets_own_reply :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Slow_First, 220, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"INCR", "counter"})
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Timeout)
	send_rec(&h, 1, []string{"INCR", "counter"})
	if !pump_rec(t, &h, 2) {
		return
	}
	testing.expect_value(t, h.rec.results[1], Result.Ok)
	testing.expect_value(t, h.rec.ints[1], i64(2))
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 2)
	testing.expect_value(t, stats(&h.store).timeouts, u64(1))
}

@(test)
test_redis_store_cancel_sent :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Slow_First, 3000, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"INCR", "counter"})
	cond := Cond_Served{srv = &h.srv, target = 1}
	if !pump_until(t, &h, cond_served_n, &cond) {
		return
	}
	command_cancel(&h.cmds[0])
	testing.expect_value(t, h.rec.n, 0)
	send_rec(&h, 1, []string{"INCR", "counter"})
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Ok)
	testing.expect_value(t, h.rec.ints[0], i64(2))
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 1)
}

@(test)
test_redis_store_cancel_waiting :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Silent, 200, 4096, 4, 4) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	send_rec(&h, 0, []string{"PING"}, 1, 0)
	send_rec(&h, 1, []string{"PING"}, 1, 0)
	command_cancel(&h.cmds[1])
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Timeout)
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 1)
}

@(test)
test_redis_storechoose_slot_prefers_ready :: proc(t: ^testing.T) {
	slots, serr := make([]Slot, 3, context.allocator)
	if !testing.expect_value(t, serr, mem.Allocator_Error.None) {
		return
	}
	defer delete(slots)
	for i in 0 ..< 3 {
		slots[i].index = i
		slots[i].state = .Idle
	}
	c := Client{slots = slots}
	testing.expect_value(t, choose_slot(&c).index, 0)
	testing.expect_value(t, choose_slot(&c).index, 1)
	slots[2].state = .Ready
	testing.expect_value(t, choose_slot(&c).index, 2)
	slots[0].state = .Ready
	c.next_slot = 2
	testing.expect_value(t, choose_slot(&c).index, 2)
	testing.expect_value(t, choose_slot(&c).index, 0)
}

@(test)
test_redis_store_full_queue :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, .Silent, 5000, 3, 6, 6) {
		harness_done(t, &h)
		return
	}
	defer harness_done(t, &h)
	for i in 0 ..< 4 {
		send_rec(&h, i, []string{"PING"}, 1, 0)
	}
	if !pump_rec(t, &h, 1) {
		return
	}
	testing.expect_value(t, h.rec.results[0], Result.Full)
	testing.expect_value(t, stats(&h.store).commands, u64(3))
	for i in 0 ..< 3 {
		command_cancel(&h.cmds[i])
	}
	pump_a_few(&h, 3)
	testing.expect_value(t, h.rec.n, 1)
}

