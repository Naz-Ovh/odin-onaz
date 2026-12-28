#+build !js
#+build !wasi
#+build !orca
package job_pool

import "core:os"

// Default worker count for Config.workers == -1: processor cores - 1,
// minimum 1 (a 0/failed count also yields 1). Cold init path only.
@(private)
default_worker_count :: proc() -> int {
	n := os.get_processor_core_count()
	if n <= 1 {
		return 1
	}
	return n - 1
}
