// C5 blend modes and global alpha.
#+build !js
package canvas

import "core:math"
import "core:testing"

@(private)
blend_chan :: proc(packed: u32, shift: u32) -> int {
	return int((packed >> shift) & 255)
}

@(private)
blend_expect_chan :: proc(t: ^testing.T, packed: u32, shift: u32, want: int, tol: int, what: string) {
	got := blend_chan(packed, shift)
	diff := got - want
	if diff < 0 {
		diff = -diff
	}
	testing.expect(t, diff <= tol, what)
}

// w3c_separable_expected computes the W3C formula for one
// channel from premultiplied packed values (test-side oracle).
@(private)
w3c_separable_expected :: proc(dst, src: u32, shift: u32, mode: Blend_Mode) -> int {
	sa := f32(src >> 24) / 255
	da := f32(dst >> 24) / 255
	cs: f32
	cb: f32
	if src >> 24 > 0 {
		cs = clamp(f32((src >> shift) & 255) / f32(src >> 24), 0, 1)
	}
	if dst >> 24 > 0 {
		cb = clamp(f32((dst >> shift) & 255) / f32(dst >> 24), 0, 1)
	}
	b: f32
	switch mode {
	case .Multiply:
		b = cb * cs
	case .Screen:
		b = cb + cs - cb * cs
	case .Overlay:
		b = 2 * cb * cs if cb <= 0.5 else 1 - 2 * (1 - cb) * (1 - cs)
	case .Darken:
		b = min(cb, cs)
	case .Lighten:
		b = max(cb, cs)
	case .Difference:
		b = abs(cb - cs)
	case .Source_Over, .Source, .Clear, .Plus, .Destination_In, .Destination_Out:
		b = cs
	}
	co := sa * (1 - da) * cs + sa * da * b + (1 - sa) * da * cb
	return int(clamp(co, 0, 1) * 255 + 0.5)
}

@(test)
test_blend_modes_opaque_pairs :: proc(t: ^testing.T) {
	dst := u32(rgba(128, 64, 32, 255))
	src := u32(rgba(255, 128, 0, 255))
	m := blend_composite(dst, src, .Multiply, 255)
	blend_expect_chan(t, m, 16, 128, 1, "multiply r")
	blend_expect_chan(t, m, 8, 32, 1, "multiply g")
	blend_expect_chan(t, m, 0, 0, 1, "multiply b")
	blend_expect_chan(t, m, 24, 255, 0, "multiply a")
	s := blend_composite(dst, src, .Screen, 255)
	blend_expect_chan(t, s, 16, 255, 1, "screen r")
	blend_expect_chan(t, s, 8, 160, 2, "screen g")
	blend_expect_chan(t, s, 0, 32, 1, "screen b")
	o := blend_composite(dst, src, .Overlay, 255)
	blend_expect_chan(t, o, 16, 255, 1, "overlay r")
	blend_expect_chan(t, o, 8, 64, 2, "overlay g")
	blend_expect_chan(t, o, 0, 0, 1, "overlay b")
	d := blend_composite(dst, src, .Darken, 255)
	blend_expect_chan(t, d, 16, 128, 0, "darken r")
	blend_expect_chan(t, d, 8, 64, 0, "darken g")
	blend_expect_chan(t, d, 0, 0, 0, "darken b")
	l := blend_composite(dst, src, .Lighten, 255)
	blend_expect_chan(t, l, 16, 255, 0, "lighten r")
	blend_expect_chan(t, l, 8, 128, 0, "lighten g")
	blend_expect_chan(t, l, 0, 32, 0, "lighten b")
	diff := blend_composite(dst, src, .Difference, 255)
	blend_expect_chan(t, diff, 16, 127, 1, "difference r")
	blend_expect_chan(t, diff, 8, 64, 1, "difference g")
	blend_expect_chan(t, diff, 0, 32, 1, "difference b")
	p := blend_composite(dst, src, .Plus, 255)
	blend_expect_chan(t, p, 16, 255, 0, "plus saturates r")
	blend_expect_chan(t, p, 8, 192, 0, "plus g")
	blend_expect_chan(t, p, 0, 32, 0, "plus b")
	blend_expect_chan(t, p, 24, 255, 0, "plus alpha saturates")
	testing.expect_value(t, blend_composite(dst, src, .Source, 255), src)
	testing.expect_value(t, blend_composite(dst, src, .Source_Over, 255), src)
}

@(test)
test_blend_modes_porter_duff_factors :: proc(t: ^testing.T) {
	dst := u32(rgba(128, 64, 32, 255))
	src := u32(rgba(255, 128, 0, 255))
	// Factor 255 (full coverage): destinations follow each mode.
	testing.expect_value(t, blend_composite(dst, src, .Clear, 255), u32(0))
	testing.expect_value(t, blend_composite(dst, src, .Destination_Out, 255), u32(0))
	testing.expect_value(t, blend_composite(dst, src, .Destination_In, 255), dst)
	// Factor 128: clear/out keep about half the destination,
	// destination-in keeps about half of it too (a=128).
	half_clear := blend_composite(dst, src, .Clear, 128)
	blend_expect_chan(t, half_clear, 24, 127, 2, "clear half alpha")
	blend_expect_chan(t, half_clear, 16, 64, 3, "clear half red")
	half_in := blend_composite(dst, src, .Destination_In, 128)
	blend_expect_chan(t, half_in, 24, 128, 2, "destination-in half alpha")
	blend_expect_chan(t, half_in, 16, 64, 3, "destination-in half red")
	half_out := blend_composite(dst, src, .Destination_Out, 128)
	testing.expect_value(t, half_out, half_clear)
	// Source ignores the destination at any factor (src scaled).
	src_half := blend_composite(dst, scale(src, 128), .Source, 128)
	blend_expect_chan(t, src_half, 24, 128, 2, "source half alpha")
	blend_expect_chan(t, src_half, 16, 128, 2, "source half red")
	_ = math.PI
}

@(test)
test_blend_modes_semitransparent_vs_w3c :: proc(t: ^testing.T) {
	dst := u32(rgba(200, 100, 50, 128))
	src := u32(rgba(40, 180, 90, 200))
	for mode in ([6]Blend_Mode{.Multiply, .Screen, .Overlay, .Darken, .Lighten, .Difference}) {
		got := blend_composite(dst, src, mode, 255)
		for shift in ([3]u32{16, 8, 0}) {
			want := w3c_separable_expected(dst, src, shift, mode)
			blend_expect_chan(t, got, shift, want, 2, "separable mode matches W3C formula")
		}
		sa := f32(src >> 24) / 255
		da := f32(dst >> 24) / 255
		want_a := int((sa + da - sa * da) * 255 + 0.5)
		blend_expect_chan(t, got, 24, want_a, 2, "separable alpha formula")
	}
}

@(test)
test_blend_global_alpha_and_modes_integration :: proc(t: ^testing.T) {
	pixels: [1024]u32
	c := canvas_make(pixels[:], 32, 32, 32)
	// Global alpha 128: opaque white over black lands mid-grey.
	clear(&c, Color(0xff000000))
	canvas_set_global_alpha(&c, 128)
	testing.expect_value(t, canvas_global_alpha(&c), u8(128))
	fill_rect(&c, {4, 4, 8, 8}, Color(0xffffffff))
	blend_expect_chan(t, pixels[6 * 32 + 6], 16, 128, 3, "global alpha grey")
	blend_expect_chan(t, pixels[6 * 32 + 6], 24, 255, 0, "global alpha dest alpha kept")
	testing.expect_value(t, pixels[6 * 32 + 20], u32(0xff000000))
	canvas_reset_global_alpha(&c)
	testing.expect_value(t, canvas_global_alpha(&c), u8(255))
	// Multiply red over blue gives black in the filled rect.
	clear(&c, rgba(0, 0, 255, 255))
	canvas_set_blend_mode(&c, .Multiply)
	testing.expect_value(t, canvas_blend_mode(&c), Blend_Mode.Multiply)
	fill_rect(&c, {4, 4, 8, 8}, rgba(255, 0, 0, 255))
	testing.expect_value(t, pixels[6 * 32 + 6], u32(0xff000000))
	testing.expect_value(t, pixels[6 * 32 + 20], u32(rgba(0, 0, 255, 255)))
	// Clear erases with any source, even fully transparent.
	canvas_set_blend_mode(&c, .Clear)
	fill_rect(&c, {20, 20, 4, 4}, Color(0))
	testing.expect_value(t, pixels[21 * 32 + 21], u32(0))
	canvas_set_blend_mode(&c, .Source_Over)
}

@(test)
test_blend_zero_canvas_defaults :: proc(t: ^testing.T) {
	c: Canvas
	testing.expect_value(t, canvas_blend_mode(&c), Blend_Mode.Source_Over)
	testing.expect_value(t, canvas_global_alpha(&c), u8(255))
	testing.expect_value(t, canvas_clip_depth(&c), 0)
	testing.expect(t, canvas_clip_mask(&c) == nil, "zero canvas has no clip mask")
	testing.expect(t, canvas_compositing_is_default(&c), "zero canvas composites by default")
}


@(test)
test_blend_save_layer :: proc(t: ^testing.T) {
	pixels: [256]u32
	c := canvas_make(pixels[:], 16, 16, 16)
	clear(&c, Color(0xff000000))
	layer: [256]u32
	testing.expect(t, canvas_save_layer(&c, layer[:], 128))
	testing.expect_value(t, canvas_layer_depth(&c), 1)
	fill_rect(&c, {2, 2, 4, 4}, Color(0xffffffff))
	testing.expect_value(t, pixels[3 * 16 + 3], u32(0xff000000))
	testing.expect(t, canvas_restore_layer(&c))
	testing.expect_value(t, canvas_layer_depth(&c), 0)
	blend_expect_chan(t, pixels[3 * 16 + 3], 16, 128, 3, "layer alpha composites at half strength")
	blend_expect_chan(t, pixels[3 * 16 + 3], 24, 255, 0, "layer keeps opaque destination alpha")
	testing.expect_value(t, pixels[10 * 16 + 10], u32(0xff000000))
	// Alpha 0 layer leaves the destination untouched.
	testing.expect(t, canvas_save_layer(&c, layer[:], 0))
	fill_rect(&c, {2, 2, 4, 4}, Color(0xffffffff))
	testing.expect(t, canvas_restore_layer(&c))
	blend_expect_chan(t, pixels[3 * 16 + 3], 16, 128, 3, "alpha 0 layer does not repaint")
	// Bad buffers and empty restore are rejected.
	small: [16]u32
	testing.expect(t, !canvas_save_layer(&c, small[:], 255))
	testing.expect(t, !canvas_restore_layer(&c))
}
