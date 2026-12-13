// C4 paints: gradients, spreads, focal radials, transforms.
#+build !js
package canvas

import "core:math"
import "core:testing"

@(private)
paint_test_canvas :: proc(w, h: i32) -> (Canvas, []u32) {
	pixels := make([]u32, int(w) * int(h), context.temp_allocator)
	c := canvas_make(pixels, w, h, w)
	clear(&c, Color(0))
	return c, pixels
}

@(private)
paint_channel :: proc(color: Color, shift: u32) -> int {
	return int((u32(color) >> shift) & 255)
}

@(private)
paint_expect_close :: proc(t: ^testing.T, got, want: int, tol: int, what: string) {
	diff := got - want
	if diff < 0 {
		diff = -diff
	}
	testing.expect(t, diff <= tol, what)
}

@(private)
bw_stops :: proc() -> [2]Gradient_Stop {
	return [2]Gradient_Stop{
		{offset = 0, color = rgba(0, 0, 0, 255)},
		{offset = 1, color = rgba(255, 255, 255, 255)},
	}
}

@(test)
test_paint_linear_midpoint :: proc(t: ^testing.T) {
	stops := bw_stops()
	paint := paint_linear(0, 0, 32, 0, stops[:])
	mid := paint_eval(paint, {16, 4})
	paint_expect_close(t, paint_channel(mid, 16), 128, 1, "linear midpoint red")
	paint_expect_close(t, paint_channel(mid, 8), 128, 1, "linear midpoint green")
	paint_expect_close(t, paint_channel(mid, 24), 255, 0, "linear midpoint alpha")
	// Pixel integration: centres 15.5 / 16.5 straddle the midpoint.
	c, pixels := paint_test_canvas(32, 16)
	fill_rect_paint(&c, {0, 0, 32, 16}, paint)
	paint_expect_close(t, paint_channel(Color(pixels[5 * 32 + 15]), 16), 124, 4, "pixel before midpoint")
	paint_expect_close(t, paint_channel(Color(pixels[5 * 32 + 16]), 16), 132, 4, "pixel after midpoint")
}

@(test)
test_paint_premultiplied_stop_interpolation :: proc(t: ^testing.T) {
	// Transparent red to opaque blue: the premultiplied midpoint
	// is half-strength blue with alpha 128, not purple at 255.
	stops := [2]Gradient_Stop{
		{offset = 0, color = rgba(255, 0, 0, 0)},
		{offset = 1, color = rgba(0, 0, 255, 255)},
	}
	paint := paint_linear(0, 0, 32, 0, stops[:])
	mid := paint_eval(paint, {16, 0})
	paint_expect_close(t, paint_channel(mid, 0), 128, 1, "premultiplied midpoint blue")
	paint_expect_close(t, paint_channel(mid, 24), 128, 1, "premultiplied midpoint alpha")
	paint_expect_close(t, paint_channel(mid, 16), 0, 1, "premultiplied midpoint red")
}

@(test)
test_paint_radial_spreads :: proc(t: ^testing.T) {
	stops := bw_stops()
	// Point (20,0) has t=1.25 for radius 16 centred at origin.
	pad := paint_radial(0, 0, 16, stops[:], .Pad)
	paint_expect_close(t, paint_channel(paint_eval(pad, {20, 0}), 16), 255, 1, "radial pad clamps")
	repeat := paint_radial(0, 0, 16, stops[:], .Repeat)
	paint_expect_close(t, paint_channel(paint_eval(repeat, {20, 0}), 16), 64, 2, "radial repeat wraps")
	reflect := paint_radial(0, 0, 16, stops[:], .Reflect)
	paint_expect_close(t, paint_channel(paint_eval(reflect, {20, 0}), 16), 191, 2, "radial reflect folds")
	// t=0.5 is spread-independent.
	paint_expect_close(t, paint_channel(paint_eval(repeat, {8, 0}), 16), 128, 1, "radial midpoint")
	// Linear repeat/reflect agree with the same folding.
	lin_repeat := paint_linear(0, 0, 16, 0, stops[:], .Repeat)
	paint_expect_close(t, paint_channel(paint_eval(lin_repeat, {20, 0}), 16), 64, 2, "linear repeat wraps")
	lin_reflect := paint_linear(0, 0, 16, 0, stops[:], .Reflect)
	paint_expect_close(t, paint_channel(paint_eval(lin_reflect, {20, 0}), 16), 191, 2, "linear reflect folds")
}

@(test)
test_paint_radial_focal :: proc(t: ^testing.T) {
	stops := bw_stops()
	// Centre (32,16) radius 32, focal (16,16): t(focal)=0,
	// t(centre)=16/(32+16)=1/3, t((64,16))=1.
	paint := paint_radial_focal(32, 16, 32, 16, 16, stops[:])
	paint_expect_close(t, paint_channel(paint_eval(paint, {16, 16}), 16), 0, 1, "focal point is t=0")
	paint_expect_close(t, paint_channel(paint_eval(paint, {32, 16}), 16), 85, 3, "centre is t=1/3")
	paint_expect_close(t, paint_channel(paint_eval(paint, {64, 16}), 16), 255, 1, "end circle east is t=1")
	// Focal far outside the circle is clamped inside at eval:
	// result stays finite and t(centre) stays in (0,1).
	wild := paint_radial_focal(32, 16, 32, 132, 16, stops[:])
	centre := paint_eval(wild, {32, 16})
	chan := paint_channel(centre, 16)
	testing.expect(t, chan > 0 && chan < 255, "clamped focal centre value in range")
	_ = math.PI
}

@(test)
test_paint_gradient_transformed_by_canvas_matrix :: proc(t: ^testing.T) {
	stops := bw_stops()
	c, pixels := paint_test_canvas(64, 32)
	testing.expect(t, canvas_push_transform(&c))
	canvas_scale(&c, 2, 2)
	// User rect 16 wide, gradient spanning user x=32: device
	// pixel 31 maps back to user x=15.75, t~0.49 (mid grey),
	// not t~0.97 as device-space gradient coords would give.
	paint := paint_linear(0, 0, 32, 0, stops[:])
	fill_rect_paint(&c, {0, 0, 16, 16}, paint)
	testing.expect(t, canvas_pop_transform(&c))
	paint_expect_close(t, paint_channel(Color(pixels[10 * 64 + 31]), 16), 125, 12, "transformed gradient pixel")
	dark := paint_channel(Color(pixels[10 * 64 + 1]), 16)
	testing.expect(t, dark < 20, "transformed gradient near origin dark")
}

@(test)
test_paint_stroke_and_fill_builder :: proc(t: ^testing.T) {
	stops := bw_stops()
	paint := paint_linear(4, 0, 28, 0, stops[:])
	c, pixels := paint_test_canvas(32, 32)
	pts := [][2]f32{{4, 16}, {28, 16}}
	style := stroke_style_make(4, .Miter, .Butt)
	stroke_path_paint(&c, []Path_Subpath{{points = pts}}, style, paint)
	dark := paint_channel(Color(pixels[16 * 32 + 6]), 16)
	light := paint_channel(Color(pixels[16 * 32 + 25]), 16)
	testing.expect(t, dark < 40, "gradient stroke dark at left")
	testing.expect(t, light > 200, "gradient stroke light at right")
	// Builder fill with a radial paint.
	clear(&c, Color(0))
	b: Path_Builder
	defer path_builder_free(&b)
	testing.expect(t, path_rect(&b, 0, 0, 32, 32))
	rpaint := paint_radial(16, 16, 16, stops[:])
	fill_path_builder_paint(&c, &b, rpaint, .Nonzero)
	paint_expect_close(t, paint_channel(Color(pixels[16 * 32 + 16]), 16), 11, 4, "radial centre dark")
	edge := paint_channel(Color(pixels[16 * 32 + 30]), 16)
	testing.expect(t, edge > 200, "radial edge light")
}

@(test)
test_paint_stop_clamping_and_degenerate :: proc(t: ^testing.T) {
	stops := [3]Gradient_Stop{
		{offset = -0.5, color = rgba(10, 20, 30, 255)},
		{offset = 0.5, color = rgba(110, 120, 130, 255)},
		{offset = 1.5, color = rgba(210, 220, 230, 255)},
	}
	paint := paint_linear(0, 0, 10, 0, stops[:])
	// Before the first stop (t<=-0.5 in ramp terms at t=0 the
	// first stop colour wins by the ramp rule: t=0 interpolates
	// halfway to the 0.5 stop; verify it stays in gamut).
	c0 := paint_eval(paint, {0, 0})
	testing.expect(t, paint_channel(c0, 16) >= 10 && paint_channel(c0, 16) <= 110, "stop ramp interior")
	last := paint_eval(paint, {10, 0})
	paint_expect_close(t, paint_channel(last, 16), 160, 2, "stop ramp at t=1 interpolates to last")
	// Empty stops paint transparent; single stop is constant.
	empty := paint_linear(0, 0, 10, 0, nil)
	testing.expect_value(t, u32(paint_eval(empty, {5, 0})), u32(0))
}

