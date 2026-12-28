# Task: every way to run work beside your code

One import has everything:

```odin
import "onaz:task"
```

```
task.async  task.thread  task.await  task.detach      start work, get the result
task.sleep  task.yield   task.start  task.stop

task.pool    task.submit        task.next           a job pool with progress,
task.cancel  task.parallel_for  task.destroy ...    cancel and priorities
```

| You want | Take |
| --- | --- |
| a web handler that waits or does heavy work | [`task.async` and `task.thread`](#async-and-await) |
| a window or tool that shows progress and can cancel | [`task.submit`](#job-pool) |
| one big loop split over the workers of a pool | [`task.parallel_for`](#parallel_for) |
| a pool of threads for your own server or driver | [the work pool](#work-pool), a package of its own |

The code behind it is in folders. You do not need to import them:

```
lib/task/              only the names you call
   |-- async/          async, await, thread, sleep ...
   |-- job_pool/       submit, next, parallel_for ...
   |-- work_pool/      the heavy threads (also used by ono.get_blocking and uploads)
   '-- stack/          the stacks of the light tasks
```

On WASM only the job pool exists, with `workers = 0`.

# Async and await

All rules and options: [`lib/task/async/README.md`](../../lib/task/async/README.md).
Try it: run `just` in [`examples/async_report`](../../examples/async_report).

## Two kinds of threads

```
light workers                       heavy threads
one per CPU thread (8 on a 4-core)  up to 4 per CPU thread (32 on a 4-core)
run task.async                      run task.thread
a waiting task leaves its worker    a call keeps its thread until it ends
```

| You want to | Call |
| --- | --- |
| start light work that waits | `task.async(f, args...)` |
| start heavy work: PDF, report, image, file | `task.thread(f, args...)` |
| get the result | `task.await(t)` |
| not need the result | `task.detach(t)` |
| wait for some time | `task.sleep(d)` |
| let other tasks go first | `task.yield()` |
| choose the number of threads | `task.start(options)` |
| wait for all tasks and end | `task.stop()` |

`f` takes 0 to 6 arguments, with or without a result.

## task.async

```
task.async(send_mail, id)
   |
   '-- put the task in the ready line, go on at once
          |
          '-- the next free light worker runs it
```

If there is no memory for a new task, `f` runs at once in the caller.

## task.thread

```
task.thread(make_pdf, id)
   |
   |-- a free thread is waiting?        -> use that one
   |-- none free, fewer than 32 open?   -> open a new one
   |-- all 32 busy?                     -> wait in line for the next free one
   '-- 4096 already wait in line?       -> run it in the caller
```

It is one thread for each running call, not for each request. A thread without work
closes after 10 seconds. For pure calculation, more threads than CPU threads do not help:
set `max_threads`.

## task.await

```
result := task.await(t)
   |
   |-- t is finished?    -> take the result, go on
   '-- not finished?     -> step aside
                              |
                              |-- the worker runs other tasks
                              '-- t finishes -> this task is ready again,
                                                any free worker continues it
```

Start first, then await. So both parts run at the same time:

```odin
a := task.thread(part_one, id)
b := task.thread(part_two, id)
total := task.await(a) + task.await(b)
```

```
a  |=========|
b  |=========|
             '-- both ready: the time of one part, not of two
```

## task.detach

```
task.detach(task.async(write_log, line))
   |
   '-- nobody waits, the task still runs to its end
```

Every task needs exactly one `await` or one `detach`.

## task.sleep

```
task.sleep(2 * time.Second)
   |
   |-- step aside, no thread is held
   |-- over 10 ms: give most of the stack memory back
   '-- time is over -> ready again, any free worker continues it
```

100 tasks that sleep 2 seconds are all done after 2 seconds, not after 200.
`time.sleep` is different: it holds the thread.

## task.yield

```
task.yield()
   |
   '-- go to the back of the ready line, the others run first
```

For a long loop inside a light task. Real heavy work belongs in `task.thread`.

## task.start and task.stop

```
task.start(options)                      task.stop()
   |                                        |
   |-- already running?  -> do nothing      |-- wait until every task ended
   '-- not running?      -> start           '-- end the threads, free the memory
```

You may leave `start` out: the first `async` or `thread` starts everything with default options.

| Option | 0 means |
| --- | --- |
| `workers` | one light worker for each CPU thread, at least 2 |
| `max_threads` | 4 heavy threads for each CPU thread, at least 8 |
| `own_threads` | false: the thread that called `start` is itself a worker. Servers use true |
| `shrink_after` | 10 ms: a longer sleep gives stack memory back |
| `stack_size` | the default size |

## In ono

```
request -> loop -> ono.get        -> handler runs on the loop       -> answer
request -> loop -> ono.get_async  -> handler runs on a light worker -> answer
                    |
                    '-- the loop is free at once for the next request
```

```odin
invoice :: proc(c: ^ono.Ctx(App)) -> ono.Res {
	id := ono.param_i64(c, "id") or_return
	size := task.await(task.thread(make_pdf, id))
	return ono.json(c, 200, size)
}

ono.get_async(&app, "/invoice/:id", invoice)
```

`ono` starts the tasks itself. To choose the numbers, call this before `ono.listen`:

```odin
task.start(task.Options{own_threads = true, max_threads = 8})
```

## Mistakes to avoid

| Mistake | What happens | Do this |
| --- | --- | --- |
| `task.await` or `task.sleep` in a plain `ono.get` | the loop stops until it is over | use `ono.get_async` |
| `time.sleep` or long calculation in a light task | its worker is held | `task.sleep`, `task.thread` |
| `await` twice, or no `await` and no `detach` | memory error or leak | exactly one of them |
| returning memory of `context.temp_allocator` | it is freed when the task ends | copy it into another allocator |
| a pointer to a local variable of a waiting task | another task changes it meanwhile | keep shared data outside |
| a task that never ends | it keeps its thread, `stop` waits for ever | nobody watches for this: write it so that it ends |

# Job pool

You send jobs in, worker threads run them, and one thread of yours takes the results out.
All memory is taken once at the start. All rules: [`lib/task/job_pool/README.md`](../../lib/task/job_pool/README.md).

```
your thread                 worker threads                your thread
submit(job)  -> [ queue ] -> run the job  -> [ results ] -> next
                                |                            release
                                |-- progress
                                |-- send
                                '-- cancelled? fail?
```

```odin
print_pages :: proc(ctx: ^task.Job_Ctx) {
	pages := (cast(^int)ctx.user_data)^
	for i in 1 ..= pages {
		if task.cancelled(ctx) {
			return
		}
		// ... print one page ...
		_ = task.progress(ctx, u32(i * 1000 / pages)) // 1000 is 100%
	}
}

pool, err := task.pool(task.Config{
	workers = 2, submit_capacity = 16, result_capacity = 64, max_result_bytes = 64,
})
defer task.destroy(pool)

pages := 4
id, submit_err := task.submit(pool, print_pages, &pages)
```

## submit

```
task.submit(pool, job, data)
   |
   |-- pool is shutting down?  -> .Shutting_Down
   |-- no free place?          -> .Queue_Full, it never waits
   '-- place is free           -> into the queue, the next free worker runs it
```

`submit_with` adds a priority (`.Low`, `.Normal`, `.High`) and, with `policy = .Block`,
waits for a free place, up to `timeout`.

```
queue:  High, High, Normal, Low
         '-- the highest first, the oldest first inside one priority
             a waiting job moves up one step after every 4 started jobs,
             so a Low job never waits for ever
```

## next and release

```
rec, ok := task.next(pool)
   |
   |-- nothing there, or the last record is not released?  -> ok is false, it does not wait
   '-- a record        -> read rec.kind, then task.release(pool, rec)
                             |
                             |-- .Progress    rec.permille
                             |-- .Result      rec.bytes
                             '-- .Finished, .Cancelled or .Failed: always the last one
```

A job keeps its place until you release its last record. Set `wake` in the config to be told
when something is there, instead of asking again and again.

## cancel and fail

```
task.cancel(pool, id)
   |
   |-- job still in the queue? -> it never runs, you get .Cancelled
   '-- job is running?         -> cancelled(ctx) becomes true, the job must look and return,
                                  you get .Finished with rec.cancelled = true
```

A job that cannot do its work calls `task.fail(ctx)`. You then get `.Failed`.

## parallel_for

```
task.parallel_for(pool, 1000, work, data)      with 4 workers
   |
   |-- work(0, 250)
   |-- work(250, 500)     all at the same time
   |-- work(500, 750)
   |-- work(750, 1000)
   '-- returns when all parts are done
```

Check the returned error: when it is not `.None`, the pool was full and some parts did not run.
Each part must write only to its own range. Do not call it from inside a job. Each part also
leaves one `.Finished` record: take it out with `next` and `release`.

## Workers, shutdown and destroy

| `workers` | Who runs the jobs |
| --- | --- |
| `0` | nobody by itself: your thread, when it calls `task.pump(pool)` (the only way on WASM) |
| `4` | 4 worker threads |
| `-1` | one thread for each CPU thread, minus one |

```
shutdown  -> takes no new jobs, runs the queued ones
destroy   -> drops the queued jobs, waits for the running ones, frees everything
```

# Work pool

The heavy threads behind `task.thread`, without results and without `await`. Use it only when
you build your own server or driver. All rules:
[`lib/task/work_pool/README.md`](../../lib/task/work_pool/README.md).

```odin
import pool "onaz:task/work_pool"
```

```
pool.pool_submit(&p, &work)
   |
   |-- a free thread is waiting?       -> use that one
   |-- none free, limit not reached?   -> open a new one
   |-- all busy?                       -> wait in line
   |-- 4096 already wait in line?      -> .Full, the work stays yours
   '-- pool is closing?                -> .Closed, the work stays yours
```

| Call | What it does |
| --- | --- |
| `pool_init(&p, options)` | prepares the pool, opens no thread |
| `pool_submit(&p, &work)` | gives work in, never waits |
| `pool_stats(&p)` | how many threads, running and waiting |
| `pool_destroy(&p)` | runs all accepted work, then ends |

The memory of `work` is yours and must live until its `run` has returned.
