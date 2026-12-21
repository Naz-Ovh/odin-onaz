#+build !js
package bench_rpc

// linear_memory_bytes is js_wasm32 only; native reports n/a.
linear_memory_bytes :: proc() -> u64 {
	return 0
}
