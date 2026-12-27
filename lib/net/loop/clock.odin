package loop

// now_ns reads the monotonic clock in nanoseconds. Only differences between two readings mean something.
// On Linux it goes through the vDSO and costs no system call; the loop timers use the same clock.
@(require_results)
now_ns :: proc "contextless" () -> i64 {
	return backend_now()
}
