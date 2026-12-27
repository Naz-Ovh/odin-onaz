package loop

import "core:log"
import "core:testing"
import "core:thread"
import "core:time"
import pool "onaz:task/work_pool"

STRESS_LOOPS :: 4
STRESS_PER_LOOP :: 25_000

Late_State :: enum u8 {
	Waiting,
	Answered,
	Timed_Out,
}

// Late is one late answer: a time limit on the loop, blocking work on the pool, and
// a post that brings the result back. All fields but `work` and `post` belong to the loop thread.
Late :: struct {
	timer:  Timer,
	work:   pool.Work,
	post:   Post,
	home:   ^Home,
	state:  Late_State,
	nap_us: u32,
}

Home :: struct {
	l:         Loop,
	requests:  []Late,
	workers:   ^pool.Pool,
	seed:      u64,
	answered:  int,
	timed_out: int,
	late:      int,
	posts_run: int,
	failed:    int,
	active:    int,
}

stress_rand :: proc(h: ^Home) -> u64 {
	h.seed ~= h.seed << 13
	h.seed ~= h.seed >> 7
	h.seed ~= h.seed << 17
	return h.seed
}

// late_work runs on a pool thread: some work is slow, then the answer goes home.
late_work :: proc(w: ^pool.Work) {
	r := cast(^Late)w.data
	if r.nap_us != 0 {
		time.sleep(time.Duration(r.nap_us) * time.Microsecond)
	}
	// A refused post would be a lost answer, and the counts at the end would not add up.
	_ = loop_post(&r.home.l, &r.post)
}

late_answer :: proc(l: ^Loop, p: ^Post) {
	r := cast(^Late)p.data
	h := r.home
	h.posts_run += 1
	switch r.state {
	case .Waiting:
		r.state = .Answered
		h.answered += 1
		timer_stop(l, &r.timer)
	case .Timed_Out:
		h.late += 1
	case .Answered:
		h.failed += 1
	}
	if h.posts_run == len(h.requests) {
		loop_stop(l)
	}
}

late_timeout :: proc(l: ^Loop, t: ^Timer) {
	r := cast(^Late)t.data
	if r.state == .Waiting {
		r.state = .Timed_Out
		r.home.timed_out += 1
	} else {
		r.home.failed += 1
	}
}

home_main :: proc(data: rawptr) {
	h := cast(^Home)data
	if loop_init(&h.l) != .None {
		h.failed += 1
		return
	}
	defer loop_destroy(&h.l)
	for i in 0 ..< len(h.requests) {
		r := &h.requests[i]
		r.home = h
		r.timer = {run = late_timeout, data = r}
		r.post = {run = late_answer, data = r}
		r.work = {run = late_work, data = r}
		if stress_rand(h) % 512 == 0 {
			r.nap_us = 500 + u32(stress_rand(h) % 3500)
		}
		// Some limits are tight and some are loose, so both outcomes happen.
		limit := i64(5 + stress_rand(h) % 60)
		if stress_rand(h) % 8 == 0 {
			limit = i64(stress_rand(h) % 3)
		}
		if timer_start(&h.l, &r.timer, limit) != .None || pool.pool_submit(h.workers, &r.work) != .None {
			h.failed += 1
			return
		}
		if i % 256 == 0 {
			// Let answers and time limits run while the requests are still coming.
			if loop_run_once(&h.l, 0) != .None {
				h.failed += 1
				return
			}
		}
	}
	for h.posts_run < len(h.requests) {
		if loop_run_once(&h.l, -1) != .None {
			h.failed += 1
			return
		}
	}
	// Every answer has come. The limits that did not fire are stopped, so none is left.
	h.active = h.l.timers.count
}

@(test)
test_four_loops_a_pool_and_100000_late_answers :: proc(t: ^testing.T) {
	workers: pool.Pool
	if !testing.expect_value(t, pool.pool_init(&workers, {max_threads = 16, max_waiting = 200_000}), .None) {
		return
	}
	homes: [STRESS_LOOPS]^Home
	threads: [STRESS_LOOPS]^thread.Thread
	for i in 0 ..< STRESS_LOOPS {
		homes[i] = new(Home)
		homes[i].requests = make([]Late, STRESS_PER_LOOP)
		homes[i].workers = &workers
		homes[i].seed = 0x9E3779B97F4A7C15 * u64(i + 1)
		threads[i] = thread.create_and_start_with_data(homes[i], home_main)
	}
	for i in 0 ..< STRESS_LOOPS {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	pool.pool_destroy(&workers)
	answered, timed_out, late, posts := 0, 0, 0, 0
	for h in homes {
		testing.expect_value(t, h.failed, 0)
		testing.expect_value(t, h.active, 0)
		testing.expect_value(t, h.posts_run, STRESS_PER_LOOP)
		testing.expect_value(t, h.answered + h.timed_out, STRESS_PER_LOOP)
		answered += h.answered
		timed_out += h.timed_out
		late += h.late
		posts += h.posts_run
		delete(h.requests)
		free(h)
	}
	log.infof("%d answered in time, %d timed out, %d late answers", answered, timed_out, late)
	testing.expect(t, answered > 0 && timed_out > 0, "the test must cover both outcomes")
	testing.expect_value(t, posts, STRESS_LOOPS * STRESS_PER_LOOP)
	testing.expect_value(t, answered + timed_out, STRESS_LOOPS * STRESS_PER_LOOP)
	// Every request that timed out also got its late answer.
	testing.expect_value(t, late, timed_out)
}
