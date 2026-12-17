#+build linux
package bench_sqlite

import "core:sys/posix"

self_cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}
