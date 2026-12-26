// Pointer dispatch (review split of dispatch.odin): the dispatch
// entry switch, hit-testing and pointer/capture handlers.
// Pure move, no behaviour change.
package ui

// dispatch applies one event to committed state. Returns whether
// the core consumed it; unconsumed events are the host's (chrome
// gestures, shortcuts). Pending actions fire only at commit.
@(require_results)
dispatch :: proc(ctx: ^Context, ev: Event) -> (bool, Error) {
	if ctx == nil || !ctx.initialized {
		return false, Ui_Error.Bad_Config
	}
	if ctx.in_frame || ctx.needs_ack {
		return false, Ui_Error.Frame_Order
	}
	// Pointer time_ms is only used for double-click deltas (never
	// anim_set_clock): OS input timestamps (Wayland CLOCK_MONOTONIC,
	// Win32 GetMessageTime, NSEvent timestamp) can drift or use a
	// different epoch from the host's context_tick clock.
	handled := false
	switch e in ev {
	case Pointer_Move:
		handled = on_pointer_move(ctx, e)
	case Pointer_Down:
		handled = on_pointer_down(ctx, e)
	case Pointer_Up:
		handled = on_pointer_up(ctx, e)
	case Pointer_Wheel:
		handled = on_pointer_wheel(ctx, e)
	case Key:
		handled = on_key(ctx, e)
	case Text_Input:
		handled = on_text_input(ctx, e)
	case Ime_Preedit:
		handled = on_ime_preedit(ctx, e)
	case Ime_Commit:
		handled = on_ime_commit(ctx, e)
	case Ime_Cancel:
		handled = on_ime_cancel(ctx)
	case Window_Focus:
		on_window_focus(ctx, e)
		handled = true
	case Cancel:
		on_cancel(ctx)
		handled = true
	case Drop_Hover:
		handled = on_drop_hover(ctx, e)
	case Drop_Leave:
		handled = on_drop_leave(ctx)
	case File_Drop:
		handled = on_file_drop(ctx, e)
	}
	ctx.ui_dirty = true
	anim_sync(ctx)
	return handled, nil
}

// hit_test finds the deepest eligible committed node at a point;
// later siblings win. Disabled/invisible nodes never hit.
hit_test :: proc(ctx: ^Context, idx: i32, x: i32, y: i32) -> i32 {
	if idx == 0 {
		// Popup layer first chance (U11 R2): an open combo
		// panel wins over every base widget under it, so row
		// clicks never fall through to siblings below.
		for i := len(ctx.nodes) - 1; i >= 1; i -= 1 {
			cn := &ctx.nodes[i]
			if cn.used && !cn.staged_new && cn.kind == .Combo_Box && cn.c_value && !cn.c_disabled && cn.c_visible {
				if combo_row_at(ctx, cn, x, y) >= 0 {
					return i32(i)
				}
			}
		}
	}
	n := &ctx.nodes[idx]
	result: i32 = -1
	if n.c_visible && n.kind == .Stack {
		// Top-most (last painted) layered child wins: visit
		// siblings last-first and stop at the first hit, so a
		// disabled/invisible overlay falls through to the layer
		// beneath it. Predecessors are found by rescanning the
		// sibling list (no allocation, bounded by the slab).
		for c := n.c_last; c >= 0; {
			if h := hit_test(ctx, c, x, y); h >= 0 {
				result = h
				break
			}
			prev: i32 = -1
			for s := n.c_first; s >= 0 && s != c; s = ctx.nodes[s].c_next {
				prev = s
			}
			c = prev
		}
	} else if n.c_visible {
		for c := n.c_first; c >= 0; c = ctx.nodes[c].c_next {
			if h := hit_test(ctx, c, x, y); h >= 0 {
				result = h
			}
		}
	}
	if idx == 0 || !n.c_visible || n.c_disabled {
		return result
	}
	// The painted scrollbar is drawn over this node's descendants,
	// so its clipped hit lane wins over them. Later siblings of
	// this node still win: the parent loop re-tests them after
	// this subtree and overwrites a hit here.
	if n.kind == .Scroll_Area {
		if g, ok := scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return idx
		}
	}
	if n.kind == .List || n.kind == .Table {
		if g, ok := lt_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return idx
		}
	}
	if n.kind == .Text_Area {
		if g, ok := ta_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return idx
		}
	}
	if n.kind == .Tree_View {
		if g, ok := lt_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return idx
		}
	}
	if n.kind == .Combo_Box && n.c_value && !n.c_disabled && y >= n.c_rect.y + n.c_rect.h && x >= n.c_rect.x && x < n.c_rect.x + n.c_rect.w {
		// The painted dropdown extends below the field rect;
		// points in a row hit the combo (combo_row_at bounds
		// the exact filtered panel).
		if combo_row_at(ctx, n, x, y) >= 0 {
			return idx
		}
	}

	if g, ok := h_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
		return idx
	}
	if result < 0 && rect_contains(rect_inter(n.c_rect, n.c_clip), x, y) {
		return idx
	}
	return result
}

// scroll_for_thumb_off inverts the painted thumb position:
// a thumb-top offset in [0, travel] maps linearly onto
// [0, max_scroll], rounded to nearest, endpoints exact. The
// product fits i64 for i32 inputs (each factor < 2^31).
scroll_for_thumb_off :: proc(g: Scrollbar_Geom, off: i64) -> i32 {
	if g.travel <= 0 || g.max_scroll <= 0 {
		return 0
	}
	clamped := clamp(off, 0, i64(g.travel))
	return i32((clamped * i64(g.max_scroll) + i64(g.travel) / 2) / i64(g.travel))
}

track_ptr :: proc(ctx: ^Context, x: i32, y: i32) {
	ctx.ptr_x, ctx.ptr_y, ctx.ptr_valid = x, y, true
}

// compute_clicks folds a Pointer_Down into the click count for
// the press on node hit: it counts up (1, 2, 3, ...) while
// presses repeat on the same node with the same button inside
// the time/distance thresholds, else restarts at 1. Hosts that
// pass no timestamps (all zero) always read 1.
compute_clicks :: proc(ctx: ^Context, hit: i32, e: Pointer_Down) -> i32 {
	clicks: i32 = 1
	gen := ctx.nodes[hit].generation
	if ctx.last_click_valid && ctx.last_click_idx == hit && ctx.last_click_gen == gen &&
	   e.button == ctx.last_click_button && !(e.time_ms == 0 && ctx.last_click_ms == 0) &&
	   within_double_click(ctx.last_click_ms, ctx.last_click_x, ctx.last_click_y,
	                       e.time_ms, e.x, e.y, ctx.double_click_ms, ctx.double_click_dist) {
		clicks = ctx.last_click_count + 1
	}
	ctx.last_click_ms = e.time_ms
	ctx.last_click_x, ctx.last_click_y = e.x, e.y
	ctx.last_click_button = e.button
	ctx.last_click_count = clicks
	ctx.last_click_idx = hit
	ctx.last_click_gen = gen
	ctx.last_click_valid = true
	return clicks
}

on_pointer_move :: proc(ctx: ^Context, e: Pointer_Move) -> bool {
	track_ptr(ctx, e.x, e.y)
	if ctx.capture_idx >= 0 && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		if ctx.cap_thumb && cap.kind == .Scroll_Area {
			if g, ok := scrollbar_geom(ctx, ctx.capture_idx); ok && g.travel > 0 {
				desired := i64(e.y) - i64(ctx.drag_y) - i64(g.lane.y)
				if desired == i64(ctx.drag_thumb_off) {
					// Unchanged thumb offset (incl. return to the
					// grab y): keep the exact grab-time scroll
					// instead of snapping to the nearest value
					// the quantised thumb offset represents.
					anim_scroll_cancel(ctx, cap)
					cap.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
				} else {
					anim_scroll_cancel(ctx, cap)
					cap.scroll_y = scroll_for_thumb_off(g, desired)
				}
			}
			return true
		}
		if cap.kind == .Slider {
			slider_drag_to(ctx, cap, e.x)
			return true
		}
		if cap.kind == .Split_Pane {
			split_drag_to(ctx, cap, e.x, e.y)
			return true
		}
		if cap.kind == .List || cap.kind == .Table {
			if ctx.cap_thumb {
				lt_thumb_drag_to(ctx, cap, e.y)
				return true
			}
			if cap.kind == .Table && ctx.drag_col >= 0 {
				lt_col_drag_to(ctx, cap, e.x)
				return true
			}
			return true
		}
		if ctx.h_drag && (cap.kind == .Scroll_Area || cap.kind == .List || cap.kind == .Table) {
			h_thumb_drag_to(ctx, cap, e.x)
			return true
		}
		if cap.kind == .Combo_Box && ctx.drag_y != 0 {
			return true // chevron/row-armed press: no caret drag
		}
		if is_text_edit_kind(cap.kind) && !(cap.kind == .Search_Field && ctx.drag_y != 0) {
			cap.caret = caret_from_x(ctx, cap, e.x)
			return true
		}
		if cap.kind == .Text_Area {
			ta_pointer_move(ctx, cap, e.x, e.y)
			return true
		}
		if cap.kind == .Canvas_View {
			canvas_deliver(ctx, ctx.capture_idx, canvas_ptr_ev(.Pointer_Move, e.x, e.y, 0, 0))
			return true
		}
		return true
	}
	hit := hit_test(ctx, 0, e.x, e.y)
	set_hover(ctx, hit)
	if hit >= 0 && ctx.nodes[hit].kind == .Canvas_View {
		canvas_deliver(ctx, hit, canvas_ptr_ev(.Pointer_Move, e.x, e.y, 0, 0))
		return true
	}
	return false
}

on_pointer_down :: proc(ctx: ^Context, e: Pointer_Down) -> bool {
	track_ptr(ctx, e.x, e.y)
	hit := hit_test(ctx, 0, e.x, e.y)
	set_hover(ctx, hit)
	if hit < 0 {
		set_focus(ctx, -1)
		return false
	}
	n := &ctx.nodes[hit]
	ctx.capture_button = e.button
	ctx.press_mods = e.mods
	ctx.capture_clicks = compute_clicks(ctx, hit, e)
	if focusable_kind(n.kind) && (n.kind != .Canvas_View || n.c_value) {
		set_focus(ctx, hit, false)
	}
	switch n.kind {
	case .Icon_Button:
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .Tabs:
		if seg := tabs_at_x(ctx, n, e.x); seg >= 0 {
			start_capture(ctx, hit, false)
			n.pressed = true
			set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
			tabs_set_committed(ctx, n, seg)
			return true
		}
		return false
	case .Split_Pane:
		start_capture(ctx, hit, false)
		n.pressed = true
		split_drag_to(ctx, n, e.x, e.y)
		return true
	case .Segmented:
		if seg := segm_at_x(ctx, n, e.x, e.y); seg >= 0 {
			start_capture(ctx, hit, false)
			n.pressed = true
			set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
			tabs_set_committed(ctx, n, seg)
			return true
		}
		return false
	case .Button, .Checkbox, .Toggle, .Radio, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch:
		if n.kind == .Button && n.c_value {
			return true // loading: swallow the press, never activate
		}
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .Slider:
		start_capture(ctx, hit, true)
		n.pressed = true
		slider_drag_to(ctx, n, e.x)
		return true
	case .Number_Input:
		ime_cancel_for(ctx, n)
		n.caret = caret_from_x(ctx, n, e.x)
		n.anchor = n.caret
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .Combo_Box:
		{
			armed_row: i32 = -1
			ctx.drag_y = 0
			if crect := combo_chevron_rect(ctx, n); rect_contains(crect, e.x, e.y) {
				ctx.drag_y = 1 // chevron-armed: toggles on release
			} else if row_pos := combo_row_at(ctx, n, e.x, e.y); row_pos >= 0 {
				ctx.drag_y = 2 // dropdown-row-armed
				armed_row = row_pos
			} else {
				ime_cancel_for(ctx, n)
				n.caret = caret_from_x(ctx, n, e.x)
				n.anchor = n.caret
			}
			start_capture(ctx, hit, false)
			ctx.drag_col = armed_row
			n.pressed = true
			return true
		}
	case .Tree_View:
		return tree_pointer_down(ctx, n, e.x, e.y)
	case .Collapsing_Header:
		if rect_contains(collapsing_header_strip(ctx, n), e.x, e.y) {
			start_capture(ctx, hit, false)
			n.pressed = true
			return true
		}
		return false
	case .Text_Field:
		ime_cancel_for(ctx, n)
		n.caret = caret_from_x(ctx, n, e.x)
		n.anchor = n.caret
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .Search_Field:
		ctx.drag_y = 0
		if crect, ok := search_clear_rect(ctx, n); ok && rect_contains(crect, e.x, e.y) {
			ctx.drag_y = 1 // clear-armed press: no caret placement
		} else {
			n.caret = caret_from_x(ctx, n, e.x)
			n.anchor = n.caret
		}
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .Stepper:
		start_capture(ctx, hit, false)
		ctx.drag_y = i32(stepper_at(ctx, n, e.x, e.y))
		n.pressed = true
		return true
	case .Text_Area:
		return ta_pointer_down(ctx, n, e.x, e.y)
	case .Canvas_View:
		start_capture(ctx, hit, false)
		n.pressed = true
		canvas_deliver(ctx, hit, canvas_ptr_ev(.Pointer_Down, e.x, e.y, e.button, ctx.capture_clicks))
		return true
	case .Menu_Bar:
		if seg := menubar_at_x(ctx, n, e.x); seg >= 0 {
			set_pending_click(n, e.button, ctx.capture_clicks)
			if menubar_open_committed(n) == seg {
				menubar_set_open(ctx, n, -1)
			} else {
				n.c_active = seg
				menubar_set_open(ctx, n, seg)
			}
			return true
		}
		return false
	case .File_Picker:
		start_capture(ctx, hit, false)
		n.pressed = true
		return true
	case .List, .Table:
		return lt_pointer_down(ctx, n, e.x, e.y)
	case .Scroll_Area:
		if hgr, hok := h_scrollbar_geom(ctx, hit); hok && rect_contains(hgr.hit_lane, e.x, e.y) {
			h_scroll_down(ctx, hit, hgr, e.x, e.y)
			return true
		}
		if g, ok := scrollbar_geom(ctx, hit); ok && rect_contains(g.hit_lane, e.x, e.y) {
			thumb_hit := rect_inter(g.thumb_lane, g.hit_lane)
			if rect_contains(thumb_hit, e.x, e.y) {
				start_capture(ctx, hit, true)
				ctx.drag_y = i32(clamp(i64(e.y) - i64(g.thumb_lane.y), 0, i64(max(1, g.thumb_lane.h - 1))))
				ctx.drag_scroll = n.scroll_y
				ctx.drag_thumb_off = i32(i64(g.thumb_lane.y) - i64(g.lane.y))
				return true
			}
			// Light track pressed outside the thumb: page one
			// viewport toward the click. The hit is the scroll
			// node itself, so nothing underneath activates.
			page_delta := -i64(g.lane.h) if e.y < g.thumb_lane.y else i64(g.lane.h)
			{
				bx, by := anim_scroll_pos(ctx, n)
				anim_scroll_set(ctx, n, bx, i32(clamp(i64(by) + page_delta, 0, i64(g.max_scroll))))
			}
			return true
		}
		return false
	case .Root, .Column, .Row, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner, .Settings_Card, .Settings_Row:
		set_focus(ctx, -1)
		return false
	}
	return false
}

on_pointer_up :: proc(ctx: ^Context, e: Pointer_Up) -> bool {
	track_ptr(ctx, e.x, e.y)
	had := ctx.capture_idx >= 0
	if had && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		hit := hit_test(ctx, 0, e.x, e.y)
		if cap.kind == .File_Picker && hit == ctx.capture_idx && e.button == ctx.capture_button {
			set_pending_click(cap, e.button, ctx.capture_clicks)
			if len(cap.c_text) > 0 && rect_contains(fp_clear_rect(ctx, cap), e.x, e.y) {
				cap.pending_text = true // picker: clear strip
			} else {
				cap.pending_act = true // picker: browse elsewhere
			}
		}
		if cap.kind == .Stepper && !ctx.cap_thumb && e.button == ctx.capture_button && hit == ctx.capture_idx {
			dir := stepper_at(ctx, cap, e.x, e.y)
			if dir != 0 && dir == ctx.drag_y {
				set_pending_click(cap, e.button, ctx.capture_clicks)
				cap.pending_tab = stepper_target(cap, dir)
				cap.pending_tab_set = true
			}
		}
		if cap.kind == .Search_Field && !ctx.cap_thumb && e.button == ctx.capture_button && hit == ctx.capture_idx {
			if crect, ok := search_clear_rect(ctx, cap); ok && rect_contains(crect, e.x, e.y) {
				set_pending_click(cap, e.button, ctx.capture_clicks)
				cap.pending_act = true
			}
			ctx.drag_y = 0
		}
		if cap.kind == .Combo_Box && !ctx.cap_thumb && e.button == ctx.capture_button && hit == ctx.capture_idx {
			if ctx.drag_y == 1 {
				if crect := combo_chevron_rect(ctx, cap); rect_contains(crect, e.x, e.y) {
					set_pending_click(cap, e.button, ctx.capture_clicks)
					combo_open_set(ctx, cap, !cap.c_value)
				}
			} else if ctx.drag_y == 2 {
				if row_pos := combo_row_at(ctx, cap, e.x, e.y); row_pos == ctx.drag_col && row_pos >= 0 {
					query := committed_text(ctx, cap)
					buf: [COMBO_FILTER_CAP]i32
					count := combo_filter_committed(ctx, cap, query, buf[:])
					if row_pos < count {
						combo_accept_item(ctx, cap, buf[row_pos])
					}
				}
			}
			ctx.drag_y = 0
		}
		if cap.kind == .Collapsing_Header && !ctx.cap_thumb && e.button == ctx.capture_button && hit == ctx.capture_idx {
			if rect_contains(collapsing_header_strip(ctx, cap), e.x, e.y) {
				set_pending_click(cap, e.button, ctx.capture_clicks)
				cap.pending_act = true
			}
		}
		if cap.kind == .Canvas_View {
			canvas_deliver(ctx, ctx.capture_idx, canvas_ptr_ev(.Pointer_Up, e.x, e.y, e.button, ctx.capture_clicks))
		}
		if !ctx.cap_thumb && e.button == ctx.capture_button && (cap.kind == .Button || cap.kind == .Checkbox || cap.kind == .Toggle || cap.kind == .Radio || cap.kind == .Icon_Button || cap.kind == .Chip || cap.kind == .Select_Button || cap.kind == .Nav_Row || cap.kind == .Toggle_Switch) &&
		   hit == ctx.capture_idx && !(cap.kind == .Button && cap.c_value) {
			set_pending_click(cap, e.button, ctx.capture_clicks)
			cap.pending_act = true
		}
		cap.pressed = false
	}
	clear_capture(ctx)
	set_hover(ctx, hit_test(ctx, 0, e.x, e.y))
	return had
}

on_pointer_wheel :: proc(ctx: ^Context, e: Pointer_Wheel) -> bool {
	track_ptr(ctx, e.x, e.y)
	hit := hit_test(ctx, 0, e.x, e.y)
	if capture_node(ctx) < 0 {
		set_hover(ctx, hit)
	}
	if hit != ctx.wheel_last_node || (ctx.anim_clock_set && ctx.wheel_last_ns > 0 && (ctx.anim_now_ns < ctx.wheel_last_ns || ctx.anim_now_ns - ctx.wheel_last_ns > 300 * NS_PER_MS)) {
		ctx.wheel_rem_x = 0
		ctx.wheel_rem_y = 0
	}
	raw_x := i64(e.dx_120) if e.dx_120 != 0 else i64(e.dx)
	raw_y := i64(e.dy_120) if e.dy_120 != 0 else i64(e.dy)
	// Shift+wheel scrolls horizontally: the vertical wheel
	// delta rides the horizontal axis; no vertical movement
	// happens on this event.
	if .Shift in e.mods {
		raw_x += raw_y
		raw_y = 0
	}
	if (raw_x > 0 && ctx.wheel_rem_x < 0) || (raw_x < 0 && ctx.wheel_rem_x > 0) {
		ctx.wheel_rem_x = 0
	}
	if (raw_y > 0 && ctx.wheel_rem_y < 0) || (raw_y < 0 && ctx.wheel_rem_y > 0) {
		ctx.wheel_rem_y = 0
	}
	scale := i64(ctx.scale) if ctx.scale > 0 else 1000
	tot_x := raw_x * scale + ctx.wheel_rem_x
	dx := i32(tot_x / 1000)
	ctx.wheel_rem_x = tot_x - i64(dx) * 1000
	tot_y := raw_y * scale + ctx.wheel_rem_y
	dy := i32(tot_y / 1000)
	ctx.wheel_rem_y = tot_y - i64(dy) * 1000
	ctx.wheel_last_node = hit
	if ctx.anim_clock_set {
		ctx.wheel_last_ns = ctx.anim_now_ns
	}
	if dx == 0 && dy == 0 {
		return false
	}
	if hit >= 0 && ctx.nodes[hit].kind == .Canvas_View {
		if canvas_deliver(ctx, hit, Canvas_Event{kind = .Pointer_Wheel, x = e.x, y = e.y, dx = dx, dy = dy}) {
			return true
		}
	}
	if hit >= 0 && ctx.nodes[hit].kind == .Number_Input {
		n_dy := e.dy if e.dy != 0 else e.dy_120
		if number_wheel(ctx, &ctx.nodes[hit], n_dy) {
			return true
		}
	}
	return wheel_bubble(ctx, hit, dx, dy, e.precise)
}

on_window_focus :: proc(ctx: ^Context, e: Window_Focus) {
	if e.gained {
		return
	}
	clear_capture(ctx)
	set_hover(ctx, -1)
	set_focus(ctx, -1)
	ctx.ptr_valid = false
}

start_capture :: proc(ctx: ^Context, idx: i32, thumb: bool) {
	ctx.drag_col = -1
	ctx.capture_idx = idx
	ctx.capture_gen = ctx.nodes[idx].generation
	ctx.cap_thumb = thumb
}

clear_capture :: proc(ctx: ^Context) {
	if ctx.capture_idx >= 0 && node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		cap := &ctx.nodes[ctx.capture_idx]
		if cap.pressed {
			cap.pressed = false
		}
	}
	ctx.capture_idx = -1
	ctx.h_drag = false
	ctx.press_mods = {}
	ctx.capture_gen = 0
	ctx.cap_thumb = false
	ctx.drag_col = -1
	ctx.capture_button = 0
	ctx.capture_clicks = 0
}

