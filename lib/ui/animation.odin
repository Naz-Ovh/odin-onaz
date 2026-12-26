// Animation clock, small transitions and smooth scrolling for
// onaz:ui (U12). PORTABLE core code: no OS types, no OS clock.
// The HOST owns time: it calls context_tick with a monotonic
// millisecond timestamp before dispatching a batch and again
// before frame_begin. Pointer_Down/Up.time_ms are used solely for
// double-click deltas and never advance the animation clock, so
// OS input timestamps from a different clock domain cannot stall
// transitions. The core never sleeps, polls or reads a clock itself.
//
// Host contract (zero idle cost):
//   - After dispatch and after every frame_end, call
//     context_next_frame_at. (0, false) means idle: block with
//     NO timer armed. (at_ms, true) means an animation is in
//     flight: ask the platform for a frame (for example
//     platform.window_request_frame, paced by the compositor
//     frame callback) and/or arm a one-shot wake at
//     at_ms - now (playground host: next_timeout delay). On
//     that wake, context_tick(now) and frame again; repeat
//     while it reports active. at_ms is on the same monotonic
//     host clock the host passes to context_tick.
//   - context_tick returns that same "active" verdict.
// While nothing animates the core asks for nothing, so an idle
// host blocks indefinitely at zero cost and zero wakeups.
//
// State lives in a caller-owned side pool (Config.anims),
// never in Node: entries are keyed by node-id hash plus slab
// index plus generation, so a reused slot with a different id
// or generation never inherits a stale transition. A nil or
// empty pool disables animation entirely (settled paint, the
// pre-U12 behaviour for every existing host and test).
// Config.reduced_motion makes every transition instant even
// with a pool. Transitions also settle instantly until the
// first context_tick (clock unset), which keeps single-frame
// snapshot renders byte-identical to the settled look:
// snapshots never dispatch hover/press/scroll input, and a
// toggle's first seen value initializes its knob settled.
//
// Covered: hover/press colour fades on buttons, icon buttons,
// chips, select buttons, nav rows and toggles (switch knob
// slide included), the focus-ring fade-in, and eased
// wheel/keyboard/page scroll targets in scroll containers and
// lists/tables. Damage is added only for animating nodes'
// committed rects (plus the focus outset while the ring
// fades). Thumb drags and ensure-visible jumps stay instant
// and cancel any in-flight scroll on that node.
package ui

import "onaz:gfx/canvas"

// Transition durations in host milliseconds. Colour fades are
// short so hover feedback stays crisp; the knob slide and
// scroll ease-out run a little longer. ANIM_FRAME_MS caps how
// far ahead context_next_frame_at promises the next frame:
// the host still gets compositor-paced frame callbacks, this
// is only the timed-wake fallback bound.
ANIM_COLOR_MS :: 120
ANIM_SWITCH_MS :: 180
ANIM_FOCUS_MS :: 160
ANIM_SCROLL_MS :: 200
ANIM_FRAME_MS :: 16

NS_PER_MS :: u64(1_000_000)
ANIM_COLOR_NS :: u64(ANIM_COLOR_MS) * NS_PER_MS
ANIM_SWITCH_NS :: u64(ANIM_SWITCH_MS) * NS_PER_MS
ANIM_FOCUS_NS :: u64(ANIM_FOCUS_MS) * NS_PER_MS
ANIM_SCROLL_NS :: u64(ANIM_SCROLL_MS) * NS_PER_MS
ANIM_SCROLL_MIN_NS :: u64(100) * NS_PER_MS
ANIM_SCROLL_SPEED_MIN_NS :: u64(50) * NS_PER_MS
ANIM_SCROLL_REPEAT_GAP_NS :: u64(250) * NS_PER_MS
ANIM_FRAME_NS :: u64(ANIM_FRAME_MS) * NS_PER_MS

// Anim_Entry is one node's transition state in the side pool.
// used=false is a free slot. *_from/*_to are scalar transition
// endpoints (0..1 amounts: hover, press, switch position,
// focus ring); *_start is the host time the transition began.
// scroll_* is the eased scroll flight: current offsets ease
// from scroll_from toward scroll_to over ANIM_SCROLL_MS.
// The zero entry is free and inert.
Anim_Entry :: struct {
	used:       bool,
	scroll_on:  bool,
	dirty:      bool,
	index:      i32,
	generation: u32,
	id_hash:    u64,

	hover_from:  f32,
	hover_to:    f32,
	hover_start: u64,
	press_from:  f32,
	press_to:    f32,
	press_start: u64,
	switch_from: f32,
	switch_to:   f32,
	switch_start: u64,
	focus_from:  f32,
	focus_to:    f32,
	focus_start: u64,

	scroll_from_x:        i32,
	scroll_from_y:        i32,
	scroll_to_x:          i32,
	scroll_to_y:          i32,
	scroll_start:         u64,
	scroll_dur_ns:        u64,
	scroll_last_input_ns: u64,
	scroll_intervals_ns:  [3]u64,
	scroll_interval_n:    u8,
}

// anim_ease_out_cubic maps linear t in [0,1] to an ease-out
// curve (fast start, soft landing): 1-(1-t)^3.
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

anim_smooths :: proc(ctx: ^Context) -> bool {
	return ctx != nil && len(ctx.anims) > 0 && ctx.anim_clock_set && !ctx.reduced_motion
}

anim_id_hash :: proc(id: string) -> u64 {
	h: u64 = 1469598103934665603
	for i in 0..<len(id) {
		h = h ~ u64(id[i])
		h *= 1099511628211
	}
	return h
}

// anim_scalar evaluates one scalar transition at the context
// clock. Reduced motion, an unset clock and zero duration all
// settle at `to`, so settled paint is always the exact target
// colour/position.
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

anim_scalar_active :: proc(ctx: ^Context, from: f32, to: f32, start: u64, dur: u64) -> bool {
	if !anim_smooths(ctx) || from == to || dur == 0 {
		return false
	}
	return ctx.anim_now_ns >= start && ctx.anim_now_ns - start < dur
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

anim_entry_find :: proc(ctx: ^Context, idx: i32, gen: u32, hash: u64) -> ^Anim_Entry {
	for i in 0..<len(ctx.anims) {
		e := &ctx.anims[i]
		if e.used && e.index == idx && e.generation == gen && e.id_hash == hash {
			return e
		}
	}
	return nil
}

anim_entry_for_node :: proc(ctx: ^Context, n: ^Node) -> ^Anim_Entry {
	if ctx == nil || n == nil || len(ctx.anims) == 0 {
		return nil
	}
	idx := lt_index_of(ctx, n)
	if idx < 0 {
		return nil
	}
	return anim_entry_find(ctx, idx, n.generation, anim_id_hash(n.c_id))
}

// anim_entry_settled reports whether an entry has nothing in
// flight (every scalar at its target, no scroll flight).
anim_entry_settled :: proc(ctx: ^Context, e: ^Anim_Entry) -> bool {
	if e.scroll_on {
		return false
	}
	return e.hover_from == e.hover_to && e.press_from == e.press_to &&
		e.switch_from == e.switch_to && e.focus_from == e.focus_to
}

anim_entry_dead :: proc(ctx: ^Context, e: ^Anim_Entry) -> bool {
	if e.index < 0 || int(e.index) >= len(ctx.nodes) {
		return true
	}
	n := &ctx.nodes[e.index]
	return !n.used || n.staged_new || n.generation != e.generation
}

// anim_entry_alloc takes a free slot, else evicts a dead
// node's entry, else the first settled entry, else the first
// used slot (its transition restarts from rest - bounded pool
// behaviour, never a crash). Returns nil for an empty pool.
anim_entry_alloc :: proc(ctx: ^Context, idx: i32, n: ^Node) -> ^Anim_Entry {
	if len(ctx.anims) == 0 {
		return nil
	}
	pick := -1
	for i in 0..<len(ctx.anims) {
		if !ctx.anims[i].used {
			pick = i
			break
		}
	}
	if pick < 0 {
		for i in 0..<len(ctx.anims) {
			if anim_entry_dead(ctx, &ctx.anims[i]) {
				pick = i
				break
			}
		}
	}
	if pick < 0 {
		for i in 0..<len(ctx.anims) {
			if anim_entry_settled(ctx, &ctx.anims[i]) {
				pick = i
				break
			}
		}
	}
	if pick < 0 {
		pick = 0
	}
	e := &ctx.anims[pick]
	e^ = {}
	e.used = true
	e.index = idx
	e.generation = n.generation
	e.id_hash = anim_id_hash(n.c_id)
	// Switch rest position is the first seen value, settled:
	// a toggle that loads on must not slide in from off.
	sw: f32 = 1 if n.c_value else 0
	e.switch_from = sw
	e.switch_to = sw
	return e
}

anim_retarget :: proc(ctx: ^Context, from: ^f32, to: ^f32, start: ^u64, desired: f32, dur: u64) {
	if desired == to^ {
		return
	}
	from^ = anim_scalar(ctx, from^, to^, start^, dur)
	to^ = desired
	start^ = ctx.anim_now_ns
	if ctx.reduced_motion || !ctx.anim_clock_set {
		from^ = desired
	}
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
// transition targets (hover, press, switch, focus) with its
// pool entry, starting transitions from the current animated
// values, then advances any scroll flight to the clock time.
// anim_snap_completed lands scalars whose time has run out:
// from snaps to target and the entry is dirtied so the
// final settled frame repaints the node exactly once.
anim_snap_completed :: proc(ctx: ^Context, e: ^Anim_Entry) {
	if !anim_smooths(ctx) {
		return
	}
	snap :: proc(ctx: ^Context, from: ^f32, to: ^f32, start: u64, dur: u64, e: ^Anim_Entry) {
		if from^ != to^ && dur > 0 && ctx.anim_now_ns >= start && ctx.anim_now_ns - start >= dur {
			from^ = to^
			e.dirty = true
		}
	}
	snap(ctx, &e.hover_from, &e.hover_to, e.hover_start, ANIM_COLOR_NS, e)
	snap(ctx, &e.press_from, &e.press_to, e.press_start, ANIM_COLOR_NS, e)
	snap(ctx, &e.switch_from, &e.switch_to, e.switch_start, ANIM_SWITCH_NS, e)
	snap(ctx, &e.focus_from, &e.focus_to, e.focus_start, ANIM_FOCUS_NS, e)
}

anim_sync_node :: proc(ctx: ^Context, idx: i32) {
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new {
		return
	}
	kind := n.kind
	color_kind := anim_color_kind(kind)
	switch_kind := kind == .Toggle || kind == .Toggle_Switch
	focused := idx == ctx.focus_idx && n.generation == ctx.focus_gen && focusable_kind(kind)
	hover_to: f32 = 1 if color_kind && n.hovered && !n.c_disabled else 0
	press_to: f32 = 1 if color_kind && n.pressed && !n.c_disabled else 0
	switch_to: f32 = 1 if n.c_value else 0
	focus_to: f32 = 1 if focused else 0
	e := anim_entry_find(ctx, idx, n.generation, anim_id_hash(n.c_id))
	if e == nil {
		need := hover_to != 0 || press_to != 0 || focus_to != 0 || switch_kind
		if !need {
			return
		}
		e = anim_entry_alloc(ctx, idx, n)
		if e == nil {
			return
		}
	}
	anim_snap_completed(ctx, e)
	if color_kind {
		anim_retarget(ctx, &e.hover_from, &e.hover_to, &e.hover_start, hover_to, ANIM_COLOR_NS)
		anim_retarget(ctx, &e.press_from, &e.press_to, &e.press_start, press_to, ANIM_COLOR_NS)
	} else {
		e.hover_from, e.hover_to = hover_to, hover_to
		e.press_from, e.press_to = press_to, press_to
	}
	if switch_kind {
		if n.c_disabled {
			e.switch_from, e.switch_to = switch_to, switch_to
		} else {
			anim_retarget(ctx, &e.switch_from, &e.switch_to, &e.switch_start, switch_to, ANIM_SWITCH_NS)
		}
	}
	if focusable_kind(kind) {
		anim_retarget(ctx, &e.focus_from, &e.focus_to, &e.focus_start, focus_to, ANIM_FOCUS_NS)
	}
	if e.scroll_on {
		anim_sync_scroll(ctx, n, e)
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

anim_scroll_dur :: proc(e: ^Anim_Entry) -> u64 {
	return e.scroll_dur_ns if e.scroll_dur_ns > 0 else ANIM_SCROLL_NS
}

anim_entry_active :: proc(ctx: ^Context, e: ^Anim_Entry) -> bool {
	if e.scroll_on {
		return true
	}
	return anim_scalar_active(ctx, e.hover_from, e.hover_to, e.hover_start, ANIM_COLOR_NS) ||
		anim_scalar_active(ctx, e.press_from, e.press_to, e.press_start, ANIM_COLOR_NS) ||
		anim_scalar_active(ctx, e.switch_from, e.switch_to, e.switch_start, ANIM_SWITCH_NS) ||
		anim_scalar_active(ctx, e.focus_from, e.focus_to, e.focus_start, ANIM_FOCUS_NS)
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
		if anim_scalar_active(ctx, e.hover_from, e.hover_to, e.hover_start, ANIM_COLOR_NS) {
			consider(e.hover_start + ANIM_COLOR_NS, &earliest, &found)
		}
		if anim_scalar_active(ctx, e.press_from, e.press_to, e.press_start, ANIM_COLOR_NS) {
			consider(e.press_start + ANIM_COLOR_NS, &earliest, &found)
		}
		if anim_scalar_active(ctx, e.switch_from, e.switch_to, e.switch_start, ANIM_SWITCH_NS) {
			consider(e.switch_start + ANIM_SWITCH_NS, &earliest, &found)
		}
		if anim_scalar_active(ctx, e.focus_from, e.focus_to, e.focus_start, ANIM_FOCUS_NS) {
			consider(e.focus_start + ANIM_FOCUS_NS, &earliest, &found)
		}
		if e.scroll_on {
			consider(e.scroll_start + anim_scroll_dur(e), &earliest, &found)
		}
	}
	return earliest, found
}

// anim_damage_active damages only animating nodes' committed
// rects (plus the focus outset while the ring fades in).
anim_damage_active :: proc(ctx: ^Context) {
	if !anim_smooths(ctx) {
		return
	}
	for i in 0..<len(ctx.anims) {
		e := &ctx.anims[i]
		if !e.used || anim_entry_dead(ctx, e) {
			continue
		}
		if !e.dirty && !anim_entry_active(ctx, e) {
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
	_, active := anim_next_deadline(ctx)
	return active && anim_smooths(ctx)
}

// context_tick injects the host monotonic time in ms.
context_tick :: proc(ctx: ^Context, now_ms: u64) -> bool {
	now_ns := max(u64) if now_ms > max(u64) / NS_PER_MS else now_ms * NS_PER_MS
	return context_tick_ns(ctx, now_ns)
}

// context_next_frame_at_ns reports the next animation wake time in ns.
context_next_frame_at_ns :: proc(ctx: ^Context) -> (at_ns: u64, active: bool) {
	if ctx == nil || !ctx.initialized || !anim_smooths(ctx) {
		return 0, false
	}
	anim_sync(ctx)
	end, found := anim_next_deadline(ctx)
	if !found {
		return 0, false
	}
	cadence := ctx.anim_frame_interval_ns if ctx.anim_frame_interval_ns > 0 else ANIM_FRAME_NS
	at := max(u64) if cadence > max(u64) - ctx.anim_now_ns else ctx.anim_now_ns + cadence
	if end < at {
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
	_, active := context_next_frame_at(ctx)
	return active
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
	return anim_scalar(ctx, e.hover_from, e.hover_to, e.hover_start, ANIM_COLOR_NS)
}

anim_press_t :: proc(ctx: ^Context, n: ^Node) -> f32 {
	e := anim_entry_for_node(ctx, n)
	if e == nil {
		return 1 if n.pressed && !n.c_disabled else 0
	}
	return anim_scalar(ctx, e.press_from, e.press_to, e.press_start, ANIM_COLOR_NS)
}

anim_switch_t :: proc(ctx: ^Context, n: ^Node) -> f32 {
	if n.c_disabled {
		return 1 if n.c_value else 0
	}
	e := anim_entry_for_node(ctx, n)
	if e == nil {
		return 1 if n.c_value else 0
	}
	return anim_scalar(ctx, e.switch_from, e.switch_to, e.switch_start, ANIM_SWITCH_NS)
}

anim_focus_t :: proc(ctx: ^Context, idx: i32) -> f32 {
	if idx < 0 || int(idx) >= len(ctx.nodes) || len(ctx.anims) == 0 {
		return 1
	}
	n := &ctx.nodes[idx]
	e := anim_entry_find(ctx, idx, n.generation, anim_id_hash(n.c_id))
	if e == nil {
		return 1
	}
	return anim_scalar(ctx, e.focus_from, e.focus_to, e.focus_start, ANIM_FOCUS_NS)
}

// anim_state_color blends base -> hover -> press by the node's
// animated hover/press amounts. At rest (or with animation
// off) it returns exactly the settled branch colour.
anim_state_color :: proc(ctx: ^Context, n: ^Node, base: canvas.Color, hover: canvas.Color, press: canvas.Color) -> canvas.Color {
	c := blend_color(base, hover, anim_hover_t(ctx, n))
	return blend_color(c, press, anim_press_t(ctx, n))
}

// --- smooth scrolling ---

anim_scroll_max :: proc(ctx: ^Context, n: ^Node) -> (max_x: i32, max_y: i32) {
	#partial switch n.kind {
	case .Scroll_Area:
		return max(0, sat_i32(i64(n.content_w) - i64(n.c_rect.w))),
			max(0, sat_i32(i64(n.content_h) - i64(n.c_rect.h)))
	case .List, .Table:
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
				e.scroll_intervals_ns[e.scroll_interval_n] = dt
				e.scroll_interval_n += 1
			} else {
				e.scroll_intervals_ns[0] = e.scroll_intervals_ns[1]
				e.scroll_intervals_ns[1] = e.scroll_intervals_ns[2]
				e.scroll_intervals_ns[2] = dt
			}
			sum: u64 = 0
			for i in 0..<int(e.scroll_interval_n) {
				sum += e.scroll_intervals_ns[i]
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
	e := anim_entry_find(ctx, idx, n.generation, anim_id_hash(n.c_id))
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
	e.scroll_dur_ns = anim_scroll_duration_ns(ctx, e, wx - cx, wy - cy)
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