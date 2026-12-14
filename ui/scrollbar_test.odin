#+build !js
// Scrollbar hit priority, drag and slim-paint regressions. The
// painted track/thumb is the slim rect centred in the full
// theme.scrollbar_w hit lane; arrange_scroll reserves that
// lane inside the scroll area, so stretched content ends at
// the lane's left edge and the lane (clipped as painted) wins
// hit-testing, while later siblings still win over the lane.
package ui

import "core:testing"
import "onaz:gfx/canvas"

sb_btn_ids := [4]string{"sb-b0", "sb-b1", "sb-b2", "sb-b3"}

sb_filler_ids := [40]string{
	"sb-f00", "sb-f01", "sb-f02", "sb-f03", "sb-f04", "sb-f05", "sb-f06", "sb-f07",
	"sb-f08", "sb-f09", "sb-f10", "sb-f11", "sb-f12", "sb-f13", "sb-f14", "sb-f15",
	"sb-f16", "sb-f17", "sb-f18", "sb-f19", "sb-f20", "sb-f21", "sb-f22", "sb-f23",
	"sb-f24", "sb-f25", "sb-f26", "sb-f27", "sb-f28", "sb-f29", "sb-f30", "sb-f31",
	"sb-f32", "sb-f33", "sb-f34", "sb-f35", "sb-f36", "sb-f37", "sb-f38", "sb-f39",
}

// Interactive tree: stretch-content column whose buttons span
// the full viewport width, i.e. underneath the scrollbar lane.
sb_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = scroll_area(&r.ctx, "view", {grow = 1})
	_ = column(&r.ctx, "content", {gap = 4, pad = 0})
	for id in sb_btn_ids {
		_, _ = button(&r.ctx, id, "Row", {})
	}
	for id in sb_filler_ids[:30] {
		_ = label(&r.ctx, id, "Filler", {align = .Start})
	}
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

sb_labels_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = scroll_area(&r.ctx, "view", {grow = 1})
	_ = column(&r.ctx, "content", {gap = 4, pad = 8})
	for id in sb_filler_ids {
		_ = label(&r.ctx, id, "Filler", {align = .Start})
	}
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_ = end(&r.ctx)
}

sb_view :: proc(t: ^testing.T, r: ^Rig) -> i32 {
	idx := find_id(&r.ctx, "view")
	testing.expect(t, idx >= 0, "scroll view exists")
	return idx
}

sb_geom :: proc(t: ^testing.T, r: ^Rig) -> Scrollbar_Geom {
	g, ok := scrollbar_geom(&r.ctx, sb_view(t, r))
	testing.expect(t, ok, "scrollbar geom ok")
	return g
}

sb_send :: proc(t: ^testing.T, r: ^Rig, ev: Event) -> bool {
	handled, err := dispatch(&r.ctx, ev)
	testing.expect(t, err == nil, "scrollbar dispatch")
	return handled
}

sb_down :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) -> bool {
	return sb_send(t, r, Event(Pointer_Down{x = x, y = y, button = 1, serial = 11}))
}

sb_up :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) -> bool {
	return sb_send(t, r, Event(Pointer_Up{x = x, y = y, button = 1, serial = 11}))
}

sb_move :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) -> bool {
	return sb_send(t, r, Event(Pointer_Move{x = x, y = y, buttons = 1}))
}

@(test)
test_scrollbar_lane_priority_over_button_underlay :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g := sb_geom(t, r)
	b0 := find_id(&r.ctx, "sb-b0")
	lane_cx := g.lane.x + g.lane.w / 2
	thumb_y := g.thumb_lane.y + 2
	testing.expect(t, r.ctx.nodes[b0].c_rect.x + r.ctx.nodes[b0].c_rect.w <= g.lane.x, "button ends at the reserved lane, never under it")
	testing.expect(t, !rect_contains(r.ctx.nodes[b0].c_rect, lane_cx, thumb_y), "lane point is outside the button")
	testing.expect(t, hit_test(&r.ctx, 0, lane_cx, thumb_y) == view, "lane hit is the scroll node, not the button")
	handled := sb_down(t, r, lane_cx, thumb_y)
	testing.expect(t, handled, "thumb press handled")
	testing.expect(t, r.ctx.capture_idx == view && r.ctx.cap_thumb, "thumb capture on scroll node")
	testing.expect(t, !r.ctx.nodes[b0].pressed, "button under thumb not pressed")
	testing.expect(t, r.ctx.focus_idx == view, "focus on scroll node, not button")
	sb_up(t, r, lane_cx, thumb_y)
	testing.expect(t, !r.ctx.nodes[b0].pending_act, "no activation behind the thumb")
	// The same button outside the lane still works normally.
	bx, by := center_of(r.ctx.nodes[b0].c_rect)
	left_x := r.ctx.nodes[view].c_rect.x + 10
	sb_down(t, r, left_x, by)
	testing.expect(t, r.ctx.focus_idx == b0 && r.ctx.nodes[b0].pressed, "button outside lane presses")
	sb_up(t, r, left_x, by)
	testing.expect(t, r.ctx.nodes[b0].pending_act, "button outside lane activates on up")
	_ = bx
}

@(test)
test_scrollbar_thumb_drag_offset_outside_release_cancel :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g := sb_geom(t, r)
	// Grab the bottom pixel of the thumb at the lane's left edge
	// (outside the slim painted thumb): offset drag, wide lane.
	grab_y := g.thumb_lane.y + g.thumb_lane.h - 1
	handled := sb_down(t, r, g.lane.x, grab_y)
	testing.expect(t, handled && r.ctx.cap_thumb, "wide-lane thumb grab")
	testing.expect(t, r.ctx.drag_y == g.thumb_lane.h - 1, "grab offset inside thumb recorded")
	// Dragging the pointer to the last lane row puts the thumb
	// top exactly at travel: max_scroll endpoint, exact.
	sb_move(t, r, g.lane.x, g.lane.y + g.lane.h - 1)
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.max_scroll, "drag to lane bottom reaches max_scroll exact")
	// Capture holds far outside the window in both directions.
	sb_move(t, r, -500, g.lane.y + g.lane.h + 500)
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.max_scroll && r.ctx.capture_idx == view, "capture holds outside below")
	sb_move(t, r, g.lane.x, g.lane.y - 500)
	testing.expect(t, r.ctx.nodes[view].scroll_y == 0, "drag above lane reaches 0 exact")
	// One pixel below the grab point moves by the inverse map.
	sb_move(t, r, g.lane.x, grab_y + 1)
	exp1 := scroll_for_thumb_off(g, 1)
	testing.expect(t, r.ctx.nodes[view].scroll_y == exp1 && exp1 > 0, "1px drag uses inverse thumb map")
	sb_up(t, r, g.lane.x, grab_y + 1)
	testing.expect(t, r.ctx.capture_idx < 0, "release ends thumb capture")
	b0 := find_id(&r.ctx, "sb-b0")
	testing.expect(t, !r.ctx.nodes[b0].pending_act && !r.ctx.nodes[b0].pressed, "no activation after thumb drag")
	// Re-grab at the lane's right edge, drag, then Cancel.
	g2 := sb_geom(t, r)
	sb_down(t, r, g2.lane.x + g2.lane.w - 1, g2.thumb_lane.y)
	testing.expect(t, r.ctx.cap_thumb, "right-edge lane grab")
	sb_move(t, r, g2.lane.x, g2.thumb_lane.y + 20)
	scrolled := r.ctx.nodes[view].scroll_y
	testing.expect(t, scrolled > exp1, "right-edge drag scrolled")
	sb_send(t, r, Event(Cancel{}))
	testing.expect(t, r.ctx.capture_idx < 0 && r.ctx.hover_idx < 0, "cancel ends capture and hover")
	testing.expect(t, r.ctx.nodes[view].scroll_y == scrolled, "cancel keeps dragged scroll, no fake release")
}

@(test)
test_scrollbar_track_click_pages :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g := sb_geom(t, r)
	lane_cx := g.lane.x + g.lane.w / 2
	b3 := find_id(&r.ctx, "sb-b3")
	page_y := r.ctx.nodes[b3].c_rect.y + 3
	testing.expect(t, page_y >= g.thumb_lane.y + g.thumb_lane.h && rect_contains(g.hit_lane, lane_cx, page_y), "page point in track below thumb")
	testing.expect(t, r.ctx.nodes[b3].c_rect.x + r.ctx.nodes[b3].c_rect.w <= g.lane.x, "button ends at the reserved lane, never under the track")
	handled := sb_down(t, r, lane_cx, page_y)
	testing.expect(t, handled, "track press handled")
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.lane.h, "track click pages down one viewport")
	testing.expect(t, !r.ctx.nodes[b3].pressed && r.ctx.focus_idx == view, "no press/focus behind track")
	sb_up(t, r, lane_cx, page_y)
	testing.expect(t, !r.ctx.nodes[b3].pending_act, "no activation behind track click")
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.lane.h, "release does not page again")
	// Second page advances another viewport (clamped at max).
	sb_down(t, r, lane_cx, g.lane.y + g.lane.h - 1)
	exp2 := i32(min(i64(2) * i64(g.lane.h), i64(g.max_scroll)))
	testing.expect(t, r.ctx.nodes[view].scroll_y == exp2, "second track click pages down again")
	sb_up(t, r, lane_cx, g.lane.y + g.lane.h - 1)
	// Near max, the sliver of track below the thumb pages and
	// clamps exactly at max_scroll.
	r.ctx.nodes[view].scroll_y = g.max_scroll - 10
	g4 := sb_geom(t, r)
	testing.expect(t, g4.thumb_lane.y + g4.thumb_lane.h < g4.lane.y + g4.lane.h, "track sliver below thumb near max")
	sb_down(t, r, lane_cx, g4.lane.y + g4.lane.h - 1)
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.max_scroll, "page down clamps at max")
	sb_up(t, r, lane_cx, g4.lane.y + g4.lane.h - 1)
	// Click above the thumb pages back up one viewport.
	g3 := sb_geom(t, r)
	sb_down(t, r, lane_cx, g3.lane.y + 2)
	testing.expect(t, r.ctx.nodes[view].scroll_y == g3.max_scroll - g3.lane.h, "track click above thumb pages up")
	sb_up(t, r, lane_cx, g3.lane.y + 2)
}

@(test)
test_scrollbar_min_thumb_large_content_endpoints :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	// Dispatch-state only (no frame after): huge content makes
	// the proportional thumb vanish, leaving the 12px minimum.
	r.ctx.nodes[view].content_h = 2_000_000_000
	r.ctx.nodes[view].scroll_y = 0
	g := sb_geom(t, r)
	testing.expect(t, g.thumb.h == 12, "minimum thumb height")
	testing.expect(t, g.max_scroll == 2_000_000_000 - r.ctx.nodes[view].c_rect.h, "large-content max scroll")
	testing.expect(t, g.travel == g.lane.h - 12, "min-thumb travel")
	sb_down(t, r, g.lane.x, g.lane.y + 2)
	testing.expect(t, r.ctx.cap_thumb && r.ctx.drag_y == 2, "min-thumb grab offset")
	sb_move(t, r, g.lane.x, g.lane.y + 3)
	exp1 := i32((i64(g.max_scroll) + i64(g.travel) / 2) / i64(g.travel))
	testing.expect(t, r.ctx.nodes[view].scroll_y == exp1, "1px min-thumb drag wide-math inverse")
	sb_move(t, r, g.lane.x, 10_000_000)
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.max_scroll, "min-thumb drag to bottom exact endpoint")
	sb_move(t, r, g.lane.x, -10_000_000)
	testing.expect(t, r.ctx.nodes[view].scroll_y == 0, "min-thumb drag to top exact endpoint")
	sb_up(t, r, g.lane.x, g.lane.y)
}

@(test)
test_scrollbar_slim_paint_lane_and_overrides :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	shipped(r)
	rig_frame(t, r, sb_labels_draw)
	th := &r.theme
	g := sb_geom(t, r)
	testing.expect(t, g.lane.w == 12 && g.track.w == 6 && g.thumb.w == 6, "painted track/thumb slim 6px in 12px lane")
	testing.expect(t, g.track.x == g.lane.x + 3 && g.thumb.x == g.lane.x + 3, "slim paint centred in lane")
	testing.expect(t, 2 * g.lane.x + g.lane.w == 2 * g.track.x + g.track.w, "same centreline")
	testing.expect(t, hit_test(&r.ctx, 0, g.lane.x + 2, g.track.y + g.thumb.h + 12) == sb_view(t, r), "pad-8 content column does not steal lane hit")
	// Track row below the thumb: exactly the 6 painted columns
	// carry the track tone; both lane edges stay surface.
	track_y := g.track.y + g.thumb.h + 12
	n := 0
	for x in g.lane.x..<g.lane.x + g.lane.w {
		if px_at(r, x, track_y) == u32(th.track) {
			n += 1
		}
	}
	testing.expect(t, n == 6, "exactly 6 track pixels wide")
	testing.expect(t, px_at(r, g.lane.x, track_y) == u32(th.surface), "left lane edge unpainted")
	testing.expect(t, px_at(r, g.lane.x + g.lane.w - 1, track_y) == u32(th.surface), "right lane edge unpainted")
	// Thumb row: exactly 6 thumb pixels, edges unpainted.
	thumb_y := g.thumb.y + g.thumb.h / 2
	m := 0
	for x in g.lane.x..<g.lane.x + g.lane.w {
		if px_at(r, x, thumb_y) == u32(th.thumb) {
			m += 1
		}
	}
	testing.expect(t, m == 6 && px_at(r, g.track.x + 3, thumb_y) == u32(th.thumb), "slim thumb pixels centred")
	// Theme override: a 20px lane paints 10px.
	r2 := rig_make(t)
	defer rig_free(r2)
	r2.theme.scrollbar_w = 20
	rig_frame(t, r2, sb_labels_draw)
	g2 := sb_geom(t, r2)
	testing.expect(t, g2.lane.w == 20 && g2.track.w == 10 && g2.track.x == g2.lane.x + 5, "override lane paints half")
	// 2x scale: 24px lane paints 12px (6 logical).
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 100, 100, 2000) == nil, "scaled frame_begin")
	sb_labels_draw(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "scaled frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "scaled ack")
	}
	g3 := sb_geom(t, r)
	testing.expect(t, g3.lane.w == 24 && g3.track.w == 12 && g3.track.x == g3.lane.x + 6, "scaled lane paints half")
}

clip_sb_subtree :: proc(r: ^Rig, root_idx: i32, clip: canvas.Rect) {
	for i in 0..<len(r.ctx.nodes) {
		for p := i32(i); p >= 0; p = r.ctx.nodes[p].c_parent {
			if p == root_idx {
				r.ctx.nodes[i].c_clip = rect_inter(r.ctx.nodes[i].c_clip, clip)
				break
			}
			if p == 0 {
				break
			}
		}
	}
}

@(test)
test_scrollbar_clipped_lane_no_hit_and_wheel :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g := sb_geom(t, r)
	lane_cx := g.lane.x + g.lane.w / 2
	// Wheel over the lane scrolls (lane hit is the scroll node).
	handled := sb_send(t, r, Event(Pointer_Wheel{x = lane_cx, y = g.thumb_lane.y + 2, dy = 30}))
	testing.expect(t, handled && r.ctx.nodes[view].scroll_y == 30, "wheel over lane scrolls")
	r.ctx.nodes[view].scroll_y = 0
	// Simulate the committed clips a shorter ancestor produces:
	// the view subtree is clipped to its top half.
	vrect := r.ctx.nodes[view].c_rect
	clip_sb_subtree(r, view, {vrect.x, vrect.y, vrect.w, vrect.h / 2})
	// Park the thumb in the clipped-off bottom half.
	r.ctx.nodes[view].scroll_y = g.max_scroll
	g2 := sb_geom(t, r)
	thumb_cy := g2.thumb_lane.y + g2.thumb_lane.h / 2
	testing.expect(t, thumb_cy >= vrect.y + vrect.h/2, "thumb centre in clipped-off zone")
	hit := hit_test(&r.ctx, 0, lane_cx, thumb_cy)
	testing.expect(t, hit != view, "clipped thumb lane does not hit scroll node")
	handled2 := sb_down(t, r, lane_cx, thumb_cy)
	testing.expect(t, !handled2 && r.ctx.capture_idx < 0, "clipped thumb press captures nothing")
	testing.expect(t, r.ctx.nodes[view].scroll_y == g.max_scroll, "clipped press does not scroll")
	handled3 := sb_send(t, r, Event(Pointer_Wheel{x = lane_cx, y = thumb_cy, dy = -30}))
	testing.expect(t, !handled3 && r.ctx.nodes[view].scroll_y == g.max_scroll, "wheel in clipped lane zone does not scroll")
	// The same thumb inside the clip still grabs.
	r.ctx.nodes[view].scroll_y = 0
	g3 := sb_geom(t, r)
	handled4 := sb_down(t, r, lane_cx, g3.thumb_lane.y + 2)
	testing.expect(t, handled4 && r.ctx.cap_thumb, "unclipped thumb still grabs")
	sb_up(t, r, lane_cx, g3.thumb_lane.y + 2)
}

@(test)
test_scrollbar_later_sibling_still_wins :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Build the sibling tree directly (manual frame).
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "sibling frame_begin")
	_ = column(&r.ctx, "root", {gap = 4, pad = 8})
	_ = scroll_area(&r.ctx, "view", {grow = 1})
	_ = column(&r.ctx, "content", {gap = 4, pad = 8})
	for id in sb_filler_ids[:24] {
		_ = label(&r.ctx, id, "Filler", {align = .Start})
	}
	_ = end(&r.ctx)
	_ = end(&r.ctx)
	_, _ = button(&r.ctx, "late", "Late", {align = .Start})
	_ = end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "sibling frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "sibling ack")
	}
	view := sb_view(t, r)
	late := find_id(&r.ctx, "late")
	g := sb_geom(t, r)
	// Simulate an overlay sibling committed over the lane's
	// thumb top half: later sibling paints and hits above.
	r.ctx.nodes[late].c_rect = {g.thumb_lane.x, g.thumb_lane.y, g.thumb_lane.w, g.thumb_lane.h / 2}
	r.ctx.nodes[late].c_clip = {0, 0, 200, 200}
	over_y := g.thumb_lane.y + 2
	testing.expect(t, hit_test(&r.ctx, 0, g.lane.x + 2, over_y) == late, "later sibling wins over lane")
	sb_down(t, r, g.lane.x + 2, over_y)
	testing.expect(t, r.ctx.capture_idx == late && r.ctx.nodes[late].pressed, "later sibling presses, not thumb")
	sb_up(t, r, g.lane.x + 2, over_y)
	testing.expect(t, r.ctx.nodes[late].pending_act, "later sibling activates")
	// The thumb half not covered by the sibling still grabs.
	under_y := g.thumb_lane.y + g.thumb_lane.h - 2
	handled := sb_down(t, r, g.lane.x + 2, under_y)
	testing.expect(t, handled && r.ctx.capture_idx == view && r.ctx.cap_thumb, "uncovered thumb grabs")
	sb_up(t, r, g.lane.x + 2, under_y)
}

@(test)
test_scrollbar_drag_roundtrip_nearest_no_snap :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, sb_draw)
	view := sb_view(t, r)
	g0 := sb_geom(t, r)
	// Find a scroll value where floor painting loses a pixel on
	// a +60 drag, nearest painting keeps it, and the absolute
	// inverse of the painted offset would snap away from the
	// exact initial scroll (the wheel-then-move jump).
	travel := i64(g0.travel)
	maxs := i64(g0.max_scroll)
	s0: i32 = -1
	s1_want: i32 = -1
	off0_want: i64 = -1
	for cand in i64(1)..<maxs {
		off0 := (travel * cand + maxs / 2) / maxs
		if (travel * cand) % maxs * 2 < maxs {
			continue
		}
		if off0 + 60 > travel {
			continue
		}
		s1 := ((off0 + 60) * maxs + travel / 2) / travel
		if s1 >= maxs {
			continue
		}
		if (travel * s1 + maxs / 2) / maxs != off0 + 60 {
			continue
		}
		if (travel * s1) / maxs != off0 + 59 {
			continue
		}
		if (off0 * maxs + travel / 2) / travel == cand {
			continue
		}
		s0 = i32(cand)
		s1_want = i32(s1)
		off0_want = off0
		break
	}
	testing.expect(t, s0 > 0, "found round-trip scroll candidate")
	r.ctx.nodes[view].scroll_y = s0
	rig_frame(t, r, sb_draw)
	g1 := sb_geom(t, r)
	off0 := i64(g1.thumb_lane.y) - i64(g1.lane.y)
	testing.expect(t, off0 == off0_want, "painted thumb offset uses nearest rounding")
	testing.expect(t, off0 != (travel * i64(s0)) / maxs, "nearest paint differs from floor paint")
	grab_y := g1.thumb_lane.y + 2
	sb_down(t, r, g1.lane.x, grab_y)
	testing.expect(t, r.ctx.cap_thumb && r.ctx.drag_thumb_off == i32(off0), "grab records thumb offset")
	// Horizontal-only move at the grab y: requested offset is
	// unchanged, so the exact initial scroll is preserved.
	sb_move(t, r, g1.lane.x + 4, grab_y)
	testing.expect(t, r.ctx.nodes[view].scroll_y == s0, "horizontal-only move does not snap scroll")
	// Drag down 60px, repaint: painted thumb moved the full 60.
	sb_move(t, r, g1.lane.x, grab_y + 60)
	testing.expect(t, r.ctx.nodes[view].scroll_y == s1_want, "60px drag inverse")
	rig_frame(t, r, sb_draw)
	g2 := sb_geom(t, r)
	testing.expect(t, i64(g2.thumb_lane.y) - i64(g2.lane.y) == off0 + 60, "painted thumb moved full 60px, not 59")
	// Return to the original y (and horizontal moves there):
	// exact initial scroll restored, no snap.
	sb_move(t, r, g1.lane.x, grab_y)
	testing.expect(t, r.ctx.nodes[view].scroll_y == s0, "return to grab y restores exact initial scroll")
	sb_move(t, r, g1.lane.x + 6, grab_y)
	testing.expect(t, r.ctx.nodes[view].scroll_y == s0, "horizontal move at grab y keeps exact scroll")
	sb_up(t, r, g1.lane.x, grab_y)
}
