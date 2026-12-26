package platform

import "onaz:platform/linux/xkb"

// Pure conversions for the Linux backend: wl_fixed coordinates,
// logical<->physical sizes at fractional scale, xkb keysyms to the
// portable key vocabulary, Linux button codes, wheel detents and
// cursor shapes. Everything here is headless-testable.

SCALE120_1X :: 120
PERMILLE_1X120 :: 120

// wp_cursor_shape_v1 shape values (cursor-shape-v1.xml).
SHAPE_DEFAULT :: 1
SHAPE_POINTER :: 4
SHAPE_TEXT :: 9
SHAPE_GRABBING :: 17
SHAPE_E_RESIZE :: 18
SHAPE_N_RESIZE :: 19
SHAPE_NE_RESIZE :: 20
SHAPE_NW_RESIZE :: 21
SHAPE_S_RESIZE :: 22
SHAPE_SE_RESIZE :: 23
SHAPE_SW_RESIZE :: 24
SHAPE_W_RESIZE :: 25
SHAPE_COL_RESIZE :: 30
SHAPE_ROW_RESIZE :: 31

// pixel_for_fixed converts a wl_fixed coordinate (24.8) at the
// given scale (120ths) to physical pixels, rounding to nearest.
pixel_for_fixed :: proc(fixed: i32, scale120: u32) -> i32 {
	scale: i64 = 120
	if scale120 > 0 && scale120 <= 120 * 16 {
		scale = i64(scale120)
	}
	denom: i64 = 256 * 120
	num := i64(fixed) * scale
	if num >= 0 {
		return i32((num + denom / 2) / denom)
	}
	return -i32(((-num) + denom / 2) / denom)
}

// physical_size_for rounds a logical size at scale120 (120ths) to
// physical pixels, with checked i64 math and the same pool-size
// ceiling the shm creation enforces on each axis (0,0 on overflow
// or a bogus scale).
physical_size_for :: proc(logical_w, logical_h: i32, scale120: u32) -> (i32, i32) {
	if logical_w <= 0 || logical_h <= 0 || scale120 == 0 || scale120 > 120 * 16 {
		return 0, 0
	}
	wide_w := (i64(logical_w) * i64(scale120) + 60) / 120
	wide_h := (i64(logical_h) * i64(scale120) + 60) / 120
	if wide_w <= 0 || wide_h <= 0 || wide_w > 268435455 || wide_h > 268435455 {
		return 0, 0
	}
	return i32(wide_w), i32(wide_h)
}

// scale_permille_for converts a fractional scale in 120ths to the
// contract permille (1000 = 1x): 120 -> 1000, 150 -> 1250.
scale_permille_for :: proc(scale120: u32) -> i32 {
	if scale120 == 0 {
		return PERMILLE_1X
	}
	return i32((u64(scale120) * 1000) / 120)
}

// clamp_configure_size resolves a compositor configure size: a
// zero axis keeps the fallback size, configured minimums win, and
// the result is never below 1x1.
clamp_configure_size :: proc(w, h, fallback_w, fallback_h, min_w, min_h: i32) -> (i32, i32) {
	cw := w if w > 0 else fallback_w
	ch := h if h > 0 else fallback_h
	if min_w > 0 {
		cw = max(cw, min_w)
	}
	if min_h > 0 {
		ch = max(ch, min_h)
	}
	return max(cw, 1), max(ch, 1)
}

// fixed_configure_size clamps a configure size; in fixed mode
// (not resizable) the requested initial size always wins.
fixed_configure_size :: proc(w, h, fallback_w, fallback_h, min_w, min_h: i32, resizable: bool, fixed_w, fixed_h: i32) -> (i32, i32) {
	cw, ch := clamp_configure_size(w, h, fallback_w, fallback_h, min_w, min_h)
	if !resizable && fixed_w > 0 && fixed_h > 0 {
		return fixed_w, fixed_h
	}
	return cw, ch
}

// platform_modifiers_for converts xkb modifiers to the portable
// modifier set (Super is Meta).
platform_modifiers_for :: proc(mods: xkb.Modifiers) -> Modifiers {
	result: Modifiers
	if .Shift in mods {
		result += {.Shift}
	}
	if .Ctrl in mods {
		result += {.Ctrl}
	}
	if .Alt in mods {
		result += {.Alt}
	}
	if .Super in mods {
		result += {.Meta}
	}
	return result
}

// key_code_for_letter maps letter keysyms (both cases) to
// Key_Code.A..Z.
@(private, require_results)
key_code_for_letter :: proc(sym: u32) -> (Key_Code, bool) {
	switch sym {
	case 0x61, 0x41:
		return .A, true
	case 0x62, 0x42:
		return .B, true
	case 0x63, 0x43:
		return .C, true
	case 0x64, 0x44:
		return .D, true
	case 0x65, 0x45:
		return .E, true
	case 0x66, 0x46:
		return .F, true
	case 0x67, 0x47:
		return .G, true
	case 0x68, 0x48:
		return .H, true
	case 0x69, 0x49:
		return .I, true
	case 0x6a, 0x4a:
		return .J, true
	case 0x6b, 0x4b:
		return .K, true
	case 0x6c, 0x4c:
		return .L, true
	case 0x6d, 0x4d:
		return .M, true
	case 0x6e, 0x4e:
		return .N, true
	case 0x6f, 0x4f:
		return .O, true
	case 0x70, 0x50:
		return .P, true
	case 0x71, 0x51:
		return .Q, true
	case 0x72, 0x52:
		return .R, true
	case 0x73, 0x53:
		return .S, true
	case 0x74, 0x54:
		return .T, true
	case 0x75, 0x55:
		return .U, true
	case 0x76, 0x56:
		return .V, true
	case 0x77, 0x57:
		return .W, true
	case 0x78, 0x58:
		return .X, true
	case 0x79, 0x59:
		return .Y, true
	case 0x7a, 0x5a:
		return .Z, true
	case:
		return .Unknown, false
	}
}

// key_code_for_digit_or_punct maps digit and punctuation
// keysyms.
@(private, require_results)
key_code_for_digit_or_punct :: proc(sym: u32) -> (Key_Code, bool) {
	switch sym {
	case 0x30:
		return .Digit_0, true
	case 0x31:
		return .Digit_1, true
	case 0x32:
		return .Digit_2, true
	case 0x33:
		return .Digit_3, true
	case 0x34:
		return .Digit_4, true
	case 0x35:
		return .Digit_5, true
	case 0x36:
		return .Digit_6, true
	case 0x37:
		return .Digit_7, true
	case 0x38:
		return .Digit_8, true
	case 0x39:
		return .Digit_9, true
	case 0x2c:
		return .Comma, true
	case 0x2e:
		return .Period, true
	case 0x2f:
		return .Slash, true
	case 0x5c:
		return .Backslash, true
	case 0x3b:
		return .Semicolon, true
	case 0x27:
		return .Apostrophe, true
	case 0x5b:
		return .Bracket_Left, true
	case 0x5d:
		return .Bracket_Right, true
	case 0x2d:
		return .Minus, true
	case 0x3d:
		return .Equal, true
	case 0x60:
		return .Grave, true
	case:
		return .Unknown, false
	}
}

// key_code_for maps an xkb keysym to the portable Key_Code
// vocabulary. Letters and digits always map (plain typing is
// distinguished by the caller via mods/text, not by dropping the
// code); ISO left tab maps to Tab with Shift forced into the
// returned modifier set.
key_code_for :: proc(sym: u32, mods_in: xkb.Modifiers) -> (code: Key_Code, out_mods: Modifiers) {
	out_mods = platform_modifiers_for(mods_in)
	if letter, is_letter := key_code_for_letter(sym); is_letter {
		return letter, out_mods
	}
	if other, is_other := key_code_for_digit_or_punct(sym); is_other {
		return other, out_mods
	}
	switch sym {
	case xkb.KEY_TAB:
		return .Tab, out_mods
	case xkb.KEY_ISO_LEFT_TAB:
		out_mods += {.Shift}
		return .Tab, out_mods
	case xkb.KEY_RETURN, xkb.KEY_KP_ENTER:
		return .Enter, out_mods
	case 0x20:
		return .Space, out_mods
	case xkb.KEY_ESCAPE:
		return .Escape, out_mods
	case xkb.KEY_BACKSPACE:
		return .Backspace, out_mods
	case xkb.KEY_DELETE:
		return .Delete, out_mods
	case 0xff63:
		return .Insert, out_mods
	case xkb.KEY_LEFT:
		return .Left, out_mods
	case xkb.KEY_RIGHT:
		return .Right, out_mods
	case xkb.KEY_UP:
		return .Up, out_mods
	case xkb.KEY_DOWN:
		return .Down, out_mods
	case xkb.KEY_HOME:
		return .Home, out_mods
	case xkb.KEY_END:
		return .End, out_mods
	case xkb.KEY_PAGE_UP:
		return .Page_Up, out_mods
	case xkb.KEY_PAGE_DOWN:
		return .Page_Down, out_mods
	case 0xffe1, 0xffe2:
		return .Shift, out_mods
	case 0xffe3, 0xffe4:
		return .Ctrl, out_mods
	case 0xffe9, 0xffea:
		return .Alt, out_mods
	case 0xffeb, 0xffec, 0xffed, 0xffee:
		return .Meta, out_mods
	case 0xffe5:
		return .Caps_Lock, out_mods
	case 0xff7f:
		return .Num_Lock, out_mods
	case 0xff61:
		return .Print_Screen, out_mods
	case 0xff14:
		return .Scroll_Lock, out_mods
	case 0xff13:
		return .Pause, out_mods
	case 0xff67:
		return .Menu, out_mods
	case 0xffbe:
		return .F1, out_mods
	case 0xffbf:
		return .F2, out_mods
	case 0xffc0:
		return .F3, out_mods
	case 0xffc1:
		return .F4, out_mods
	case 0xffc2:
		return .F5, out_mods
	case 0xffc3:
		return .F6, out_mods
	case 0xffc4:
		return .F7, out_mods
	case 0xffc5:
		return .F8, out_mods
	case 0xffc6:
		return .F9, out_mods
	case 0xffc7:
		return .F10, out_mods
	case 0xffc8:
		return .F11, out_mods
	case 0xffc9:
		return .F12, out_mods
	case:
		return .Unknown, out_mods
	}
}

// is_text_sym reports whether xkb text for this keysym is printable
// text a text consumer should receive. Control keys (return, tab,
// escape, backspace, delete, navigation keys) produce no text;
// space, letters, digits and punctuation do.
is_text_sym :: proc(sym: u32) -> bool {
	switch sym {
	case xkb.KEY_RETURN, xkb.KEY_KP_ENTER, xkb.KEY_TAB, xkb.KEY_ISO_LEFT_TAB,
	     xkb.KEY_ESCAPE, xkb.KEY_BACKSPACE, xkb.KEY_DELETE,
	     xkb.KEY_LEFT, xkb.KEY_RIGHT, xkb.KEY_UP, xkb.KEY_DOWN,
	     xkb.KEY_PAGE_UP, xkb.KEY_PAGE_DOWN, xkb.KEY_HOME, xkb.KEY_END, 0xff63:
		return false
	case:
		return true
	}
}

// should_emit_text reports whether key text may be emitted as
// Text_Input (and carried on Key.text): printable text for a
// text-reporting keysym, never while Ctrl is held.
should_emit_text :: proc(sym: u32, mods: xkb.Modifiers, text: string) -> bool {
	if len(text) == 0 || text[0] < 0x20 {
		return false
	}
	if .Ctrl in mods {
		return false
	}
	return is_text_sym(sym)
}

// repeat_emits_key reports whether a key-repeat tick may emit a
// Key event. Space repeats as text only; Tab/Shift-Tab (with the
// forced Shift from ISO left tab) do not repeat at all.
repeat_emits_key :: proc(sym: u32) -> bool {
	switch sym {
	case 0x20, xkb.KEY_TAB, xkb.KEY_ISO_LEFT_TAB:
		return false
	case:
		return true
	}
}

// mouse_button_for_linux maps a Linux input button code to the
// portable button vocabulary.
mouse_button_for_linux :: proc(linux_btn: u32) -> (Mouse_Button, bool) {
	switch linux_btn {
	case BUTTON_LEFT:
		return .Left, true
	case BUTTON_RIGHT:
		return .Right, true
	case BUTTON_MIDDLE:
		return .Middle, true
	case 0x113:
		return .Back, true
	case 0x114:
		return .Forward, true
	case 0:
		return .Other, false
	case:
		return .Other, true
	}
}

// wheel_rows accumulates axis units (15 per wheel detent) into
// whole detents.
wheel_rows :: proc(acc: ^f64, value: f64) -> i32 {
	acc^ += value
	rows := i32(acc^ / 15.0)
	acc^ -= f64(rows) * 15.0
	return rows
}

// WHEEL_PIXELS_PER_ROW is the physical-pixel delta sent per
// detent (documented in the contract's Pointer_Wheel).
WHEEL_PIXELS_PER_ROW :: 120

// wheel_flush_compute resolves one wl_pointer.frame wheel update
// from axis_source, axis_value120, or legacy axis units, keeping
// fractional remainders in acc_x/acc_y so nothing is dropped.
@(private, require_results)
wheel_flush_compute :: proc(
	acc_x, acc_y: ^f64,
	axis_x, axis_y: f64,
	v120_x, v120_y: i32,
	v120_seen: bool,
	source: u32,
	source_seen: bool,
	scale120: u32,
) -> (dx, dy, dx_120, dy_120: i32, precise: bool, emit: bool) {
	if source_seen && (source == POINTER_AXIS_SOURCE_FINGER || source == POINTER_AXIS_SOURCE_CONTINUOUS) {
		scale := f64(scale120) / 120.0 if scale120 > 0 && scale120 <= 120 * 16 else 1.0
		acc_x^ += axis_x * scale
		acc_y^ += axis_y * scale
		dx = i32(acc_x^)
		dy = i32(acc_y^)
		acc_x^ -= f64(dx)
		acc_y^ -= f64(dy)
		precise = true
		emit = dx != 0 || dy != 0
		return
	}
	if v120_seen {
		dx_120 = v120_x
		dy_120 = v120_y
		acc_x^ += f64(v120_x) * (f64(WHEEL_PIXELS_PER_ROW) / 120.0)
		acc_y^ += f64(v120_y) * (f64(WHEEL_PIXELS_PER_ROW) / 120.0)
		dx = i32(acc_x^)
		dy = i32(acc_y^)
		acc_x^ -= f64(dx)
		acc_y^ -= f64(dy)
		precise = false
		emit = dx != 0 || dy != 0 || dx_120 != 0 || dy_120 != 0
		return
	}
	rx := wheel_rows(acc_x, axis_x)
	ry := wheel_rows(acc_y, axis_y)
	dx = rx * WHEEL_PIXELS_PER_ROW
	dy = ry * WHEEL_PIXELS_PER_ROW
	dx_120 = rx * 120
	dy_120 = ry * 120
	precise = false
	emit = rx != 0 || ry != 0
	return
}

EDGE_TOP :: 1
EDGE_BOTTOM :: 2
EDGE_LEFT :: 4
EDGE_RIGHT :: 8

// edges_to_mask converts the portable edge set to xdg resize
// edge values (top=1, bottom=2, left=4, right=8).
edges_to_mask :: proc(edges: Resize_Edges) -> u32 {
	mask: u32 = 0
	if .Top in edges {
		mask |= EDGE_TOP
	}
	if .Bottom in edges {
		mask |= EDGE_BOTTOM
	}
	if .Left in edges {
		mask |= EDGE_LEFT
	}
	if .Right in edges {
		mask |= EDGE_RIGHT
	}
	return mask
}

// resize_edges_for_point maps a physical-pixel point to resize
// edges, or the empty set outside the edge band and corner grip,
// or while maximized. Edge bands are 8 physical pixels; the
// bottom-right 22px grip is a bottom+right corner.
resize_edges_for_point :: proc(x, y, w, h: i32, maximized: bool) -> Resize_Edges {
	if maximized || x < 0 || y < 0 || x >= w || y >= h || w <= 0 || h <= 0 {
		return {}
	}
	if x >= w - 22 && y >= h - 22 {
		return {.Bottom, .Right}
	}
	edges: Resize_Edges
	if y < 8 {
		edges += {.Top}
	}
	if y >= h - 8 {
		edges += {.Bottom}
	}
	if x < 8 {
		edges += {.Left}
	}
	if x >= w - 8 {
		edges += {.Right}
	}
	return edges
}

// resize_edge_mask is the xdg-value form of resize_edges_for_point.
resize_edge_mask :: proc(x, y, w, h: i32, maximized: bool) -> u32 {
	return edges_to_mask(resize_edges_for_point(x, y, w, h, maximized))
}

point_in_rect :: proc(r: Rect, x, y: i32) -> bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

// in_title_region is the reserved default title region check
// (180x40 physical pixels at the origin) kept from the playground
// host for its default drag rect.
in_title_region :: proc(x, y: i32) -> bool {
	return point_in_rect({0, 0, 180, 40}, x, y)
}

// drag_threshold_passed reports movement past the ~3 physical
// pixel threshold that turns a stationary titlebar press into an
// actual drag (Chebyshev distance).
drag_threshold_passed :: proc(dx, dy: i32) -> bool {
	return dx < -3 || dx > 3 || dy < -3 || dy > 3
}

// native_shape_for_kind maps a portable cursor kind to its
// wp_cursor_shape_v1 shape value.
native_shape_for_kind :: proc(kind: Cursor_Kind) -> u32 {
	switch kind {
	case .Default:
		return SHAPE_DEFAULT
	case .Pointer:
		return SHAPE_POINTER
	case .Text:
		return SHAPE_TEXT
	case .Grabbing:
		return SHAPE_GRABBING
	case .Col_Resize:
		return SHAPE_COL_RESIZE
	case .Row_Resize:
		return SHAPE_ROW_RESIZE
	case .Resize_N:
		return SHAPE_N_RESIZE
	case .Resize_S:
		return SHAPE_S_RESIZE
	case .Resize_E:
		return SHAPE_E_RESIZE
	case .Resize_W:
		return SHAPE_W_RESIZE
	case .Resize_NE:
		return SHAPE_NE_RESIZE
	case .Resize_NW:
		return SHAPE_NW_RESIZE
	case .Resize_SE:
		return SHAPE_SE_RESIZE
	case .Resize_SW:
		return SHAPE_SW_RESIZE
	}
	return SHAPE_DEFAULT
}

// shape_for_edge_mask maps an xdg edge mask to a resize shape.
shape_for_edge_mask :: proc(mask: u32) -> u32 {
	switch mask {
	case EDGE_TOP:
		return SHAPE_N_RESIZE
	case EDGE_BOTTOM:
		return SHAPE_S_RESIZE
	case EDGE_LEFT:
		return SHAPE_W_RESIZE
	case EDGE_RIGHT:
		return SHAPE_E_RESIZE
	case EDGE_TOP | EDGE_LEFT:
		return SHAPE_NW_RESIZE
	case EDGE_TOP | EDGE_RIGHT:
		return SHAPE_NE_RESIZE
	case EDGE_BOTTOM | EDGE_LEFT:
		return SHAPE_SW_RESIZE
	case EDGE_BOTTOM | EDGE_RIGHT:
		return SHAPE_SE_RESIZE
	case:
		return SHAPE_DEFAULT
	}
}

// effective_shape applies custom-titlebar overrides: edge resize
// wins, then an active titlebar drag (grabbing), then the wanted
// kind. Overrides apply only in fallback (custom) mode.
effective_shape :: proc(kind: Cursor_Kind, edges: Resize_Edges, grabbing: bool, custom: bool) -> u32 {
	if custom && card(edges) > 0 {
		return shape_for_edge_mask(edges_to_mask(edges))
	}
	if custom && grabbing {
		return SHAPE_GRABBING
	}
	return native_shape_for_kind(kind)
}
