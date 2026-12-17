#+build !linux
package main

// self_cpu_seconds is unavailable on non-Linux targets.
self_cpu_seconds :: proc() -> f64 {
	return 0
}

// current_peak_rss_kb is unavailable on non-Linux targets.
current_peak_rss_kb :: proc() -> int {
	return 0
}

// reset_peak_rss is a no-op on non-Linux targets.
reset_peak_rss :: proc() {}
