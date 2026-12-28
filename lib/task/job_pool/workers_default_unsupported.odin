#+build js, wasi, orca
package job_pool

// core:os (and therefore the processor count) is unavailable on this
// target. Threaded configs are rejected with .Unsupported during
// validation, so this value never materializes a pool here.
@(private)
default_worker_count :: proc() -> int {
	return 1
}
