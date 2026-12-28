#+build linux, windows, darwin
package job_pool

// Deterministic lost-wake interleavings (design section 6, tests 5a/5b).
// Desktop-only: these drive a real publisher thread against the pool
// mutex. The 32-bit/wasm builds of the package proper are unaffected.

import sync "core:sync"
import "core:testing"
import "core:thread"

Latch :: struct {
	mu:        sync.Mutex,
	cond:      sync.Cond,
	attempting: bool,
	done:      bool,
}

Pub_Wait :: struct {
	ctx:     Job_Ctx,
	payload: [2]u8,
	ok:      bool,
	latch:   ^Latch,
}

publisher_thread :: proc(data: rawptr) {
	pw := cast(^Pub_Wait)data
	sync.mutex_lock(&pw.latch.mu)
	pw.latch.attempting = true
	sync.cond_signal(&pw.latch.cond)
	sync.mutex_unlock(&pw.latch.mu)

	pw.ok = publish_result(&pw.ctx, &pw.payload[0], 2)

	sync.mutex_lock(&pw.latch.mu)
	pw.latch.done = true
	sync.cond_signal(&pw.latch.cond)
	sync.mutex_unlock(&pw.latch.mu)
}

latch_wait_attempting :: proc(l: ^Latch) {
	sync.mutex_lock(&l.mu)
	defer sync.mutex_unlock(&l.mu)
	for !l.attempting {
		sync.cond_wait(&l.cond, &l.mu)
	}
}

latch_wait_done :: proc(l: ^Latch) {
	sync.mutex_lock(&l.mu)
	defer sync.mutex_unlock(&l.mu)
	for !l.done {
		sync.cond_wait(&l.cond, &l.mu)
	}
}

// setup_running_slot submits a job and flips its slot to Running
// in-package, so a fabricated Job_Ctx can publish from a test thread
// exactly as a stage-2 worker would.
setup_running_slot :: proc(t: ^testing.T, pool: ^Pool) -> (ctx: Job_Ctx, id: Job_Id) {
	sid, serr := submit(pool, job_count, nil)
	testing.expect(t, serr == .None, "setup submit failed")
	sync.mutex_lock(&pool.mu)
	pool.slots[sid.index].state = .Running
	sync.mutex_unlock(&pool.mu)
	return {pool = pool, job = sid}, sid
}

@(test)
test_lost_wake_disarm_wins :: proc(t: ^testing.T) {
	counter: Wake_Counter
	pool := make_pool(t, test_config(&counter))
	defer destroy(pool)
	ctx, _ := setup_running_slot(t, pool)

	latch: Latch
	pw, pw_err := new(Pub_Wait, context.allocator)
	testing.expect(t, pw_err == nil, "alloc Pub_Wait failed")
	defer free(pw, context.allocator)
	pw.ctx = ctx
	pw.payload = {'x', 'y'}
	pw.latch = &latch

	// Consumer holds the pool mutex across the whole attempt window:
	// the publish cannot interleave between empty-check and disarm.
	sync.mutex_lock(&pool.mu)
	th := thread.create_and_start_with_data(pw, publisher_thread)
	latch_wait_attempting(&latch)
	_, ok := next_result_locked(pool)
	testing.expect(t, !ok && !pool.wake_armed,
		"empty drain must disarm in the same mutex hold")
	sync.mutex_unlock(&pool.mu)

	thread.join(th)
	thread.destroy(th)
	testing.expect(t, pw.ok, "blocked publish must succeed after unlock")
	testing.expect(t, counter.count == 1, "publish after disarm must re-wake exactly once")

	got, gok := next_result(pool)
	testing.expect(t, gok && got.kind == .Result && string(got.bytes) == "xy",
		"no record may be stranded after disarm")
	release_result(pool, got)
}

@(test)
test_lost_wake_publish_wins :: proc(t: ^testing.T) {
	counter: Wake_Counter
	pool := make_pool(t, test_config(&counter))
	defer destroy(pool)
	ctx, _ := setup_running_slot(t, pool)

	latch: Latch
	pw, pw_err := new(Pub_Wait, context.allocator)
	testing.expect(t, pw_err == nil, "alloc Pub_Wait failed")
	defer free(pw, context.allocator)
	pw.ctx = ctx
	pw.payload = {'x', 'y'}
	pw.latch = &latch

	th := thread.create_and_start_with_data(pw, publisher_thread)
	latch_wait_done(&latch)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, pw.ok, "publish must succeed")
	testing.expect(t, counter.count == 1, "one publish wakes once")
	testing.expect(t, pool.wake_armed, "armed until a drain observes empty")

	got, gok := next_result(pool)
	testing.expect(t, gok && got.kind == .Result && string(got.bytes) == "xy",
		"consumer must see the record in the same drain")
	release_result(pool, got)

	_, ok := next_result(pool)
	testing.expect(t, !ok && !pool.wake_armed, "empty drain disarms")
}