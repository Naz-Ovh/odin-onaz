#+build !linux
package bench_rpc

// self_cpu_seconds reports unavailable on targets without a portable process
// CPU clock (including js_wasm32); callers print n/a cpu_ns_op.
self_cpu_seconds :: proc() -> (f64, bool) {
	return 0, false
}
