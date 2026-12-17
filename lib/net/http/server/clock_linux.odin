#+build linux
package server

import "core:sys/posix"

// libc clock_gettime resolves through the vDSO on Linux, so reading the
// wall clock for Date caching costs no syscall.
@(private)
wall_unix_seconds :: proc "contextless" () -> i64 {
	ts: posix.timespec
	if posix.clock_gettime(.REALTIME, &ts) != .OK {
		return -1
	}
	return i64(ts.tv_sec)
}
