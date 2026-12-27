package work_pool

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

// Job is one piece of work with the room to record what happened to it.
Job :: struct {
	work:  Work,
	index: int,
	gate:  ^sync.Sema,
	log:   ^Log,
}

Log :: struct {
	order:    [256]int,
	count:    int,
	running:  int,
	peak:     int,
	finished: int,
}

// wait_until polls a condition for at most two seconds.
wait_until :: proc(ok: proc(data: rawptr) -> bool, data: rawptr) -> bool {
	for _ in 0 ..< 400 {
		if ok(data) {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return ok(data)
}

record_run :: proc(w: ^Work) {
	j := cast(^Job)w.data
	// One thread runs these jobs, so the log needs no lock.
	j.log.order[j.log.count] = j.index
	j.log.count += 1
}

@(test)
test_unused_pool_has_no_thread :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p), .None)
	testing.expect_value(t, pool_stats(&p), Stats{})
	testing.expect(t, p.max_threads >= 8, "default thread limit is under 8")
	testing.expect_value(t, pool_init(&p), .Invalid)
	pool_destroy(&p)
	pool_destroy(&p)
	testing.expect_value(t, pool_init(nil), .Invalid)
	testing.expect_value(t, pool_init(&p, {max_threads = -1}), .Invalid)
	testing.expect_value(t, pool_init(&p, {idle_seconds = -1}), .Invalid)
	testing.expect_value(t, pool_init(&p, {max_waiting = -1}), .Invalid)
	testing.expect_value(t, pool_init(&p, {stack_size = -1}), .Invalid)
}

@(test)
test_submit_rejects_bad_arguments :: proc(t: ^testing.T) {
	p: Pool
	w := Work{run = proc(w: ^Work) {}}
	testing.expect_value(t, pool_submit(&p, &w), .Invalid) // not started
	testing.expect_value(t, pool_init(&p), .None)
	defer pool_destroy(&p)
	empty: Work
	testing.expect_value(t, pool_submit(&p, &empty), .Invalid)
	testing.expect_value(t, pool_submit(&p, nil), .Invalid)
	testing.expect_value(t, pool_submit(nil, &w), .Invalid)
}

@(test)
test_work_runs_in_order :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1}), .None)
	log: Log
	jobs: [100]Job
	for i in 0 ..< len(jobs) {
		jobs[i] = {work = {run = record_run}, index = i, log = &log}
		jobs[i].work.data = &jobs[i]
		testing.expect_value(t, pool_submit(&p, &jobs[i].work), .None)
	}
	pool_destroy(&p)
	// destroy ran everything that was accepted.
	testing.expect_value(t, log.count, len(jobs))
	for i in 0 ..< log.count {
		testing.expect_value(t, log.order[i], i)
	}
}

blocking_run :: proc(w: ^Work) {
	j := cast(^Job)w.data
	now := sync.atomic_add(&j.log.running, 1) + 1
	for {
		peak := sync.atomic_load(&j.log.peak)
		if now <= peak {
			break
		}
		if _, swapped := sync.atomic_compare_exchange_strong(&j.log.peak, peak, now); swapped {
			break
		}
	}
	sync.wait(j.gate)
	sync.atomic_sub(&j.log.running, 1)
	sync.atomic_add(&j.log.finished, 1)
}

Stat_Probe :: struct {
	p:       ^Pool,
	want:    Stats,
}

stats_match :: proc(data: rawptr) -> bool {
	s := cast(^Stat_Probe)data
	return pool_stats(s.p) == s.want
}

@(test)
test_threads_start_when_needed_up_to_the_limit :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 4}), .None)
	gate: sync.Sema
	log: Log
	jobs: [10]Job
	for i in 0 ..< len(jobs) {
		jobs[i] = {work = {run = blocking_run}, index = i, gate = &gate, log = &log}
		jobs[i].work.data = &jobs[i]
		testing.expect_value(t, pool_submit(&p, &jobs[i].work), .None)
	}
	probe := Stat_Probe{&p, {threads = 4, running = 4, waiting = 6}}
	testing.expect(t, wait_until(stats_match, &probe), "four threads did not run four jobs")
	sync.post(&gate, len(jobs))
	pool_destroy(&p)
	testing.expect_value(t, sync.atomic_load(&log.finished), len(jobs))
	testing.expect_value(t, sync.atomic_load(&log.peak), 4)
}

@(test)
test_full_line_refuses_without_queueing :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1, max_waiting = 3}), .None)
	gate: sync.Sema
	log: Log
	jobs: [5]Job
	for i in 0 ..< len(jobs) {
		jobs[i] = {work = {run = blocking_run}, index = i, gate = &gate, log = &log}
		jobs[i].work.data = &jobs[i]
	}
	testing.expect_value(t, pool_submit(&p, &jobs[0].work), .None)
	probe := Stat_Probe{&p, {threads = 1, running = 1, waiting = 0}}
	testing.expect(t, wait_until(stats_match, &probe), "the first job did not start")
	for i in 1 ..= 3 {
		testing.expect_value(t, pool_submit(&p, &jobs[i].work), .None)
	}
	testing.expect_value(t, pool_submit(&p, &jobs[4].work), .Full)
	testing.expect_value(t, pool_stats(&p).waiting, 3)
	sync.post(&gate, 4)
	pool_destroy(&p)
	testing.expect_value(t, sync.atomic_load(&log.finished), 4)
}

Closing :: struct {
	probes:   [1000]Work,
	accepted: int,
	closed:   bool,
}

probe_run :: proc(w: ^Work) {
	sync.atomic_add(cast(^int)w.data, 1)
}

closing_destroy :: proc(data: rawptr) {
	pool_destroy(cast(^Pool)data)
}

@(test)
test_destroy_runs_accepted_work_and_refuses_new :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1}), .None)
	gate: sync.Sema
	log: Log
	blocker := Job{work = {run = blocking_run}, gate = &gate, log = &log}
	blocker.work.data = &blocker
	testing.expect_value(t, pool_submit(&p, &blocker.work), .None)
	probe := Stat_Probe{&p, {threads = 1, running = 1, waiting = 0}}
	testing.expect(t, wait_until(stats_match, &probe), "the blocker did not start")
	// destroy waits for the blocker, so it runs on its own thread.
	c := new(Closing)
	defer free(c)
	ran := 0
	d := thread.create_and_start_with_data(&p, closing_destroy)
	for i in 0 ..< len(c.probes) {
		c.probes[i] = {run = probe_run, data = &ran}
		err := pool_submit(&p, &c.probes[i])
		if err == .Closed {
			c.closed = true
			break
		}
		testing.expect_value(t, err, .None)
		c.accepted += 1
		time.sleep(100 * time.Microsecond)
	}
	testing.expect(t, c.closed, "destroy never closed the pool")
	sync.post(&gate)
	thread.join(d)
	thread.destroy(d)
	testing.expect_value(t, sync.atomic_load(&ran), c.accepted)
	testing.expect_value(t, sync.atomic_load(&log.finished), 1)
}

@(test)
test_idle_threads_end_and_start_again :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 3, idle_seconds = 1}), .None)
	defer pool_destroy(&p)
	for _ in 0 ..< 2 {
		gate: sync.Sema
		log: Log
		jobs: [3]Job
		for i in 0 ..< len(jobs) {
			jobs[i] = {work = {run = blocking_run}, index = i, gate = &gate, log = &log}
			jobs[i].work.data = &jobs[i]
			testing.expect_value(t, pool_submit(&p, &jobs[i].work), .None)
		}
		probe := Stat_Probe{&p, {threads = 3, running = 3, waiting = 0}}
		testing.expect(t, wait_until(stats_match, &probe), "three threads did not start")
		sync.post(&gate, 3)
		idle := Stat_Probe{&p, {}}
		// Idle for about a second, then every thread ends: the pool costs no thread.
		start := time.tick_now()
		testing.expect(t, wait_until(stats_match, &idle), "idle threads did not end")
		took := time.tick_since(start)
		testing.expect(t, took >= 500 * time.Millisecond, "threads ended before they were idle")
		testing.expect_value(t, sync.atomic_load(&log.finished), 3)
	}
}

@(test)
test_accepted_submit_ignores_full_line :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1, max_waiting = 1}), .None)
	gate: sync.Sema
	log: Log
	jobs: [4]Job
	for i in 0 ..< len(jobs) {
		jobs[i] = {work = {run = blocking_run}, index = i, gate = &gate, log = &log}
		jobs[i].work.data = &jobs[i]
	}
	testing.expect_value(t, pool_submit(&p, &jobs[0].work), .None)
	probe := Stat_Probe{&p, {threads = 1, running = 1, waiting = 0}}
	testing.expect(t, wait_until(stats_match, &probe), "the blocker did not start")
	testing.expect_value(t, pool_submit(&p, &jobs[1].work), .None)
	testing.expect_value(t, pool_submit(&p, &jobs[2].work), .Full)
	testing.expect_value(t, pool_submit_accepted(&p, &jobs[2].work), .None)
	testing.expect_value(t, pool_submit_accepted(&p, &jobs[3].work), .None)
	testing.expect_value(t, pool_stats(&p).waiting, 3)
	sync.post(&gate, len(jobs))
	pool_destroy(&p)
	testing.expect_value(t, sync.atomic_load(&log.finished), len(jobs))
}

@(test)
test_accepted_submit_closed_pool :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1}), .None)
	gate: sync.Sema
	log: Log
	blocker := Job{work = {run = blocking_run}, gate = &gate, log = &log}
	blocker.work.data = &blocker
	testing.expect_value(t, pool_submit(&p, &blocker.work), .None)
	probe := Stat_Probe{&p, {threads = 1, running = 1, waiting = 0}}
	testing.expect(t, wait_until(stats_match, &probe), "the blocker did not start")
	d := thread.create_and_start_with_data(&p, closing_destroy)
	ran := 0
	accepted := 0
	closed := false
	probes: [1000]Work
	for i in 0 ..< len(probes) {
		probes[i] = {run = probe_run, data = &ran}
		err := pool_submit_accepted(&p, &probes[i])
		if err == .Closed {
			closed = true
			break
		}
		testing.expect_value(t, err, .None)
		accepted += 1
		time.sleep(100 * time.Microsecond)
	}
	testing.expect(t, closed, "accepted submit never saw the closed pool")
	sync.post(&gate)
	thread.join(d)
	thread.destroy(d)
	testing.expect_value(t, sync.atomic_load(&ran), accepted)
	testing.expect_value(t, sync.atomic_load(&log.finished), 1)
}

@(test)
test_accepted_submit_thread_failure_stays_queued :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {stack_size = 1 << 60}), .None)
	log: Log
	job := Job{work = {run = record_run}, log = &log}
	job.work.data = &job
	testing.expect_value(t, pool_submit_accepted(&p, &job.work), .Thread)
	testing.expect_value(t, pool_stats(&p).waiting, 1)
	other := Job{work = {run = record_run}, log = &log}
	other.work.data = &other
	testing.expect_value(t, pool_submit(&p, &other.work), .Thread)
	testing.expect_value(t, pool_stats(&p).waiting, 1)
	pool_destroy(&p)
	// Destroy ran the queued accepted work even though no thread could start.
	testing.expect_value(t, log.count, 1)
}

@(test)
test_failed_thread_start_is_reported :: proc(t: ^testing.T) {
	// A stack of this size cannot be made, so no thread can start.
	p: Pool
	testing.expect_value(t, pool_init(&p, {stack_size = 1 << 60}), .None)
	defer pool_destroy(&p)
	log: Log
	job := Job{work = {run = record_run}, log = &log}
	job.work.data = &job
	testing.expect_value(t, pool_submit(&p, &job.work), .Thread)
	testing.expect_value(t, pool_stats(&p), Stats{})
	testing.expect_value(t, log.count, 0)
}

Temp_Log :: struct {
	ptrs: [10]rawptr,
	n:    int,
}

temp_run :: proc(w: ^Work) {
	l := cast(^Temp_Log)w.data
	buf := make([]u8, 64 * 1024, context.temp_allocator)
	l.ptrs[l.n] = raw_data(buf)
	l.n += 1
}

@(test)
test_temporary_memory_is_given_back_after_each_work :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1}), .None)
	l: Temp_Log
	works: [10]Work
	for i in 0 ..< len(works) {
		works[i] = {run = temp_run, data = &l}
		testing.expect_value(t, pool_submit(&p, &works[i]), .None)
	}
	pool_destroy(&p)
	testing.expect_value(t, l.n, 10)
	// With the memory given back, each work gets the same block again.
	for i in 1 ..< l.n {
		testing.expect(t, l.ptrs[i] == l.ptrs[0], "temporary memory was not given back")
	}
}

Context_Seen :: struct {
	allocator_ok: bool,
	temp_ok:      bool,
	want:         rawptr,
}

context_run :: proc(w: ^Work) {
	s := cast(^Context_Seen)w.data
	s.allocator_ok = rawptr(context.allocator.procedure) == s.want
	s.temp_ok = context.temp_allocator.procedure != nil
}

@(test)
test_pool_thread_context :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 1}, context.allocator), .None)
	s := Context_Seen{want = rawptr(context.allocator.procedure)}
	w := Work{run = context_run, data = &s}
	testing.expect_value(t, pool_submit(&p, &w), .None)
	pool_destroy(&p)
	testing.expect(t, s.allocator_ok, "pool thread does not use the pool allocator")
	testing.expect(t, s.temp_ok, "pool thread has no temporary allocator")
}

Producer :: struct {
	p:      ^Pool,
	counts: ^int,
	jobs:   []Work,
	errors: int,
}

producer_main :: proc(data: rawptr) {
	pr := cast(^Producer)data
	for i in 0 ..< len(pr.jobs) {
		pr.jobs[i] = {run = probe_run, data = pr.counts}
		for {
			err := pool_submit(pr.p, &pr.jobs[i])
			if err == .None {
				break
			}
			if err != .Full {
				pr.errors += 1
				break
			}
			// The line is full: let the threads catch up.
			time.sleep(50 * time.Microsecond)
		}
	}
}

@(test)
test_many_threads_submit :: proc(t: ^testing.T) {
	p: Pool
	testing.expect_value(t, pool_init(&p, {max_threads = 6, max_waiting = 512}), .None)
	count := 0
	producers: [4]Producer
	threads: [4]^thread.Thread
	for i in 0 ..< len(producers) {
		producers[i] = {p = &p, counts = &count, jobs = make([]Work, 5000)}
		threads[i] = thread.create_and_start_with_data(&producers[i], producer_main)
	}
	for i in 0 ..< len(producers) {
		thread.join(threads[i])
		thread.destroy(threads[i])
		testing.expect_value(t, producers[i].errors, 0)
	}
	pool_destroy(&p)
	for i in 0 ..< len(producers) {
		delete(producers[i].jobs)
	}
	testing.expect_value(t, count, 20000)
}
