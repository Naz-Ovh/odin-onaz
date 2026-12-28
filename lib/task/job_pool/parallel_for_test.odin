#+build linux, windows, darwin
package job_pool

// K2 threaded tests: parallel_for coverage, threaded priority
// order, Block-policy submit waking on freed space and on
// shutdown, and a Failed job among completing threaded jobs.
// All rendezvous is mutex+cond (existing harness in
// executor_thread_test.odin); no sleeps.

import sync "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

Cover_Data :: struct {
	counts: []int,
	calls:  int,
	calls_mu: sync.Mutex,
}

cover_work :: proc(start: int, end: int, data: rawptr) {
	cover := cast(^Cover_Data)data
	sync.mutex_lock(&cover.calls_mu)
	cover.calls += 1
	sync.mutex_unlock(&cover.calls_mu)
	for i in start ..< end {
		cover.counts[i] += 1
	}
}

@(test)
test_parallel_for_threaded_covers_every_index_once :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 4, 16, 16))
	defer destroy(pool)
	counts: [1000]int
	cover := Cover_Data{counts = counts[:]}
	err := parallel_for(pool, 1000, cover_work, &cover)
	testing.expect(t, err == .None, "parallel_for must succeed")
	for i in 0 ..< 1000 {
		testing.expect(t, cover.counts[i] == 1, "every index must be covered exactly once")
	}
	// Chunk terminals are ordinary records; drain them so slots free.
	drain_until_terminals(pool, &latch, 4)
}

@(test)
test_parallel_for_uneven_and_empty :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 4, 16, 16))
	defer destroy(pool)
	counts: [10]int
	cover := Cover_Data{counts = counts[:]}
	testing.expect(t, parallel_for(pool, 0, cover_work, &cover) == .None, "empty range must succeed")
	testing.expect(t, cover.calls == 0, "empty range must not call work")
	testing.expect(t, parallel_for(pool, 10, cover_work, &cover) == .None, "uneven range must succeed")
	for i in 0 ..< 10 {
		testing.expect(t, cover.counts[i] == 1, "uneven chunks must still cover exactly once")
	}
	drain_until_terminals(pool, &latch, 4)
	testing.expect(t, parallel_for(pool, -1, cover_work, &cover) == .Invalid_Config, "negative count must be rejected")
	testing.expect(t, parallel_for(pool, 3, nil, &cover) == .Invalid_Config, "nil work must be rejected")
}

@(test)
test_parallel_for_inline_and_from_job_refused :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(8, 8))
	defer destroy(pool)
	counts: [37]int
	cover := Cover_Data{counts = counts[:]}
	testing.expect(t, parallel_for(pool, 37, cover_work, &cover) == .None, "inline parallel_for must succeed")
	for i in 0 ..< 37 {
		testing.expect(t, cover.counts[i] == 1, "inline chunks must cover exactly once")
	}
	drain_all(pool)
	// A full inline ring makes the chunk submit fail fast; the
	// error is reported and previously queued jobs still run.
	fill_a, fill_b: Pub_User
	tiny := make_pool(t, prio_config(2, 4))
	defer destroy(tiny)
	_, _ = submit(tiny, job_count, &fill_a)
	_, _ = submit(tiny, job_count, &fill_b)
	testing.expect(t, parallel_for(tiny, 5, cover_work, &cover) == .Queue_Full, "full ring must be reported")
	testing.expect(t, pump(tiny) == 2, "previously queued jobs must still run")
	drain_all(tiny)
}

Para_From_Job :: struct {
	pool: ^Pool,
	err:  Error,
}

job_calls_parallel_for :: proc(ctx: ^Job_Ctx) {
	user := cast(^Para_From_Job)ctx.user_data
	counts: [4]int
	cover := Cover_Data{counts = counts[:]}
	user.err = parallel_for(ctx.pool, 4, cover_work, &cover)
}

@(test)
test_parallel_for_from_inside_job_refused :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(4, 4))
	defer destroy(pool)
	user := Para_From_Job{pool = pool, err = .None}
	_, serr := submit(pool, job_calls_parallel_for, &user)
	testing.expect(t, serr == .None, "submit failed")
	pump(pool)
	testing.expect(t, user.err == .Invalid_Config, "parallel_for inside a job must be refused, not deadlock")
	drain_all(pool)
}

@(test)
test_threaded_priority_order_single_worker :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 8, 8))
	defer destroy(pool)
	gate: Gate
	_, gerr := submit(pool, gate_job, &gate)
	testing.expect(t, gerr == .None, "gate submit failed")
	gate_wait_started(&gate)
	log: Order_Log
	users: [3]Order_User
	users[0] = Order_User{log = &log, index = 0}
	_, e0 := submit_with(pool, job_record_order, &users[0], Submit_Options{priority = .Low})
	users[1] = Order_User{log = &log, index = 1}
	_, e1 := submit_with(pool, job_record_order, &users[1], Submit_Options{priority = .High})
	users[2] = Order_User{log = &log, index = 2}
	_, e2 := submit_with(pool, job_record_order, &users[2], Submit_Options{priority = .Normal})
	testing.expect(t, e0 == .None && e1 == .None && e2 == .None, "queued priority submits failed")
	gate_release(&gate)
	drain_until_terminals(pool, &latch, 4)
	want := [3]int{1, 2, 0}
	testing.expect(t, order_matches(&log, want[:]), "single worker must run High, Normal, Low")
}

Block_Submit :: struct {
	mu:      sync.Mutex,
	cond:    sync.Cond,
	pool:    ^Pool,
	user:    ^Pub_User,
	options: Submit_Options,
	entered: bool,
	done:    bool,
	err:     Error,
}

block_submit_main :: proc(data: rawptr) {
	blocker := cast(^Block_Submit)data
	sync.mutex_lock(&blocker.mu)
	blocker.entered = true
	sync.cond_broadcast(&blocker.cond)
	sync.mutex_unlock(&blocker.mu)
	_, serr := submit_with(blocker.pool, job_count, blocker.user, blocker.options)
	sync.mutex_lock(&blocker.mu)
	blocker.err = serr
	blocker.done = true
	sync.cond_broadcast(&blocker.cond)
	sync.mutex_unlock(&blocker.mu)
}

block_wait_entered :: proc(blocker: ^Block_Submit) {
	sync.mutex_lock(&blocker.mu)
	defer sync.mutex_unlock(&blocker.mu)
	for !blocker.entered {
		sync.cond_wait(&blocker.cond, &blocker.mu)
	}
}

block_wait_done :: proc(blocker: ^Block_Submit) {
	sync.mutex_lock(&blocker.mu)
	defer sync.mutex_unlock(&blocker.mu)
	for !blocker.done {
		sync.cond_wait(&blocker.cond, &blocker.mu)
	}
}

@(test)
test_submit_block_succeeds_when_space_frees :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 2, 8))
	defer destroy(pool)
	gate: Gate
	_, gerr := submit(pool, gate_job, &gate)
	testing.expect(t, gerr == .None, "gate submit failed")
	gate_wait_started(&gate)
	q1, q2, blocked_user: Pub_User
	_, e1 := submit(pool, job_count, &q1)
	_, e2 := submit(pool, job_count, &q2)
	testing.expect(t, e1 == .None && e2 == .None, "filling submits failed")
	blocker := Block_Submit{
		pool = pool,
		user = &blocked_user,
		options = Submit_Options{policy = .Block, timeout = 10 * time.Second},
	}
	th := thread.create_and_start_with_data(&blocker, block_submit_main)
	block_wait_entered(&blocker)
	gate_release(&gate)
	// Draining the first three terminals frees slots; the blocked
	// submit then enqueues and its job runs as the fourth.
	drain_until_terminals(pool, &latch, 3)
	block_wait_done(&blocker)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, blocker.err == .None, "blocked submit must succeed once space frees")
	drain_until_terminals(pool, &latch, 1)
	testing.expect(t, blocked_user.ran == 1, "blocked-submitted job must run")
}

@(test)
test_submit_block_woken_by_shutdown :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 1, 2, 8))
	gate: Gate
	_, gerr := submit(pool, gate_job, &gate)
	testing.expect(t, gerr == .None, "gate submit failed")
	gate_wait_started(&gate)
	q1, q2, blocked_user: Pub_User
	_, e1 := submit(pool, job_count, &q1)
	_, e2 := submit(pool, job_count, &q2)
	testing.expect(t, e1 == .None && e2 == .None, "filling submits failed")
	blocker := Block_Submit{
		pool = pool,
		user = &blocked_user,
		options = Submit_Options{policy = .Block},
	}
	th := thread.create_and_start_with_data(&blocker, block_submit_main)
	block_wait_entered(&blocker)
	shutdown(pool)
	block_wait_done(&blocker)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, blocker.err == .Shutting_Down, "shutdown must wake blocked submitters with Shutting_Down")
	testing.expect(t, blocked_user.ran == 0, "rejected job must never run")
	gate_release(&gate)
	drain_until_terminals(pool, &latch, 3)
	destroy(pool)
}

@(test)
test_threaded_failed_job_while_others_complete :: proc(t: ^testing.T) {
	latch: Drain_Latch
	pool := make_pool(t, threaded_test_config(&latch, 4, 16, 16))
	defer destroy(pool)
	fail_user: Fail_User
	ok_users: [4]Pub_User
	fail_id, serr := submit(pool, job_failer, &fail_user)
	testing.expect(t, serr == .None, "failer submit failed")
	for i in 0 ..< 4 {
		_, err := submit(pool, job_count, &ok_users[i])
		testing.expect(t, err == .None, "normal submit failed")
	}
	failed_seen, finished_seen := 0, 0
	for terminals := 0; terminals < 5; {
		rec := next_with_wait(pool, &latch)
		if rec.kind == .Failed && rec.job == fail_id {
			failed_seen += 1
		}
		if rec.kind == .Finished {
			finished_seen += 1
		}
		if rec.kind == .Finished || rec.kind == .Failed {
			terminals += 1
		}
		release_result(pool, rec)
	}
	testing.expect(t, failed_seen == 1, "exactly one .Failed terminal expected")
	testing.expect(t, finished_seen == 4, "all other jobs must finish")
	for u in ok_users {
		testing.expect(t, u.ran == 1, "normal threaded jobs must all run")
	}
}
