// Benchmark-style glyph blend check: 10 000 blends of a 64x64
// mask through blend_mask in the default canvas state (the
// fast path) must stay correct and comfortably fast. Timing is
// printed for before/after comparisons; only a generous bound
// is asserted so loaded CI machines do not flake.
#+build !js
package canvas

import "core:fmt"
import "core:testing"
import "core:time"

@(test)
test_blend_mask_bench_10000 :: proc(t: ^testing.T) {
	pixels: [4096]u32
	c := canvas_make(pixels[:], 64, 64, 64)
	clear(&c, Color(0))
	mask: [4096]u8
	for i in 0 ..< len(mask) {
		mask[i] = u8((i * 37 + 11) % 256)
	}
	sw: time.Stopwatch
	time.stopwatch_start(&sw)
	for _ in 0 ..< 10000 {
		blend_mask(&c, 0, 0, mask[:], 64, 64, 64, Color(0xffffffff))
	}
	time.stopwatch_stop(&sw)
	dur := time.stopwatch_duration(sw)
	fmt.eprintf("BENCH blend_mask 10000x64x64: %v\n", dur)
	testing.expect(t, dur < time.Second * 5, "10000 glyph blends under 5s")
	// Pixel 228 has mask 255 (opaque white after one blend);
	// pixel 145 has mask 0 (untouched). Other values converge
	// to div255 fixed points below 255, so are not asserted.
	testing.expect_value(t, pixels[228], u32(0xffffffff))
	testing.expect_value(t, pixels[145], u32(0))

}

