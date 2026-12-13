package platform

import "core:unicode/utf16"
import "core:unicode/utf8"

// Pure macOS conversions: backing-scale math, virtual-key
// (kVK, <HIToolbox/Events.h>) mapping, modifier packing,
// AppKit bottom-left -> contract top-left coordinate flips
// and damage clipping. No OS types and no build tag, so the
// logic is unit-tested headlessly on every OS
// (darwin_convert_test.odin) and the darwin backend files
// stay thin translation layers, exactly like convert_windows.

// permille_of_factor converts an AppKit backing scale factor
// (1.0, 2.0 for Retina) to scale_permille (1000 = 1x). A
// non-positive or sub-0.5 factor is clamped to 1x.
@(private, require_results)
permille_of_factor :: proc "contextless" (factor: f64) -> i32 {
	if !(factor >= 0.5) {
		return PERMILLE_1X
	}
	return i32(factor*1000.0 + 0.5)
}

// factor_of_permille is the inverse: 2000 -> 2.0, anything
// below 1000 clamps to 1.0 (AppKit never reports < 1x).
@(private, require_results)
factor_of_permille :: proc "contextless" (permille: i32) -> f64 {
	if permille < PERMILLE_1X {
		return 1.0
	}
	return f64(permille) / 1000.0
}

// logical_to_physical_darwin scales a logical-pixel size to
// physical pixels at factor, rounding to nearest.
// Non-positive sizes pass through so unset-axis sentinels
// survive.
@(private, require_results)
logical_to_physical_darwin :: proc "contextless" (v: i32, factor: f64) -> i32 {
	if v <= 0 {
		return v
	}
	f := factor
	if !(f >= 0.5) {
		f = 1.0
	}
	return i32(f64(v)*f + 0.5)
}

// physical_to_logical_darwin is the inverse rounding.
@(private, require_results)
physical_to_logical_darwin :: proc "contextless" (v: i32, factor: f64) -> i32 {
	if v <= 0 {
		return v
	}
	f := factor
	if !(f >= 0.5) {
		f = 1.0
	}
	return i32(f64(v)/f + 0.5)
}

// clamp_initial_size_darwin clamps the requested logical
// size to the option limits, never below 1x1. Sizes were
// validated > 0 by check_logical_size before this runs.
// (Same rule as the Windows backend's clamp_initial_size;
// kept local so this file builds on every OS.)
@(private, require_results)
clamp_initial_size_darwin :: proc "contextless" (w, h, min_w, min_h, max_w, max_h: i32) -> (i32, i32) {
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

// is_fixed_size_darwin reports the min == max on both axes
// shape the contract treats as a fixed-size window.
@(private, require_results)
is_fixed_size_darwin :: proc "contextless" (min_w, min_h, max_w, max_h: i32) -> bool {
	return min_w > 0 && max_w == min_w && min_h > 0 && max_h == min_h
}

// key_code_for_kvk maps a macOS virtual key code (NSEvent
// keyCode, Carbon kVK_* values) to the portable vocabulary.
// Letters, digits and F-keys use the hardware layout codes;
// keypad digits map to Digit_0..9 like Windows. The raw code
// stays available in Key.raw for other layouts.
@(private, require_results)
key_code_for_kvk :: proc "contextless" (vk: u16) -> Key_Code {
	switch vk {
	case 0x00: // kVK_ANSI_A
		return .A
	case 0x0B: // kVK_ANSI_B
		return .B
	case 0x08: // kVK_ANSI_C
		return .C
	case 0x02: // kVK_ANSI_D
		return .D
	case 0x0E: // kVK_ANSI_E
		return .E
	case 0x03: // kVK_ANSI_F
		return .F
	case 0x05: // kVK_ANSI_G
		return .G
	case 0x04: // kVK_ANSI_H
		return .H
	case 0x22: // kVK_ANSI_I
		return .I
	case 0x26: // kVK_ANSI_J
		return .J
	case 0x28: // kVK_ANSI_K
		return .K
	case 0x25: // kVK_ANSI_L
		return .L
	case 0x2E: // kVK_ANSI_M
		return .M
	case 0x2D: // kVK_ANSI_N
		return .N
	case 0x1F: // kVK_ANSI_O
		return .O
	case 0x23: // kVK_ANSI_P
		return .P
	case 0x0C: // kVK_ANSI_Q
		return .Q
	case 0x0F: // kVK_ANSI_R
		return .R
	case 0x01: // kVK_ANSI_S
		return .S
	case 0x11: // kVK_ANSI_T
		return .T
	case 0x20: // kVK_ANSI_U
		return .U
	case 0x09: // kVK_ANSI_V
		return .V
	case 0x0D: // kVK_ANSI_W
		return .W
	case 0x07: // kVK_ANSI_X
		return .X
	case 0x10: // kVK_ANSI_Y
		return .Y
	case 0x06: // kVK_ANSI_Z
		return .Z
	case:
		return key_code_for_kvk_tail(vk)
	}
}

// key_code_for_kvk_tail covers digits, keypad, navigation,
// modifiers, F-keys and punctuation.
@(private, require_results)
key_code_for_kvk_tail :: proc "contextless" (vk: u16) -> Key_Code {
	switch vk {
	case 0x1D: // kVK_ANSI_0
		return .Digit_0
	case 0x12: // kVK_ANSI_1
		return .Digit_1
	case 0x13: // kVK_ANSI_2
		return .Digit_2
	case 0x14: // kVK_ANSI_3
		return .Digit_3
	case 0x15: // kVK_ANSI_4
		return .Digit_4
	case 0x17: // kVK_ANSI_5
		return .Digit_5
	case 0x16: // kVK_ANSI_6
		return .Digit_6
	case 0x1A: // kVK_ANSI_7
		return .Digit_7
	case 0x1C: // kVK_ANSI_8
		return .Digit_8
	case 0x19: // kVK_ANSI_9
		return .Digit_9
	case 0x52: // kVK_ANSI_Keypad0
		return .Digit_0
	case 0x53: // kVK_ANSI_Keypad1
		return .Digit_1
	case 0x54: // kVK_ANSI_Keypad2
		return .Digit_2
	case 0x55: // kVK_ANSI_Keypad3
		return .Digit_3
	case 0x56: // kVK_ANSI_Keypad4
		return .Digit_4
	case 0x57: // kVK_ANSI_Keypad5
		return .Digit_5
	case 0x58: // kVK_ANSI_Keypad6
		return .Digit_6
	case 0x59: // kVK_ANSI_Keypad7
		return .Digit_7
	case 0x5B: // kVK_ANSI_Keypad8
		return .Digit_8
	case 0x5C: // kVK_ANSI_Keypad9
		return .Digit_9
	case 0x41: // kVK_ANSI_KeypadDecimal
		return .Period
	case 0x24: // kVK_Return
		return .Enter
	case 0x4C: // kVK_ANSI_KeypadEnter
		return .Enter
	case 0x30: // kVK_Tab
		return .Tab
	case 0x31: // kVK_Space
		return .Space
	case 0x33: // kVK_Delete (Backspace)
		return .Backspace
	case 0x75: // kVK_ForwardDelete
		return .Delete
	case 0x35: // kVK_Escape
		return .Escape
	case 0x73: // kVK_Home
		return .Home
	case 0x77: // kVK_End
		return .End
	case 0x74: // kVK_PageUp
		return .Page_Up
	case 0x79: // kVK_PageDown
		return .Page_Down
	case 0x7B: // kVK_LeftArrow
		return .Left
	case 0x7C: // kVK_RightArrow
		return .Right
	case 0x7E: // kVK_UpArrow
		return .Up
	case 0x7D: // kVK_DownArrow
		return .Down
	case 0x38, 0x3C: // kVK_Shift, kVK_RightShift
		return .Shift
	case 0x3A, 0x3D: // kVK_Option, kVK_RightOption
		return .Alt
	case 0x37, 0x36: // kVK_Command, kVK_RightCommand
		return .Meta
	case 0x3B, 0x3E: // kVK_Control, kVK_RightControl
		return .Ctrl
	case 0x39: // kVK_CapsLock
		return .Caps_Lock
	case:
		return key_code_for_kvk_tail2(vk)
	}
}

// key_code_for_kvk_tail2 covers F-keys and punctuation.
@(private, require_results)
key_code_for_kvk_tail2 :: proc "contextless" (vk: u16) -> Key_Code {
	switch vk {
	case 0x7A: // kVK_F1
		return .F1
	case 0x78: // kVK_F2
		return .F2
	case 0x63: // kVK_F3
		return .F3
	case 0x76: // kVK_F4
		return .F4
	case 0x60: // kVK_F5
		return .F5
	case 0x61: // kVK_F6
		return .F6
	case 0x64: // kVK_F7
		return .F7
	case 0x65: // kVK_F8
		return .F8
	case 0x6D: // kVK_F9
		return .F9
	case 0x67: // kVK_F10
		return .F10
	case 0x6F: // kVK_F11
		return .F11
	case 0x71: // kVK_F12
		return .F12
	case 0x2B: // kVK_ANSI_Comma
		return .Comma
	case 0x2F: // kVK_ANSI_Slash
		return .Slash
	case 0x2A: // kVK_ANSI_Backslash
		return .Backslash
	case 0x29: // kVK_ANSI_Semicolon
		return .Semicolon
	case 0x27: // kVK_ANSI_Quote
		return .Apostrophe
	case 0x21: // kVK_ANSI_LeftBracket
		return .Bracket_Left
	case 0x1E: // kVK_ANSI_RightBracket
		return .Bracket_Right
	case 0x1B: // kVK_ANSI_Minus
		return .Minus
	case 0x18: // kVK_ANSI_Equal
		return .Equal
	case 0x32: // kVK_ANSI_Grave
		return .Grave
	case 0x6B: // kVK_ANSI_KeypadComma (no Key_Code; raw kept)
		return .Unknown
	case 0x43: // kVK_ANSI_KeypadMultiply
		return .Unknown
	case 0x45: // kVK_ANSI_KeypadPlus
		return .Unknown
	case 0x47: // kVK_ANSI_KeypadClear
		return .Unknown
	case 0x4B: // kVK_ANSI_KeypadDivide
		return .Unknown
	case 0x51: // kVK_ANSI_KeypadEquals
		return .Unknown
	case 0x7F: // kVK_Function (fn key; no portable name)
		return .Unknown
	case:
		return .Unknown
	}
}

// modifiers_from_modflags packs NSEvent modifier booleans
// (from -[NSEvent modifierFlags] & NSEventModifierFlag*
// masks) into the portable modifier set. Ctrl is the
// Control key (not Command); Command maps to Meta.
@(private, require_results)
modifiers_from_modflags :: proc "contextless" (shift, ctrl, alt, meta: bool) -> Modifiers {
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

// held_buttons_from_mask reads the pressed-button bits of
// an NSEvent mouseMoved/mouseDragged event (pressedMouseButtons
// bit mask: bit 0 left, bit 1 right, bit 2 middle).
@(private, require_results)
held_buttons_from_mask :: proc "contextless" (buttons: int) -> Held_Buttons {
	result: Held_Buttons
	if buttons & 0x1 != 0 {
		result += {.Left}
	}
	if buttons & 0x2 != 0 {
		result += {.Right}
	}
	if buttons & 0x4 != 0 {
		result += {.Middle}
	}
	return result
}

// mouse_button_for_number maps an NSEvent buttonNumber
// (0 left, 1 right, 2 middle, 3+ extra) to Mouse_Button.
@(private, require_results)
mouse_button_for_number :: proc "contextless" (button_number: int) -> Mouse_Button {
	switch button_number {
	case 0:
		return .Left
	case 1:
		return .Right
	case 2:
		return .Middle
	case 3:
		return .Back
	case 4:
		return .Forward
	case:
		return .Other
	}
}

// flip_y converts a bottom-left AppKit logical Y (0 at the
// bottom) into the contract top-left physical Y for a view
// of the given logical height at factor: the point lands at
// physical row height_phys - 1 - y*factor (nearest). X needs
// no flip (multiplied by factor at the call site).
@(private, require_results)
flip_y :: proc "contextless" (appkit_y: f64, logical_height: i32, factor: f64) -> i32 {
	phys_h := logical_to_physical_darwin(logical_height, factor)
	f := factor
	if !(f >= 0.5) {
		f = 1.0
	}
	row := i32(appkit_y*f + 0.5)
	if row < 0 {
		row = 0
	}
	if phys_h > 0 && row >= phys_h {
		row = phys_h - 1
	}
	return phys_h - 1 - row
}

// appkit_y_for_physical is the inverse flip (contract
// physical Y -> AppKit logical Y) for IME rects and cursor
// rects the backend hands back to AppKit.
@(private, require_results)
appkit_y_for_physical :: proc "contextless" (physical_y: i32, logical_height: i32, factor: f64) -> f64 {
	phys_h := logical_to_physical_darwin(logical_height, factor)
	f := factor
	if !(f >= 0.5) {
		f = 1.0
	}
	row_from_bottom := phys_h - 1 - physical_y
	return f64(row_from_bottom) / f
}

// phys_point converts an AppKit logical point in a view to
// contract physical pixels (top-left origin): x scales by
// factor, y flips. Points outside the view clamp into it.
@(private, require_results)
phys_point :: proc "contextless" (appkit_x, appkit_y: f64, logical_w, logical_h: i32, factor: f64) -> (i32, i32) {
	phys_w := logical_to_physical_darwin(logical_w, factor)
	x := i32(appkit_x*factor + 0.5)
	if x < 0 {
		x = 0
	}
	if phys_w > 0 && x >= phys_w {
		x = phys_w - 1
	}
	return x, flip_y(appkit_y, logical_h, factor)
}

// clip_damage_darwin clips one damage rect to the surface
// (physical pixels). Empty or fully-outside rects report
// ok=false.
@(private, require_results)
clip_damage_darwin :: proc "contextless" (r: Rect, pw, ph: i32) -> (Rect, bool) {
	if r.w <= 0 || r.h <= 0 {
		return {}, false
	}
	x0 := max(r.x, i32(0))
	y0 := max(r.y, i32(0))
	x1 := min(r.x + r.w, pw)
	y1 := min(r.y + r.h, ph)
	if x1 <= x0 || y1 <= y0 {
		return {}, false
	}
	return {x0, y0, x1 - x0, y1 - y0}, true
}

// damage_is_full_darwin reports whether presenting damage
// must show the whole surface: nil/empty damage, or damage
// that clips away entirely (mirrors the Windows present).
@(private, require_results)
damage_is_full_darwin :: proc "contextless" (damage: []Rect, pw, ph: i32) -> bool {
	if len(damage) == 0 {
		return true
	}
	for r in damage {
		if _, ok := clip_damage_darwin(r, pw, ph); ok {
			return false
		}
	}
	return true
}

// cursor_kind_is_edge reports whether a cursor kind is one
// of the eight resize directions (edge hover wins over the
// app's cursor in custom-titlebar mode).
@(private, require_results)
cursor_kind_is_edge :: proc "contextless" (kind: Cursor_Kind) -> bool {
	switch kind {
	case .Resize_N, .Resize_S, .Resize_E, .Resize_W, .Resize_NE, .Resize_NW, .Resize_SE, .Resize_SW:
		return true
	case .Default, .Pointer, .Text, .Grabbing, .Col_Resize, .Row_Resize:
		return false
	}
	return false
}

// utf16_to_utf8_darwin decodes UTF-16 into dst, stopping
// before a rune that does not fit whole (never a partial
// sequence). Unpaired surrogates become U+FFFD. Returns
// bytes written. (Same rule as the Windows backend helper;
// kept local so this file builds on every OS.)
@(private, require_results)
utf16_to_utf8_darwin :: proc "contextless" (dst: []byte, src: []u16) -> int {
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
		need := darwin_utf8_rune_len(r)
		if written + need > len(dst) {
			break
		}
		tmp, n := utf8.encode_rune(r)
		copy(dst[written:], tmp[:n])
		written += n
	}
	return written
}

// utf8_rune_len_darwin is the encoded byte length of a rune.
@(private, require_results)
darwin_utf8_rune_len :: proc "contextless" (r: rune) -> int {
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

// utf8_to_utf16_darwin encodes src into dst (no terminator
// written), stopping before a rune that does not fit whole.
// Invalid sequences become U+FFFD via the utf8 decoder.
// Returns units written.
@(private, require_results)
utf8_to_utf16_darwin :: proc "contextless" (dst: []u16, src: string) -> int {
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

// utf16_utf8_byte_offsets maps UTF-16 unit indexes of src
// to UTF-8 byte offsets of its conversion: offsets[u] is
// the byte offset of unit u (len(src)+1 entries, last is
// the total). Unpaired surrogates count as U+FFFD (3 bytes)
// and a trail surrogate maps past its lead's rune, matching
// utf16_to_utf8_darwin.
@(private)
utf16_utf8_byte_offsets :: proc "contextless" (src: []u16, offsets: []i32) {
	byte_off: i32 = 0
	i := 0
	for i < len(src) {
		if offsets != nil && i < len(offsets) {
			offsets[i] = byte_off
		}
		unit := src[i]
		if unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			if offsets != nil && i + 1 < len(offsets) {
				offsets[i + 1] = byte_off
			}
			byte_off += 4
			i += 2
			continue
		}
		if unit >= 0xD800 && unit <= 0xDFFF {
			byte_off += 3
		} else {
			byte_off += i32(darwin_utf8_rune_len(rune(unit)))
		}
		i += 1
	}
	if offsets != nil && len(src) < len(offsets) {
		offsets[len(src)] = byte_off
	}
}
