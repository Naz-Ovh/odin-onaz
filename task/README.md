# onaz:task — inline task pool (stage 1)

A bounded, UI-independent task pool: submit jobs, run them inline via
`pump`, publish results and coalesced progress back, and get one
coalesced `wake` per batch. No threads, no OS APIs, no hidden
allocations in stage 1 — the threaded executor (stage 2) joins behind
this same contract. Design: `docs/code/onaz-task.md` in FDM.

Build with `-collection:onaz=packages/onaz`, then `import "onaz:task"`.

## API

```odin
import task "onaz:task"

config := task.Config{
	workers = 0, submit_capacity = 16, result_capacity = 64,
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
- `pump(pool, max_jobs = -1) -> int` — runs queued jobs on the calling
  thread, snapshot-bounded; jobs submitted during a pump wait for the
  next one.
- Worker side (inside a job proc): `publish_result(ctx, data, size)`,
  `publish_progress(ctx, permille)`, `cancelled(ctx)`.
- Consumer side (one thread): `next_result` / `release_result` drain
  records in per-job order: results, progress, terminal last.
- `shutdown(pool)` stops accepting submits only; `destroy(pool)` is
  teardown (owner thread only, never from a job proc, never with a
  borrowed `Result` outstanding) — legal and expected after shutdown.

## Rules worth knowing

- **Caller memory.** One allocation of the layout size plus one
  maximum alignment unit. Submit/publish/cancel/drain allocate nothing. Results are
  copied into a fixed arena partitioned per ring record.
  `pool_init_into` storage must be aligned to the layout's widest
  section (allocator memory is; an odd-offset subslice usually is
  not) — misalignment is rejected with `.Bad_Size` at runtime in
  every build mode, before any typed cast. `pool_make` requests a
  sufficiently aligned allocation itself and frees that exact base.
- **Wake is signal-only.** The wake callback runs on the publisher's
  stack after the pool lock is released; it may only signal the
  consumer loop (post, write a wakeup fd, set a flag). Calling
  `pump`/`next_result`/`release_result` synchronously from inside it
  is refused by the `in_pump` guard (returns empty), and `destroy`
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

## Stage 1 limits (deliberate)

- `workers != 0` returns `.Unsupported`; `init_context` must be nil.
  Both are stage-2 surface, kept in `Config` from day one.
- Jobs run on the consumer thread via `pump` — long jobs block it, by
  design. Cross-job delivery order is unspecified; per-job order is
  guaranteed.
- Memory budget is the storage formula above (measure with
  `pool_storage_size`); RSS/CPU numbers land with the stage-4
  measurement gate, not estimated here.

## Imports and backends

Imports: `base:runtime`, `core:mem`, `core:sync` only. No OS backend
files in stage 1 (the wake handle belongs to the caller's platform
backend). Linux, Windows, macOS and WASM (`js_wasm32`) all run the
inline executor; threaded tests are desktop-only by build tag.

## Tests

`odin test . -collection:onaz=packages/onaz` from this directory with
the house vet flags and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`:
config/storage exactness, ordering, back-pressure without eviction,
queued-cancel slot retention and generation reuse, self-cancellation,
wake coalescing, pump bounds, shutdown/destroy, progress fairness,
zero pool, plus deterministic threaded lost-wake interleavings
(disarm-wins and publish-wins).
