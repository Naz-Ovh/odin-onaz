package platform

import win "core:sys/windows"
import "core:unicode/utf16"
import "core:unicode/utf8"

// Pure Windows conversions: DPI math, virtual-key mapping, hit
// tests, cursor resources and UTF-16 joins. No OS calls, so the
// logic is unit-tested headlessly (convert_windows_test.odin) and
// the WndProc stays a thin translation layer. Every helper treats
// a zero DPI as 96 (100%) and hostile sizes through i64 math
// before narrowing.

// dpi_to_permille converts a Win32 DPI (96 = 100%) to the
// contract scale_permille (1000 = 1x).
@(private, require_results)
dpi_to_permille :: proc "contextless" (dpi: u32) -> i32 {
	if dpi == 0 {
		return PERMILLE_1X
	}
	return i32((u64(dpi) * 1000) / 96)
}

// logical_to_physical scales a logical-pixel size to physical
// pixels at dpi, rounding to nearest. Non-positive sizes pass
// through so "unset axis" sentinels survive.
@(private, require_results)
logical_to_physical :: proc "contextless" (v: i32, dpi: u32) -> i32 {
	if v <= 0 {
		return v
	}
	d := i64(dpi)
	if d <= 0 {
		d = 96
	}
	return i32((i64(v) * d + 48) / 96)
}

// physical_to_logical is the inverse rounding of
// logical_to_physical.
@(private, require_results)
physical_to_logical :: proc "contextless" (v: i32, dpi: u32) -> i32 {
	if v <= 0 {
		return v
	}
	d := i64(dpi)
	if d <= 0 {
		d = 96
	}
	return i32((i64(v) * 96 + d / 2) / d)
}

// resize_edge_px is the 8 logical-pixel resize band of custom
// titlebars in physical pixels at dpi (8 at 96 DPI).
@(private, require_results)
resize_edge_px :: proc "contextless" (dpi: u32) -> i32 {
	px := logical_to_physical(8, dpi)
	return max(px, 1)
}

// is_fixed_size reports the min == max on both axes shape the
// contract treats as a fixed-size window.
@(private, require_results)
is_fixed_size :: proc "contextless" (min_w, min_h, max_w, max_h: i32) -> bool {
	return min_w > 0 && max_w == min_w && min_h > 0 && max_h == min_h
}

// clamp_initial_size clamps the requested logical size to the
// option limits, never below 1x1. Sizes were validated > 0 by
// check_logical_size before this runs.
@(private, require_results)
clamp_initial_size :: proc "contextless" (w, h, min_w, min_h, max_w, max_h: i32) -> (i32, i32) {
	cw, ch := w, h
	if min_w > 0 {
		cw = max(cw, min_w)
	}
	if min_h > 0 {
		ch = max(ch, min_h)
	}
	if max_w > 0 {
		cw = min(cw, max_w)
	}
	if max_h > 0 {
		ch = min(ch, max_h)
	}
	return max(cw, 1), max(ch, 1)
}

// window_style_for is the CreateWindowExW style for the options:
// overlapped window with the native caption/frame, minus the
// thick frame and maximize box when fixed or not resizable.
@(private, require_results)
window_style_for :: proc "contextless" (resizable: bool, fixed: bool) -> win.UINT {
	style := win.WS_OVERLAPPEDWINDOW | win.WS_VISIBLE | win.WS_CLIPCHILDREN | win.WS_CLIPSIBLINGS
	if !resizable || fixed {
		style &~= win.WS_THICKFRAME | win.WS_MAXIMIZEBOX
	}
	return style
}

// key_code_for_vk maps a Win32 virtual-key code to the portable
// vocabulary. Letters, digits and F-keys use the contiguous VK
// and Key_Code ranges; numpad digits map to Digit_0..9; VK_OEM_1
// and friends map to the US-layout punctuation names (the raw VK
// stays available in Key.raw for other layouts).
@(private, require_results)
key_code_for_vk :: proc "contextless" (vk: u32) -> Key_Code {
	if vk >= u32(win.VK_A) && vk <= u32(win.VK_Z) {
		return Key_Code(int(Key_Code.A) + int(vk) - int(win.VK_A))
	}
	if vk >= u32(win.VK_0) && vk <= u32(win.VK_9) {
		return Key_Code(int(Key_Code.Digit_0) + int(vk) - int(win.VK_0))
	}
	if vk >= u32(win.VK_NUMPAD0) && vk <= u32(win.VK_NUMPAD9) {
		return Key_Code(int(Key_Code.Digit_0) + int(vk) - int(win.VK_NUMPAD0))
	}
	if vk >= u32(win.VK_F1) && vk <= u32(win.VK_F12) {
		return Key_Code(int(Key_Code.F1) + int(vk) - int(win.VK_F1))
	}
	switch vk {
	case u32(win.VK_ESCAPE):
		return .Escape
	case u32(win.VK_RETURN):
		return .Enter
	case u32(win.VK_SPACE):
		return .Space
	case u32(win.VK_TAB):
		return .Tab
	case u32(win.VK_BACK):
		return .Backspace
	case u32(win.VK_DELETE):
		return .Delete
	case u32(win.VK_INSERT):
		return .Insert
	case u32(win.VK_HOME):
		return .Home
	case u32(win.VK_END):
		return .End
	case u32(win.VK_PRIOR):
		return .Page_Up
	case u32(win.VK_NEXT):
		return .Page_Down
	case u32(win.VK_LEFT):
		return .Left
	case u32(win.VK_RIGHT):
		return .Right
	case u32(win.VK_UP):
		return .Up
	case u32(win.VK_DOWN):
		return .Down
	case u32(win.VK_SHIFT):
		return .Shift
	case u32(win.VK_CONTROL):
		return .Ctrl
	case u32(win.VK_MENU):
		return .Alt
	case u32(win.VK_LWIN), u32(win.VK_RWIN):
		return .Meta
	case u32(win.VK_CAPITAL):
		return .Caps_Lock
	case u32(win.VK_NUMLOCK):
		return .Num_Lock
	case u32(win.VK_SNAPSHOT):
		return .Print_Screen
	case u32(win.VK_SCROLL):
		return .Scroll_Lock
	case u32(win.VK_PAUSE):
		return .Pause
	case u32(win.VK_APPS):
		return .Menu
	case u32(win.VK_OEM_COMMA):
		return .Comma
	case u32(win.VK_OEM_PERIOD), u32(win.VK_DECIMAL):
		return .Period
	case u32(win.VK_OEM_2):
		return .Slash
	case u32(win.VK_OEM_5):
		return .Backslash
	case u32(win.VK_OEM_1):
		return .Semicolon
	case u32(win.VK_OEM_7):
		return .Apostrophe
	case u32(win.VK_OEM_4):
		return .Bracket_Left
	case u32(win.VK_OEM_6):
		return .Bracket_Right
	case u32(win.VK_OEM_MINUS):
		return .Minus
	case u32(win.VK_OEM_PLUS):
		return .Equal
	case u32(win.VK_OEM_3):
		return .Grave
	case:
		return .Unknown
	}
}

// modifiers_from_keys packs the four key-state booleans into the
// portable modifier set.
@(private, require_results)
modifiers_from_keys :: proc "contextless" (shift, ctrl, alt, meta: bool) -> Modifiers {
	result: Modifiers
	if shift {
		result += {.Shift}
	}
	if ctrl {
		result += {.Ctrl}
	}
	if alt {
		result += {.Alt}
	}
	if meta {
		result += {.Meta}
	}
	return result
}

// held_buttons_from_wparam reads MK_* bits from a pointer
// message wParam. The contract Held_Buttons has no X-button
// bits, so back/forward holds are not reported here.
@(private, require_results)
held_buttons_from_wparam :: proc "contextless" (wparam: u32) -> Held_Buttons {
	result: Held_Buttons
	if wparam & u32(win.MK_LBUTTON) != 0 {
		result += {.Left}
	}
	if wparam & u32(win.MK_MBUTTON) != 0 {
		result += {.Middle}
	}
	if wparam & u32(win.MK_RBUTTON) != 0 {
		result += {.Right}
	}
	return result
}

// lparam_xy extracts signed client coordinates from a pointer
// message lParam (two signed 16-bit halves).
@(private, require_results)
lparam_xy :: proc "contextless" (v: u32) -> (i32, i32) {
	return i32(i16(v & 0xFFFF)), i32(i16(v >> 16))
}

// wheel_delta_from_wparam extracts the signed wheel delta from
// the high word of a WM_MOUSEWHEEL/WM_MOUSEHWHEEL wParam.
@(private, require_results)
wheel_delta_from_wparam :: proc "contextless" (wparam: u32) -> i32 {
	return i32(i16(wparam >> 16))
}

// wheel_is_precise reports whether a delta is a partial detent
// (touchpad pixel delta), so Pointer_Wheel.precise can be set.
@(private, require_results)
wheel_is_precise :: proc "contextless" (delta: i32) -> bool {
	return delta % win.WHEEL_DELTA != 0
}

// hit_test_client is the WM_NCHITTEST policy for custom
// titlebars, in client physical pixels: resize corners and
// edges first (suppressed when maximized or not resizable),
// then the drag rectangle as caption, else client. Returns a
// Win32 HT* code.
@(private, require_results)
hit_test_client :: proc "contextless" (x, y, w, h: i32, drag: Rect, drag_valid: bool, edge: i32, resizable: bool, maximized: bool) -> i32 {
	if w <= 0 || h <= 0 {
		return win.HTCLIENT
	}
	if resizable && !maximized && edge > 0 {
		left := x < edge
		right := x >= w - edge
		top := y < edge
		bottom := y >= h - edge
		switch {
		case left && top:
			return win.HTTOPLEFT
		case right && top:
			return win.HTTOPRIGHT
		case left && bottom:
			return win.HTBOTTOMLEFT
		case right && bottom:
			return win.HTBOTTOMRIGHT
		case left:
			return win.HTLEFT
		case right:
			return win.HTRIGHT
		case top:
			return win.HTTOP
		case bottom:
			return win.HTBOTTOM
		case:
		}
	}
	if drag_valid && x >= drag.x && x < drag.x + drag.w && y >= drag.y && y < drag.y + drag.h {
		return win.HTCAPTION
	}
	return win.HTCLIENT
}

// edges_to_hit_code maps a Resize_Edges set to the HT* code the
// window_start_resize modal loop needs.
@(private, require_results)
edges_to_hit_code :: proc "contextless" (edges: Resize_Edges) -> i32 {
	top := .Top in edges
	bottom := .Bottom in edges
	left := .Left in edges
	right := .Right in edges
	switch {
	case top && left:
		return win.HTTOPLEFT
	case top && right:
		return win.HTTOPRIGHT
	case bottom && left:
		return win.HTBOTTOMLEFT
	case bottom && right:
		return win.HTBOTTOMRIGHT
	case left:
		return win.HTLEFT
	case right:
		return win.HTRIGHT
	case top:
		return win.HTTOP
	case bottom:
		return win.HTBOTTOM
	case:
		return win.HTNOWHERE
	}
}

// hit_code_cursor_kind maps a resize HT* code to its cursor
// kind for WM_SETCURSOR edge hover. False for non-edge codes.
@(private, require_results)
hit_code_cursor_kind :: proc "contextless" (hit: i32) -> (Cursor_Kind, bool) {
	switch hit {
	case win.HTLEFT:
		return .Resize_W, true
	case win.HTRIGHT:
		return .Resize_E, true
	case win.HTTOP:
		return .Resize_N, true
	case win.HTBOTTOM:
		return .Resize_S, true
	case win.HTTOPLEFT:
		return .Resize_NW, true
	case win.HTTOPRIGHT:
		return .Resize_NE, true
	case win.HTBOTTOMLEFT:
		return .Resize_SW, true
	case win.HTBOTTOMRIGHT:
		return .Resize_SE, true
	case:
		return .Default, false
	}
}

// cursor_resource_id is the MAKEINTRESOURCE id of the stock
// Win32 cursor for a kind (IDC_* values from core:sys/windows).
@(private, require_results)
cursor_resource_id :: proc "contextless" (kind: Cursor_Kind) -> u16 {
	switch kind {
	case .Default:
		return 32512
	case .Pointer:
		return 32649
	case .Text:
		return 32513
	case .Grabbing:
		return 32646
	case .Col_Resize, .Resize_E, .Resize_W:
		return 32644
	case .Row_Resize, .Resize_N, .Resize_S:
		return 32645
	case .Resize_NE, .Resize_SW:
		return 32643
	case .Resize_NW, .Resize_SE:
		return 32642
	}
	return 32512
}

// Char_State joins WM_CHAR UTF-16 surrogate pairs across
// messages: a high surrogate is held until the next code unit.
Char_State :: struct {
	pending: u16,
	has_pending: bool,
}

// char_feed consumes one WM_CHAR code unit and returns a rune
// when one is complete. A lone surrogate is dropped (or the
// follow-up unit processed on its own).
@(private, require_results)
char_feed :: proc "contextless" (state: ^Char_State, unit: u16) -> (rune, bool) {
	if state.has_pending {
		state.has_pending = false
		high := state.pending
		state.pending = 0
		if unit >= 0xDC00 && unit <= 0xDFFF {
			return utf16.decode_surrogate_pair(rune(high), rune(unit)), true
		}
		// Pending high surrogate had no partner: fall through
		// and treat this unit as its own character.
	}
	if unit >= 0xD800 && unit <= 0xDBFF {
		state.pending = unit
		state.has_pending = true
		return 0, false
	}
	if unit >= 0xDC00 && unit <= 0xDFFF {
		return 0, false
	}
	return rune(unit), true
}

// char_is_text_rune reports whether a completed rune may be
// delivered as Text_Input. Control codes (Enter, Backspace,
// Ctrl chords as ..) never become text, mirroring the
// Linux should_emit_text rule.
@(private, require_results)
char_is_text_rune :: proc "contextless" (r: rune) -> bool {
	return r >= 0x20 && r != 0x7F
}

// utf8_rune_len is the encoded byte length of a rune.
@(private, require_results)
utf8_rune_len :: proc "contextless" (r: rune) -> int {
	switch {
	case r < 0x80:
		return 1
	case r < 0x800:
		return 2
	case r < 0x10000:
		return 3
	case:
		return 4
	}
}

// utf16_utf8_len counts the UTF-8 bytes for src. Unpaired
// surrogates count as U+FFFD, matching utf16_to_utf8.
@(private, require_results)
utf16_utf8_len :: proc "contextless" (src: []u16) -> int {
	total := 0
	i := 0
	for i < len(src) {
		unit := src[i]
		if unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			r := utf16.decode_surrogate_pair(rune(unit), rune(src[i + 1]))
			total += utf8_rune_len(r)
			i += 2
			continue
		}
		if unit >= 0xD800 && unit <= 0xDFFF {
			total += utf8_rune_len(0xFFFD)
		} else {
			total += utf8_rune_len(rune(unit))
		}
		i += 1
	}
	return total
}

// utf16_to_utf8 decodes UTF-16 into dst, stopping before a rune
// that does not fit whole (never a partial sequence). Unpaired
// surrogates become U+FFFD. Returns bytes written.
@(private, require_results)
utf16_to_utf8 :: proc "contextless" (dst: []byte, src: []u16) -> int {
	written := 0
	i := 0
	for i < len(src) {
		unit := src[i]
		r: rune = 0xFFFD
		if unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			r = utf16.decode_surrogate_pair(rune(unit), rune(src[i + 1]))
			i += 2
		} else {
			if unit < 0xD800 || unit > 0xDFFF {
				r = rune(unit)
			}
			i += 1
		}
		need := utf8_rune_len(r)
		if written + need > len(dst) {
			break
		}
		tmp, n := utf8.encode_rune(r)
		copy(dst[written:], tmp[:n])
		written += n
	}
	return written
}

// utf8_to_utf16 encodes src into dst (no terminator written),
// stopping before a rune that does not fit whole. Invalid
// sequences become U+FFFD via the utf8 decoder. Returns units
// written. len(src) units always suffice for valid UTF-8.
@(private, require_results)
utf8_to_utf16 :: proc "contextless" (dst: []u16, src: string) -> int {
	written := 0
	i := 0
	for i < len(src) {
		r, size := utf8.decode_rune_in_string(src[i:])
		if size <= 0 {
			break
		}
		i += size
		if r >= 0x10000 {
			if written + 2 > len(dst) {
				break
			}
			r1, r2 := utf16.encode_surrogate_pair(r)
			dst[written] = u16(r1)
			dst[written + 1] = u16(r2)
			written += 2
			continue
		}
		if written + 1 > len(dst) {
			break
		}
		dst[written] = u16(r)
		written += 1
	}
	return written
}

// format_class_name writes "OnazWindow.<hex seed>" plus a null
// terminator into dst and returns the length excluding the
// terminator. The seed is the backend pointer, unique among
// live Platforms, so RegisterClassExW never collides between
// two Platforms in one process.
@(private, require_results)
format_class_name :: proc "contextless" (dst: []u16, seed: uintptr) -> int {
	prefix := [11]u16{'O', 'n', 'a', 'z', 'W', 'i', 'n', 'd', 'o', 'w', '.'}
	n := 0
	for u in prefix {
		if n >= len(dst) {
			return n
		}
		dst[n] = u
		n += 1
	}
	digits := [16]u16{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}
	tmp: [16]u16
	t := 0
	v := seed
	if v == 0 {
		tmp[t] = '0'
		t += 1
	}
	for v > 0 {
		tmp[t] = digits[v & 0xF]
		t += 1
		v >>= 4
	}
	for t > 0 {
		t -= 1
		if n >= len(dst) {
			return n
		}
		dst[n] = tmp[t]
		n += 1
	}
	if n < len(dst) {
		dst[n] = 0
	}
	return n
}
