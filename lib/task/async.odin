#+build !js
#+build !wasi
#+build !orca
package task

import light "onaz:task/async"

// [Async] Task is the handle of a started task. Use each one exactly once, with await or detach.
Task :: light.Task

// [Async] None is the result type of a task whose procedure has no result.
None :: light.None

// [Async] Options sets the numbers of threads for start. The zero value is the default everywhere.
Options :: light.Options

// [Async] async starts light work that may wait, for a procedure with 0 to 6 arguments.
// See: thread, await
async :: light.async

// [Async] thread starts heavy or blocking work on a thread of its own from a pool.
// See: async, await
thread :: light.thread

// [Async] await waits for a task and returns its result. A light task holds no thread while it waits.
await :: light.await

// [Async] detach lets a task run to its end without anybody waiting for it.
detach :: light.detach

// [Async] sleep waits for a time. A light task holds no thread while it sleeps.
sleep :: light.sleep

// [Async] yield lets other ready tasks run first.
yield :: light.yield

// [Async] start starts the light workers with options. Without it the first async or thread uses the defaults.
// If they already run, the options are ignored and it returns true.
start :: light.start

// [Async] stop waits until every task has ended, then ends the threads and frees the memory.
stop :: light.stop
