#+build linux
package bench_db

import "core:sys/posix"
import "core:sys/linux"

self_cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}

// pin_process_cpu keeps timing pairs on one core to avoid frequency drift.
pin_process_cpu :: proc() {
	mask: u64 = 1
	_, _ = linux.sched_setaffinity(0, size_of(mask), &mask)
}
