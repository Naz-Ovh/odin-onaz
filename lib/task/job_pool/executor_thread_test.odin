#+build linux, windows, darwin
package job_pool

// Threaded-executor tests (stage 2). Desktop-only: they drive real
// worker threads. All rendezvous is mutex+cond latches — no sleeps.
// The wake latch counter is incremented under latch.mu by the wake
// proc on whichever worker publishes, so no atomic is needed in the
// harness; record visibility itself is ordered by pool.mu.

import "core:os"
import sync "core:sync"
import "core:testing"
import "core:thread"

Drain_Latch :: struct {
	mu:         sync.Mutex,
	cond:       sync.Cond,
	wakes_seen: int,
}

wake_latch_proc :: proc "contextless" (ctx: rawptr) {
	latch := cast(^Drain_Latch)ctx
	sync.mutex_lock(&latch.mu)
	latch.wakes_seen += 1
	sync.cond_broadcast(&latch.cond)
	sync.mutex_unlock(&latch.mu)
}

wait_wake :: proc(latch: ^Drain_Latch, seen: int) {
	sync.mutex_lock(&latch.mu)
	defer sync.mutex_unlock(&latch.mu)
	for latch.wakes_seen == seen {
		sync.cond_wait(&latch.cond, &latch.mu)
	}
}

// next_with_wait drains one record, blocking on the latch when the
// pool is momentarily empty. The wake count is sampled BEFORE the
// drain attempt: a publish after the empty observation re-arms and
// fires (count changes), a publish before it is seen by the drain.
next_with_wait :: proc(pool: ^Pool, latch: ^Drain_Latch) -> Result {
	for {
		sync.mutex_lock(&latch.mu)
		seen := latch.wakes_seen
		sync.mutex_unlock(&latch.mu)
		rec, ok := next_result(pool)
		if ok {
			return rec
		}
		wait_wake(latch, seen)
	}
}

drain_until_terminals :: proc(pool: ^Pool, latch: ^Drain_Latch, target: int) -> int {
	terminals := 0
	for terminals < target {
		rec := next_with_wait(pool, latch)
		if rec.kind == .Finished || rec.kind == .Cancelled {
			terminals += 1
		}
		release_result(pool, rec)
	}
	return terminals
}

threaded_test_config :: proc(latch: ^Drain_Latch, workers, submit_cap, result_cap: int) -> Config {
	return Config{
		workers = workers,
		submit_capacity = submit_cap,
		result_capacity = result_cap,
		max_result_bytes = 8,
		wake = wake_latch_proc,
		wake_ctx = latch,
	}
}

Gate :: struct {
	mu:       sync.Mutex,
	cond:     sync.Cond,
	started:  bool,
	released: bool,
	ran:      int,
}

gate_job :: proc(ctx: ^Job_Ctx) {
	g := cast(^Gate)ctx.user_data
	sync.mutex_lock(&g.mu)
	g.ran += 1
	g.started = true
	sync.cond_broadcast(&g.cond)
	for !g.released {
		sync.cond_wait(&g.cond, &g.mu)
	}
	sync.mutex_unlock(&g.mu)
}

gate_wait_started :: proc(g: ^Gate) {
	sync.mutex_lock(&g.mu)
	defer sync.mutex_unlock(&g.mu)
	for !g.started {
		sync.cond_wait(&g.cond, &g.mu)
	}
}

gate_release :: proc(g: ^Gate) {
	sync.mutex_lock(&g.mu)
	g.released = true
	sync.cond_broadcast(&g.cond)
	sync.mutex_unlock(&g.mu)
}

gate_ran :: proc(g: ^Gate) -> int {
	sync.mutex_lock(&g.mu)
	defer sync.mutex_unlock(&g.mu)
	return g.ran
}

Once_User :: struct {
	index:     int,
	ran:       int,
	published: bool,
}

once_job :: proc(ctx: ^Job_Ctx) {
	user := cast(^Once_User)ctx.user_data
	user.ran += 1
	b: [1]u8 = {u8(user.index)}
	user.published = publish_result(ctx, &b[0], 1)
}

Spin_User :: struct {
	mu:            sync.Mutex,
	cond:          sync.Cond,
	started:       bool,
	pub_before:    bool,
	pub_after:     bool,
	saw_cancelled: bool,
}

spin_until_cancelled :: proc(ctx: ^Job_Ctx) {
	user := cast(^Spin_User)ctx.user_data
	x: [1]u8 = {'x'}
	user.pub_before = publish_result(ctx, &x[0], 1)
	sync.mutex_lock(&user.mu)
	user.started = true
	sync.cond_broadcast(&user.cond)
	sync.mutex_unlock(&user.mu)
	for !cancelled(ctx) {
		thread.yield()
	}
	user.saw_cancelled = true
	y: [1]u8 = {'y'}
	user.pub_after = publish_result(ctx, &y[0], 1)
}

spin_wait_started :: proc(user: ^Spin_User) {
	sync.mutex_lock(&user.mu)
	defer sync.mutex_unlock(&user.mu)
	for !user.started {
		sync.cond_wait(&user.cond, &user.mu)
	}
}

destroyer_main :: proc(data: rawptr) {
	destroy(cast(^Pool)data)
}

@(test)
test_threaded_1000_jobs_4_workers :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 4, 1024, 1024))
	defer destroy(pool)
	testing.expect(t, pool.worker_count == 4, "worker_count must be 4")

	users: [1000]Once_User
	for i in 0 ..< 1000 {
		users[i].index = i
		_, err := submit(pool, once_job, &users[i])
		testing.expect(t, err == .None, "submit under capacity must succeed")
	}
	terminals := drain_until_terminals(pool, &latch, 1000)
	testing.expect(t, terminals == 1000, "every job must terminate exactly once")
	for u in users {
		testing.expect(t, u.ran == 1 && u.published, "each job must run and publish exactly once")
	}

	sync.mutex_lock(&latch.mu)
	wakes1 := latch.wakes_seen
	sync.mutex_unlock(&latch.mu)
	testing.expect(t, wakes1 >= 1, "wake must fire at least once per published batch")
	_, ok := next_result(pool)
	testing.expect(t, !ok, "pool must be drained")

	extra: Once_User
	extra.index = 7
	_, err := submit(pool, once_job, &extra)
	testing.expect(t, err == .None, "slot reuse after release must succeed")
	drain_until_terminals(pool, &latch, 1)
	testing.expect(t, extra.ran == 1 && extra.published, "second batch job must run")
	sync.mutex_lock(&latch.mu)
	wakes2 := latch.wakes_seen
	sync.mutex_unlock(&latch.mu)
	testing.expect(t, wakes2 > wakes1, "second batch must wake again")
}

@(test)
test_threaded_cancel_queued :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 4, 4))
	defer destroy(pool)

	gate: Gate
	id_gate, err1 := submit(pool, gate_job, &gate)
	testing.expect(t, err1 == .None, "gate submit failed")
	gate_wait_started(&gate)

	queued_user: Pub_User
	id_queued, err2 := submit(pool, job_count, &queued_user)
	testing.expect(t, err2 == .None, "queued submit failed")
	testing.expect(t, cancel(pool, id_queued), "queued cancel must succeed")

	gate_release(&gate)
	seen_finished, seen_cancelled := false, false
	for terminals := 0; terminals < 2; {
		rec := next_with_wait(pool, &latch)
		if rec.kind == .Finished && rec.job == id_gate {
			seen_finished = true
		}
		if rec.kind == .Cancelled && rec.job == id_queued {
			seen_cancelled = true
		}
		if rec.kind == .Finished || rec.kind == .Cancelled {
			terminals += 1
		}
		release_result(pool, rec)
	}
	testing.expect(t, seen_finished && seen_cancelled, "both terminals must arrive with the right kinds")
	testing.expect(t, gate_ran(&gate) == 1, "gate job must have run")
	testing.expect(t, queued_user.ran == 0, "cancelled queued job must never run")
}

@(test)
test_threaded_cancel_running :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 4, 4))
	defer destroy(pool)

	user: Spin_User
	id, err := submit(pool, spin_until_cancelled, &user)
	testing.expect(t, err == .None, "spin submit failed")
	spin_wait_started(&user)
	testing.expect(t, cancel(pool, id), "running cancel must succeed")

	rec := next_with_wait(pool, &latch)
	testing.expect(t, rec.kind == .Result && string(rec.bytes) == "x", "pre-cancel result must arrive")
	release_result(pool, rec)
	rec = next_with_wait(pool, &latch)
	testing.expect(t, rec.kind == .Finished && rec.cancelled && rec.job == id,
		"running job terminal must carry cancelled")
	release_result(pool, rec)

	sync.mutex_lock(&user.mu)
	pub_before, pub_after, saw := user.pub_before, user.pub_after, user.saw_cancelled
	sync.mutex_unlock(&user.mu)
	testing.expect(t, pub_before && saw && !pub_after,
		"job must observe the cancel flag and later publishes must be rejected")
}

@(test)
test_threaded_shutdown_drain_then_destroy :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 2, 8, 8))

	gate_a, gate_b: Gate
	_, err_a := submit(pool, gate_job, &gate_a)
	_, err_b := submit(pool, gate_job, &gate_b)
	testing.expect(t, err_a == .None && err_b == .None, "gate submits failed")
	gate_wait_started(&gate_a)
	gate_wait_started(&gate_b)

	queued_user: Pub_User
	_, err_q := submit(pool, job_count, &queued_user)
	testing.expect(t, err_q == .None, "queued submit failed")

	shutdown(pool)
	_, err_after := submit(pool, job_count, &queued_user)
	testing.expect(t, err_after == .Shutting_Down, "submit after shutdown must fail")

	gate_release(&gate_a)
	gate_release(&gate_b)
	terminals := drain_until_terminals(pool, &latch, 3)
	testing.expect(t, terminals == 3, "shutdown must drain queued jobs")
	testing.expect(t, gate_ran(&gate_a) == 1 && gate_ran(&gate_b) == 1, "running jobs must finish")
	testing.expect(t, queued_user.ran == 1, "queued job must run after shutdown")
	destroy(pool)
}

@(test)
test_threaded_destroy_abandons_queued :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 4, 4))

	gate: Gate
	_, err := submit(pool, gate_job, &gate)
	testing.expect(t, err == .None, "gate submit failed")
	gate_wait_started(&gate)

	abandoned: Pub_User
	_, err2 := submit(pool, job_count, &abandoned)
	testing.expect(t, err2 == .None, "queued submit failed")

	th := thread.create_and_start_with_data(pool, destroyer_main)
	for {
		sync.mutex_lock(&pool.mu)
		destroying := pool.destroying
		sync.mutex_unlock(&pool.mu)
		if destroying {
			break
		}
		thread.yield()
	}
	gate_release(&gate)
	thread.join(th)
	thread.destroy(th)

	testing.expect(t, gate_ran(&gate) == 1, "running job must finish before destroy returns")
	testing.expect(t, abandoned.ran == 0, "queued job must be abandoned by destroy")
}

@(test)
test_threaded_default_and_init_into :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, -1, 4, 4))
	defer destroy(pool)
	want := os.get_processor_core_count() - 1
	if want < 1 {
		want = 1
	}
	testing.expect(t, pool.worker_count == want, "workers=-1 must default to cores-1 (min 1)")

	user: Pub_User
	_, err := submit(pool, job_count, &user)
	testing.expect(t, err == .None, "default-workers submit failed")
	drain_until_terminals(pool, &latch, 1)
	testing.expect(t, user.ran == 1, "default-worker job must run")

	latch2: Drain_Latch
	config := threaded_test_config(&latch2, 2, 4, 4)
	total, serr := pool_storage_size(config)
	testing.expect(t, serr == .None && total > 0, "threaded storage size failed")
	header_span, _ := align_up_checked(size_of(Pool), align_of(Pool))
	need := total - header_span
	storage, merr := make([]u8, need + 16, context.allocator)
	testing.expect(t, merr == nil, "alloc storage failed")
	defer delete(storage, context.allocator)
	off := (16 - uintptr(raw_data(storage)) % 16) % 16
	aligned := storage[int(off):][:need]

	p: Pool
	testing.expect(t, pool_init_into(&p, aligned, config) == .None, "threaded init_into must succeed")
	testing.expect(t, p.worker_count == 2, "init_into worker_count must be 2")
	user2: Pub_User
	_, err2 := submit(&p, job_count, &user2)
	testing.expect(t, err2 == .None, "init_into submit failed")
	drain_until_terminals(&p, &latch2, 1)
	testing.expect(t, user2.ran == 1, "init_into job must run on a worker")
	destroy(&p)
	testing.expect(t, p.state == .Destroyed, "destroy must mark caller storage destroyed")
	destroy(&p)
}
