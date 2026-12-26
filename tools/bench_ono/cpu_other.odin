#+build !linux
package main

// self_cpu_seconds is unavailable on non-Linux targets.
self_cpu_seconds :: proc() -> f64 {
	return 0
}

// thread_cpu_seconds is unavailable on non-Linux targets.
thread_cpu_seconds :: proc() -> f64 {
	return 0
}

// process_stats is unavailable on non-Linux targets.
process_stats :: proc() -> (cpu_ns: i64, peak_kib: int) {
	return -1, -1
}
