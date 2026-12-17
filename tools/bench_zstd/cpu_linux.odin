#+build linux
package main

import "core:sys/posix"

self_cpu_seconds :: proc() -> f64 {
	ts: posix.timespec
	if posix.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != .OK {
		return 0
	}
	return f64(ts.tv_sec) + f64(ts.tv_nsec) * 1.0e-9
}

children_cpu_seconds :: proc() -> f64 {
	ru: posix.rusage
	if posix.getrusage(.CHILDREN, &ru) != .OK {
		return 0
	}
	user := f64(ru.ru_utime.tv_sec) + f64(ru.ru_utime.tv_usec) * 1.0e-6
	sys := f64(ru.ru_stime.tv_sec) + f64(ru.ru_stime.tv_usec) * 1.0e-6
	return user + sys
}
