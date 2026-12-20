#+build linux
package bench_evm

import "core:sys/posix"

// self_cpu_seconds returns process CPU time (user + system) from the POSIX
// per-process clock. It does not use core:os, so the harness stays portable.
self_cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}
