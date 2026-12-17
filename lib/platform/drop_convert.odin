package platform

import "core:unicode/utf16"
import "core:unicode/utf8"

// Pure Windows drag-and-drop / cursor / hit-test conversions shared
// by the Windows backend. This file carries no build tag and calls
// no OS procs: it compiles and is unit-tested on every OS
// (drop_convert_test.odin), while the Win32 calls that use it live
// in dragdrop_windows.odin. The only sys/windows values touched
// here are plain constants (IDC_* resource ids, HT* codes) read as
// literals so the logic stays testable headlessly.

// cursor_resource_ids returns the stock cursor resource id
// (MAKEINTRESOURCE value of an IDC_* cursor) for every
// Cursor_Kind (all 14 values of the contract enum). Axis and
// diagonal kinds share the stock cursors they geometrically are
// (Col_Resize/Resize_E/Resize_W -> IDC_SIZEWE, NE/SW ->
// IDC_SIZENESW, NW/SE -> IDC_SIZENWSE). An out-of-range kind
// (only reachable through a cast) falls back to the arrow.
@(private, require_results)
cursor_resource_ids :: proc "contextless" (kind: Cursor_Kind) -> u16 {
	switch kind {
	case .Default:
		return 32512 // IDC_ARROW
	case .Pointer:
		return 32649 // IDC_HAND
	case .Text:
		return 32513 // IDC_IBEAM
	case .Grabbing:
		return 32646 // IDC_SIZEALL
	case .Col_Resize, .Resize_E, .Resize_W:
		return 32644 // IDC_SIZEWE
	case .Row_Resize, .Resize_N, .Resize_S:
		return 32645 // IDC_SIZENS
	case .Resize_NE, .Resize_SW:
		return 32643 // IDC_SIZENESW
	case .Resize_NW, .Resize_SE:
		return 32642 // IDC_SIZENWSE
	}
	return 32512
}

// drop_path_utf16_len counts the UTF-8 bytes src needs, with
// unpaired surrogates as U+FFFD (same rule as utf16_to_utf8 in
// convert_windows.odin, kept here so this file is self-contained
// and testable on Linux).
@(private, require_results)
drop_path_utf16_len :: proc "contextless" (src: []u16) -> int {
	total := 0
	i := 0
	for i < len(src) {
		unit := src[i]
		if unit >= 0xD800 && unit <= 0xDBFF && i + 1 < len(src) && src[i + 1] >= 0xDC00 && src[i + 1] <= 0xDFFF {
			r := utf16.decode_surrogate_pair(rune(unit), rune(src[i + 1]))
			total += drop_utf8_len(r)
			i += 2
			continue
		}
		if unit >= 0xD800 && unit <= 0xDFFF {
			total += drop_utf8_len(0xFFFD)
		} else {
			total += drop_utf8_len(rune(unit))
		}
		i += 1
	}
	return total
}

// drop_utf8_len is the encoded byte length of one rune.
@(private, require_results)
drop_utf8_len :: proc "contextless" (r: rune) -> int {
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

// drop_utf16_to_utf8 decodes src (one dropped path, no terminator)
// into dst, stopping before a rune that does not fit whole: the
// result is never a partial UTF-8 sequence. Unpaired surrogates
// become U+FFFD. Returns bytes written; an empty dst writes 0.
@(private, require_results)
drop_utf16_to_utf8 :: proc "contextless" (dst: []byte, src: []u16) -> int {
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
		need := drop_utf8_len(r)
		if written + need > len(dst) {
			break
		}
		tmp, n := utf8.encode_rune(r)
		copy(dst[written:], tmp[:n])
		written += n
	}
	return written
}

// drop_paths_utf16_to_utf8 converts a batch of dropped paths into
// dst under a strict-prefix rule: paths are written in order, each
// truncated at the first rune that does not fit whole; when the
// buffer fills, the path being written keeps its whole-rune prefix
// and every later path is dropped (offsets after the cut stay
// zero). Callers must apply the same rule to their length view:
// a returned offset equal to the previous offset means "no bytes
// for this path" and the caller skips it. Returns total bytes
// written. Dst is never written past its length.
@(private, require_results)
drop_paths_utf16_to_utf8 :: proc "contextless" (dst: []byte, srcs: [][]u16) -> int {
	written := 0
	for src in srcs {
		if written >= len(dst) {
			break
		}
		written += drop_utf16_to_utf8(dst[written:], src)
	}
	return written
}

// hit_offset_for_maximized is the client-relative inset of a
// maximized borderless window: Windows places the maximized window
// rect one sizing-frame outside the work area, so the client area
// starts at (frame, frame) in window coordinates. ScreenToClient
// against the (frames-extended) window already yields client
// coordinates for the visible client area; this offset is the
// window-relative correction the WM_NCHITTEST handler applies
// when it tests points given in window (not client) coordinates.
// A non-maximized window has no inset.
@(private, require_results)
hit_offset_for_maximized :: proc "contextless" (maximized: bool, frame_x: i32, frame_y: i32) -> (i32, i32) {
	if !maximized {
		return 0, 0
	}
	return frame_x, frame_y
}

// hit_code_for_screen_point maps a window-relative point to an
// HT* code after translating the point by the maximized inset.
// This inlines hit_test_client's policy (convert_windows.odin,
// Windows-only) with literal HT* codes so the maximized-inset
// math is testable on Linux too; the two must stay in lockstep:
// resize corners/edges first (suppressed when maximized or not
// resizable), then the drag rectangle as caption, else client.
// HTCLIENT=1, HTCAPTION=2, HTLEFT=10, HTRIGHT=11, HTTOP=12,
// HTTOPLEFT=13, HTTOPRIGHT=14, HTBOTTOM=15, HTBOTTOMLEFT=16,
// HTBOTTOMRIGHT=17 (sys/windows types.odin). Points outside the
// window pass through the same policy (edge bands still win at
// negative offsets in window-relative space, matching how the
// handler tests the pre-ScreenToClient point).
@(private, require_results)
hit_code_for_screen_point :: proc "contextless" (x, y, w, h: i32, drag: Rect, drag_valid: bool, edge: i32, resizable: bool, maximized: bool, frame_x: i32, frame_y: i32) -> i32 {
	if w <= 0 || h <= 0 {
		return 1 // HTCLIENT
	}
	ox, oy := hit_offset_for_maximized(maximized, frame_x, frame_y)
	cx := x - ox
	cy := y - oy
	if resizable && !maximized && edge > 0 {
		left := cx < edge
		right := cx >= w - edge
		top := cy < edge
		bottom := cy >= h - edge
		switch {
		case left && top:
			return 13 // HTTOPLEFT
		case right && top:
			return 14 // HTTOPRIGHT
		case left && bottom:
			return 16 // HTBOTTOMLEFT
		case right && bottom:
			return 17 // HTBOTTOMRIGHT
		case left:
			return 10 // HTLEFT
		case right:
			return 11 // HTRIGHT
		case top:
			return 12 // HTTOP
		case bottom:
			return 15 // HTBOTTOM
		case:
		}
	}
	if drag_valid && cx >= drag.x && cx < drag.x + drag.w && cy >= drag.y && cy < drag.y + drag.h {
		return 2 // HTCAPTION
	}
	return 1 // HTCLIENT
}

// nccalcsize_client_rect insets the proposed window rect by the
// sizing frame when maximized, so the client area covers the work
// area exactly (no 1px sliver at the top/left). Non-maximized
// returns r unchanged (the WM_NCCALCSIZE handler returns 0 there,
// leaving rgrc[0] as the whole window rect). Negative frame values
// clamp to 0 and the inset never goes below a 0-size rect.
@(private, require_results)
nccalcsize_client_rect :: proc "contextless" (r: Rect, maximized: bool, frame_x: i32, frame_y: i32) -> Rect {
	if !maximized {
		return r
	}
	fx := max(frame_x, 0)
	fy := max(frame_y, 0)
	out: Rect
	out.x = r.x + fx
	out.y = r.y + fy
	out.w = max(r.w - 2 * fx, 0)
	out.h = max(r.h - 2 * fy, 0)
	return out
}
