# onaz:task/async

Light tasks run on worker threads and step aside while they wait, so their
worker runs other tasks. Heavy or blocking work runs on a separate thread
pool. One global runtime serves the whole program.

Drawings of what each call does: [`docs/code/task.md`](../../../docs/code/task.md).

```odin
package main
import "core:fmt"
import "onaz:task"
add_one :: proc(x: int) -> int {
	return x + 1
}
main :: proc() {
	task.start(task.Options{workers = 2})
	defer task.stop()
	a := task.async(add_one, 41)
	b := task.thread(add_one, 1)
	fmt.println(task.await(a) + task.await(b))
}
```

## Procedures

- `start(options)` starts the runtime. The calling thread becomes worker 0.
  If the runtime is already running, `start` does nothing and returns
  `true`. It returns `false` for bad options or when needed memory cannot
  be got. The first `async` or `thread` call starts the runtime with
  default options if `start` was not called.
- `stop()` waits until every task has ended, then ends the extra worker
  threads and the blocking pool and frees the runtime. Task handles are
  not valid after `stop`. Start again with `start` to use the runtime
  again. If the runtime is not running, `stop` does nothing. Do not race
  `stop` with a spawn, an `await` or a `detach` on another thread.
- `async(f, args...)` starts a light task, for a procedure with 0 to 6
  arguments, with or without a result. It returns `Task(R)`, or
  `Task(None)` when the procedure has no result. If the task cannot be
  created, the procedure runs at once on the calling thread and `await`
  returns its result.
- `thread(f, args...)` is the same set of procedures for blocking work.
  The procedure runs on a blocking-pool thread, not on a light worker.
- `await(t)` waits for the task to end and returns its result. It is the
  one use of `t`.
- `detach(t)` gives up the result. It is the other one use of `t`. A
  detached task still ends before `stop` returns.
- `try_detach(f, data)` (only in `onaz:task/async`) starts a task that nobody awaits, for event loops.
  `async` runs `f` in the caller when there is no memory for a task;
  `try_detach` never does and returns false instead.
- `runs_alone()` (only in `onaz:task/async`) tells whether tasks run while the thread that called
  `start` never waits in this package. It is false for a runtime whose only
  worker is that thread.
- `sleep(d)` waits in a light task without holding its worker. On the
  starting thread it waits while that thread runs ready light tasks. On a
  plain thread it blocks that thread.
- `yield()` puts a light task at the back of its worker's ready ring, so
  other ready tasks can run first. Outside a task it yields the
  operating-system thread.

## Options

- `workers` is the most light workers, counting the starting thread. Zero
  means one per processor thread, and at least 2.
- `max_threads` is the most blocking-pool threads. Zero means the
  `work_pool` default.
- `stack_size` is the address range of each light-task stack. Zero means
  the `task/stack` default. A smaller value is raised to 16 KB.
- `shrink_after` says how long a sleeping task may wait before its stack is
  offered for shrinking. Zero means 10 ms. Negative turns it off.
- `own_threads` is for programs whose threads never wait in this package,
  such as servers. The calling thread does not become a worker: worker 0
  gets a thread of its own. Then `stop` may be called from any thread that
  is not a worker, and also from another one than `start`. If two threads
  call `stop`, the second waits until the first is done.

## Rules for users

- Use each task exactly once: `await` it or `detach` it. Never both, never
  twice, and do not just drop the handle.
- Put heavy or blocking work in `task.thread`. Use `async` for light work
  that yields, sleeps or awaits.
- A stuck light task keeps its worker thread. Other workers keep running,
  and no other worker can move that task. `stop` waits for it, so ending
  stuck work is your job.
- Never give another task a pointer to a local of a waiting task. The
  other task can run while the first task waits, and can then use that
  local at a time you did not plan. Keep shared state in memory that lives
  outside task stacks.
- What the temporary allocator holds ends with the task. A task gets its
  own `context.temp_allocator`, and that memory is freed when the task
  ends. Do not return a pointer to it.
- Call `start` and `stop` on the same thread. That thread is worker 0.
  This does not hold with `own_threads`.
- With `workers = 1`, light tasks run only while that thread waits in
  `await`, `sleep` or `stop`.
- A task inherits the caller's context, beyond its own temporary
  allocator. That context must stay usable until the task is cleaned up
  with `await` or `detach`.
- A change of the floating-point rounding mode belongs to the thread, not to
  the task. Set it back before the task waits.
- A panic in a task ends the program, as in the rest of Odin.

## How it works

- Each light task is one box with its header, arguments and result, plus
  its own stack. Each `thread` task is one box on the blocking pool.
  Extra light workers start on demand, up to `workers`.
- Each worker has a fast slot and a ring of ready tasks. Workers steal
  ring tasks from each other. Tasks sent from plain threads, and tasks
  spilled from a full ring, use a shared list.
- A task that yields, sleeps or awaits only notes what it wants and
  switches back to its worker. Only then does the worker publish the
  task: on a ring, on the shared list, on the timer, or as a waiter on
  the task it awaits. So no worker can take a task whose switch back has
  not finished.
- The finisher exchanges the task's one completion word to done and wakes
  whoever claimed that word: a waiting task, the starting thread, or a
  plain thread. One atomic exchange decides who owns the wake-up, so the
  result and the wake-up cannot be lost.
- `sleep` uses a timer heap ordered by deadline. The earliest deadline is published
  at all times, and a parked worker that holds the timer role waits only until that deadline.
  A worker taking due timers holds the timer lock for at most 64 tasks at a time.
  It publishes the next deadline before it unlocks. If more tasks are due, or if it
  queued tasks on its own ring, it wakes one helper. The helper can take the next
  portion at once, so due tasks do not wait behind one busy worker.
- A worker that finds no work searches briefly for work to steal, then
  parks. Before it waits, it announces itself parked and scans every
  source once more. A waker claims that announcement with one atomic
  change and then signals the futex. So a wake-up either lands before the
  wait, and the wait sees the changed word and returns at once, or lands
  during the wait and wakes it. The worker scans again before it parks
  again. That is why no wake-up is lost.
- Workers count the tasks they start and end, and plain threads use shared
  counts. `stop` sets the stopping flag and drains on the starting thread until
  the counts match, then joins the workers and frees the pools and the runtime memory.
- All clock reads in this package use one clock. On Linux it comes from libc,
  so reading it does not enter the kernel. Other systems use the standard
  library clock. `sleep` decides at sleep time whether the coming wait is
  longer than `shrink_after`, so the worker needs no second clock read.
- A sleeping task that waits longer than `shrink_after` may give back most
  of its stack pages. The used bytes are restored before the task runs
  again. Waits in `await` are not shrunk, because their length is not known.
  A worker does not shrink one stack at a time. It collects up to 32 sleeping
  stacks and shrinks them together. It flushes the batch when the batch is
  full, before it searches for work, before it parks, and before it leaves
  its loop. A sleeping task can wake while a flush is running. The header
  slot decides who owns the stack. One side wins the slot. The loser either
  leaves the stack alone, or waits until the flush marks the header done.
  A worker stuck in a task with a half full batch therefore holds memory,
  but its sleeping tasks still wake on time on other workers.
- A worker that finds no work parks for at most 100 ms the first time. If
  that park ends with no work, it gives its unused stacks to the pool and
  the pool's idle memory to the system, then parks without a time limit. It waits there until work or a
  timer wakes it. An idle runtime has no repeated wake-ups.
