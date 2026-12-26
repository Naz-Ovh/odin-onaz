// Smooth scrolling for onaz:ui: eased wheel, keyboard and page
// targets in scroll containers and lists/tables. Thumb drags and
// ensure-visible jumps stay instant and cancel any flight. Scroll
// timing and curve are fixed; theme motion does not change them.
package ui

ANIM_SCROLL_MS :: 200
ANIM_SCROLL_NS :: u64(ANIM_SCROLL_MS) * NS_PER_MS
ANIM_SCROLL_MIN_NS :: u64(100) * NS_PER_MS
ANIM_SCROLL_SPEED_MIN_NS :: u64(50) * NS_PER_MS
ANIM_SCROLL_REPEAT_GAP_NS :: u64(250) * NS_PER_MS

// anim_ease_out_cubic maps linear t in [0,1] to an ease-out
// curve (fast start, soft landing): 1-(1-t)^3. Scrolling only.
anim_ease_out_cubic :: proc(t: f32) -> f32 {
	if t <= 0 {
		return 0
	}
	if t >= 1 {
		return 1
	}
	u := 1 - t
	return 1 - u * u * u
}

// anim_scalar evaluates one scroll transition at the context
// clock. Reduced motion, an unset clock and zero duration all
// settle at `to`, the exact target position.
anim_scalar :: proc(ctx: ^Context, from: f32, to: f32, start: u64, dur: u64) -> f32 {
	if !anim_smooths(ctx) || dur == 0 {
		return to
	}
	if ctx.anim_now_ns <= start {
		return from
	}
	if ctx.anim_now_ns - start >= dur {
		return to
	}
	t := f32(f64(ctx.anim_now_ns - start) / f64(dur))
	return from + (to - from) * anim_ease_out_cubic(t)
}

anim_scroll_dur :: proc(e: ^Anim_Entry) -> u64 {
	return u64(e.scroll_dur_ns) if e.scroll_dur_ns > 0 else ANIM_SCROLL_NS
}

anim_scroll_max :: proc(ctx: ^Context, n: ^Node) -> (max_x: i32, max_y: i32) {
	#partial switch n.kind {
	case .Scroll_Area:
		return max(0, sat_i32(i64(n.content_w) - i64(n.c_rect.w))),
			max(0, sat_i32(i64(n.content_h) - i64(n.c_rect.h)))
	case .List, .Table, .Tree_View:
		return h_max_scroll(ctx, n), lt_max_scroll(ctx, n)
	case:
		return 0, 0
	}
}

// anim_scroll_duration_ns computes a distance and velocity-aware
// scroll duration: 200 ms for <= 120 logical px, linear to 100 ms
// at >= 480 logical px, tightened by repeated ticks within 250 ms.
anim_scroll_duration_ns :: proc(ctx: ^Context, e: ^Anim_Entry, dx: i32, dy: i32) -> u64 {
	scale := i64(ctx.scale) if ctx.scale > 1000 else 1000
	adx := abs(i64(dx))
	ady := abs(i64(dy))
	d_log := (max(adx, ady) * 1000) / scale
	dist_dur: u64
	if d_log <= 120 {
		dist_dur = ANIM_SCROLL_NS
	} else if d_log >= 480 {
		dist_dur = ANIM_SCROLL_MIN_NS
	} else {
		span := ANIM_SCROLL_NS - ANIM_SCROLL_MIN_NS
		dist_dur = ANIM_SCROLL_NS - (u64(d_log - 120) * span) / 360
	}
	dur := dist_dur
	if e.scroll_last_input_ns > 0 && ctx.anim_now_ns >= e.scroll_last_input_ns {
		dt := ctx.anim_now_ns - e.scroll_last_input_ns
		if dt <= ANIM_SCROLL_REPEAT_GAP_NS {
			if e.scroll_interval_n < 3 {
				e.scroll_intervals_ns[e.scroll_interval_n] = u32(dt)
				e.scroll_interval_n += 1
			} else {
				e.scroll_intervals_ns[0] = e.scroll_intervals_ns[1]
				e.scroll_intervals_ns[1] = e.scroll_intervals_ns[2]
				e.scroll_intervals_ns[2] = u32(dt) // dt <= the repeat gap
			}
			sum: u64 = 0
			for i in 0..<int(e.scroll_interval_n) {
				sum += u64(e.scroll_intervals_ns[i])
			}
			avg := sum / u64(e.scroll_interval_n)
			speed_dur := clamp(avg * 2, ANIM_SCROLL_SPEED_MIN_NS, ANIM_SCROLL_NS)
			dur = min(dist_dur, speed_dur)
		} else {
			e.scroll_interval_n = 0
		}
	}
	e.scroll_last_input_ns = ctx.anim_now_ns
	return dur
}

anim_scroll_pos_at :: proc(ctx: ^Context, e: ^Anim_Entry) -> (i32, i32) {
	if !anim_smooths(ctx) || !e.scroll_on {
		return e.scroll_to_x, e.scroll_to_y
	}
	dur := anim_scroll_dur(e)
	lerp_i :: proc(ctx: ^Context, from: i32, to: i32, start: u64, dur: u64) -> i32 {
		tt := anim_scalar(ctx, 0, 1, start, dur)
		if tt <= 0 {
			return from
		}
		if tt >= 1 {
			return to
		}
		v := f32(from) + f32(i64(to) - i64(from)) * tt + 0.5
		if v < 0 {
			v = 0
		}
		return i32(v)
	}
	return lerp_i(ctx, e.scroll_from_x, e.scroll_to_x, e.scroll_start, dur),
		lerp_i(ctx, e.scroll_from_y, e.scroll_to_y, e.scroll_start, dur)
}

// anim_scroll_pos is the position wheel/keyboard deltas base
// on: the in-flight target when a flight is running (so rapid
// wheels accumulate), else the committed offsets.
anim_scroll_pos :: proc(ctx: ^Context, n: ^Node) -> (i32, i32) {
	e := anim_entry_for_node(ctx, n)
	if e != nil && e.scroll_on {
		return e.scroll_to_x, e.scroll_to_y
	}
	return n.scroll_x, n.scroll_y
}

// anim_sync_scroll writes the eased offsets for the clock time
// into the node and lands the flight at its target when done.
anim_sync_scroll :: proc(ctx: ^Context, n: ^Node, e: ^Anim_Entry) {
	max_x, max_y := anim_scroll_max(ctx, n)
	e.scroll_to_x = clamp(e.scroll_to_x, 0, max_x)
	e.scroll_to_y = clamp(e.scroll_to_y, 0, max_y)
	if !anim_smooths(ctx) {
		n.scroll_x, n.scroll_y = e.scroll_to_x, e.scroll_to_y
		e.scroll_on = false
		return
	}
	x, y := anim_scroll_pos_at(ctx, e)
	n.scroll_x, n.scroll_y = x, y
	dur := anim_scroll_dur(e)
	if ctx.anim_now_ns >= e.scroll_start && ctx.anim_now_ns - e.scroll_start >= dur {
		n.scroll_x, n.scroll_y = e.scroll_to_x, e.scroll_to_y
		e.scroll_on = false
		e.dirty = true
	}
}

// anim_scroll_set targets new offsets: an eased flight when
// animation is live, an instant set otherwise (no pool, no
// clock tick yet, or reduced motion). Targets clamp to the
// node's current scroll range.
anim_scroll_set :: proc(ctx: ^Context, n: ^Node, want_x: i32, want_y: i32) {
	if ctx == nil || n == nil {
		return
	}
	max_x, max_y := anim_scroll_max(ctx, n)
	wx := clamp(want_x, 0, max_x)
	wy := clamp(want_y, 0, max_y)
	if !anim_smooths(ctx) {
		n.scroll_x, n.scroll_y = wx, wy
		if e := anim_entry_for_node(ctx, n); e != nil {
			e.scroll_on = false
			e.scroll_to_x, e.scroll_to_y = wx, wy
		}
		return
	}
	idx := lt_index_of(ctx, n)
	if idx < 0 {
		n.scroll_x, n.scroll_y = wx, wy
		return
	}
	e := anim_entry_at(ctx, idx)
	if e == nil {
		e = anim_entry_alloc(ctx, idx, n)
		if e == nil {
			n.scroll_x, n.scroll_y = wx, wy
			return
		}
	}
	cx, cy := n.scroll_x, n.scroll_y
	if e.scroll_on {
		cx, cy = anim_scroll_pos_at(ctx, e)
	}
	e.scroll_from_x, e.scroll_from_y = cx, cy
	e.scroll_to_x, e.scroll_to_y = wx, wy
	e.scroll_start = ctx.anim_now_ns
	e.scroll_dur_ns = u32(anim_scroll_duration_ns(ctx, e, wx - cx, wy - cy)) // <= 200 ms
	e.scroll_on = !(wx == cx && wy == cy)
	if !e.scroll_on {
		n.scroll_x, n.scroll_y = wx, wy
	}
}

// anim_scroll_cancel drops any in-flight scroll on n (thumb
// drags and ensure-visible jumps own the offsets directly).
anim_scroll_cancel :: proc(ctx: ^Context, n: ^Node) {
	e := anim_entry_for_node(ctx, n)
	if e != nil {
		e.scroll_on = false
		e.scroll_to_x, e.scroll_to_y = n.scroll_x, n.scroll_y
	}
}