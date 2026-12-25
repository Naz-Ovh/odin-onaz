#+build !linux
package bench_compare

// self_cpu_seconds is unavailable on this target; callers report n/a.
self_cpu_seconds :: proc() -> f64 {
	return 0
}
