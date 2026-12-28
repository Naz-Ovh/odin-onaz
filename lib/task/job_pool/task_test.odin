#+build !js
package job_pool

import "base:runtime"
import "core:testing"

Wake_Counter :: struct {
	count: int,
}

wake_counter_proc :: proc "contextless" (ctx: rawptr) {
	c := cast(^Wake_Counter)ctx
	c.count += 1
}

Pub_User :: struct {
	ran:           int,
	ctx_copy:      Job_Ctx,
	has_ctx:       bool,
	pub1:          bool,
	pub2:          bool,
	progress_ok:   bool,
	saw_cancelled: bool,
	inner_ran:     int,
	inner_err:     Error,
}

test_config :: proc(wake_ctx: rawptr = nil) -> Config {
	cfg := Config{
		workers = 0,
		submit_capacity = 4,
		result_capacity = 4,
		max_result_bytes = 8,
		wake_ctx = wake_ctx,
	}
	if wake_ctx != nil {
		cfg.wake = wake_counter_proc
	}
	return cfg
}

drain_all :: proc(pool: ^Pool) {
	for {
		rec, ok := next_result(pool)
		if !ok {
			break
		}
		release_result(pool, rec)
	}
}

make_pool :: proc(t: ^testing.T, config: Config) -> ^Pool {
	pool, err := pool_make(config)
	testing.expect(t, err == .None, "pool_make failed")
	return pool
}

job_two_results :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
	user.ctx_copy = ctx^
	user.has_ctx = true
	aa: [2]u8 = {'a', 'a'}
	bb: [2]u8 = {'b', 'b'}
	user.pub1 = publish_result(ctx, &aa[0], 2)
	testing_ok := publish_progress(ctx, 250)
	user.progress_ok = testing_ok && publish_progress(ctx, 750)
	user.pub2 = publish_result(ctx, &bb[0], 2)
}

job_count :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
}

job_three_results :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
	one: [1]u8 = {'1'}
	two: [1]u8 = {'2'}
	three: [1]u8 = {'3'}
	user.pub1 = publish_result(ctx, &one[0], 1)
	user.pub2 = publish_result(ctx, &two[0], 1)
	user.progress_ok = publish_result(ctx, &three[0], 1)
}

job_self_cancel :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
	x: [1]u8 = {'x'}
	y: [1]u8 = {'y'}
	user.pub1 = publish_result(ctx, &x[0], 1)
	cancel(ctx.pool, ctx.job)
	user.saw_cancelled = cancelled(ctx)
	user.pub2 = publish_result(ctx, &y[0], 1)
	user.progress_ok = publish_progress(ctx, 100)
}

job_submit_inner :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
	_, err := submit(ctx.pool, job_count, ctx.user_data)
	user.inner_err = err
}

job_progress_only :: proc(ctx: ^Job_Ctx) {
	user := cast(^Pub_User)ctx.user_data
	user.ran += 1
	user.pub1 = publish_progress(ctx, u32(user.inner_ran))
}

@(test)
test_config_validation :: proc(t: ^testing.T) {
	base := test_config()
	bad_workers := base
	bad_workers.workers = -2
	_, err := pool_storage_size(bad_workers)
	testing.expect(t, err == .Invalid_Config, "workers < -1 must be Invalid_Config")

	threaded := base
	threaded.workers = 1
	tbytes, terr := pool_storage_size(threaded)
	testing.expect(t, terr == .None && tbytes > 0, "workers=1 must size a threaded pool")

	deflt := base
	deflt.workers = -1
	dbytes, derr := pool_storage_size(deflt)
	testing.expect(t, derr == .None && dbytes > 0, "workers=-1 must size the default pool")

	bad_ctx := base
	bad_ctx.init_context = runtime.default_context()
	_, err2 := pool_storage_size(bad_ctx)
	testing.expect(t, err2 == .None, "init_context must be accepted with the threaded executor")

	bad_cap := base
	bad_cap.submit_capacity = 0
	_, err3 := pool_storage_size(bad_cap)
	testing.expect(t, err3 == .Invalid_Config, "zero capacity must be Invalid_Config")

	huge := base
	huge.submit_capacity = max(int) / 2
	huge.result_capacity = max(int) / 2
	huge.max_result_bytes = max(int) / 2
	_, err4 := pool_storage_size(huge)
	testing.expect(t, err4 == .Bad_Size, "overflowing sizes must be Bad_Size")
}

@(test)
test_storage_exact_and_too_small :: proc(t: ^testing.T) {
	config := test_config()
	total, serr := pool_storage_size(config)
	testing.expect(t, serr == .None && total > 0, "storage size failed")
	header_span, _ := align_up_checked(size_of(Pool), align_of(Pool))
	need := total - header_span

	small, merr := make([]u8, need - 1, context.allocator)
	defer delete(small, context.allocator)
	testing.expect(t, merr == nil, "alloc small failed")
	p: Pool
	testing.expect(t, pool_init_into(&p, small, config) == .Bad_Size,
		"too-small storage must be Bad_Size")

	storage, merr2 := make([]u8, need + 16, context.allocator)
	testing.expect(t, merr2 == nil, "alloc storage failed")
	off := (16 - uintptr(raw_data(storage)) % 16) % 16
	aligned := storage[int(off):][:need]
	testing.expect(t, pool_init_into(&p, aligned, config) == .None, "init_into failed")
	testing.expect(t, int(p.slots[0].generation) == 1, "slot generations must start at 1")
	destroy(&p)
	destroy(&p)
	delete(storage, context.allocator)
}

@(test)
test_submit_pump_drain_order :: proc(t: ^testing.T) {
	pool := make_pool(t, test_config())
	defer destroy(pool)
	user: Pub_User
	id, serr := submit(pool, job_two_results, &user)
	testing.expect(t, serr == .None && id.generation != 0, "submit failed")
	n := pump(pool)
	testing.expect(t, n == 1, "pump must run exactly the queued job")
	testing.expect(t, user.ran == 1 && user.pub1 && user.pub2 && user.progress_ok,
		"job publishes failed")

	rec, ok := next_result(pool)
	testing.expect(t, ok && rec.kind == .Result && string(rec.bytes) == "aa", "first result")
	_, ok2 := next_result(pool)
	testing.expect(t, !ok2, "second next while borrowed must be false")
	release_result(pool, rec)

	rec, ok = next_result(pool)
	testing.expect(t, ok && rec.kind == .Result && string(rec.bytes) == "bb", "second result")
	release_result(pool, rec)

	rec, ok = next_result(pool)
	testing.expect(t, ok && rec.kind == .Progress && rec.permille == 750, "coalesced progress")
	release_result(pool, rec)

	rec, ok = next_result(pool)
	testing.expect(t, ok && rec.kind == .Finished && !rec.cancelled && rec.job == id, "terminal")
	release_result(pool, rec)

	_, ok = next_result(pool)
	testing.expect(t, !ok, "pool must be drained")

	fake_ctx := Job_Ctx{pool = pool, job = id, user_data = &user}
	z: [1]u8 = {'z'}
	testing.expect(t, !publish_result(&fake_ctx, &z[0], 1), "publish after finish must fail")
	testing.expect(t, !publish_progress(&fake_ctx, 1), "progress after finish must fail")
}

@(test)
test_result_ring_full_no_eviction :: proc(t: ^testing.T) {
	config := test_config()
	config.result_capacity = 2
	pool := make_pool(t, config)
	defer destroy(pool)
	user: Pub_User
	_, serr := submit(pool, job_three_results, &user)
	testing.expect(t, serr == .None, "submit failed")
	pump(pool)
	testing.expect(t, user.pub1 && user.pub2 && !user.progress_ok,
		"third publish on a full ring must fail without evicting")

	r1, ok1 := next_result(pool)
	testing.expect(t, ok1 && string(r1.bytes) == "1", "first record intact")
	release_result(pool, r1)
	r2, ok2 := next_result(pool)
	testing.expect(t, ok2 && string(r2.bytes) == "2", "second record intact")
	release_result(pool, r2)
	r3, ok3 := next_result(pool)
	testing.expect(t, ok3 && r3.kind == .Finished, "terminal after full ring")
	release_result(pool, r3)
}

@(test)
test_cancel_queued_slot_retention :: proc(t: ^testing.T) {
	config := test_config()
	config.submit_capacity = 2
	pool := make_pool(t, config)
	defer destroy(pool)
	a_user, b_user: Pub_User
	id_a, _ := submit(pool, job_count, &a_user)
	id_b, _ := submit(pool, job_count, &b_user)
	testing.expect(t, cancel(pool, id_a), "queued cancel must succeed")
	testing.expect(t, pump(pool) == 1, "only the non-cancelled job runs")
	testing.expect(t, a_user.ran == 0 && b_user.ran == 1, "cancelled job must never run")

	_, serr := submit(pool, job_count, &a_user)
	testing.expect(t, serr == .Queue_Full, "undrained terminals must hold their slots")

	r1, ok1 := next_result(pool)
	testing.expect(t, ok1 && r1.kind == .Cancelled && r1.job == id_a, "cancelled terminal first")
	release_result(pool, r1)
	r2, ok2 := next_result(pool)
	testing.expect(t, ok2 && r2.kind == .Finished && r2.job == id_b, "finished terminal second")
	release_result(pool, r2)

	id_c, serr2 := submit(pool, job_count, &a_user)
	testing.expect(t, serr2 == .None, "released slot must be reusable")
	testing.expect(t, id_c.index == id_a.index && id_c.generation == id_a.generation + 1,
		"reused slot must carry the next generation")
	testing.expect(t, !cancel(pool, id_a), "stale id must not cancel")
}

@(test)
test_cancel_running_self :: proc(t: ^testing.T) {
	pool := make_pool(t, test_config())
	defer destroy(pool)
	user: Pub_User
	id, _ := submit(pool, job_self_cancel, &user)
	pump(pool)
	testing.expect(t, user.pub1 && user.saw_cancelled && !user.pub2 && !user.progress_ok,
		"publishes after self-cancel must be rejected")

	r1, ok1 := next_result(pool)
	testing.expect(t, ok1 && r1.kind == .Result && string(r1.bytes) == "x", "pre-cancel result")
	release_result(pool, r1)
	r2, ok2 := next_result(pool)
	testing.expect(t, ok2 && r2.kind == .Finished && r2.cancelled && r2.job == id,
		"terminal must carry cancelled")
	release_result(pool, r2)
}

@(test)
test_wake_coalescing :: proc(t: ^testing.T) {
	counter: Wake_Counter
	pool := make_pool(t, test_config(&counter))
	defer destroy(pool)
	user: Pub_User
	_, serr_job_two_results := submit(pool, job_two_results, &user)
	testing.expect(t, serr_job_two_results == .None, "submit failed")
	pump(pool)
	testing.expect(t, counter.count == 1, "many publishes must coalesce to one wake")

	for {
		rec, ok := next_result(pool)
		if !ok {
			break
		}
		release_result(pool, rec)
	}
	testing.expect(t, !pool.wake_armed, "drain to empty must disarm")

	user2: Pub_User
	_, serr_job_count := submit(pool, job_count, &user2)
	testing.expect(t, serr_job_count == .None, "submit failed")
	pump(pool)
	testing.expect(t, counter.count == 2, "next batch must wake again")
	for {
		rec, ok := next_result(pool)
		if !ok {
			break
		}
		release_result(pool, rec)
	}
}

@(test)
test_pump_bounds_and_deferred :: proc(t: ^testing.T) {
	pool := make_pool(t, test_config())
	defer destroy(pool)
	user: Pub_User
	_, serr_job_submit_inner := submit(pool, job_submit_inner, &user)
	testing.expect(t, serr_job_submit_inner == .None, "submit failed")
	testing.expect(t, pump(pool) == 1, "snapshot pump runs only the entry at entry")
	testing.expect(t, user.ran == 1 && user.inner_err == .None, "inner submit must succeed")
	testing.expect(t, pump(pool, 0) == 0, "max_jobs 0 runs nothing")
	testing.expect(t, pump(pool) == 1, "deferred inner job runs on the next pump")
	drain_all(pool) // releases both terminals, freeing their slots

	users: [3]Pub_User
	for i in 0 ..< 3 {
		_, serr_job_count := submit(pool, job_count, &users[i])
		testing.expect(t, serr_job_count == .None, "submit failed")
	}
	testing.expect(t, pump(pool, 2) == 2, "max_jobs caps executed jobs")
	testing.expect(t, pump(pool, 5) == 1, "remaining job runs next")
}

@(test)
test_shutdown_then_pump_and_destroy :: proc(t: ^testing.T) {
	config := test_config()
	pool := make_pool(t, config)
	defer destroy(pool)
	user: Pub_User
	_, serr_job_count := submit(pool, job_count, &user)
	testing.expect(t, serr_job_count == .None, "submit failed")
	shutdown(pool)
	_, serr := submit(pool, job_count, &user)
	testing.expect(t, serr == .Shutting_Down, "submit after shutdown must fail")
	testing.expect(t, pump(pool) == 1 && user.ran == 1, "shutdown must not discard queued jobs")

	abandoned: Pub_User
	pool2 := make_pool(t, config)
	_, serr2 := submit(pool2, job_count, &abandoned)
	testing.expect(t, serr2 == .None, "submit failed")
	shutdown(pool2)
	destroy(pool2)
	testing.expect(t, abandoned.ran == 0, "destroy must abandon queued jobs")
}

@(test)
test_progress_fairness :: proc(t: ^testing.T) {
	pool := make_pool(t, test_config())
	defer destroy(pool)
	a_user := Pub_User{inner_ran = 100}
	b_user := Pub_User{inner_ran = 200}
	id_a, _ := submit(pool, job_progress_only, &a_user)
	id_b, _ := submit(pool, job_progress_only, &b_user)
	pump(pool)

	r1, ok1 := next_result(pool)
	testing.expect(t, ok1 && r1.kind == .Progress && r1.job == id_a && r1.permille == 100,
		"oldest progress first")
	release_result(pool, r1)
	r2, ok2 := next_result(pool)
	testing.expect(t, ok2 && r2.kind == .Progress && r2.job == id_b && r2.permille == 200,
		"second progress")
	release_result(pool, r2)
	r3, ok3 := next_result(pool)
	testing.expect(t, ok3 && r3.kind == .Finished && r3.job == id_a, "first terminal")
	release_result(pool, r3)
	r4, ok4 := next_result(pool)
	testing.expect(t, ok4 && r4.kind == .Finished && r4.job == id_b, "second terminal")
	release_result(pool, r4)
}

@(test)
test_zero_pool :: proc(t: ^testing.T) {
	pool: Pool
	_, serr := submit(&pool, job_count, nil)
	testing.expect(t, serr == .Invalid_Config, "zero pool must reject submit")
	testing.expect(t, pump(&pool) == 0, "zero pool pump")
	testing.expect(t, !cancel(&pool, {index = 0, generation = 1}), "zero pool cancel")
	_, ok := next_result(&pool)
	testing.expect(t, !ok, "zero pool next")
	shutdown(&pool)
	destroy(&pool)
}

@(test)
test_near_limit_config :: proc(t: ^testing.T) {
	cfg := test_config()
	// One section near max(int): cumulative layout arithmetic must
	// fail with Bad_Size, never wrap signed and report a small size.
	cfg.submit_capacity = int((i64(max(int)) - 128) / i64(size_of(Submit_Entry)))
	cfg.result_capacity = 1
	cfg.max_result_bytes = 0
	bytes, err := pool_storage_size(cfg)
	testing.expect(t, err == .Bad_Size && bytes == 0,
		"near-limit config must be Bad_Size, never a wrapped size")
	pool, perr := pool_make(cfg)
	testing.expect(t, perr == .Bad_Size && pool == nil, "near-limit pool_make must fail cleanly")
}

@(test)
test_misaligned_storage_rejected :: proc(t: ^testing.T) {
	config := test_config()
	total, serr := pool_storage_size(config)
	testing.expect(t, serr == .None, "storage size failed")
	header_span, _ := align_up_checked(size_of(Pool), align_of(Pool))
	need := total - header_span
	buf, merr := make([]u8, need + 17, context.allocator)
	defer delete(buf, context.allocator)
	testing.expect(t, merr == nil, "alloc failed")
	off := (16 - uintptr(raw_data(buf)) % 16) % 16
	aligned := buf[int(off):][:need+1]

	p: Pool
	testing.expect(t, pool_init_into(&p, aligned[1:], config) == .Bad_Size,
		"misaligned caller storage must be rejected in all build modes")
	testing.expect(t, pool_init_into(&p, aligned, config) == .None,
		"aligned caller storage must be accepted")
	destroy(&p)
}

@(test)
test_invalid_high_index :: proc(t: ^testing.T) {
	pool := make_pool(t, test_config())
	defer destroy(pool)
	testing.expect(t, !cancel(pool, {index = max(u32), generation = 1}),
		"index u32::MAX must be rejected before narrowing")
	testing.expect(t, !cancel(pool, {index = 0, generation = max(u32)}),
		"unknown generation must be rejected")

	fake := Job_Ctx{pool = pool, job = {index = max(u32), generation = 1}}
	z: [1]u8 = {'z'}
	testing.expect(t, !publish_result(&fake, &z[0], 1), "high-index publish must fail")
	testing.expect(t, !publish_progress(&fake, 1), "high-index progress must fail")
	testing.expect(t, !cancelled(&fake), "high-index cancelled must fail")

	// Fabricated release with a high index: no-op, no crash.
	release_result(pool, Result{kind = .Finished, job = {index = max(u32), generation = 1}, seq = 999})

	// Double release after a real drain is also a no-op.
	user: Pub_User
	id, serr := submit(pool, job_count, &user)
	testing.expect(t, serr == .None, "submit failed")
	pump(pool)
	rec, ok := next_result(pool)
	testing.expect(t, ok && rec.kind == .Finished && rec.job == id, "terminal expected")
	release_result(pool, rec)
	release_result(pool, rec)
}

Reentrant_Wake :: struct {
	pool:       ^Pool,
	count:      int,
	inner_pump: int,
	inner_next_ok: bool,
}

wake_reentrant_proc :: proc "contextless" (ctx: rawptr) {
	// Signal-only: a contextless wake cannot even call pump/next_result
	// (they need an implicit context) — that is the contract. It only
	// counts, proving publication reached it during the job.
	rw := cast(^Reentrant_Wake)ctx
	rw.count += 1
}

job_reentrant :: proc(ctx: ^Job_Ctx) {
	rw := cast(^Reentrant_Wake)ctx.user_data
	aa: [2]u8 = {'a', 'a'}
	publish_result(ctx, &aa[0], 2)
	rw.inner_pump = pump(ctx.pool)
	_, ok := next_result(ctx.pool)
	rw.inner_next_ok = ok
}

@(test)
test_reentrancy_guarded :: proc(t: ^testing.T) {
	rw: Reentrant_Wake
	config := test_config()
	config.wake = wake_reentrant_proc
	config.wake_ctx = &rw
	pool := make_pool(t, config)
	defer destroy(pool)
	rw.pool = pool

	rw.inner_pump = -1
	_, serr := submit(pool, job_reentrant, &rw)
	testing.expect(t, serr == .None, "submit failed")
	testing.expect(t, pump(pool) == 1, "outer pump must complete despite re-entrant calls")
	testing.expect(t, rw.count >= 1, "wake must have fired during the job")
	testing.expect(t, rw.inner_pump == 0, "re-entrant pump from a job must be refused")
	testing.expect(t, !rw.inner_next_ok, "re-entrant next_result from a job must be refused")
	drain_all(pool)
}
