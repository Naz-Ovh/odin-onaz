#+build linux
package async

import "core:sys/posix"
import "core:time"

// clock_now reads the monotonic clock through libc. The vDSO answers it without a system call.
clock_now :: proc "contextless" () -> time.Tick {
	ts: posix.timespec
	// A failed read cannot happen: the clock exists and ts is a valid local.
	if posix.clock_gettime(.MONOTONIC, &ts) != .OK {
		panic_contextless("clock_gettime failed")
	}
	return tick_from_ns(i64(ts.tv_sec) * 1_000_000_000 + i64(ts.tv_nsec))
}

// sched_yield_os yields this OS thread through libc sched_yield.
sched_yield_os :: proc "contextless" () {
	_ = posix.sched_yield()
}
