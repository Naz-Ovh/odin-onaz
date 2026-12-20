#+build !linux
package bench_evm

// self_cpu_seconds returns 0 on targets without a portable process CPU clock
// (including js_wasm32). Callers fall back to wall-clock timing and can read
// process CPU externally with /usr/bin/time.
self_cpu_seconds :: proc() -> f64 {
	return 0
}
