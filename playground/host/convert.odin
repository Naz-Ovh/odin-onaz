package host

import "onaz:gfx/canvas"
import "onaz:ui"
import "onaz:platform/linux/xkb"

// key_code_for maps an xkb keysym to the portable key vocabulary.
// The returned shift flag reflects the modifier state, forced on
// for ISO left tab (Shift+Tab).
key_code_for :: proc(sym: u32, mods: xkb.Modifiers) -> (code: ui.Key_Code, shift: bool) {
	shift = .Shift in mods
	switch sym {
	case xkb.KEY_TAB:
		return .Tab, shift
	case xkb.KEY_ISO_LEFT_TAB:
		return .Tab, true
	case xkb.KEY_RETURN, xkb.KEY_KP_ENTER:
		return .Enter, shift
	case 0x20:
		return .Space, shift
	case xkb.KEY_ESCAPE:
		return .Escape, shift
	case xkb.KEY_BACKSPACE:
		return .Backspace, shift
	case xkb.KEY_DELETE:
		return .Delete, shift
	case xkb.KEY_LEFT:
		return .Left, shift
	case xkb.KEY_RIGHT:
		return .Right, shift
	case xkb.KEY_UP:
		return .Up, shift
	case xkb.KEY_DOWN:
		return .Down, shift
	case xkb.KEY_HOME:
		return .Home, shift
	case xkb.KEY_END:
		return .End, shift
	case 0x61, 0x41:
		// 'a'/'A' keysyms: only a shortcut (Ctrl+A) surfaces as
		// a Key; plain typing stays Text_Input-only (.None).
		if .Ctrl in mods {
			return .A, shift
		}
		return .None, shift
	case 0x63, 0x43:
		if .Ctrl in mods {
			return .C, shift
		}
		return .None, shift
	case 0x78, 0x58:
		if .Ctrl in mods {
			return .X, shift
		}
		return .None, shift
	case 0x76, 0x56:
		if .Ctrl in mods {
			return .V, shift
		}
		return .None, shift
	case:
		return .None, shift
	}
}

// is_text_sym reports whether xkb text for this keysym is printable
// text the text field should receive. Control keys (return, tab,
// escape, backspace, delete) produce no text input; space does.
is_text_sym :: proc(sym: u32) -> bool {
	switch sym {
	case xkb.KEY_RETURN, xkb.KEY_KP_ENTER, xkb.KEY_TAB, xkb.KEY_ISO_LEFT_TAB,
	     xkb.KEY_ESCAPE, xkb.KEY_BACKSPACE, xkb.KEY_DELETE,
	     xkb.KEY_LEFT, xkb.KEY_RIGHT, xkb.KEY_UP, xkb.KEY_DOWN,
	     xkb.KEY_PAGE_UP, xkb.KEY_PAGE_DOWN, xkb.KEY_HOME, xkb.KEY_END:
		return false
	case:
		return true
	}
}

// should_emit_text reports whether key text may be emitted as
// Text_Input: printable text for a text-reporting keysym, and
// never while Ctrl is held (Ctrl+A must not insert as well as
// select; other Ctrl chords must not leak their letter).
should_emit_text :: proc(sym: u32, mods: xkb.Modifiers, text: string) -> bool {
	if len(text) == 0 || text[0] < 0x20 {
		return false
	}
	if .Ctrl in mods {
		return false
	}
	return is_text_sym(sym)
}

// pixel_for_fixed converts a wl_fixed coordinate (24.8) at the
// given scale (120ths) to canvas pixels, rounding to nearest.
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

// ui_button_for_linux maps a Linux input button code to the
// portable UI button number (1 primary, 2 middle, 3 secondary).
// Values mirror BUTTON_LEFT/RIGHT/MIDDLE in protocol_linux.odin;
// literals keep this helper portable to non-Linux targets.
ui_button_for_linux :: proc(linux_btn: u32) -> (i32, bool) {
	switch linux_btn {
	case 0x110:
		return 1, true
	case 0x111:
		return 3, true
	case 0x112:
		return 2, true
	case:
		return 0, false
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

// WHEEL_PIXELS_PER_ROW is the canvas-pixel delta sent per detent.
WHEEL_PIXELS_PER_ROW :: 120

// Reserved title region for the undecorated fallback move gesture,
// in canvas pixels: x in [0, TITLE_REGION_W), y in [0, TITLE_REGION_H).
TITLE_REGION_W :: 180
TITLE_REGION_H :: 40
// Edge band thickness for fallback resize, in canvas pixels.
EDGE_RESIZE_PX :: 8

EDGE_TOP :: 1
EDGE_BOTTOM :: 2
EDGE_LEFT :: 4
EDGE_RIGHT :: 8

in_title_region :: proc(x, y: i32) -> bool {
	return x >= 0 && x < TITLE_REGION_W && y >= 0 && y < TITLE_REGION_H
}

// resize_edge_mask maps a canvas-pixel point to xdg resize edges,
// or 0 outside the edge band and corner grip, or while maximized.
resize_edge_mask :: proc(x, y, w, h: i32, maximized: bool) -> u32 {
	if maximized || x < 0 || y < 0 || x >= w || y >= h {
		return 0
	}
	// The inspector paints all three grip marks in this 22px square.
	if x >= w - 22 && y >= h - 22 {
		return EDGE_BOTTOM | EDGE_RIGHT
	}
	mask: u32 = 0
	if y >= 0 && y < EDGE_RESIZE_PX {
		mask |= EDGE_TOP
	}
	if y >= h - EDGE_RESIZE_PX && y < h {
		mask |= EDGE_BOTTOM
	}
	if x >= 0 && x < EDGE_RESIZE_PX {
		mask |= EDGE_LEFT
	}
	if x >= w - EDGE_RESIZE_PX && x < w {
		mask |= EDGE_RIGHT
	}
	return mask
}

// repeat_emits_key reports whether a key-repeat tick may emit a
// Key event. Space repeats as text only (so a focused button is
// not re-activated); Tab/Shift-Tab do not repeat at all.
repeat_emits_key :: proc(sym: u32) -> bool {
	switch sym {
	case 0x20, xkb.KEY_TAB, xkb.KEY_ISO_LEFT_TAB:
		return false
	case:
		return true
	}
}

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

native_shape_for_kind :: proc(kind: ui.Cursor_Kind) -> u32 {
	switch kind {
	case .Default:
		return SHAPE_DEFAULT
	case .Pointer:
		return SHAPE_POINTER
	case .Text:
		return SHAPE_TEXT
	case .Col_Resize:
		return SHAPE_COL_RESIZE
	case .Row_Resize:
		return SHAPE_ROW_RESIZE
	}
	return SHAPE_DEFAULT
}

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

// effective_shape applies undecorated overrides: edge resize wins,
// then an active titlebar drag (grabbing), then the UI kind.
effective_shape :: proc(kind: ui.Cursor_Kind, mask: u32, grabbing: bool, fallback: bool) -> u32 {
	if fallback && mask != 0 {
		return shape_for_edge_mask(mask)
	}
	if fallback && grabbing {
		return SHAPE_GRABBING
	}
	return native_shape_for_kind(kind)
}
point_in_rect :: proc(r: canvas.Rect, x, y: i32) -> bool {
	return x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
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

// drag_threshold_passed reports movement past the ~3px canvas-
// pixel threshold that turns a stationary titlebar press into
// an actual drag (Chebyshev distance).
drag_threshold_passed :: proc(dx, dy: i32) -> bool {
	return dx < -3 || dx > 3 || dy < -3 || dy > 3
}
