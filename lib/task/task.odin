// Package task is the one import for work beside your code: task.async, task.await, task.thread,
// and a job pool with progress, cancel and priorities. The code lives in the folders below.
package task

import "onaz:task/job_pool"

// [Job pool] Pool is a job pool. Make it with task.pool and end it with task.destroy.
Pool :: job_pool.Pool

// [Job pool] Config sizes a job pool and says how many workers it has.
Config :: job_pool.Config

// [Job pool] Error is what the calls of the job pool return.
Error :: job_pool.Error

// [Job pool] Pool_State is the life stage of a job pool.
Pool_State :: job_pool.Pool_State

// [Job pool] Job_Proc is a job: a procedure that gets its Job_Ctx.
Job_Proc :: job_pool.Job_Proc

// [Job pool, inside a job] Job_Ctx is what a running job knows: its pool, its id and the data given to submit.
Job_Ctx :: job_pool.Job_Ctx

// [Job pool] Job_Id names one submitted job, for cancel and in every Result.
Job_Id :: job_pool.Job_Id

// [Job pool] Priority orders the waiting jobs: Low, Normal or High.
Priority :: job_pool.Priority

// [Job pool] PRIORITY_AGING_DEQUEUES is the number of started jobs after which a waiting job moves up one priority.
PRIORITY_AGING_DEQUEUES :: job_pool.PRIORITY_AGING_DEQUEUES

// [Job pool] Submit_Policy says what submit_with does when the pool is full: fail at once, or wait.
Submit_Policy :: job_pool.Submit_Policy

// [Job pool] Submit_Options sets priority, policy and timeout of one submit_with.
Submit_Options :: job_pool.Submit_Options

// [Job pool] Result is one record of a job: progress, a result, or its end.
Result :: job_pool.Result

// [Job pool] Result_Kind tells what a Result is.
Result_Kind :: job_pool.Result_Kind

// [Job pool] Parallel_For_Proc is the work of parallel_for on one range.
Parallel_For_Proc :: job_pool.Parallel_For_Proc

// [Job pool] PARALLEL_FOR_MAX_CHUNKS is the most parts parallel_for makes.
PARALLEL_FOR_MAX_CHUNKS :: job_pool.PARALLEL_FOR_MAX_CHUNKS

// [Job pool] pool allocates a job pool and starts its workers.
pool :: job_pool.pool

// [Job pool] pool_size tells how many bytes pool_into needs.
pool_size :: job_pool.pool_size

// [Job pool] pool_into makes a job pool in memory of the caller.
pool_into :: job_pool.pool_into

// [Job pool] submit queues a job. It never waits: a full pool returns .Queue_Full.
submit :: job_pool.submit

// [Job pool] submit_with queues a job with a priority, and may wait for a free place.
submit_with :: job_pool.submit_with

// [Job pool] cancel stops a waiting job, or asks a running one to stop.
cancel :: job_pool.cancel

// [Job pool] pump runs waiting jobs on the calling thread, for a pool with workers = 0.
pump :: job_pool.pump

// [Job pool, inside a job] progress sends the progress of a running job, 0 to 1000.
progress :: job_pool.progress

// [Job pool, inside a job] send sends a copy of bytes from a running job to next.
// Fails: returns false when they are too big, the results are full, or the job was cancelled or failed.
send :: job_pool.send

// [Job pool, inside a job] cancelled tells a running job that somebody asked it to stop.
cancelled :: job_pool.cancelled

// [Job pool, inside a job] fail marks the running job as failed.
fail :: job_pool.fail

// [Job pool, inside a job] failed tells whether the running job is marked as failed.
failed :: job_pool.failed

// [Job pool, inside a job] job_assertion_failure_proc marks an asserting job as failed before the program ends. For init_context.
job_assertion_failure_proc :: job_pool.job_assertion_failure_proc

// [Job pool] next takes the next record. It returns false when there is none, or when the last one is not released yet.
// See: release
next :: job_pool.next

// [Job pool] release gives a record back to the pool.
release :: job_pool.release

// [Job pool] parallel_for splits a range over the workers and waits for all parts.
// Fails: any error but .None means that some parts did not run, for example when the pool is full.
parallel_for :: job_pool.parallel_for

// [Job pool] shutdown takes no new jobs and lets the waiting ones run.
shutdown :: job_pool.shutdown

// [Job pool] destroy drops the waiting jobs, waits for the running ones and frees the pool.
destroy :: job_pool.destroy
