// Wheel and scrollbar scrolling for overlay menus: window
// clamping, lane hit-testing, and thumb drag maths shared
// by input_pointer_wheel and the root-menu scrollbar.
package overlay

import ui "onaz:ui"

// clamp_highlight_to_window keeps the highlight selectable
// inside the visible window after a window-only scroll
// (wheel, scrollbar page/drag).
clamp_highlight_to_window :: proc(s: ^State) {
	vis := max(1, s.visible_n)
	s.scroll_off = clamp_int(s.scroll_off, 0, max(0, s.item_count - vis))
	if s.highlight < 0 {
		return
	}
	if s.highlight < s.scroll_off {
		s.highlight = s.scroll_off
	}
	if s.highlight >= s.scroll_off + vis {
		s.highlight = s.scroll_off + vis - 1
	}
	if !item_selectable(s, s.highlight) {
		s.highlight = nearest_selectable_in(s, s.highlight, s.scroll_off, s.scroll_off + vis)
	}
}

// scroll_window_by moves the window by steps rows (clamped)
// and keeps the highlight inside it.
scroll_window_by :: proc(s: ^State, steps: int) {
	vis := max(1, s.visible_n)
	s.scroll_off = clamp_int(s.scroll_off + steps, 0, max(0, s.item_count - vis))
	clamp_highlight_to_window(s)
}

// scrollbar_at reports whether (x,y) is in the root lane and
// whether it is on the thumb, from the last draw geometry.
scrollbar_at :: proc(s: ^State, x: i32, y: i32) -> (in_lane: bool, on_thumb: bool) {
	if s.sub_depth > 0 || s.sb_lane.w <= 0 {
		return false, false
	}
	in_lane = point_in(s.sb_lane, x, y)
	on_thumb = in_lane && point_in(s.sb_thumb, x, y)
	return
}

// scrollbar_drag_to maps a pointer y during a thumb drag to
// a scroll offset (ui.list thumb-drag maths, row based).
scrollbar_drag_to :: proc(s: ^State, y: i32) {
	visible_h := s.sb_lane.h
	total_h := menu_total_height(s, s.row_h)
	_, thumb_h, ok := menu_thumb_geom(total_h, visible_h, menu_scroll_px(s), spx(s.scale, SCROLLBAR_MIN_THUMB))
	if !ok {
		return
	}
	travel := visible_h - thumb_h
	if travel <= 0 {
		return
	}
	desired := i32(clamp_int(int(sat_sub(sat_sub(y, s.sb_lane.y), s.sb_grab_off)), 0, int(travel)))
	max_px := total_h - visible_h
	target_px := i32((i64(desired) * i64(max_px) + i64(travel) / 2) / i64(travel))
	s.scroll_off = menu_off_for_px(s, target_px)
	clamp_highlight_to_window(s)
}

input_pointer_wheel :: proc(s: ^State, e: ui.Pointer_Wheel) {
	if !is_list_kind(s.kind) || s.item_count == 0 {
		return
	}
	steps := int(e.dy) / 60
	if e.dy > 0 && steps < 1 {
		steps = 1
	}
	if e.dy < 0 && steps > -1 {
		steps = -1
	}
	scroll_window_by(s, steps)
}
