// Animation clock and small transitions for onaz:ui. The HOST owns
// time: context_tick before dispatch and frame_begin, then
// context_next_frame_at after both ((0, false) = block, no timer).
// Entries live in Config.anims only while something is in flight or
// held; a nil pool, reduced motion and an unset clock are instant.
package ui

import "onaz:gfx/canvas"
import "onaz:ui/motion"

// ANIM_FRAME_MS caps how far ahead context_next_frame_at promises
// the next frame: the timed-wake fallback bound.
ANIM_FRAME_MS :: 16

NS_PER_MS :: u64(1_000_000)
ANIM_FRAME_NS :: u64(ANIM_FRAME_MS) * NS_PER_MS

// ANIM_UNSHOWN is the start of a combo list fade that waits for its
// first paint; until then it rests on its first frame.
ANIM_UNSHOWN :: max(u64)

// Anim_Channel is one scalar transition of a node. Value is the
// switch knob, the checkbox/radio fill or the progress fraction.
Anim_Channel :: enum u8 {
	Hover,
	Press,
	Value,
	Focus,
}

// Anim_Entry is one node's transition state in the side pool.
// A channel is in flight while from != to; val is its amount at
// eval_ns, computed once per clock step and read by paint. The
// zero entry is free and inert.
Anim_Entry :: struct {
	used:              bool,
	scroll_on:         bool,
	dirty:             bool,
	scroll_interval_n: u8,
	index:             i32,
	generation:        u32,
	scroll_dur_ns:     u32,
	id_hash:           u64,
	eval_ns:           u64,

	start: [Anim_Channel]u64,
	from:  [Anim_Channel]f32,
	to:    [Anim_Channel]f32,
	val:   [Anim_Channel]f32,

	scroll_from_x:        i32,
	scroll_from_y:        i32,
	scroll_to_x:          i32,
	scroll_to_y:          i32,
	scroll_start:         u64,
	scroll_last_input_ns: u64,
	scroll_intervals_ns:  [3]u32,
}

anim_smooths :: proc(ctx: ^Context) -> bool {
	return ctx != nil && len(ctx.anims) > 0 && ctx.anim_clock_set && !ctx.reduced_motion
}

// blend_color lerps two premultiplied ARGB colours per channel
// (alpha included). t<=0 returns a and t>=1 returns b exactly,
// which is what keeps settled pixels byte-identical.
blend_color :: proc(a: canvas.Color, b: canvas.Color, t: f32) -> canvas.Color {
	if t <= 0 {
		return a
	}
	if t >= 1 {
		return b
	}
	lerp_ch :: proc(x: u32, y: u32, t: f32) -> u32 {
		v := f32(x) + f32(i32(y) - i32(x)) * t + 0.5
		if v < 0 {
			return 0
		}
		if v > 255 {
			return 255
		}
		return u32(v)
	}
	av := u32(a)
	bv := u32(b)
	r := lerp_ch((av >> 16) & 0xff, (bv >> 16) & 0xff, t)
	g := lerp_ch((av >> 8) & 0xff, (bv >> 8) & 0xff, t)
	bl := lerp_ch(av & 0xff, bv & 0xff, t)
	al := lerp_ch(av >> 24, bv >> 24, t)
	return canvas.Color(al << 24 | r << 16 | g << 8 | bl)
}

// anim_value_target is where the value channel of n should rest.
anim_value_target :: proc(n: ^Node) -> f32 {
	#partial switch n.kind {
	case .Toggle, .Toggle_Switch, .Radio:
		return 1 if n.c_value else 0
	case .Checkbox:
		return 1 if n.c_value || n.c_indet else 0
	case .Combo_Box:
		return 1 if n.c_value else 0
	case .Progress:
		return n.c_frac
	case:
		return 0
	}
}

// anim_channel_motion picks one channel's curve and time: the node's
// own Common_Opts.motion, and the theme's for what that leaves unset.
anim_channel_motion :: proc(ctx: ^Context, n: ^Node, ch: Anim_Channel) -> (m: motion.Motion, dur: u64) {
	set: motion.Set
	if ctx.theme != nil {
		set = ctx.theme.motion
	}
	default_ms: i32 = motion.FAST_MS
	m = set.fast
	if ch == .Value {
		#partial switch n.kind {
		case .Toggle, .Toggle_Switch, .Combo_Box:
			m, default_ms = set.mid, motion.MID_MS
		case .Progress:
			m, default_ms = set.slow, motion.SLOW_MS
		}
	}
	if n.c_motion != 0 {
		own := committed_motion(ctx, n)
		if own.ms == 0 {
			own.ms = m.ms
		}
		m = own
	}
	return m, motion.duration_ns(m, default_ms)
}

// anim_step evaluates every channel in flight at the clock time,
// once per clock step. A finished channel lands exactly on its
// target and dirties the entry so that frame is painted.
anim_step :: proc(ctx: ^Context, n: ^Node, e: ^Anim_Entry) {
	smooth := anim_smooths(ctx)
	if smooth && e.eval_ns == ctx.anim_now_ns {
		return
	}
	e.eval_ns = ctx.anim_now_ns
	for ch in Anim_Channel {
		if e.from[ch] == e.to[ch] {
			continue
		}
		m, dur := anim_channel_motion(ctx, n, ch)
		elapsed := ctx.anim_now_ns - min(ctx.anim_now_ns, e.start[ch])
		if !smooth || elapsed >= dur {
			e.from[ch] = e.to[ch]
			e.val[ch] = e.to[ch]
			e.dirty = e.dirty || smooth
		} else {
			t := f32(f64(elapsed) / f64(dur))
			e.val[ch] = e.from[ch] + (e.to[ch] - e.from[ch]) * motion.progress(m, t)
		}
	}
}

// anim_retarget starts a transition from the value on screen, or
// lands at once when this transition is instant.
anim_retarget :: proc(ctx: ^Context, n: ^Node, e: ^Anim_Entry, ch: Anim_Channel, desired: f32) {
	if desired == e.to[ch] {
		return
	}
	e.to[ch] = desired
	if _, dur := anim_channel_motion(ctx, n, ch); dur == 0 || !anim_smooths(ctx) {
		e.from[ch], e.val[ch] = desired, desired
		return
	}
	e.from[ch] = e.val[ch]
	e.start[ch] = ANIM_UNSHOWN if n.kind == .Combo_Box && ch == .Value else ctx.anim_now_ns
}

anim_color_kind :: proc(kind: Kind) -> bool {
	#partial switch kind {
	case .Button, .Icon_Button, .Chip, .Select_Button, .Nav_Row, .Toggle, .Toggle_Switch:
		return true
	case:
		return false
	}
}

anim_scroll_kind :: proc(kind: Kind) -> bool {
	#partial switch kind {
	case .Scroll_Area, .List, .Table:
		return true
	case:
		return false
	}
}

// anim_sync_node reconciles one committed node's desired
// transition targets (hover, press, value, focus) with its
// pool entry, starting transitions from the current animated
// values, advances any scroll flight to the clock time and
// releases an entry that came to rest.
anim_sync_node :: proc(ctx: ^Context, idx: i32) {
	n := &ctx.nodes[idx]
	// Nearly every node is at rest: nothing to look up.
	if n.anim_slot == 0 && !n.hovered && !n.pressed && idx != ctx.focus_idx {
		return
	}
	if !n.used || n.staged_new {
		return
	}
	kind := n.kind
	color_kind := anim_color_kind(kind)
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && focusable_kind(kind)
	hover_to: f32 = 1 if color_kind && n.hovered && !n.c_disabled else 0
	press_to: f32 = 1 if color_kind && n.pressed && !n.c_disabled else 0
	focus_to: f32 = 1 if focused else 0
	e := anim_entry_at(ctx, idx)
	if e == nil {
		if hover_to == 0 && press_to == 0 && focus_to == 0 {
			return
		}
		e = anim_entry_alloc(ctx, idx, n)
		if e == nil {
			return
		}
	}
	anim_step(ctx, n, e)
	anim_retarget(ctx, n, e, .Hover, hover_to)
	anim_retarget(ctx, n, e, .Press, press_to)
	anim_retarget(ctx, n, e, .Focus, focus_to)
	value_to := anim_value_target(n)
	// A combo list closes at once.
	if n.c_disabled || (kind == .Progress && n.c_prog_indet) || (kind == .Combo_Box && (!n.c_value || !n.c_visible)) {
		e.from[.Value], e.to[.Value], e.val[.Value] = value_to, value_to, value_to
	} else {
		anim_retarget(ctx, n, e, .Value, value_to)
	}
	if e.scroll_on {
		anim_sync_scroll(ctx, n, e)
	}
	if anim_entry_resting(e) {
		anim_entry_release(n, e)
	}
}

// anim_sync reconciles every committed node against the clock.
// It is called by context_tick, at the end of dispatch, and
// inside frame_begin/frame_end so paint always reads values
// for the current injected time. With no pool it is a no-op.
anim_sync :: proc(ctx: ^Context) {
	if ctx == nil || !ctx.initialized || len(ctx.anims) == 0 {
		return
	}
	for i in 1..<len(ctx.nodes) {
		anim_sync_node(ctx, i32(i))
	}
}

anim_next_deadline :: proc(ctx: ^Context) -> (u64, bool) {
	earliest: u64
	found := false
	consider :: proc(end: u64, earliest: ^u64, found: ^bool) {
		if !found^ || end < earliest^ {
			earliest^ = end
			found^ = true
		}
	}
	for i in 0..<len(ctx.anims) {
		e := &ctx.anims[i]
		if !e.used || anim_entry_dead(ctx, e) {
			continue
		}
		if anim_entry_moving(e) && anim_smooths(ctx) {
			n := &ctx.nodes[e.index]
			for ch in Anim_Channel {
				if e.from[ch] == e.to[ch] {
					continue
				}
				_, dur := anim_channel_motion(ctx, n, ch)
				if ctx.anim_now_ns >= e.start[ch] && ctx.anim_now_ns - e.start[ch] < dur {
					consider(e.start[ch] + dur, &earliest, &found)
				}
			}
		}
		if e.scroll_on {
			consider(e.scroll_start + anim_scroll_dur(e), &earliest, &found)
		}
	}
	return earliest, found
}

// anim_damage_active marks the UI dirty while any entry moves or
// has just landed; the display list diff finds the changed pixels.
anim_damage_active :: proc(ctx: ^Context) {
	if !anim_smooths(ctx) {
		return
	}
	for i in 0..<len(ctx.anims) {
		e := &ctx.anims[i]
		if !e.used || anim_entry_dead(ctx, e) {
			continue
		}
		if !e.dirty && anim_entry_settled(e) {
			continue
		}
		ctx.ui_dirty = true
		e.dirty = false
	}
}

anim_set_clock_ns :: proc(ctx: ^Context, now_ns: u64) {
	if ctx.anim_clock_set && now_ns < ctx.anim_now_ns {
		return
	}
	ctx.anim_now_ns = now_ns
	ctx.anim_clock_set = true
}

// context_set_frame_interval_ns sets the cadence cap returned by
// context_next_frame_at_ns (0 uses the default 16 ms cap).
context_set_frame_interval_ns :: proc(ctx: ^Context, interval_ns: u64) {
	if ctx == nil || !ctx.initialized {
		return
	}
	ctx.anim_frame_interval_ns = interval_ns
}

// context_tick_ns advances the monotonic animation clock in ns.
context_tick_ns :: proc(ctx: ^Context, now_ns: u64) -> bool {
	if ctx == nil || !ctx.initialized {
		return false
	}
	anim_set_clock_ns(ctx, now_ns)
	anim_sync(ctx)
	anim_damage_active(ctx)
	if ctx.edit.auto {
		drag_scroll_step(ctx)
	}
	_, active := anim_next_deadline(ctx)
	return (active && anim_smooths(ctx)) || ctx.edit.auto
}

// context_tick injects the host monotonic time in ms.
context_tick :: proc(ctx: ^Context, now_ms: u64) -> bool {
	now_ns := max(u64) if now_ms > max(u64) / NS_PER_MS else now_ms * NS_PER_MS
	return context_tick_ns(ctx, now_ns)
}

// context_next_frame_at_ns reports when the next frame is wanted: the
// next animation step, or one cadence after a control wrote an app value.
context_next_frame_at_ns :: proc(ctx: ^Context) -> (at_ns: u64, active: bool) {
	if ctx == nil || !ctx.initialized {
		return 0, false
	}
	end := max(u64)
	found := false
	if anim_smooths(ctx) {
		anim_sync(ctx)
		end, found = anim_next_deadline(ctx)
	}
	// After a write, nodes built before the control still show the old value.
	if !found && !ctx.redraw_due && !(ctx.edit.auto && ctx.capture_idx >= 0) {
		return 0, false
	}
	cadence := ctx.anim_frame_interval_ns if ctx.anim_frame_interval_ns > 0 else ANIM_FRAME_NS
	at := max(u64) if cadence > max(u64) - ctx.anim_now_ns else ctx.anim_now_ns + cadence
	if found && end < at {
		at = end
	}
	return at, true
}

// context_next_frame_at is the ms wrapper over context_next_frame_at_ns.
context_next_frame_at :: proc(ctx: ^Context) -> (at_ms: u64, active: bool) {
	at_ns, ok := context_next_frame_at_ns(ctx)
	if !ok {
		return 0, false
	}
	return at_ns / NS_PER_MS, true
}

// context_anim_active reports whether any transition or
// scroll flight is currently in flight at the last tick.
context_anim_active :: proc(ctx: ^Context) -> bool {
	if ctx == nil || !ctx.initialized || !anim_smooths(ctx) {
		return false
	}
	anim_sync(ctx)
	_, found := anim_next_deadline(ctx)
	return found
}

// context_set_reduced_motion flips the reduced-motion flag at
// runtime (the Config flag is the static form). Turning it on
// snaps every in-flight transition to its target and damages
// the whole surface so the settled look paints next frame.
@(require_results)
context_set_reduced_motion :: proc(ctx: ^Context, reduced: bool) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	ctx.reduced_motion = reduced
	if reduced {
		anim_sync(ctx)
		if dmg_ready(ctx) {
			return context_damage_all(ctx)
		}
	}
	return nil
}

// --- paint-side amounts (settled values when animation off) ---

anim_hover_t :: proc(ctx: ^Context, n: ^Node) -> f32 {
	e := anim_entry_for_node(ctx, n)
	if e == nil {
		return 1 if n.hovered && !n.c_disabled else 0
	}
	return e.val[.Hover]
}

anim_press_t :: proc(ctx: ^Context, n: ^Node) -> f32 {
	e := anim_entry_for_node(ctx, n)
	if e == nil {
		return 1 if n.pressed && !n.c_disabled else 0
	}
	return e.val[.Press]
}

// anim_value_t is the switch position, fill amount or progress
// fraction to paint; back and spring curves may leave 0..1.
anim_value_t :: proc(ctx: ^Context, n: ^Node) -> f32 {
	if n.c_disabled {
		return anim_value_target(n)
	}
	e := anim_entry_for_node(ctx, n)
	if e == nil {
		return anim_value_target(n)
	}
	return e.val[.Value]
}

anim_focus_t :: proc(ctx: ^Context, idx: i32) -> f32 {
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return 1
	}
	e := anim_entry_at(ctx, idx)
	if e == nil {
		return 1
	}
	return e.val[.Focus]
}

// anim_state_color blends base -> hover -> press by the node's
// animated hover/press amounts. At rest (or with animation
// off) it returns exactly the settled branch colour.
anim_state_color :: proc(ctx: ^Context, n: ^Node, base: canvas.Color, hover: canvas.Color, press: canvas.Color) -> canvas.Color {
	c := blend_color(base, hover, anim_hover_t(ctx, n))
	return blend_color(c, press, anim_press_t(ctx, n))
}
