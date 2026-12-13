// Input events, hit-testing, capture, keyboard and text editing.
// Dispatch runs against committed rects before frame_begin (section 5).
package ui


// Pointer_Move carries device-pixel position and held buttons mask.
Pointer_Move :: struct {
	x, y, buttons: i32,
}

// Pointer_Down starts a capture on the hit node. time_ms is a
// host-supplied monotonic timestamp in milliseconds (0 = the
// host passes no timestamps; double-click counting then never
// triggers). button is the host button code (1 = primary,
// 3 = right on the Linux host; see playground/host). mods
// carries the host modifier state at press (Ctrl/Shift drive
// list/table multi-select; see list_table.odin).
Pointer_Down :: struct {
	x, y:    i32,
	button:  i32,
	serial:  u32,
	time_ms: u64,
	mods:    Modifiers,
}

// Pointer_Up ends a capture; inside the pressed node, released
// with the same button that pressed it, it activates.
Pointer_Up :: struct {
	x, y:    i32,
	button:  i32,
	serial:  u32,
	time_ms: u64,
	mods:    Modifiers,
}

// Default double-click thresholds (Config overrides them):
// a repeat press within 400 ms and 4 device px of the previous
// press on the same node with the same button counts up.
DEFAULT_DOUBLE_CLICK_MS :: 400
DEFAULT_DOUBLE_CLICK_DIST :: 4

within_double_click :: proc(prev_ms: u64, prev_x: i32, prev_y: i32, time_ms: u64, x: i32, y: i32, ms_limit: i32, dist_limit: i32) -> bool {
	ms := ms_limit if ms_limit > 0 else DEFAULT_DOUBLE_CLICK_MS
	dist := dist_limit if dist_limit > 0 else DEFAULT_DOUBLE_CLICK_DIST
	if time_ms < prev_ms || time_ms - prev_ms > u64(ms) {
		return false
	}
	dx := i64(x) - i64(prev_x)
	dy := i64(y) - i64(prev_y)
	d := i64(dist)
	return dx * dx + dy * dy <= d * d
}

// Pointer_Wheel deltas are logical pixels (host-scaled). mods
// carries the host modifier state for this wheel event
// (Shift+wheel scrolls horizontally; see on_pointer_wheel).
Pointer_Wheel :: struct {
	x, y: i32,
	dx:   i32,
	dy:   i32,
	mods: Modifiers,
}

// Modifier is one keyboard modifier bit in Modifiers.
Modifier :: enum {
	Shift,
	Ctrl,
	Alt,
	Meta,
}

Modifiers :: bit_set[Modifier; u8]

// Key_Code is the core's portable key vocabulary. It mirrors
// onaz:platform's Key_Code name-for-name and in the same order
// (letters, digits, F1-F12, punctuation, modifiers) so a host
// converts by name; ui never imports platform. Unknown catches
// keys with no portable meaning (hosts map to it, never drop).
Key_Code :: enum {
	None,
	Unknown,
	Escape,
	Enter,
	Space,
	Tab,
	Backspace,
	Delete,
	Insert,
	Home,
	End,
	Page_Up,
	Page_Down,
	Left,
	Right,
	Up,
	Down,
	Shift,
	Ctrl,
	Alt,
	Meta,
	Caps_Lock,
	Num_Lock,
	Print_Screen,
	Scroll_Lock,
	Pause,
	Menu,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
	A,
	B,
	C,
	D,
	E,
	F,
	G,
	H,
	I,
	J,
	K,
	L,
	M,
	N,
	O,
	P,
	Q,
	R,
	S,
	T,
	U,
	V,
	W,
	X,
	Y,
	Z,
	Digit_0,
	Digit_1,
	Digit_2,
	Digit_3,
	Digit_4,
	Digit_5,
	Digit_6,
	Digit_7,
	Digit_8,
	Digit_9,
	Comma,
	Period,
	Slash,
	Backslash,
	Semicolon,
	Apostrophe,
	Bracket_Left,
	Bracket_Right,
	Minus,
	Equal,
	Grave,
}

// Key is one key press or release (host-mapped). shift/ctrl/alt
// stay for existing callers; meta and the portable mods set are
// the U1 additions. Hosts should fill mods; mods_of unions both
// spellings so either one alone behaves identically.
Key :: struct {
	code:  Key_Code,
	down:  bool,
	shift: bool,
	ctrl:  bool,
	alt:   bool,
	meta:  bool,
	mods:  Modifiers,
}

// mods_of resolves the effective modifier set for a key event:
// the portable mods bits unioned with the legacy flags (meta
// included), so hosts may fill either spelling. Shortcut
// matching compares mods_of values for exact equality.
mods_of :: proc(e: Key) -> Modifiers {
	m := e.mods
	if e.shift {
		m += {.Shift}
	}
	if e.ctrl {
		m += {.Ctrl}
	}
	if e.alt {
		m += {.Alt}
	}
	if e.meta {
		m += {.Meta}
	}
	return m
}

// mods_empty reports whether e carries no modifiers in either
// spelling (plain keys eligible for overlay navigation etc.).
mods_empty :: proc(e: Key) -> bool {
	return mods_of(e) == {}
}

// is_chord_code reports whether code is a letter or digit key
// (contiguous enum ranges): the keys whose plain press types.
is_chord_code :: proc(code: Key_Code) -> bool {
	c := int(code)
	if c >= int(Key_Code.A) && c <= int(Key_Code.Z) {
		return true
	}
	if c >= int(Key_Code.Digit_0) && c <= int(Key_Code.Digit_9) {
		return true
	}
	return false
}

// is_text_bearing_code reports whether a plain (unmodified)
// press of code types text in a text field: letters, digits,
// punctuation, Space, and Enter (which inserts a newline in a
// text_area). Shortcut dispatch never fires a plain chord on
// these keys while a text widget is focused, whatever scope
// registered it; modified chords and non-text keys (F5, Tab
// chords, arrows) still fire.
is_text_bearing_code :: proc(code: Key_Code) -> bool {
	if is_chord_code(code) {
		return true
	}
	#partial switch code {
	case .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave, .Space, .Enter:
		return true
	case:
		return false
	}
}

// Text_Input carries composed bytes valid for this dispatch call.
Text_Input :: struct {
	bytes: []u8,
}

// Window_Focus reports OS window focus gain/loss.
Window_Focus :: struct {
	gained: bool,
}

// Cancel reports a lost grab/leave from the host.
Cancel :: struct {}

// Drop_Hover reports a host drag hovering at device px.
Drop_Hover :: struct {
	x, y: i32,
}

// Drop_Leave reports the host drag leaving the surface.
Drop_Leave :: struct {}

// File_Drop delivers a dropped file path at device px.
File_Drop :: struct {
	x, y: i32,
	path: string,
}

// Event is one portable input batch entry.
Event :: union {
	Pointer_Move,
	Pointer_Down,
	Pointer_Up,
	Pointer_Wheel,
	Key,
	Text_Input,
	Window_Focus,
	Cancel,
	Drop_Hover,
	Drop_Leave,
	File_Drop,
}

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
	switch e in ev {
	case Pointer_Move:
		return on_pointer_move(ctx, e), nil
	case Pointer_Down:
		return on_pointer_down(ctx, e), nil
	case Pointer_Up:
		return on_pointer_up(ctx, e), nil
	case Pointer_Wheel:
		return on_pointer_wheel(ctx, e), nil
	case Key:
		return on_key(ctx, e), nil
	case Text_Input:
		return on_text_input(ctx, e), nil
	case Window_Focus:
		on_window_focus(ctx, e)
		return true, nil
	case Cancel:
		on_cancel(ctx)
		return true, nil
	case Drop_Hover:
		return on_drop_hover(ctx, e), nil
	case Drop_Leave:
		return on_drop_leave(ctx), nil
	case File_Drop:
		return on_file_drop(ctx, e), nil
	}
	return false, nil
}

// hit_test finds the deepest eligible committed node at a point;
// later siblings win. Disabled/invisible nodes never hit.
hit_test :: proc(ctx: ^Context, idx: i32, x: i32, y: i32) -> i32 {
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
					cap.scroll_y = clamp(ctx.drag_scroll, 0, g.max_scroll)
				} else {
					cap.scroll_y = scroll_for_thumb_off(g, desired)
				}
			}
			add_damage(ctx, cap.c_rect)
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
		if cap.kind == .Text_Field {
			cap.caret = caret_from_x(ctx, cap, e.x)
			add_damage(ctx, cap.c_rect)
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
		set_focus(ctx, hit)
	}
	switch n.kind {
	case .Icon_Button:
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
		return true
	case .Tabs:
		if seg := tabs_at_x(ctx, n, e.x); seg >= 0 {
			start_capture(ctx, hit, false)
			n.pressed = true
			set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
			tabs_set_committed(ctx, n, seg)
			add_damage(ctx, n.c_rect)
			return true
		}
		return false
	case .Split_Pane:
		start_capture(ctx, hit, false)
		n.pressed = true
		split_drag_to(ctx, n, e.x, e.y)
		add_damage(ctx, n.c_rect)
		return true
	case .Segmented:
		if seg := segm_at_x(ctx, n, e.x, e.y); seg >= 0 {
			start_capture(ctx, hit, false)
			n.pressed = true
			set_pending_click(n, ctx.capture_button, ctx.capture_clicks)
			tabs_set_committed(ctx, n, seg)
			add_damage(ctx, n.c_rect)
			return true
		}
		return false
	case .Button, .Checkbox, .Toggle, .Radio, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch:
		if n.kind == .Button && n.c_value {
			return true // loading: swallow the press, never activate
		}
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
		return true
	case .Slider:
		start_capture(ctx, hit, true)
		n.pressed = true
		slider_drag_to(ctx, n, e.x)
		add_damage(ctx, n.c_rect)
		return true
	case .Text_Field:
		n.caret = caret_from_x(ctx, n, e.x)
		n.anchor = n.caret
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
		return true
	case .Text_Area:
		return ta_pointer_down(ctx, n, e.x, e.y)
	case .Canvas_View:
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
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
			add_damage(ctx, n.c_rect)
			return true
		}
		return false
	case .File_Picker:
		start_capture(ctx, hit, false)
		n.pressed = true
		add_damage(ctx, n.c_rect)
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
			n.scroll_y = i32(clamp(i64(n.scroll_y) + page_delta, 0, i64(g.max_scroll)))
			add_damage(ctx, n.c_rect)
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
		if cap.kind == .Canvas_View {
			canvas_deliver(ctx, ctx.capture_idx, canvas_ptr_ev(.Pointer_Up, e.x, e.y, e.button, ctx.capture_clicks))
		}
		if !ctx.cap_thumb && e.button == ctx.capture_button && (cap.kind == .Button || cap.kind == .Checkbox || cap.kind == .Toggle || cap.kind == .Radio || cap.kind == .Icon_Button || cap.kind == .Chip || cap.kind == .Select_Button || cap.kind == .Nav_Row || cap.kind == .Toggle_Switch) &&
		   hit == ctx.capture_idx && !(cap.kind == .Button && cap.c_value) {
			set_pending_click(cap, e.button, ctx.capture_clicks)
			cap.pending_act = true
		}
		cap.pressed = false
		add_damage(ctx, cap.c_rect)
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
	scale_delta :: proc(ctx: ^Context, v: i32) -> i32 {
		return i32(i64(v) * i64(ctx.scale) / 1000)
	}
	dy := scale_delta(ctx, e.dy)
	dx := scale_delta(ctx, e.dx)
	// Shift+wheel scrolls horizontally: the vertical wheel
	// delta rides the horizontal axis; no vertical movement
	// happens on this event.
	if .Shift in e.mods {
		dx += dy
		dy = 0
	}
	if dx == 0 && dy == 0 {
		return false
	}
	if hit >= 0 && ctx.nodes[hit].kind == .Canvas_View {
		if canvas_deliver(ctx, hit, Canvas_Event{kind = .Pointer_Wheel, x = e.x, y = e.y, dx = dx, dy = dy}) {
			return true
		}
	}
	return wheel_bubble(ctx, hit, dx, dy)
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
			add_damage(ctx, cap.c_rect)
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

on_key :: proc(ctx: ^Context, e: Key) -> bool {
	if e.code == .Tab && e.down {
		return move_focus(ctx, -1 if e.shift else 1)
	}
	if e.down && (e.code == .F10 || e.code == .Alt) && menubar_focus_first(ctx) {
		return true
	}
	if shortcut_try(ctx, e) {
		return true
	}
	if ctx.focus_idx < 0 || !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return false
	}
	n := &ctx.nodes[ctx.focus_idx]
	if n.kind == .Canvas_View {
		if canvas_deliver(ctx, ctx.focus_idx, Canvas_Event{kind = .Key, key = e}) {
			return true
		}
		return false
	}
	switch e.code {
	case .Escape:
		if e.down && n.kind == .Menu_Bar && menubar_open_committed(n) >= 0 {
			menubar_set_open(ctx, n, -1)
			return true
		}
		if e.down {
			set_focus(ctx, -1)
			return true
		}
	case .Enter, .Space:
		if e.down && n.kind == .Text_Area && e.code == .Enter {
			return ta_enter(ctx, n)
		}
		if e.down && (n.kind == .Tabs || n.kind == .Segmented) {
			return tabs_key(ctx, n, e)
		}
		if e.down && n.kind == .Menu_Bar {
			return menubar_key(ctx, n, e)
		}
		if e.down && n.kind == .List {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			add_damage(ctx, n.c_rect)
			return true
		}
		if e.down && n.kind == .Button && n.c_value {
			return true // loading: Enter/Space cannot submit
		}
		if e.down && n.kind == .File_Picker {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			add_damage(ctx, n.c_rect)
			return true
		}
		if e.down && (n.kind == .Button || n.kind == .Checkbox || n.kind == .Toggle || n.kind == .Radio || n.kind == .Icon_Button || n.kind == .Chip || n.kind == .Select_Button || n.kind == .Nav_Row || n.kind == .Toggle_Switch) {
			set_pending_click(n, 0, 1)
			n.pending_act = true
			add_damage(ctx, n.c_rect)
			return true
		}
	case .Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down, .Backspace, .Delete, .Insert, .A, .B, .C, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .V, .W, .X, .Y, .Z, .Comma, .Period, .Unknown, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
		if n.kind == .Menu_Bar && e.down {
			return menubar_key(ctx, n, e)
		}
		if n.kind == .Text_Field {
			return text_key(ctx, n, e)
		}
		if n.kind == .Text_Area {
			return ta_text_key(ctx, n, e)
		}
		if n.kind == .Scroll_Area && e.down {
			return scroll_key(ctx, n, e)
		}
		if n.kind == .Slider && e.down {
			return slider_key(ctx, n, e)
		}
		if (n.kind == .Tabs || n.kind == .Segmented) && e.down {
			return tabs_key(ctx, n, e)
		}
		if (n.kind == .List || n.kind == .Table) && e.down {
			return lt_key(ctx, n, e)
		}
		if n.kind == .Split_Pane && e.down {
			return split_key(ctx, n, e)
		}
	case .Tab, .None:
	}
	return false
}

