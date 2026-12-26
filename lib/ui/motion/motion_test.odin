#+build !js
package motion

import "core:math"
import "core:testing"

// ref_bezier is an independent f64 bisection of a CSS cubic-bezier.
@(private = "file")
ref_bezier :: proc(x1, y1, x2, y2, t: f64) -> f64 {
	at :: proc(p1, p2, s: f64) -> f64 {
		u := 1 - s
		return 3 * u * u * s * p1 + 3 * u * s * s * p2 + s * s * s
	}
	lo, hi := f64(0), f64(1)
	for _ in 0 ..< 100 {
		mid := (lo + hi) / 2
		if at(x1, x2, mid) < t {
			lo = mid
		} else {
			hi = mid
		}
	}
	return at(y1, y2, (lo + hi) / 2)
}

@(private = "file")
ref_bounce :: proc(t: f64) -> f64 {
	n, d := 7.5625, 2.75
	u := t
	if u < 1 / d {
		return n * u * u
	}
	if u < 2 / d {
		u -= 1.5 / d
		return n * u * u + 0.75
	}
	if u < 2.5 / d {
		u -= 2.25 / d
		return n * u * u + 0.9375
	}
	u -= 2.625 / d
	return n * u * u + 0.984375
}

@(private = "file")
ref_ease :: proc(e: Ease, t: f64) -> f64 {
	b :: ref_bezier
	switch e {
	case .Default:       return b(.2, .8, .2, 1, t)
	case .Linear:        return b(0, 0, 1, 1, t)
	case .Ease:          return b(.25, .1, .25, 1, t)
	case .Ease_In:       return b(.42, 0, 1, 1, t)
	case .Ease_Out:      return b(0, 0, .58, 1, t)
	case .Ease_In_Out:   return b(.42, 0, .58, 1, t)
	case .In_Sine:       return b(.12, 0, .39, 0, t)
	case .Out_Sine:      return b(.61, 1, .88, 1, t)
	case .In_Out_Sine:   return b(.37, 0, .63, 1, t)
	case .In_Quad:       return b(.11, 0, .5, 0, t)
	case .Out_Quad:      return b(.5, 1, .89, 1, t)
	case .In_Out_Quad:   return b(.45, 0, .55, 1, t)
	case .In_Cubic:      return b(.32, 0, .67, 0, t)
	case .Out_Cubic:     return b(.33, 1, .68, 1, t)
	case .In_Out_Cubic:  return b(.65, 0, .35, 1, t)
	case .In_Quart:      return b(.5, 0, .75, 0, t)
	case .Out_Quart:     return b(.25, 1, .5, 1, t)
	case .In_Out_Quart:  return b(.76, 0, .24, 1, t)
	case .In_Expo:       return b(.7, 0, .84, 0, t)
	case .Out_Expo:      return b(.16, 1, .3, 1, t)
	case .In_Out_Expo:   return b(.87, 0, .13, 1, t)
	case .In_Circ:       return b(.55, 0, 1, .45, t)
	case .Out_Circ:      return b(0, .55, .45, 1, t)
	case .In_Back:       return b(.36, 0, .66, -.56, t)
	case .Out_Back:      return b(.34, 1.56, .64, 1, t)
	case .In_Out_Back:   return b(.68, -.6, .32, 1.6, t)
	case .Spring_Soft:   return 1 - math.exp(-6 * t) * math.cos(9 * t)
	case .Spring_Bouncy: return 1 - math.exp(-4.5 * t) * math.cos(18 * t)
	case .Bounce:        return ref_bounce(t)
	case .Steps_4:       return min(1, math.floor(t * 4) / 3)
	}
	return 0
}

@(test)
test_every_ease_matches_the_f64_reference :: proc(t: ^testing.T) {
	testing.expect_value(t, len(Ease), 30)
	for e in Ease {
		m := Motion{ease = e}
		testing.expect_value(t, progress(m, 0), f32(0))
		testing.expect_value(t, progress(m, -1), f32(0))
		testing.expect_value(t, progress(m, 1), f32(1))
		testing.expect_value(t, progress(m, 2), f32(1))
		worst, at: f64
		for i in 1 ..< 2000 {
			x := f32(i) / 2000
			d := abs(f64(progress(m, x)) - ref_ease(e, f64(x)))
			if d > worst {
				worst, at = d, f64(x)
			}
		}
		testing.expectf(t, worst <= 1e-4, "%v: error %v at t=%v", e, worst, at)
	}
}

@(test)
test_custom_curve_wins_over_ease :: proc(t: ^testing.T) {
	m := Motion{ease = .Linear, curve = {0.2, 0.8, 0.2, 1}}
	testing.expect_value(t, progress(m, 0.5), progress({}, 0.5))
	// Infinite slope in the middle: the solver still converges.
	steep := Motion{curve = {1, 0, 0, 1}}
	for i in 1 ..< 1000 {
		x := f32(i) / 1000
		d := abs(f64(progress(steep, x)) - ref_bezier(1, 0, 0, 1, f64(x)))
		testing.expectf(t, d <= 1e-4, "steep: error %v at t=%v", d, x)
	}
}

@(test)
test_bad_curve_numbers_give_finite_results :: proc(t: ^testing.T) {
	bad := [?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1), 1e38, -1e38, -3, 7}
	for a in bad {
		for b in bad {
			for x in ([?]f32{0.001, 0.25, 0.5, 0.75, 0.999}) {
				v := progress({curve = {a, b, b, a}}, x)
				testing.expectf(t, !math.is_nan(v) && !math.is_inf(v), "curve %v %v at %v gave %v", a, b, x, v)
			}
		}
	}
	// x control points are limited to 0..1, as in CSS.
	testing.expect_value(t, progress({curve = {-5, 0.5, 9, 0.5}}, 0.3), progress({curve = {0, 0.5, 1, 0.5}}, 0.3))
	testing.expect_value(t, progress({}, math.nan_f32()), f32(1))
}

@(test)
test_merged_and_duration :: proc(t: ^testing.T) {
	base := Motion{ease = .Out_Back, ms = 200}
	testing.expect_value(t, merged({}, base), base)
	testing.expect_value(t, merged({ms = 50}, base), Motion{ease = .Out_Back, ms = 50})
	testing.expect_value(t, merged({ease = .Linear}, base), Motion{ease = .Linear, ms = 200})
	custom := Curve{0.2, 0.8, 0.2, 1}
	testing.expect_value(t, merged({curve = custom}, base), Motion{curve = custom, ms = 200})
	testing.expect_value(t, merged({}, {curve = custom}), Motion{curve = custom})
	set: Set
	testing.expect_value(t, duration_ns(set.fast, FAST_MS), u64(90_000_000))
	testing.expect_value(t, duration_ns(set.mid, MID_MS), u64(140_000_000))
	testing.expect_value(t, duration_ns(set.slow, SLOW_MS), u64(220_000_000))
	testing.expect_value(t, duration_ns(base, FAST_MS), u64(200_000_000))
	testing.expect_value(t, duration_ns({ms = -1}, FAST_MS), u64(0))
}
