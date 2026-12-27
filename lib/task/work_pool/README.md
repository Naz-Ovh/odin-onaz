# onaz:task/work_pool

A pool of threads for blocking work: a database call, a file read, a slow
computation. Threads start when work waits and none is free, and end when they
have been idle for a while. An unused pool has no thread at all.

It is not `onaz:task`. That pool has one consumer that drains copied results.
This one has no results: the work finishes by itself, for example by calling
`loop_post` to bring the answer back to the event loop of the request.

```odin
import pool "onaz:task/work_pool"

Query :: struct {
	work: pool.Work,
	// ... input, output, a Post to send the answer back
}

run_query :: proc(w: ^pool.Work) {
	q := cast(^Query)w.data
	// Blocking work is fine here.
}

p: pool.Pool
if pool.pool_init(&p) != .None { /* handle */ }
defer pool.pool_destroy(&p)

q := new(Query)
q.work = {run = run_query, data = q}
if pool.pool_submit(&p, &q.work) != .None { /* .Full or .Closed: free q, answer an error */ }
```

## API

- `pool_init(&p, options, allocator)` prepares the pool and starts no thread.
  `Options` is `{max_threads, max_waiting, idle_seconds, stack_size}`, and zero
  means the default.
  - `max_threads`: four for each processor, at least 8.
  - `max_waiting`: 4096. This is how much work may wait for a thread.
  - `idle_seconds`: 10.
  - `stack_size`: the system default, in bytes. A size the system refuses makes
    `pool_submit` return `.Thread`.
- `pool_submit(&p, &w)` queues `w` from any thread and never blocks. It returns
  `.Full` when `max_waiting` pieces of work already wait, `.Closed` while the
  pool is being destroyed, `.Thread` when no thread could be started and no
  thread is there to run it, and `.Invalid` for a nil pool or work or a work
  without `run`. When it returns an error, `w` was not queued and stays with the
  caller.
- `pool_destroy(&p)` refuses new work, lets the threads run all work that was
  accepted, and waits until the last thread has gone. Never call it from inside
  work. Afterwards the pool can be started again with `pool_init`.
- `pool_stats(&p)` gives `{threads, running, waiting}` at one moment.

## Rules

- `Work` is owned by the caller and lives until `run` has returned. The pool
  does not allocate for work: it links the `Work` record into a list. Because of
  that, put the `Work` in the same record as the data it needs.
- Work starts in the order it arrived. With one thread it also ends in that
  order. With more threads the runs overlap.
- A thread starts when `pool_submit` finds work waiting and no idle thread, and
  fewer than `max_threads` threads. It ends when it found no work for
  `idle_seconds`. Idle threads sleep on a condition variable; nothing polls.
- Submitting takes one short lock. It wakes one thread, and only when an idle
  thread is free.
- Each thread has a default `context`, except that `context.allocator` is the
  allocator given to `pool_init`, which must be safe to use from several threads.
  The pool calls `free_all(context.temp_allocator)` of the thread after each
  piece of work, and gives all temporary memory back when the thread ends.
- Threads are created with the system calls (`pthread_create`, `CreateThread`)
  and not with `core:thread`, because `core:thread` cannot set the stack size.
  They are detached: `pool_destroy` waits for the thread count to reach zero.

## Verification

```
odin test lib/task/work_pool -collection:onaz=lib -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

The tests cover order, the thread limit, a full waiting line, destroy with work
that was accepted, idle threads ending and starting again, a failed thread
start, the temporary memory, the context, and four threads that submit at once.
`lib/net/loop/stress_test.odin` runs four loops, a pool and 100,000 pieces of
work that each post their answer back.

Measured on one machine, with four worker threads: `pool_submit` about 240 ns
when the threads take the work at the same time, and 5 µs for one piece of work
that is submitted, run, and the waiting thread woken.

| File | Purpose |
| --- | --- |
| pool.odin | `Pool`, `Work`, `Options`, the worker loop and the API |
| thread_posix.odin, thread_windows.odin, thread_unsupported.odin | Start one detached thread, with a stack size |
| pool_test.odin | Tests |
