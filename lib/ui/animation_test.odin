#+build !js
// Animation clock tests (U12): injected time drives hover/press
// fades, the switch-knob slide, focus-ring fade and smooth
// scrolling; idle reports no wake; reduced motion and a
// never-ticked clock settle instantly. Rigs without a pool
// (rig_make) keep the pre-U12 settled behaviour untouched.
package ui

import "core:testing"
import "onaz:gfx/canvas"
import "onaz:ui/motion"

// rig_anim_enable rebinds the rig context with a side pool.
rig_anim_enable :: proc(t: ^testing.T, r: ^Rig, reduced: bool) {
	r.anims = make([]Anim_Entry, 64)
	cfg := Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, display_list = &r.dl, theme = &r.theme, text = r.ctx.text,
		anims = r.anims, reduced_motion = reduced,
	}
	testing.expect(t, context_init(&r.ctx, cfg) == nil, "anim context_init")
}

anim_frame :: proc(t: ^testing.T, r: ^Rig, now_ms: u64, draw: proc(r: ^Rig)) {
	_ = context_tick(&r.ctx, now_ms)
	rig_frame(t, r, draw)
}

anim_px :: proc(r: ^Rig, x: i32, y: i32) -> u32 {
	return r.pixels[int(y) * 200 + int(x)]
}

anim_btn_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = button(&r.ctx, "abtn", "Go", {align = .Start})
	_ = end(&r.ctx)
}

anim_scroll_ids := [40]string{
	"an-s00", "an-s01", "an-s02", "an-s03", "an-s04", "an-s05", "an-s06", "an-s07", "an-s08", "an-s09",
	"an-s10", "an-s11", "an-s12", "an-s13", "an-s14", "an-s15", "an-s16", "an-s17", "an-s18", "an-s19",
	"an-s20", "an-s21", "an-s22", "an-s23", "an-s24", "an-s25", "an-s26", "an-s27", "an-s28", "an-s29",
	"an-s30", "an-s31", "an-s32", "an-s33", "an-s34", "an-s35", "an-s36", "an-s37", "an-s38", "an-s39",
}

anim_scroll_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = scroll_area(&r.ctx, "aview", {grow = 1})
	_ = column(&r.ctx, "acontent", {gap = 4, pad = 8})
	for id in anim_scroll_ids {
		_ = label(&r.ctx, id, "Filler", {align = .Start})
	}
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

anim_tog_on := false

anim_toggle_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_, _ = toggle(&r.ctx, "atgl", "Power", anim_tog_on, {align = .Start})
	_ = end(&r.ctx)
}

@(test)
test_anim_hover_fade_and_wake_deadline :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	anim_tog_on = false
	anim_frame(t, r, 1000, anim_btn_draw)
	idx := find_id(&r.ctx, "abtn")
	testing.expect(t, idx >= 0, "anim button exists")
	rect := r.ctx.nodes[idx].c_rect
	sx := rect.x + rect.w / 2
	sy := rect.y + 2
	testing.expect_value(t, anim_px(r, sx, sy), u32(r.theme.surface))
	_, at_idle := context_next_frame_at(&r.ctx)
	testing.expect(t, !at_idle, "idle context asks for no wake")
	cx, cy := center_of(rect)
	_, err := dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, err == nil, "hover dispatch")
	anim_frame(t, r, 1000, anim_btn_draw)
	testing.expect_value(t, anim_px(r, sx, sy), u32(r.theme.surface))
	at, active := context_next_frame_at(&r.ctx)
	testing.expect(t, active && at == 1000 + ANIM_FRAME_MS, "hover fade reports next frame capped at cadence")
	anim_frame(t, r, 1045, anim_btn_draw)
	want_mid := blend_color(r.theme.surface, r.theme.hover, motion.progress({}, 0.5))
	testing.expect_value(t, anim_px(r, sx, sy), u32(want_mid))
	at2, active2 := context_next_frame_at(&r.ctx)
	testing.expect(t, active2 && at2 == 1045 + ANIM_FRAME_MS, "mid-fade wake at cadence")
	anim_frame(t, r, 1090, anim_btn_draw)
	testing.expect_value(t, anim_px(r, sx, sy), u32(r.theme.hover))
	_, active3 := context_next_frame_at(&r.ctx)
	testing.expect(t, !active3, "settled fade asks for no wake")
	testing.expect(t, !context_tick(&r.ctx, 2000), "tick after settle reports idle")
}

@(test)
test_anim_reduced_motion_and_unset_clock_settle :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, true)
	anim_frame(t, r, 1000, anim_btn_draw)
	idx := find_id(&r.ctx, "abtn")
	testing.expect(t, idx >= 0, "anim button exists")
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	anim_frame(t, r, 1000, anim_btn_draw)
	testing.expect_value(t, anim_px(r, rect.x + rect.w / 2, rect.y + 2), u32(r.theme.hover))
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, !active, "reduced motion never arms a wake")
	// Never-ticked clock: no pool transitions run at all.
	r2 := rig_make(t)
	defer rig_free(r2)
	rig_anim_enable(t, r2, false)
	rig_frame(t, r2, anim_btn_draw)
	idx2 := find_id(&r2.ctx, "abtn")
	rect2 := r2.ctx.nodes[idx2].c_rect
	cx2, cy2 := center_of(rect2)
	_, _ = dispatch(&r2.ctx, Event(Pointer_Move{x = cx2, y = cy2}))
	rig_frame(t, r2, anim_btn_draw)
	testing.expect_value(t, anim_px(r2, rect2.x + rect2.w / 2, rect2.y + 2), u32(r2.theme.hover))
	testing.expect(t, !context_anim_active(&r2.ctx), "unset clock never arms a wake")
}

@(test)
test_anim_smooth_scroll_converges :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	anim_frame(t, r, 1000, anim_scroll_draw)
	view := find_id(&r.ctx, "aview")
	testing.expect(t, view >= 0, "scroll view exists")
	rect := r.ctx.nodes[view].c_rect
	cx, cy := rect.x + 20, rect.y + 20
	handled, err := dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = 120}))
	testing.expect(t, err == nil && handled, "wheel handled")
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, i32(0))
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, active, "scroll flight arms a wake")
	anim_frame(t, r, 1100, anim_scroll_draw)
	mid := r.ctx.nodes[view].scroll_y
	testing.expect(t, mid > 0 && mid < 120, "scroll mid-flight is eased between offsets")
	anim_frame(t, r, 1200, anim_scroll_draw)
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, i32(120))
	_, active2 := context_next_frame_at(&r.ctx)
	testing.expect(t, !active2, "landed scroll asks for no wake")
	// Keyboard scroll on the focused container eases the same way.
	_, _ = dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect_value(t, r.ctx.focus_idx, view)
	_, _ = dispatch(&r.ctx, Event(Key{code = .Down, down = true}))
	anim_frame(t, r, 1400, anim_scroll_draw)
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, i32(144))
}

@(test)
test_anim_switch_knob_slide :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	anim_tog_on = false
	anim_frame(t, r, 1000, anim_toggle_draw)
	idx := find_id(&r.ctx, "atgl")
	testing.expect(t, idx >= 0, "toggle exists")
	n := &r.ctx.nodes[idx]
	testing.expect_value(t, anim_value_t(&r.ctx, n), f32(0))
	anim_tog_on = true
	anim_frame(t, r, 1000, anim_toggle_draw)
	testing.expect_value(t, anim_value_t(&r.ctx, n), f32(0))
	anim_frame(t, r, 1070, anim_toggle_draw)
	testing.expect_value(t, anim_value_t(&r.ctx, n), motion.progress({}, 0.5))
	anim_frame(t, r, 1140, anim_toggle_draw)
	testing.expect_value(t, anim_value_t(&r.ctx, n), f32(1))
	track, _ := toggle_track_geom(&r.ctx, n)
	inset := scale_px(&r.ctx, 2)
	knob_d := track.h - 2 * inset
	kcx := track.x + track.w - inset - knob_d / 2
	kcy := track.y + track.h / 2
	testing.expect_value(t, anim_px(r, kcx, kcy), u32(r.theme.accent_text))
}

@(test)
test_anim_focus_ring_fade :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	r.theme.focus = canvas.Color(0xffff0000)
	rig_anim_enable(t, r, false)
	anim_frame(t, r, 1000, anim_btn_draw)
	idx := find_id(&r.ctx, "abtn")
	testing.expect(t, idx >= 0, "anim button exists")
	handled, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && handled, "tab handled")
	testing.expect_value(t, r.ctx.focus_idx, idx)
	rect := r.ctx.nodes[idx].c_rect
	sx := rect.x + rect.w / 2
	sy := rect.y - 1
	anim_frame(t, r, 1000, anim_btn_draw)
	testing.expect_value(t, anim_px(r, sx, sy), u32(r.theme.surface))
	anim_frame(t, r, 1090, anim_btn_draw)
	testing.expect_value(t, anim_px(r, sx, sy), u32(r.theme.focus))
}

@(test)
test_anim_pool_key_and_node_size :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Node) == 1088, "animation state lives in the side pool, Node unchanged")
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	testing.expect_value(t, len(r.ctx.anims), 64)
	anim_frame(t, r, 1000, anim_btn_draw)
	idx := find_id(&r.ctx, "abtn")
	rect := r.ctx.nodes[idx].c_rect
	cx, cy := center_of(rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	anim_frame(t, r, 1000, anim_btn_draw)
	e := anim_entry_for_node(&r.ctx, &r.ctx.nodes[idx])
	testing.expect(t, e != nil && e.index == idx, "entry keyed by slot")
	testing.expect_value(t, e.id_hash, anim_id_hash("abtn"))
	// A reused slot with a bumped generation never inherits it.
	e2 := anim_entry_find(&r.ctx, idx, r.ctx.nodes[idx].generation + 1, e.id_hash)
	testing.expect(t, e2 == nil, "stale generation misses the entry")
}

@(test)
test_anim_clock_ignores_pointer_timestamp_drift :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	anim_frame(t, r, 1000, anim_scroll_draw)
	view := find_id(&r.ctx, "aview")
	testing.expect(t, view >= 0, "scroll view exists")
	rect := r.ctx.nodes[view].c_rect
	cx, cy := center_of(rect)
	// Simulate an OS pointer event whose clock is 5s ahead of context_tick.
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, time_ms = 6000}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1, time_ms = 6010}))
	testing.expect_value(t, r.ctx.anim_now_ns, u64(1000) * NS_PER_MS)
	// Scrolling immediately after must ease on the host clock without stalling.
	_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = 48}))
	anim_frame(t, r, 1100, anim_scroll_draw)
	testing.expect(t, r.ctx.nodes[view].scroll_y > 0, "scroll advances immediately on host clock")
	anim_frame(t, r, 1200, anim_scroll_draw)
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, i32(48))
}

@(test)
test_anim_144hz_sub_ms_smoothness :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	step_ns := u64(6_944_444) // 144 Hz
	base_ns := u64(1_000_000_000)
	_ = context_tick_ns(&r.ctx, base_ns)
	context_set_frame_interval_ns(&r.ctx, step_ns)
	rig_frame(t, r, anim_scroll_draw)
	view := find_id(&r.ctx, "aview")
	testing.expect(t, view >= 0, "scroll view exists")
	rect := r.ctx.nodes[view].c_rect
	_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = rect.x + 20, y = rect.y + 20, dy = 240}))
	at_ns, active := context_next_frame_at_ns(&r.ctx)
	testing.expect(t, active && at_ns == base_ns + step_ns, "144 Hz cadence reported in ns")
	prev := r.ctx.nodes[view].scroll_y
	for i in 1 ..= 6 {
		_ = context_tick_ns(&r.ctx, base_ns + u64(i) * step_ns)
		rig_frame(t, r, anim_scroll_draw)
		cur := r.ctx.nodes[view].scroll_y
		testing.expect(t, cur > prev, "every 144 Hz step advances monotonically")
		prev = cur
	}
}

@(test)
test_anim_scroll_duration_distance_and_speed :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	r.ctx.scale = 1000
	e: Anim_Entry

	// Short 1-notch scroll -> 200 ms.
	r.ctx.anim_now_ns = 1_000 * NS_PER_MS
	testing.expect_value(t, anim_scroll_duration_ns(&r.ctx, &e, 0, 120), u64(200) * NS_PER_MS)

	// Reset gap (>250 ms) so distance curve applies cleanly.
	r.ctx.anim_now_ns = 2_000 * NS_PER_MS
	testing.expect_value(t, anim_scroll_duration_ns(&r.ctx, &e, 0, 480), u64(100) * NS_PER_MS)

	// Midpoint 300 px -> 150 ms.
	r.ctx.anim_now_ns = 3_000 * NS_PER_MS
	testing.expect_value(t, anim_scroll_duration_ns(&r.ctx, &e, 0, 300), u64(150) * NS_PER_MS)

	// Rapid wheel ticks (40 ms apart) tighten duration toward 2 * avg_dt = 80 ms.
	e = {}
	r.ctx.anim_now_ns = 4_000 * NS_PER_MS
	_ = anim_scroll_duration_ns(&r.ctx, &e, 0, 120)
	r.ctx.anim_now_ns = 4_040 * NS_PER_MS
	d1 := anim_scroll_duration_ns(&r.ctx, &e, 0, 120)
	r.ctx.anim_now_ns = 4_080 * NS_PER_MS
	d2 := anim_scroll_duration_ns(&r.ctx, &e, 0, 120)
	testing.expect_value(t, d1, u64(80) * NS_PER_MS)
	testing.expect_value(t, d2, u64(80) * NS_PER_MS)

	// Extremely rapid ticks (10 ms apart) clamp at 50 ms floor.
	e = {}
	r.ctx.anim_now_ns = 5_000 * NS_PER_MS
	_ = anim_scroll_duration_ns(&r.ctx, &e, 0, 120)
	r.ctx.anim_now_ns = 5_010 * NS_PER_MS
	testing.expect_value(t, anim_scroll_duration_ns(&r.ctx, &e, 0, 120), u64(50) * NS_PER_MS)
}

@(test)
test_wheel_fractional_v120_flip_and_precise :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_anim_enable(t, r, false)
	// Use 1.25x scale so dy_120 = 15 yields fractional device px (18.75 px each).
	_ = context_tick_ns(&r.ctx, 1_000 * NS_PER_MS)
	testing.expect(t, frame_begin(&r.ctx, canvas.canvas_make(r.pixels, 200, 200, 200), 160, 160, 1250) == nil, "begin 1.25x")
	anim_scroll_draw(r)
	committed, _ := frame_end(&r.ctx)
	testing.expect(t, committed, "commit 1.25x")
	if context_needs_ack(&r.ctx) {
		_ = context_present_ack(&r.ctx, true)
	}
	view := find_id(&r.ctx, "aview")
	testing.expect(t, view >= 0, "scroll view exists")
	rect := r.ctx.nodes[view].c_rect
	cx, cy := rect.x + 20, rect.y + 20
	for _ in 0 ..< 8 {
		_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy_120 = 15}))
	}
	// Land the eased scroll flight at 1.25x: 8 * 15 * 1.25 = exact 150 device px.
	_ = context_tick_ns(&r.ctx, 2_000 * NS_PER_MS)
	testing.expect(t, frame_begin(&r.ctx, canvas.canvas_make(r.pixels, 200, 200, 200), 160, 160, 1250) == nil, "begin land 1.25x")
	anim_scroll_draw(r)
	committed2, _ := frame_end(&r.ctx)
	testing.expect(t, committed2, "commit land 1.25x")
	if context_needs_ack(&r.ctx) {
		_ = context_present_ack(&r.ctx, true)
	}
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, i32(150))

	// Direction flip clears fractional remainder immediately.
	_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy_120 = 15}))
	testing.expect(t, r.ctx.wheel_rem_y > 0, "fractional remainder accumulated")
	_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy_120 = -15}))
	testing.expect(t, r.ctx.wheel_rem_y < 0, "direction flip replaced remainder with negative fraction")

	// precise = true moves immediately without ease-out animation.
	before := r.ctx.nodes[view].scroll_y
	_, _ = dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = 20, precise = true}))
	testing.expect_value(t, r.ctx.nodes[view].scroll_y, before + 25)
	_, active := context_next_frame_at_ns(&r.ctx)
	testing.expect(t, !active, "precise touchpad scroll leaves no animation running")
}