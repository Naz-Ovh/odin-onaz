package realtime

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "onaz:ono"

// Rt_Heavy_State coordinates the publisher threads of the heavy history test.
Rt_Heavy_State :: struct {
	mu:     sync.Mutex,
	go:     bool,
	done:   int,
	app:    ^ono.App(Rt_State),
}

// Rt_Heavy_Job carries one publisher thread of the heavy history test.
Rt_Heavy_Job :: struct {
	st:    ^Rt_Heavy_State,
	count: int,
}

// rt_heavy_is_go reads the start flag of the heavy publishers.
rt_heavy_is_go :: proc(st: ^Rt_Heavy_State) -> bool {
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.go
}

// rt_heavy_publisher waits for the start flag and publishes its share.
rt_heavy_publisher :: proc(data: rawptr) {
	job := cast(^Rt_Heavy_Job)data
	defer free(job, runtime.heap_allocator())
	for !rt_heavy_is_go(job.st) {
		time.sleep(time.Millisecond)
	}
	for _ in 0 ..< job.count {
		_ = publish(job.st.app, "prices/A", "tick", Rt_Note{text = "x"})
	}
	sync.mutex_lock(&job.st.mu)
	job.st.done += 1
	sync.mutex_unlock(&job.st.mu)
}

// rt_heavy_start starts one publisher thread with count messages.
rt_heavy_start :: proc(st: ^Rt_Heavy_State, count: int) -> ^thread.Thread {
	job := new(Rt_Heavy_Job, runtime.heap_allocator())
	job^ = Rt_Heavy_Job{st = st, count = count}
	return thread.create_and_start_with_data(rawptr(job), rt_heavy_publisher)
}

// rt_heavy_expect_range reads frames until want_last, checking every sequence once in order.
rt_heavy_expect_range :: proc(t: ^testing.T, c: ^Rt_Cli, first: u64, want_last: u64) {
	prev := first - 1
	for prev < want_last {
		text := rt_next_text(t, c)
		if len(text) == 0 {
			break
		}
		if strings.contains(text, `"event":"joined"`) {
			continue
		}
		seq, ok := rt_field_u64(text, "seq")
		testing.expectf(t, ok && seq == prev + 1, "sequence %d after %d", seq, prev)
		if !ok {
			break
		}
		prev = seq
	}
	testing.expect_value(t, prev, want_last)
}

@(test)
test_realtime_topic_history_replay_under_concurrent_publish :: proc(t: ^testing.T) {
	app := ono.app_init(Rt_State, Rt_State{})
	defer ono.app_destroy(&app)
	// Both limits hold the whole test: a client without CPU time must not become a slow reader, and the
	// history must still reach back to its number when it joins late.
	rs, ok := rt_topic_begin(t, &app, Topic{history = 10000, history_bytes = 4 * 1024 * 1024}, "prices/*", ono.Ws_Options{max_waiting = 4 * 1024 * 1024}, 2)
	if !ok {
		return
	}
	defer ono.stop(&rs)
	before := rt_topic_newest(t, rs.port, "prices/A")
	base := before + 1
	for _ in 0 ..< 100 {
		testing.expect(t, publish(&app, "prices/A", "tick", Rt_Note{text = "x"}), "initial publish")
	}
	c, cok := rt_open(t, rs.port, "/live/1")
	if !cok {
		return
	}
	since_text := rt_u64_text(before)
	rt_join_send(t, &c, "prices/A", since_text)
	delete(since_text)
	rt_heavy_expect_range(t, &c, base, base + 99)
	rt_expect_text(t, &c, `{"event":"joined","data":{"result":"joined"}}`)
	// Live phase: two threads publish while this client reads.
	heavy: Rt_Heavy_State
	heavy.app = &app
	th1 := rt_heavy_start(&heavy, 400)
	th2 := rt_heavy_start(&heavy, 400)
	sync.mutex_lock(&heavy.mu)
	heavy.go = true
	sync.mutex_unlock(&heavy.mu)
	rt_heavy_expect_range(t, &c, base + 100, base + 499)
	thread.join(th1)
	thread.destroy(th1)
	thread.join(th2)
	thread.destroy(th2)
	// Reconnect phase: replay from 500 while two more threads publish.
	c2, cok2 := rt_open(t, rs.port, "/live/2")
	defer rt_close_cli(&c2)
	if !cok2 {
		rt_close_cli(&c)
		return
	}
	heavy2: Rt_Heavy_State
	heavy2.app = &app
	th3 := rt_heavy_start(&heavy2, 1000)
	th4 := rt_heavy_start(&heavy2, 1000)
	since_text = rt_u64_text(base + 499)
	rt_join_send(t, &c2, "prices/A", since_text)
	delete(since_text)
	sync.mutex_lock(&heavy2.mu)
	heavy2.go = true
	sync.mutex_unlock(&heavy2.mu)
	rt_heavy_expect_range(t, &c2, base + 500, base + 2899)
	thread.join(th3)
	thread.destroy(th3)
	thread.join(th4)
	thread.destroy(th4)
	rt_close_cli(&c)
	testing.expect_value(t, heavy.done, 2)
	testing.expect_value(t, heavy2.done, 2)
}
