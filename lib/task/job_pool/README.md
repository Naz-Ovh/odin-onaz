# Job pool (inline + threaded executors)

Drawings of what each call does: [`docs/code/task.md`](../../../docs/code/task.md).

A bounded, UI-independent task pool: submit jobs, run them either
inline via `pump` (`workers = 0`) or on N worker threads
(`workers > 0`, or `-1` for cores - 1), publish results and coalesced
progress back, and get one coalesced `wake` per batch. Both executors
share the same job/result/progress types, rings and contracts, and no
proc allocates after init. Design: `docs/code/onaz-task.md` in FDM.

The code of `task.submit`, `task.parallel_for` and the other pool calls. Programs use it with
`import "onaz:task"`.

## API

```odin
import "onaz:task"

config := task.Config{
	workers = 0, // 0 = inline/pump; > 0 = N workers; -1 = cores-1 (min 1)
	submit_capacity = 16, result_capacity = 64,
	max_result_bytes = 256,
	wake = my_wake_proc, wake_ctx = &state, // optional
}
pool, err := task.pool_make(config) // or pool_init_into over caller storage
defer task.destroy(pool)
```

- `pool_storage_size(config) -> (int, Error)` — aligned layout size
  including the header and internal padding (checked arithmetic).
- `pool_init_into(pool, storage, config) -> Error` — caller-storage
  form; `storage` holds everything except the `Pool` header.
- `submit(pool, job, user_data) -> (Job_Id, Error)` — never blocks;
  `.Queue_Full` / `.Shutting_Down` instead of growing. This is
  `submit_with(pool, job, user_data, Submit_Options{})`: Normal
  priority, fail fast (see priorities/backpressure below).
- `cancel(pool, id) -> bool` — queued: reserved `.Cancelled` terminal;
  running: cooperative flag.
- `pump(pool, max_jobs = -1) -> int` — inline pools only: runs queued
  jobs on the calling thread, snapshot-bounded; jobs submitted during
  a pump wait for the next one. On a threaded pool it is a no-op
  returning 0 (the workers own execution).
- Worker side (inside a job proc): `publish_result(ctx, data, size)`,
  `publish_progress(ctx, permille)`, `cancelled(ctx)`.
- Consumer side (one thread): `next_result` / `release_result` drain
  records in per-job order: results, progress, terminal last.
- `shutdown(pool)` stops accepting submits only (threaded workers
  drain the queue, then exit); `destroy(pool)` is teardown (owner
  thread only, never from a job proc, never with a borrowed `Result`
  outstanding) — it abandons queued jobs, joins every worker, then
  frees. Legal and expected after shutdown.

## Rules worth knowing

- **Caller memory.** One allocation of the layout size plus one
  maximum alignment unit (the layout includes the job-slot table —
  `submit_capacity + workers` slots — and, for threaded pools, the
  worker thread-handle table). Submit/publish/cancel/drain allocate
  nothing. Results are
  copied into a fixed arena partitioned per ring record.
  `pool_init_into` storage must be aligned to the layout's widest
  section (allocator memory is; an odd-offset subslice usually is
  not) — misalignment is rejected with `.Bad_Size` at runtime in
  every build mode, before any typed cast. `pool_make` requests a
  sufficiently aligned allocation itself and frees that exact base.
  With `workers > 0`, init also creates the `core:thread` threads via
  the context allocator, which must therefore be thread-safe.
- **Wake is signal-only.** The wake callback runs on the publisher's
  stack after the pool lock is released; it may only signal the
  consumer loop (post, write a wakeup fd, set a flag). In threaded
  pools the wake runs on a worker thread's stack. Calling
  `pump`/`next_result`/`release_result` synchronously from inside it
  is refused by the `in_pump`/`in_job_thread` guards (returns empty), and `destroy`
  from a job/wake stack is a precondition violation. Never call them
  there.
- **No eviction.** An accepted result is never overwritten or dropped;
  a full ring rejects the new publish (`false`) and the worker decides.
- **Reserved terminals.** Every job slot carries its terminal record;
  the slot (and your `user_data`) stays occupied until the terminal is
  drained and released. Undrained terminals therefore bound
  outstanding jobs — `submit` returns `.Queue_Full` when slots run out.
- **No lost wakes.** Empty-check and wake-disarm happen under the same
  mutex hold as publication; the wake proc itself is called outside
  the lock. Ten publishes wake once.
- **Reentrancy.** A job may call `submit`/`cancel`/`shutdown`. It must
  not call `pump`/`next_result`/`release_result`/`destroy`
  (debug-asserted).

## Executors and limits

- `workers`: `0` = inline/`pump` executor (the only mode on
  js/wasi/orca, where threaded configs return `.Unsupported`); `> 0` =
  that many worker threads; `-1` = default, processor cores - 1 with
  a minimum of 1. Job slots total `submit_capacity + workers`.
- Threaded workers block on a condition variable when idle (0% CPU,
  no polling) and never hold the pool lock across a job proc. Memory
  ordering is mutex-based — no atomics in the library — so lock
  release/acquire pairs are the happens-before edges; `destroy`'s
  join orders the last worker touch before the free. A running job
  always finishes cooperatively: `destroy` blocks until it returns.
- `init_context`, when set, becomes every worker thread's context
  (the worker wrapper then destroys the default temp allocator on
  exit, mirroring `core:thread`); nil leaves core's default context.
- Inline jobs run on the consumer thread via `pump` — long jobs block
  it, by design. Cross-job delivery order is unspecified; per-job
  order is guaranteed.

## Priorities, backpressure, failure and parallel_for (K2)

- **Priorities.** `submit_with(pool, job, user_data,
  Submit_Options{priority = .High})` with `Priority{Low, Normal,
  High}` (zero value Normal: plain `submit` is unchanged). Queued
  jobs run highest effective priority first, FIFO within a
  priority. Aging uses a dequeue counter, not wall time: a waiting
  job gains one effective level per `PRIORITY_AGING_DEQUEUES` (4)
  dequeues (capped at High), so Low cannot starve behind a steady
  High stream — after 8 dequeues a waited Low competes as High and
  wins FIFO ties. Selection is shared by the inline and threaded
  executors.
- **Backpressure.** `Submit_Options{policy = .Block, timeout = ...}`
  makes `submit_with` wait on a condition variable (no polling)
  until ring/slot space frees, the pool shuts down
  (`.Shutting_Down`), or the deadline expires (`.Queue_Full`).
  `timeout = 0` waits until space or shutdown. The default
  `Fail_Fast` never blocks, so a UI thread on the default path can
  never block here; `Block` is per-call opt-in and the caller owns
  the deadline. On an inline pool nobody frees space while the
  consumer waits, so `Block` there simply expires by timeout.
- **Failure.** A job that hits an expected failure calls
  `fail_job(ctx)` (check with `job_failed(ctx)`) instead of
  asserting: later publishes are rejected and its terminal record
  is the new `.Failed` kind; other jobs and workers are unaffected.
  Odin assertions cannot be caught and resumed (the failure proc
  returns `!` and traps), so `job_assertion_failure_proc` is an
  opt-in `init_context` handler that marks the asserting job
  `.Failed` (best-effort) and then chains to the default trapping
  handler — attributed and loud, not silent. Details in
  `failure.odin` and `docs/code/onaz-task.md` section 10.
- **parallel_for.** `parallel_for(pool, count, work, data) -> Error`
  runs `work(start, end, data)` over balanced chunks covering
  `[0, count)` exactly once (chunk count = workers, 1 inline,
  max 64) and returns only after every chunk returned, waiting on
  a mutex+cond latch (no busy-wait). Chunks run as ordinary jobs
  with no pool lock held, so `work` must keep its per-range state
  disjoint (shared state is the caller's synchronisation). Chunk
  `.Finished` terminals stay queued for the consumer to drain like
  any job's — drain them or slots stay occupied. Calling it from
  inside a job proc returns `.Invalid_Config`. It allocates
  nothing. Natural use: canvas row-band tiles
  (`onaz:gfx/canvas` `canvas_split_row_bands`, example in
  `gfx/canvas/tile_parallel_test/`).
- Memory budget is the storage formula above (measure with
  `pool_storage_size`); RSS/CPU numbers land with the stage-4
  measurement gate, not estimated here.

## Imports and backends

Imports: `base:runtime`, `core:mem`, `core:sync`, `core:thread`,
`core:time` (Block submit deadlines), and
`core:os` (default worker count, desktop helper file only). The wake
handle still belongs to the caller's platform backend. Linux,
Windows and macOS run both executors; WASM (`js_wasm32`) runs inline
only (threaded configs are `.Unsupported`); threaded tests are
desktop-only by build tag.

## Tests

`odin test . -collection:onaz=../..` from this directory with
the house vet flags and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`:
config/storage exactness, ordering, back-pressure without eviction,
queued-cancel slot retention and generation reuse, self-cancellation,
wake coalescing, pump bounds, shutdown/destroy, progress fairness,
zero pool, plus the K2 suites (`priority_test.odin`,
`parallel_for_test.odin`: priority order and aging, fail-fast and
Block deadline/shutdown-wake policies, `.Failed` terminals inline
and threaded, assertion-handler marking, parallel_for covering
every index exactly once), deterministic threaded lost-wake
interleavings (disarm-wins and publish-wins), and the stage-2
threaded suite:
1000 jobs across 4 workers exactly-once, cancel-queued vs
cancel-running, shutdown-drain then destroy, destroy abandoning
queued jobs, default worker count, and threaded `pool_init_into`.
