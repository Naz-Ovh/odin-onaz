#+build linux, darwin
package main

import "core:sys/posix"

// thread_cpu_ns returns the CPU time that the calling thread has used, in nanoseconds.
thread_cpu_ns :: proc() -> i64 {
	ts: posix.timespec
	if posix.clock_gettime(.THREAD_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return i64(ts.tv_sec) * 1_000_000_000 + i64(ts.tv_nsec)
}
