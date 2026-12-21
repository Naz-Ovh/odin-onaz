#+build linux
package bench_rpc

import "core:sys/posix"

// self_cpu_seconds returns process CPU time (user + system) from the POSIX
// per-process clock and explicitly reports whether the clock call succeeded.
// It does not use core:os, so the harness stays portable.
self_cpu_seconds :: proc() -> (seconds: f64, ok: bool) {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0, false
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9, true
}
