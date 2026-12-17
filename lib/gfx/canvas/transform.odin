// 2D affine transforms for onaz:gfx/canvas: a point matrix type
// plus a push/pop transform stack on the Canvas. Path drawing
// (fill_path, fill_path_builder, stroke_path and, when the transform
// is not the identity, the fill_* shape procs) transforms user-space
// points by the canvas's current transform at draw time. Device-space
// operations (clear, clip, blits, mask/bitmap blends) ignore it.
package canvas

import "core:math"

// Affine is a 2D affine matrix mapping a point (x, y) to
// (a*x + c*y + e, b*x + d*y + f). The zero value is the singular
// zero matrix, not the identity; the canvas treats an unset
// transform (never canvas_make'd, or a Canvas built by hand) as the
// identity, see canvas_current_transform.
Affine :: struct {
	a, b, c, d, e, f: f32,
}

// AFFINE_IDENTITY maps every point to itself.
AFFINE_IDENTITY :: Affine{1, 0, 0, 1, 0, 0}

// TRANSFORM_STACK_MAX bounds the canvas transform stack depth.
TRANSFORM_STACK_MAX :: 32

// transform_identity returns the identity matrix.
transform_identity :: proc() -> Affine {
	return AFFINE_IDENTITY
}

// transform_translate returns a translation matrix.
transform_translate :: proc(tx, ty: f32) -> Affine {
	return {1, 0, 0, 1, tx, ty}
}

// transform_scale returns a scaling matrix.
transform_scale :: proc(sx, sy: f32) -> Affine {
	return {sx, 0, 0, sy, 0, 0}
}

// transform_rotate returns a rotation by angle radians. Coordinates
// are y-down (screen) coordinates, so a positive angle rotates
// clockwise on screen: (1, 0) rotated by +90 degrees is (0, 1).
transform_rotate :: proc(angle: f32) -> Affine {
	cs := math.cos(angle)
	sn := math.sin(angle)
	return {cs, sn, -sn, cs, 0, 0}
}

// transform_skew returns a skew matrix for the given x and y skew
// angles in radians: x' = x + tan(angle_x)*y, y' = tan(angle_y)*x + y.
transform_skew :: proc(angle_x, angle_y: f32) -> Affine {
	return {1, math.tan(angle_y), math.tan(angle_x), 1, 0, 0}
}

// transform_multiply returns m * n: the matrix that applies n to a
// point first and m second, i.e.
// transform_apply(transform_multiply(m, n), p) ==
// transform_apply(m, transform_apply(n, p)).
transform_multiply :: proc(m, n: Affine) -> Affine {
	return {
		m.a * n.a + m.c * n.b,
		m.b * n.a + m.d * n.b,
		m.a * n.c + m.c * n.d,
		m.b * n.c + m.d * n.d,
		m.a * n.e + m.c * n.f + m.e,
		m.b * n.e + m.d * n.f + m.f,
	}
}

// transform_apply maps one point by m.
transform_apply :: proc(m: Affine, p: [2]f32) -> [2]f32 {
	return {m.a * p[0] + m.c * p[1] + m.e, m.b * p[0] + m.d * p[1] + m.f}
}

// transform_determinant returns a*d - b*c.
transform_determinant :: proc(m: Affine) -> f32 {
	return m.a * m.d - m.b * m.c
}

// transform_scale_factor returns the larger length of the two basis
// images (the images of (1, 0) and (0, 1)). For a uniform-scale
// matrix this is the scale; under rotation/shear it is an upper bound
// on how far the matrix can stretch a length.
transform_scale_factor :: proc(m: Affine) -> f32 {
	return max(math.sqrt(m.a * m.a + m.b * m.b), math.sqrt(m.c * m.c + m.d * m.d))
}

// transform_is_identity reports an exact identity matrix.
transform_is_identity :: proc(m: Affine) -> bool {
	return m == AFFINE_IDENTITY
}

// transform_is_finite reports whether every component is finite
// (neither NaN nor infinite).
transform_is_finite :: proc(m: Affine) -> bool {
	values := [6]f32{m.a, m.b, m.c, m.d, m.e, m.f}
	for v in values {
		if v != v || abs(v) == math.INF_F32 {
			return false
		}
	}
	return true
}

// transform_invert returns the inverse of m, or false (and the zero
// matrix) when m is singular or non-finite.
@(require_results)
transform_invert :: proc(m: Affine) -> (Affine, bool) {
	det := transform_determinant(m)
	if det == 0 || det != det || abs(det) == math.INF_F32 || !transform_is_finite(m) {
		return {}, false
	}
	inv := Affine{
		a = m.d / det,
		b = -m.b / det,
		c = -m.c / det,
		d = m.a / det,
	}
	inv.e = -(inv.a * m.e + inv.c * m.f)
	inv.f = -(inv.b * m.e + inv.d * m.f)
	if !transform_is_finite(inv) {
		return {}, false
	}
	return inv, true
}

// canvas_current_transform returns the canvas transform. A canvas
// whose transform was never set (canvas_make always sets the
// identity) reads as the identity, so a hand-built Canvas{} behaves
// like an untransformed one instead of collapsing every point to 0.
canvas_current_transform :: proc(c: ^Canvas) -> Affine {
	if c == nil || !c.transform_set {
		return AFFINE_IDENTITY
	}
	return c.transform
}

// canvas_set_transform replaces the current transform outright
// (the HTML-canvas setTransform contract).
canvas_set_transform :: proc(c: ^Canvas, m: Affine) {
	if c == nil {
		return
	}
	c.transform = m
	c.transform_set = true
}

// canvas_reset_transform restores the identity transform.
canvas_reset_transform :: proc(c: ^Canvas) {
	canvas_set_transform(c, AFFINE_IDENTITY)
}

// canvas_concat_transform post-multiplies the current transform by
// m: m acts in the current user space, so a point drawn afterwards
// lands at current * m * p. This is the composition canvas_translate,
// canvas_scale, canvas_rotate and canvas_skew build on.
canvas_concat_transform :: proc(c: ^Canvas, m: Affine) {
	canvas_set_transform(c, transform_multiply(canvas_current_transform(c), m))
}

// canvas_translate moves the user-space origin by (tx, ty).
canvas_translate :: proc(c: ^Canvas, tx, ty: f32) {
	canvas_concat_transform(c, transform_translate(tx, ty))
}

// canvas_scale scales user space by (sx, sy) about its origin.
canvas_scale :: proc(c: ^Canvas, sx, sy: f32) {
	canvas_concat_transform(c, transform_scale(sx, sy))
}

// canvas_rotate rotates user space by angle radians (clockwise on
// screen for a positive angle, y-down coordinates).
canvas_rotate :: proc(c: ^Canvas, angle: f32) {
	canvas_concat_transform(c, transform_rotate(angle))
}

// canvas_skew skews user space by the given x and y angles.
canvas_skew :: proc(c: ^Canvas, angle_x, angle_y: f32) {
	canvas_concat_transform(c, transform_skew(angle_x, angle_y))
}

// canvas_push_transform saves the current transform on the stack.
// False (no state change) when the stack is full.
@(require_results)
canvas_push_transform :: proc(c: ^Canvas) -> bool {
	if c == nil || c.transform_depth >= TRANSFORM_STACK_MAX {
		return false
	}
	c.transform_stack[c.transform_depth] = canvas_current_transform(c)
	c.transform_depth += 1
	c.transform_set = true
	return true
}

// canvas_pop_transform restores the most recently pushed transform.
// False (no state change) when the stack is empty.
@(require_results)
canvas_pop_transform :: proc(c: ^Canvas) -> bool {
	if c == nil || c.transform_depth <= 0 {
		return false
	}
	c.transform_depth -= 1
	c.transform = c.transform_stack[c.transform_depth]
	c.transform_set = true
	return true
}

// canvas_save is an alias for canvas_push_transform.
canvas_save :: canvas_push_transform

// canvas_restore is an alias for canvas_pop_transform.
canvas_restore :: canvas_pop_transform
