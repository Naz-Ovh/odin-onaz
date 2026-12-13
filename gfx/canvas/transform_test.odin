// Affine transforms and the canvas transform stack.
#+build !js
#+private
package canvas

import "core:math"
import "core:testing"

@(private)
transform_test_point :: proc(t: ^testing.T, got, want: [2]f32) {
	testing.expect(t, abs(got[0] - want[0]) < 0.0001, "x mismatch")
	testing.expect(t, abs(got[1] - want[1]) < 0.0001, "y mismatch")
}

@(test)
test_transform_identity_and_apply :: proc(t: ^testing.T) {
	m := transform_identity()
	testing.expect(t, transform_is_identity(m))
	transform_test_point(t, transform_apply(m, {3, -2}), {3, -2})
	testing.expect(t, transform_is_finite(m))
}

@(test)
test_transform_constructors :: proc(t: ^testing.T) {
	transform_test_point(t, transform_apply(transform_translate(5, -3), {1, 1}), {6, -2})
	transform_test_point(t, transform_apply(transform_scale(2, 3), {1, 1}), {2, 3})
	// Positive rotation is clockwise in y-down coordinates.
	quarter := transform_rotate(f32(math.PI) / 2)
	transform_test_point(t, transform_apply(quarter, {1, 0}), {0, 1})
	transform_test_point(t, transform_apply(quarter, {0, 1}), {-1, 0})
	skewed := transform_skew(f32(math.PI) / 4, 0)
	transform_test_point(t, transform_apply(skewed, {0, 1}), {1, 1})
	transform_test_point(t, transform_apply(skewed, {1, 0}), {1, 0})
}

@(test)
test_transform_multiply_order :: proc(t: ^testing.T) {
	tr := transform_translate(10, 0)
	sc := transform_scale(2, 2)
	// multiply(m, n) applies n first, then m.
	transform_test_point(t, transform_apply(transform_multiply(tr, sc), {1, 1}), {12, 2})
	transform_test_point(t, transform_apply(transform_multiply(sc, tr), {1, 1}), {22, 2})
	// Point-wise composition agrees.
	p := [2]f32{3, -4}
	transform_test_point(
		t,
		transform_apply(transform_multiply(tr, sc), p),
		transform_apply(tr, transform_apply(sc, p)),
	)
	testing.expect(t, transform_multiply(transform_identity(), sc) == sc)
	testing.expect(t, transform_multiply(sc, transform_identity()) == sc)
}

@(test)
test_transform_invert :: proc(t: ^testing.T) {
	m := transform_multiply(
		transform_translate(3, -2),
		transform_multiply(transform_rotate(0.7), transform_scale(2, 0.5)),
	)
	inv, ok := transform_invert(m)
	testing.expect(t, ok, "invertible matrix")
	p := [2]f32{4, 9}
	transform_test_point(t, transform_apply(inv, transform_apply(m, p)), p)
	_, zero_ok := transform_invert(transform_scale(0, 1))
	testing.expect(t, !zero_ok, "singular scale rejected")
	_, zero_matrix_ok := transform_invert({})
	testing.expect(t, !zero_matrix_ok, "zero matrix rejected")
	_, inf_ok := transform_invert(transform_translate(math.INF_F32, 0))
	testing.expect(t, !inf_ok, "non-finite rejected")
	testing.expect(t, !transform_is_finite(transform_translate(math.INF_F32, 0)))
}

@(test)
test_transform_determinant_and_scale :: proc(t: ^testing.T) {
	testing.expect(t, transform_determinant(transform_scale(2, 3)) == 6)
	testing.expect(t, transform_scale_factor(transform_scale(2, 3)) == 3)
	testing.expect(t, transform_scale_factor(transform_identity()) == 1)
	testing.expect(t, abs(transform_scale_factor(transform_rotate(1.2)) - 1) < 0.0001)
	// A mirrored matrix has a negative determinant.
	testing.expect(t, transform_determinant(transform_scale(-1, 1)) == -1)
}

@(test)
test_canvas_transform_stack :: proc(t: ^testing.T) {
	pixels: [16]u32
	c := canvas_make(pixels[:], 4, 4, 4)
	testing.expect(t, transform_is_identity(canvas_current_transform(&c)))
	testing.expect(t, canvas_push_transform(&c))
	canvas_translate(&c, 5, 7)
	transform_test_point(t, transform_apply(canvas_current_transform(&c), {0, 0}), {5, 7})
	testing.expect(t, canvas_push_transform(&c))
	canvas_scale(&c, 2, 2)
	// Post-multiply: scale acts in the translated user space.
	transform_test_point(t, transform_apply(canvas_current_transform(&c), {1, 0}), {7, 7})
	testing.expect(t, canvas_pop_transform(&c))
	transform_test_point(t, transform_apply(canvas_current_transform(&c), {1, 0}), {6, 7})
	testing.expect(t, canvas_pop_transform(&c))
	testing.expect(t, transform_is_identity(canvas_current_transform(&c)))
	testing.expect(t, !canvas_pop_transform(&c), "empty pop fails without change")
	// Overflow: exactly TRANSFORM_STACK_MAX pushes succeed.
	for _ in 0 ..< TRANSFORM_STACK_MAX {
		testing.expect(t, canvas_push_transform(&c))
	}
	testing.expect(t, !canvas_push_transform(&c), "full stack push fails")
	for _ in 0 ..< TRANSFORM_STACK_MAX {
		testing.expect(t, canvas_pop_transform(&c))
	}
	canvas_set_transform(&c, transform_translate(1, 2))
	canvas_reset_transform(&c)
	testing.expect(t, transform_is_identity(canvas_current_transform(&c)))
}

@(test)
test_canvas_transform_zero_value :: proc(t: ^testing.T) {
	// A zero Canvas reads as identity until a transform is set, so
	// hand-built canvases never collapse points to the origin.
	c: Canvas
	testing.expect(t, transform_is_identity(canvas_current_transform(&c)))
	canvas_translate(&c, 1, 2)
	transform_test_point(t, transform_apply(canvas_current_transform(&c), {0, 0}), {1, 2})
	testing.expect(t, canvas_push_transform(&c))
	testing.expect(t, canvas_pop_transform(&c))
}
