// Package task is the one import for work beside your code: task.async, task.await, task.thread,
// and a job pool with progress, cancel and priorities. The code lives in the folders below.
package task

import "onaz:task/job_pool"

// Pool is a job pool. Make it with pool_make and end it with destroy.
Pool :: job_pool.Pool

// Config sizes a job pool and says how many workers it has.
Config :: job_pool.Config

// Error is what the calls of the job pool return.
Error :: job_pool.Error

// Pool_State is the life stage of a job pool.
Pool_State :: job_pool.Pool_State

// Job_Proc is a job: a procedure that gets its Job_Ctx.
Job_Proc :: job_pool.Job_Proc

// Job_Ctx is what a running job knows: its pool, its id and the data given to submit.
Job_Ctx :: job_pool.Job_Ctx

// Job_Id names one submitted job, for cancel and in every Result.
Job_Id :: job_pool.Job_Id

// Priority orders the waiting jobs: Low, Normal or High.
Priority :: job_pool.Priority

// PRIORITY_AGING_DEQUEUES is the number of started jobs after which a waiting job moves up one priority.
PRIORITY_AGING_DEQUEUES :: job_pool.PRIORITY_AGING_DEQUEUES

// Submit_Policy says what submit_with does when the pool is full: fail at once, or wait.
Submit_Policy :: job_pool.Submit_Policy

// Submit_Options sets priority, policy and timeout of one submit_with.
Submit_Options :: job_pool.Submit_Options

// Result is one record of a job: progress, a result, or its end.
Result :: job_pool.Result

// Result_Kind tells what a Result is.
Result_Kind :: job_pool.Result_Kind

// Parallel_For_Proc is the work of parallel_for on one range.
Parallel_For_Proc :: job_pool.Parallel_For_Proc

// PARALLEL_FOR_MAX_CHUNKS is the most parts parallel_for makes.
PARALLEL_FOR_MAX_CHUNKS :: job_pool.PARALLEL_FOR_MAX_CHUNKS

// pool_make allocates a job pool and starts its workers.
pool_make :: job_pool.pool_make

// pool_storage_size tells how many bytes pool_init_into needs.
pool_storage_size :: job_pool.pool_storage_size

// pool_init_into makes a job pool in memory of the caller.
pool_init_into :: job_pool.pool_init_into

// submit queues a job. It never waits: a full pool returns .Queue_Full.
submit :: job_pool.submit

// submit_with queues a job with a priority, and may wait for a free place.
submit_with :: job_pool.submit_with

// cancel stops a waiting job, or asks a running one to stop.
cancel :: job_pool.cancel

// pump runs waiting jobs on the calling thread, for a pool with workers = 0.
pump :: job_pool.pump

// publish_progress sends the progress of a running job, 0 to 1000.
publish_progress :: job_pool.publish_progress

// publish_result sends bytes from a running job.
publish_result :: job_pool.publish_result

// cancelled tells a running job that somebody asked it to stop.
cancelled :: job_pool.cancelled

// fail_job marks the running job as failed.
fail_job :: job_pool.fail_job

// job_failed tells whether the running job is marked as failed.
job_failed :: job_pool.job_failed

// job_assertion_failure_proc marks an asserting job as failed before the program ends. For init_context.
job_assertion_failure_proc :: job_pool.job_assertion_failure_proc

// next_result takes the next record, if there is one. Give it back with release_result.
next_result :: job_pool.next_result

// release_result gives a record back to the pool.
release_result :: job_pool.release_result

// parallel_for splits a range over the workers and returns when all parts are done.
parallel_for :: job_pool.parallel_for

// shutdown takes no new jobs and lets the waiting ones run.
shutdown :: job_pool.shutdown

// destroy drops the waiting jobs, waits for the running ones and frees the pool.
destroy :: job_pool.destroy
