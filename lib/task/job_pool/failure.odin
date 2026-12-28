package job_pool

// Job failure reporting (K2): an explicit cooperative path
// (fail_job) plus the assertion-handler path (job_assertion_failure_proc).
// What Odin allows, stated plainly:
//   - There is no exception unwinding or catch in core:/base: Odin
//     assertions and panic() call context.assertion_failure_proc,
//     whose type returns ! (never) — see base/runtime/core.odin
//     (Assertion_Failure_Proc) and default_assertion_failure_proc,
//     which prints and traps. A handler therefore cannot resume the
//     asserting job or its caller; anyone who installs a handler
//     that returns would violate the ! contract.
//   - So a true assert() inside a job still terminates the process
//     via the default handler. job_assertion_failure_proc makes
//     that loud and attributable instead of silent: it marks the
//     running job Failed (terminal kind .Failed, slot freed on
//     drain like any terminal) and fires the pool wake, then chains
//     to the default handler. The mark is best-effort only (see
//     mark_current_job_failed) — the trap is the contract.
//   - Jobs that need isolation must not assert on expected failure
//     paths: call fail_job(ctx) (or return early). That path is
//     fully isolated: the job ends .Failed, other workers and jobs
//     are unaffected, and every other job completes normally.
// The marking below is mutex-ordered (pool.mu release/acquire), no
// atomics: the handler try-locks pool.mu, never blocks on it, and
// never holds it across the chain to the default handler.

import "base:runtime"
import sync "core:sync"

// fail_job marks the calling job Failed. Callable only from inside
// the job proc itself (via its ^Job_Ctx, while Running). After the
// call, publish_result/publish_progress are rejected (like after a
// cancel request) and the terminal record written when the proc
// returns has kind .Failed instead of .Finished. Returns false —
// changing nothing — for a stale, finished or fabricated ctx.
// Takes pool.mu briefly; never held across user code.
fail_job :: proc(ctx: ^Job_Ctx) -> bool {
	if ctx == nil || !pool_live(ctx.pool) {
		return false
	}
	pool := ctx.pool
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	slot, ok := slot_of(pool, ctx)
	if !ok {
		return false
	}
	slot.failed = true
	return true
}

// job_failed reports whether the calling job has been marked
// Failed (by fail_job or by the assertion handler). Briefly takes
// pool.mu; call it like cancelled(ctx).
job_failed :: proc(ctx: ^Job_Ctx) -> bool {
	if ctx == nil || !pool_live(ctx.pool) {
		return false
	}
	pool := ctx.pool
	sync.mutex_lock(&pool.mu)
	defer sync.mutex_unlock(&pool.mu)
	slot, ok := slot_of(pool, ctx)
	return ok && slot.failed
}

// mark_current_job_failed flags the job running on this thread, if
// any. Best-effort by design: it try-locks pool.mu so an assertion
// fired while pool.mu is held on this thread (an internal library
// invariant, not a job's) skips the mark instead of deadlocking;
// the subsequent trap still terminates loudly.
@(private)
mark_current_job_failed :: proc() {
	if !current_job_valid {
		return
	}
	pool := current_job.pool
	if pool == nil || !pool_live(pool) {
		return
	}
	if !sync.mutex_try_lock(&pool.mu) {
		return
	}
	slot, ok := slot_of(pool, &current_job)
	fire := false
	if ok && !slot.failed {
		slot.failed = true
		fire = arm_wake_locked(pool)
	}
	sync.mutex_unlock(&pool.mu)
	fire_wake(pool, fire)
}

// job_assertion_failure_proc is an opt-in context.assertion_failure_proc
// for worker contexts: install it by building the pool's
// init_context with this proc (see README). It marks the asserting
// job Failed on a best-effort basis, then chains to
// runtime.default_assertion_failure_proc, which prints the failure
// and traps — Odin assertions cannot be resumed (see file header).
// Do not install it expecting asserting jobs to be survivable;
// install it so the failure is attributed to a job, not silent.
job_assertion_failure_proc :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	mark_current_job_failed()
	runtime.default_assertion_failure_proc(prefix, message, loc)
}
