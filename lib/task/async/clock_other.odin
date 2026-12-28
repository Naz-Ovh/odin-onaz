#+build !linux
package async

import thr "core:thread"
import "core:time"

// clock_now reads the monotonic clock with the standard library on systems without the Linux file.
clock_now :: proc "contextless" () -> time.Tick {
	return time.tick_now()
}

// sched_yield_os yields this OS thread. Thread yield is sched_yield on Unix systems.
sched_yield_os :: proc() {
	thr.yield()
}
