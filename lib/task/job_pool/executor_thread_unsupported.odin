#+build js, wasi, orca
package job_pool

import "core:thread"

// Threaded execution is unavailable on this target (every core:thread
// op is unimplemented on js/wasi/orca). Config validation rejects
// threaded configs with .Unsupported before init reaches
// start_workers, and a threaded pool can therefore never exist here,
// so joining is a no-op. The inline executor is the only mode.

@(private)
start_workers :: proc(pool: ^Pool) -> Error {
	_ = pool
	return .Unsupported
}

@(private)
join_workers :: proc(threads: []^thread.Thread) {
	_ = threads
}
