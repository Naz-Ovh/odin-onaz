// Release benchmark suite for onaz:valo: Layer 0 primitives, single-object
// JSON parsing/validation, zero-alloc in-memory validation and KV parsing,
// and multicore batch scaling. Build with -o:speed -lto:thin.
package main

import "base:intrinsics"
import "core:fmt"
import "core:time"

@(private)
g_sink: u64

@(private)
blackhole :: proc(val: u64) {
	intrinsics.volatile_store(&g_sink, val)
}

@(private)
report_row :: proc(label: string, ops, bytes_per_op: int, elapsed: time.Duration) {
	secs := time.duration_seconds(elapsed)
	ns_op := (secs * 1e9 / f64(ops)) if ops > 0 else 0
	mops := (f64(ops) / secs / 1e6) if secs > 0 else 0
	mb_s := (f64(ops) * f64(bytes_per_op) / secs) / (1024 * 1024) if secs > 0 else 0
	fmt.printfln("%-42s %10.2f ns/op %10.2f Mops/s %10.2f MB/s", label, ns_op, mops, mb_s)
}

@(private)
ns_per_item :: proc(elapsed: time.Duration, items: int) -> f64 {
	if items <= 0 {
		return 0
	}
	return time.duration_seconds(elapsed) * 1e9 / f64(items)
}

main :: proc() {
	fmt.printfln("=== onaz:valo release benchmark (single-core + multicore) ===")
	run_primitive_bench(2_000_000)
	run_json_bench(200_000)
	run_memory_bench(500_000)
	run_multicore_bench()
	fmt.printfln("\nblackhole sink: %d", g_sink)
}
