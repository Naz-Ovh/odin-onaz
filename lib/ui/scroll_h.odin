// Horizontal scrolling (U7): scroll_area, list and table gain
// a bottom horizontal lane whenever content is wider than the
// viewport. Geometry mirrors the vertical lane (slim painted
// track/thumb centred in the theme hit lane); dragging the
// thumb and paging on track clicks follow the vertical rules.
// Wheel hand-off: Shift+wheel and dx deltas ride bubble upward;
// the innermost area consumes what it can and the remainder
// bubbles only when the inner area is at its edge (nested
// scroll). Layout reserve: scroll_area content height grows by
// one lane when a lane shows; list/table bodies shrink alike.
package ui

import dl "onaz:gfx/display_list"

H_SCROLL_LANE :: 12

// h_content_w is the committed content width for idx.
h_content_w :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.kind == .List {
		return n.c_rect.w
	}
	if n.kind == .Table {
		total: i64 = 0
		for i in 0..<len(n.c_table_cols) {
			total += i64(lt_col_w_dev(ctx, n, i32(i))) // effective widths incl. stretch (UIM M2)
		}
		return sat_i32(total)
	}
	if n.kind == .Scroll_Area {
		return n.content_w
	}
	return 0
}

h_view_w :: proc(ctx: ^Context, n: ^Node) -> i32 {
	// The vertical lane only narrows the horizontal view when
	// the content genuinely overflows the full width: a scroll
	// area whose content fits the width must not reserve or
	// show a horizontal lane merely because the vertical lane
	// is showing (the lane reserve in arrange_scroll already
	// keys on the full width).
	lane: i32 = 0
	if h_content_w(ctx, n) > n.c_rect.w {
		if g, ok := scrollbar_geom(ctx, lt_index_of(ctx, n)); ok {
			lane = g.lane.w
		}
	}
	return max(0, sat_i32(i64(n.c_rect.w) - i64(lane)))
}

h_max_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return max(0, sat_i32(i64(h_content_w(ctx, n)) - i64(h_view_w(ctx, n))))
}

h_eff_scroll :: proc(ctx: ^Context, n: ^Node) -> i32 {
	return clamp(n.scroll_x, 0, h_max_scroll(ctx, n))
}

h_lane_h :: proc(ctx: ^Context) -> i32 {
	return scale_px(ctx, H_SCROLL_LANE)
}

// h_scrollbar_geom is the horizontal counterpart of
// scrollbar_geom: lane spans the (vertical-lane-excluded)
// bottom strip; track/thumb are the slim centred rects.
h_scrollbar_geom :: proc(ctx: ^Context, idx: i32) -> (Scrollbar_Geom, bool) {
	g: Scrollbar_Geom
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return g, false
	}
	n := &ctx.nodes[idx]
	if n.kind != .Scroll_Area && n.kind != .List && n.kind != .Table {
		return g, false
	}
	rect := n.c_rect
	if !n.used || n.staged_new || !n.c_visible || n.c_disabled || rect.w <= 0 || rect.h <= 0 {
		return g, false
	}
	content := h_content_w(ctx, n)
	view_w := h_view_w(ctx, n)
	if content <= view_w || view_w <= 0 {
		return g, false
	}
	sw := scale_px(ctx, ctx.theme.scrollbar_w)
	if sw <= 0 || rect.h <= sw {
		return g, false
	}
	lane_h := h_lane_h(ctx)
	if lane_h <= 0 || lane_h >= rect.h {
		return g, false
	}
	max64 := i64(h_max_scroll(ctx, n))
	if max64 <= 0 {
		return g, false
	}
	total64 := i64(content)
	thumb_w64 := i64(view_w) * i64(view_w) / total64
	if min_thumb := i64(scale_px(ctx, 12)); thumb_w64 < min_thumb {
		thumb_w64 = min_thumb
	}
	if thumb_w64 > i64(view_w) {
		thumb_w64 = i64(view_w)
	}
	if thumb_w64 < 1 {
		thumb_w64 = 1
	}
	travel64 := i64(view_w) - thumb_w64
	scroll64 := clamp(i64(h_eff_scroll(ctx, n)), 0, max64)
	thumb_off := i32((travel64 * scroll64 + max64 / 2) / max64)
	lane_x := rect.x
	lane_y := sat_i32(i64(rect.y) + i64(rect.h) - i64(lane_h))
	paint_h := i32((i64(lane_h) + 1) / 2)
	if paint_h < 1 {
		paint_h = 1
	}
	paint_y := sat_i32(i64(lane_y) + i64(lane_h - paint_h) / 2)
	thumb_x := sat_i32(i64(lane_x) + i64(thumb_off))
	g.lane = {lane_x, lane_y, view_w, lane_h}
	g.track = {lane_x, paint_y, view_w, paint_h}
	g.thumb = {thumb_x, paint_y, i32(thumb_w64), paint_h}
	g.thumb_lane = {thumb_x, lane_y, i32(thumb_w64), lane_h}
	g.travel = i32(travel64)
	g.max_scroll = i32(max64)
	visible := rect_inter(rect, rect_inter(n.c_clip, ancestor_clip_of(ctx, idx)))
	g.hit_lane = rect_inter(g.lane, visible)
	return g, true
}

h_has_lane :: proc(ctx: ^Context, n: ^Node) -> bool {
	_, ok := h_scrollbar_geom(ctx, lt_index_of(ctx, n))
	return ok
}

h_body_h :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if h_has_lane(ctx, n) {
		return max(0, sat_i32(i64(n.c_rect.h) - i64(h_lane_h(ctx))))
	}
	return n.c_rect.h
}

// h_scroll_down handles a press in the horizontal hit lane:
// thumb grab starts a drag; track press pages one viewport.
h_scroll_down :: proc(ctx: ^Context, idx: i32, g: Scrollbar_Geom, x: i32, y: i32) -> bool {
	n := &ctx.nodes[idx]
	thumb_hit := rect_inter(g.thumb_lane, g.hit_lane)
	if rect_contains(thumb_hit, x, y) {
		start_capture(ctx, idx, false)
		ctx.h_drag = true
		ctx.drag_x = i32(clamp(i64(x) - i64(g.thumb_lane.x), 0, i64(max(1, g.thumb_lane.w - 1))))
		ctx.drag_scroll_x = n.scroll_x
		ctx.drag_thumb_off_x = i32(i64(g.thumb_lane.x) - i64(g.lane.x))
		return true
	}
	page_delta := -i64(g.lane.w) if x < g.thumb_lane.x else i64(g.lane.w)
	{
		bx, by := anim_scroll_pos(ctx, n)
		anim_scroll_set(ctx, n, i32(clamp(i64(bx) + page_delta, 0, i64(g.max_scroll))), by)
	}
	return true
}

h_thumb_drag_to :: proc(ctx: ^Context, n: ^Node, x: i32) {
	idx := lt_index_of(ctx, n)
	g, ok := h_scrollbar_geom(ctx, idx)
	if !ok || g.travel <= 0 {
		return
	}
	anim_scroll_cancel(ctx, n)
	desired := i64(x) - i64(ctx.drag_x) - i64(g.lane.x)
	if desired == i64(ctx.drag_thumb_off_x) {
		n.scroll_x = clamp(ctx.drag_scroll_x, 0, g.max_scroll)
	} else {
		n.scroll_x = scroll_for_thumb_off(g, desired)
	}
}

// wheel_bubble is the nested-scroll hand-off: innermost first,
// each area consumes what it can on both axes independently;
// any remainder after the chain is unconsumed (host chrome).
// When precise is true, deltas apply directly for 1:1 tracking.
// Returns true when anything moved.
wheel_bubble :: proc(ctx: ^Context, hit: i32, dx: i32, dy: i32, precise := false) -> bool {
	moved_any := false
	rdx, rdy := dx, dy
	for idx := hit; idx > 0; idx = ctx.nodes[idx].c_parent {
		n := &ctx.nodes[idx]
		if n.c_disabled || !n.c_visible {
			continue
		}
		if n.kind == .List || n.kind == .Table || n.kind == .Tree_View {
			bx, by := n.scroll_x, n.scroll_y
			if !precise {
				bx, by = anim_scroll_pos(ctx, n)
			}
			if rdy != 0 {
				mxx := lt_max_scroll(ctx, n)
				if mxx > 0 {
					want := clamp(by + rdy, 0, mxx)
					rdy -= want - by
					if want != by {
						if precise {
							anim_scroll_cancel(ctx, n)
							n.scroll_x, n.scroll_y = bx, want
							by = want
						} else {
							anim_scroll_set(ctx, n, bx, want)
							bx, by = anim_scroll_pos(ctx, n)
						}
						moved_any = true
					}
				}
			}
			if rdx != 0 && n.kind != .Tree_View {
				mxx := h_max_scroll(ctx, n)
				if mxx > 0 {
					want := clamp(bx + rdx, 0, mxx)
					rdx -= want - bx
					if want != bx {
						if precise {
							anim_scroll_cancel(ctx, n)
							n.scroll_x, n.scroll_y = want, by
						} else {
							anim_scroll_set(ctx, n, want, by)
						}
						moved_any = true
					}
				}
			}
			continue
		}
		if n.kind == .Text_Area {
			if rdy != 0 {
				before := n.scroll_y
				if ta_wheel_scroll(ctx, n, rdy) {
					moved_any = true
					rdy -= n.scroll_y - before
				}
			}
			continue
		}
		if n.kind != .Scroll_Area {
			continue
		}
		bx, by := n.scroll_x, n.scroll_y
		if !precise {
			bx, by = anim_scroll_pos(ctx, n)
		}
		if rdy != 0 && n.content_h > n.c_rect.h {
			want := clamp(by + rdy, 0, n.content_h - n.c_rect.h)
			rdy -= want - by
			if want != by {
				if precise {
					anim_scroll_cancel(ctx, n)
					n.scroll_x, n.scroll_y = bx, want
					by = want
				} else {
					anim_scroll_set(ctx, n, bx, want)
					bx, by = anim_scroll_pos(ctx, n)
				}
				moved_any = true
			}
		}
		if rdx != 0 && n.content_w > n.c_rect.w {
			want := clamp(bx + rdx, 0, n.content_w - n.c_rect.w)
			rdx -= want - bx
			if want != bx {
				if precise {
					anim_scroll_cancel(ctx, n)
					n.scroll_x, n.scroll_y = want, by
				} else {
					anim_scroll_set(ctx, n, want, by)
				}
				moved_any = true
			}
		}
		if rdx == 0 && rdy == 0 {
			break
		}
	}
	if moved_any {
		return true
	}
	return false
}


paint_h_scrollbar :: proc(ctx: ^Context, idx: i32) {
	g, ok := h_scrollbar_geom(ctx, idx)
	if !ok {
		return
	}
	dl.fill_rect(ctx.dl, g.track, ctx.theme.track)
	dl.fill_rect(ctx.dl, g.thumb, ctx.theme.thumb)
}

scroll_key :: proc(ctx: ^Context, n: ^Node, e: Key) -> bool {
	line := scale_px(ctx, 24)
	bx, by := anim_scroll_pos(ctx, n)
	switch e.code {
	case .Down:
		anim_scroll_set(ctx, n, bx, clamp(by + line, 0, max(0, n.content_h - n.c_rect.h)))
	case .Up:
		anim_scroll_set(ctx, n, bx, clamp(by - line, 0, max(0, n.content_h - n.c_rect.h)))
	case .Right:
		anim_scroll_set(ctx, n, clamp(bx + line, 0, max(0, n.content_w - n.c_rect.w)), by)
	case .Left:
		anim_scroll_set(ctx, n, clamp(bx - line, 0, max(0, n.content_w - n.c_rect.w)), by)
	case .Home:
		anim_scroll_set(ctx, n, bx, 0)
	case .End:
		anim_scroll_set(ctx, n, bx, max(0, n.content_h - n.c_rect.h))
	case .Backspace, .Delete, .Tab, .Escape, .Enter, .Space, .None, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		return false
	}
	return true
}
