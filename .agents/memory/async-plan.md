---
name: async-plan
description: Design of async/await for Odin tasks and later ono, with measured numbers (2026-12-28). Building started the same day.
metadata:
  type: project
---

**Goal (owner):** a waiting handler never blocks the others, with little memory and little CPU.
Keep it stupidly simple. The model is Tokio's; the calling style is `task.async(procedure, args...)`, `task.thread(procedure, args...)` for
heavy or blocking work, and `task.await(task)`.

**Status (2026-12-28):** `lib/task/stack`, `lib/task/async` (programs use both through `import "onaz:task"`, which only exports names; the older job pool is in `lib/task/job_pool`) and `tools/bench_async` are on
`main`. The numbers below are good, so `ono.get_async` is being built. `ono.get` runs on the loop with no async cost and is the default.
Open question to the owner: remove `ono.get_blocking` and its sisters once `get_async` has proven itself.

## Design

- Flow the owner chose (2026-12-28): the loop only takes requests and puts handlers on a ready list; any free thread
  runs the next one. After a wait the handler goes back to the ready list and any thread continues it, as in Go and Tokio.
- One handler thread per CPU thread. More bring no speed. `ono.get` still runs on the loop itself, without this hand-over.
- Open: the hand-over between threads costs time. Measure one shared list against a list per thread with stealing.
- Every task has its own stack address. Waiting tasks use no thread.
- Short wait: the stack stays. Long wait (first guess: over 10 ms): keep only the used bytes, give the pages back to
  the system, copy the bytes back to the same address later.
- No watcher (owner, 2026-12-28): a stuck task stays stuck and keeps its thread. Writing code that does not get stuck is
  the user's job. The docs must say it: heavy or blocking work belongs in `task.thread`.
- `await` in a plain `main` runs other tasks until the result is there. No `async` marking of procedures.
- ono gets separate routes (`ono.get_async`, ...). `ono.get` stays exactly as fast as today.
- Rule for users: never give another task a pointer to a local variable of a waiting task.
- Not included: watcher, limit per route, priorities, restart helper.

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

## Against Go (same PC, median of 3, all 8 threads)

| Case | Odin time / CPU / memory | Go time / CPU / memory |
| --- | --- | --- |
| Start 2 million tasks | 0.24 s / 0.70 s / 3 MB | 0.75 s / 1.31 s / 11 MB |
| 1 million yields | 0.013 s / 0.07 s / 7 MB | 0.160 s / 1.16 s / 5 MB |
| Tree of 524,287 tasks | 0.08 s / 0.49 s / 153 MB | 0.17 s / 1.03 s / 100 MB |
| 100,000 tasks sleep 1 s | 1.11 s / 1.02 s / 100 MB | 1.16 s / 0.53 s / 278 MB |
| The same with formatting | 1.16 s / 1.35 s / 120 MB | 1.25 s / 1.19 s / 482 MB |
| 64 heavy parts | 0.27 s / 1.97 s | 0.28 s / 1.96 s |

Still behind Go: CPU time of many sleeping tasks on all threads, memory of a big tree, and one stuck task with a single worker
stops everything (by design).

Lessons: a system call per task costs more than the whole scheduler, so memory calls are grouped. A searching worker that looks at a
busy one too early slows it down: a pause of 2 µs before the first look made groups of 1,000 tasks 25% faster. Single benchmark runs
lie by up to 5% through code layout alone: compare old and new alternately, with the release flags.

Tried on 2026-12-28 to lower the CPU of 100,000 sleeping tasks (1.01 to 0.85 s) and refused, because small programs would pay for it:
one shared allocation for 32 saved stacks (one long sleeper keeps all 32 in memory), touching all 64 stacks of a new slab
(256 KB for a program with one task, and a crash on Windows, where a stack is committed at first use), and dropping only the top
pages of a stack (pages of one deep call stay in memory). What is left is kernel work: giving pages back and guard pages.

## Routes in ono (one server core, a handler that never waits, 64 connections)

| Route | Requests per second | CPU per request |
| --- | --- | --- |
| `ono.get` | 259,722 | 3.9 µs |
| `ono.get_async` | 168,145 | 9.0 µs |
| `ono.get_blocking` | 136,178 | 11.4 µs |

`ono.get` before and after `get_async`: 257,770 and 257,160 (best of 20 rounds), which is noise.

## Order

1. Done: tasks, stacks, scheduler, benchmarks against Go.
2. Done: `Options.own_threads` and the routes `ono.get_async`, `post_async`, ... Example: `examples/async_report`.
3. Next, needs the owner's yes: network waits on `onaz:net/loop`, so a handler can wait for a socket like for a sleep.
4. Never run: Windows, macOS and ARM versions are only compile-checked.
