#+build !js
package job_pool

// K2 deterministic tests (inline executor): priority order with
// FIFO inside a class, dequeue-clock aging against starvation,
// full-queue policies, and Failed terminals. Threaded variants
// live in parallel_for_test.odin.

import sync "core:sync"
import "core:testing"
import "core:time"

Order_Log :: struct {
	mu:    sync.Mutex,
	items: [32]int,
	count: int,
}

Order_User :: struct {
	log:   ^Order_Log,
	index: int,
	ran:   int,
}

job_record_order :: proc(ctx: ^Job_Ctx) {
	user := cast(^Order_User)ctx.user_data
	user.ran += 1
	sync.mutex_lock(&user.log.mu)
	user.log.items[user.log.count] = user.index
	user.log.count += 1
	sync.mutex_unlock(&user.log.mu)
}

order_matches :: proc(log: ^Order_Log, want: []int) -> bool {
	if log.count != len(want) {
		return false
	}
	for i in 0 ..< len(want) {
		if log.items[i] != want[i] {
			return false
		}
	}
	return true
}

prio_config :: proc(submit_cap, result_cap: int) -> Config {
	cfg := test_config()
	cfg.submit_capacity = submit_cap
	cfg.result_capacity = result_cap
	return cfg
}

@(test)
test_priority_order_fifo_within_class :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(16, 16))
	defer destroy(pool)
	log: Order_Log
	users: [6]Order_User
	priorities := [6]Priority{.Low, .Normal, .High, .Low, .Normal, .High}
	for i in 0 ..< 6 {
		users[i] = Order_User{log = &log, index = i}
		_, serr := submit_with(pool, job_record_order, &users[i], Submit_Options{priority = priorities[i]})
		testing.expect(t, serr == .None, "priority submit failed")
	}
	testing.expect(t, pump(pool) == 6, "pump must run all six jobs")
	want := [6]int{2, 5, 1, 4, 0, 3}
	testing.expect(t, order_matches(&log, want[:]), "priority order with FIFO inside each class")
	drain_all(pool)
}

@(test)
test_priority_aging_prevents_low_starvation :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(16, 16))
	defer destroy(pool)
	log: Order_Log
	users: [11]Order_User
	users[0] = Order_User{log = &log, index = 0}
	_, serr0 := submit_with(pool, job_record_order, &users[0], Submit_Options{priority = .Low})
	testing.expect(t, serr0 == .None, "low submit failed")
	for i in 1 ..< 11 {
		users[i] = Order_User{log = &log, index = i}
		_, serr := submit_with(pool, job_record_order, &users[i], Submit_Options{priority = .High})
		testing.expect(t, serr == .None, "high submit failed")
	}
	testing.expect(t, pump(pool) == 11, "pump must run all eleven jobs")
	want := [11]int{1, 2, 3, 4, 5, 6, 7, 8, 0, 9, 10}
	testing.expect(t, order_matches(&log, want[:]), "aged Low must beat the tail of the High stream")
	drain_all(pool)
}

@(test)
test_submit_full_fail_fast_default :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(1, 4))
	defer destroy(pool)
	a_user := Pub_User{}
	b_user := Pub_User{}
	_, serr_a := submit(pool, job_count, &a_user)
	testing.expect(t, serr_a == .None, "first submit must fit")
	_, serr_b := submit(pool, job_count, &b_user)
	testing.expect(t, serr_b == .Queue_Full, "default policy must fail fast on a full ring")
	_, serr_c := submit_with(pool, job_count, &b_user, Submit_Options{priority = .High})
	testing.expect(t, serr_c == .Queue_Full, "explicit Fail_Fast must also fail fast")
	testing.expect(t, pump(pool) == 1, "only the queued job runs")
	testing.expect(t, a_user.ran == 1 && b_user.ran == 0, "rejected jobs must never run")
	drain_all(pool)
}

@(test)
test_submit_block_times_out_when_full :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(1, 4))
	defer destroy(pool)
	a_user := Pub_User{}
	b_user := Pub_User{}
	_, serr_a := submit(pool, job_count, &a_user)
	testing.expect(t, serr_a == .None, "first submit must fit")
	start := time.now()
	_, serr := submit_with(pool, job_count, &b_user, Submit_Options{
		policy = .Block,
		timeout = 60 * time.Millisecond,
	})
	elapsed := time.since(start)
	testing.expect(t, serr == .Queue_Full, "expired Block submit must report Queue_Full")
	testing.expect(t, elapsed >= 30 * time.Millisecond, "Block submit must wait out its deadline")
	testing.expect(t, pump(pool) == 1 && a_user.ran == 1 && b_user.ran == 0,
		"timed-out submit must not enqueue")
	drain_all(pool)
}

Fail_User :: struct {
	ran:        int,
	published:  bool,
	after_fail: bool,
	saw_failed: bool,
	fail_ok:    bool,
}

job_failer :: proc(ctx: ^Job_Ctx) {
	user := cast(^Fail_User)ctx.user_data
	user.ran += 1
	x: [1]u8 = {'x'}
	user.published = publish_result(ctx, &x[0], 1)
	user.fail_ok = fail_job(ctx)
	user.saw_failed = job_failed(ctx)
	user.after_fail = publish_result(ctx, &x[0], 1)
}

@(test)
test_failed_job_terminal_others_complete :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(4, 4))
	defer destroy(pool)
	fail_user: Fail_User
	ok_user: Pub_User
	fail_id, serr1 := submit(pool, job_failer, &fail_user)
	testing.expect(t, serr1 == .None, "failer submit failed")
	ok_id, serr2 := submit(pool, job_count, &ok_user)
	testing.expect(t, serr2 == .None, "normal submit failed")
	testing.expect(t, pump(pool) == 2, "both jobs must run")
	testing.expect(t, fail_user.fail_ok && fail_user.saw_failed && fail_user.published && !fail_user.after_fail,
		"fail_job must mark the job and reject later publishes")
	testing.expect(t, ok_user.ran == 1, "the other job must complete normally")

	rec, ok := next_result(pool)
	testing.expect(t, ok && rec.kind == .Result && string(rec.bytes) == "x",
		"publish before failure must still be delivered")
	release_result(pool, rec)
	saw_failed, saw_finished := false, false
	for {
		r, rok := next_result(pool)
		if !rok {
			break
		}
		if r.kind == .Failed && r.job == fail_id {
			saw_failed = true
		}
		if r.kind == .Finished && r.job == ok_id {
			saw_finished = true
			testing.expect(t, !r.cancelled, "normal terminal must not be cancelled")
		}
		release_result(pool, r)
	}
	testing.expect(t, saw_failed, "failed job must end with a .Failed terminal")
	testing.expect(t, saw_finished, "other job must end .Finished")

	fake := Job_Ctx{pool = pool, job = fail_id, user_data = &fail_user}
	testing.expect(t, !fail_job(&fake), "fail_job after finish must fail")
	testing.expect(t, !fail_job(nil), "fail_job on nil ctx must fail")
}

@(test)
test_assertion_handler_marks_running_job_failed :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(4, 4))
	defer destroy(pool)
	user: Pub_User
	id, serr := submit(pool, job_count, &user)
	testing.expect(t, serr == .None, "submit failed")
	sync.mutex_lock(&pool.mu)
	pool.slots[id.index].state = .Running
	sync.mutex_unlock(&pool.mu)
	current_job = Job_Ctx{pool = pool, job = id, user_data = &user}
	current_job_valid = true
	mark_current_job_failed()
	current_job_valid = false
	current_job = {}
	sync.mutex_lock(&pool.mu)
	marked := pool.slots[id.index].failed
	pool.slots[id.index].state = .Queued
	sync.mutex_unlock(&pool.mu)
	testing.expect(t, marked, "handler marking must flag the running job")

	testing.expect(t, pump(pool) == 1, "marked job must still run via pump")
	rec, ok := next_result(pool)
	testing.expect(t, ok && rec.kind == .Failed && rec.job == id,
		"marked job must terminate .Failed, not .Finished")
	release_result(pool, rec)
}

Submit_High_User :: struct {
	log:      ^Order_Log,
	index:    int,
	inner:    ^Order_User,
	sub_err:  Error,
}

job_submits_high :: proc(ctx: ^Job_Ctx) {
	user := cast(^Submit_High_User)ctx.user_data
	sync.mutex_lock(&user.log.mu)
	user.log.items[user.log.count] = user.index
	user.log.count += 1
	sync.mutex_unlock(&user.log.mu)
	_, serr := submit_with(ctx.pool, job_record_order, user.inner, Submit_Options{priority = .High})
	user.sub_err = serr
}

@(test)
test_pump_snapshot_newborn_high_waits :: proc(t: ^testing.T) {
	pool := make_pool(t, prio_config(8, 8))
	defer destroy(pool)
	log: Order_Log
	inner := Order_User{log = &log, index = 2}
	first := Submit_High_User{log = &log, index = 0, inner = &inner}
	second := Order_User{log = &log, index = 1}
	_, serr1 := submit_with(pool, job_submits_high, &first, Submit_Options{priority = .Low})
	_, serr2 := submit_with(pool, job_record_order, &second, Submit_Options{priority = .Low})
	testing.expect(t, serr1 == .None && serr2 == .None, "snapshot submits failed")
	testing.expect(t, pump(pool) == 2, "pump must run exactly its snapshot")
	testing.expect(t, first.sub_err == .None, "inner submit during pump must succeed")
	want1 := [2]int{0, 1}
	testing.expect(t, order_matches(&log, want1[:]), "newborn High must not jump the snapshot")
	testing.expect(t, pump(pool) == 1, "newborn runs on the next pump")
	want2 := [3]int{0, 1, 2}
	testing.expect(t, order_matches(&log, want2[:]), "newborn High runs after the snapshot")
	drain_all(pool)
}
