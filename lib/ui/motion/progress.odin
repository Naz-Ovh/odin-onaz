// Evaluation of a Motion's shape at a linear time t.
package motion

import "core:math"

// Control points of the Bezier eases, copied from the EASE table of
// docs/design/final-style.html. Spring, Bounce and Steps entries are
// unused: progress computes those from their own formulas.
@(private, rodata)
EASE_CURVES := [Ease]Curve {
	.Default       = {0.2, 0.8, 0.2, 1},
	.Linear        = {0, 0, 1, 1},
	.Ease          = {0.25, 0.1, 0.25, 1},
	.Ease_In       = {0.42, 0, 1, 1},
	.Ease_Out      = {0, 0, 0.58, 1},
	.Ease_In_Out   = {0.42, 0, 0.58, 1},
	.In_Sine       = {0.12, 0, 0.39, 0},
	.Out_Sine      = {0.61, 1, 0.88, 1},
	.In_Out_Sine   = {0.37, 0, 0.63, 1},
	.In_Quad       = {0.11, 0, 0.5, 0},
	.Out_Quad      = {0.5, 1, 0.89, 1},
	.In_Out_Quad   = {0.45, 0, 0.55, 1},
	.In_Cubic      = {0.32, 0, 0.67, 0},
	.Out_Cubic     = {0.33, 1, 0.68, 1},
	.In_Out_Cubic  = {0.65, 0, 0.35, 1},
	.In_Quart      = {0.5, 0, 0.75, 0},
	.Out_Quart     = {0.25, 1, 0.5, 1},
	.In_Out_Quart  = {0.76, 0, 0.24, 1},
	.In_Expo       = {0.7, 0, 0.84, 0},
	.Out_Expo      = {0.16, 1, 0.3, 1},
	.In_Out_Expo   = {0.87, 0, 0.13, 1},
	.In_Circ       = {0.55, 0, 1, 0.45},
	.Out_Circ      = {0, 0.55, 0.45, 1},
	.In_Back       = {0.36, 0, 0.66, -0.56},
	.Out_Back      = {0.34, 1.56, 0.64, 1},
	.In_Out_Back   = {0.68, -0.6, 0.32, 1.6},
	.Spring_Soft   = {},
	.Spring_Bouncy = {},
	.Bounce        = {},
	.Steps_4       = {},
}

// CURVE_Y_LIMIT bounds custom y control points so results stay finite.
@(private)
CURVE_Y_LIMIT :: f64(16)

// progress maps linear time t to the eased position: exactly 0 at
// t <= 0 and exactly 1 at t >= 1 (or NaN). Back and spring shapes
// leave 0..1 in between.
progress :: proc "contextless" (m: Motion, t: f32) -> f32 {
	if t <= 0 {
		return 0
	}
	if !(t < 1) {
		return 1
	}
	if m.curve != {} {
		return bezier(m.curve, t)
	}
	switch m.ease {
	case .Linear:
		return t
	case .Spring_Soft:
		return spring(6, 9, t)
	case .Spring_Bouncy:
		return spring(4.5, 18, t)
	case .Bounce:
		return bounce(t)
	case .Steps_4:
		return min(1, f32(i32(t * 4)) / 3)
	case .Default, .Ease, .Ease_In, .Ease_Out, .Ease_In_Out, .In_Sine, .Out_Sine, .In_Out_Sine, .In_Quad, .Out_Quad, .In_Out_Quad, .In_Cubic, .Out_Cubic, .In_Out_Cubic, .In_Quart, .Out_Quart, .In_Out_Quart, .In_Expo, .Out_Expo, .In_Out_Expo, .In_Circ, .Out_Circ, .In_Back, .Out_Back, .In_Out_Back:
		return bezier(EASE_CURVES[m.ease], t)
	}
	return t // a value outside the enum animates linearly
}

// spring is a damped cosine settling on 1.
@(private)
spring :: proc "contextless" (damping, frequency, t: f32) -> f32 {
	return 1 - math.exp_f32(-damping * t) * math.cos_f32(frequency * t)
}

// bounce is the four-arc ease-out bounce.
@(private)
bounce :: proc "contextless" (t: f32) -> f32 {
	N :: f32(7.5625)
	D :: f32(2.75)
	u := t
	switch {
	case u < 1 / D:
		return N * u * u
	case u < 2 / D:
		u -= 1.5 / D
		return N * u * u + 0.75
	case u < 2.5 / D:
		u -= 2.25 / D
		return N * u * u + 0.9375
	}
	u -= 2.625 / D
	return N * u * u + 0.984375
}

// bezier solves x(s) = t by Newton steps kept inside a shrinking
// bracket (bisection when a step leaves it), then returns y(s).
// x is monotonic because x1 and x2 are limited to 0..1, as in CSS.
@(private)
bezier :: proc "contextless" (c: Curve, t: f32) -> f32 {
	// limit maps NaN to 0 and bounds everything else.
	limit :: proc "contextless" (v: f32, lo, hi: f64) -> f64 {
		if v != v {
			return 0
		}
		return clamp(f64(v), lo, hi)
	}
	x1 := limit(c.x1, 0, 1)
	x2 := limit(c.x2, 0, 1)
	y1 := limit(c.y1, -CURVE_Y_LIMIT, CURVE_Y_LIMIT)
	y2 := limit(c.y2, -CURVE_Y_LIMIT, CURVE_Y_LIMIT)
	// Polynomial form: ((a*s + b)*s + c)*s.
	cx := 3 * x1
	bx := 3 * (x2 - x1) - cx
	ax := 1 - cx - bx
	target := f64(t)
	lo, hi := f64(0), f64(1)
	s := target
	for _ in 0 ..< 40 {
		err := ((ax * s + bx) * s + cx) * s - target
		if abs(err) < 1e-9 {
			break
		}
		if err < 0 {
			lo = s
		} else {
			hi = s
		}
		slope := (3 * ax * s + 2 * bx) * s + cx
		next := s - err / slope if slope > 1e-9 else lo
		if !(next > lo && next < hi) {
			next = (lo + hi) / 2
		}
		s = next
	}
	cy := 3 * y1
	by := 3 * (y2 - y1) - cy
	ay := 1 - cy - by
	return f32(((ay * s + by) * s + cy) * s)
}
