#+build js
package bench_rpc

import "base:intrinsics"

WASM_PAGE_SIZE :: 64 * 1024

// linear_memory_bytes returns the current wasm linear memory size in bytes.
// memory.grow 0 reports the current page count without growing.
linear_memory_bytes :: proc() -> u64 {
	prev := intrinsics.wasm_memory_grow(0, 0)
	if prev < 0 {
		return 0
	}
	return u64(prev) * WASM_PAGE_SIZE
}
