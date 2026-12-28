---
name: async-plan
description: Design of async/await for Odin tasks and later ono, with measured numbers (2026-12-28). Building started the same day.
metadata:
  type: project
---

**Goal (owner):** one slow or broken handler never blocks the others, with little memory and little CPU.
Keep it stupidly simple. The model is Tokio's; the calling style is `task.async(procedure, args...)`, `task.thread(procedure, args...)` for
heavy or blocking work, and `task.await(task)`.

**Status:** the owner said build (2026-12-28). `lib/task/stack` and `lib/task/async` (used as `import task "onaz:task/async"`)
come first, `ono` is not touched before the numbers are good. Whether the project moves to Blood depends on this result.

## Design

- Flow the owner chose (2026-12-28): the loop only takes requests and puts handlers on a ready list; any free thread
  runs the next one. After a wait the handler goes back to the ready list and any thread continues it, as in Go and Tokio.
- One handler thread per CPU thread. More bring no speed. `ono.get` still runs on the loop itself, without this hand-over.
- Open: the hand-over between threads costs time. Measure one shared list against a list per thread with stealing.
- Every task has its own stack address. Waiting tasks use no thread.
- Short wait: the stack stays. Long wait (first guess: over 10 ms): keep only the used bytes, give the pages back to
  the system, copy the bytes back to the same address later.
- A stuck handler holds only its own thread; the loop and the other threads go on. A watcher sees it and starts an
  extra thread in its place. The number of extra threads has a maximum.
- `await` in a plain `main` runs other tasks until the result is there. No `async` marking of procedures.
- ono gets separate routes (`ono.get_async`, ...). `ono.get` stays exactly as fast as today.
- Rule for users: never give another task a pointer to a local variable of a waiting task.
- Not included: limit per route, priorities, restart helper.

## Measured (i3-10100, scratch experiments)

| What | Result |
| --- | --- |
| One stack switch | 8.5 ns |
| 10,000 tasks moved between 8 threads, switch in Odin's own `asm` | 1.75 million moves, 0 wrong, about 280 ns per step with one shared lock |
| 100,000 tasks waiting 100 ms on one thread | done after 227 ms |
| Memory per waiting task, whole stack kept | 4 to 8 KB |
| Memory per waiting task, shrunk | 0.76 KB (568 bytes saved, page tables included) |
| Extra time for one shrunk wait | about 3 to 4 µs |
| Go, per waiting goroutine | 2.7 to 4.8 KB |

## Order

1. Done: a task continues on another thread. Open: the watcher that replaces a worker with a stuck task.
2. The package: `async`, `await`, `thread`, `sleep`, then the watcher, then network waits on `onaz:net/loop`.
3. Measure against Go: speed, CPU, memory.
4. Only with good numbers: `ono.get_async`.
