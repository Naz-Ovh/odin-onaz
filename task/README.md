# onaz:task — task pool (inline + threaded executors)

A bounded, UI-independent task pool: submit jobs, run them either
inline via `pump` (`workers = 0`) or on N worker threads
(`workers > 0`, or `-1` for cores - 1), publish results and coalesced
progress back, and get one coalesced `wake` per batch. Both executors
share the same job/result/progress types, rings and contracts, and no
proc allocates after init. Design: `docs/code/onaz-task.md` in FDM.

Build with `-collection:onaz=packages/onaz`, then `import "onaz:task"`.

## API

```odin
import task "onaz:task"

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
  `.Queue_Full` / `.Shutting_Down` instead of growing.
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
- Memory budget is the storage formula above (measure with
  `pool_storage_size`); RSS/CPU numbers land with the stage-4
  measurement gate, not estimated here.

## Imports and backends

Imports: `base:runtime`, `core:mem`, `core:sync`, `core:thread`, and
`core:os` (default worker count, desktop helper file only). The wake
handle still belongs to the caller's platform backend. Linux,
Windows and macOS run both executors; WASM (`js_wasm32`) runs inline
only (threaded configs are `.Unsupported`); threaded tests are
desktop-only by build tag.

## Tests

`odin test . -collection:onaz=packages/onaz` from this directory with
the house vet flags and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`:
config/storage exactness, ordering, back-pressure without eviction,
queued-cancel slot retention and generation reuse, self-cancellation,
wake coalescing, pump bounds, shutdown/destroy, progress fairness,
zero pool, plus deterministic threaded lost-wake interleavings
(disarm-wins and publish-wins), and the stage-2 threaded suite:
1000 jobs across 4 workers exactly-once, cancel-queued vs
cancel-running, shutdown-drain then destroy, destroy abandoning
queued jobs, default worker count, and threaded `pool_init_into`.
