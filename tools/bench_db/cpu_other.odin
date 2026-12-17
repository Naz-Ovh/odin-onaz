#+build !linux
package bench_db

self_cpu_seconds :: proc() -> f64 {
	return 0
}

pin_process_cpu :: proc() {}
