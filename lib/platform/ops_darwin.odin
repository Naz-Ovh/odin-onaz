package platform

import "base:intrinsics"

import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"

// Window operations: frame request, title/size/limits,
// minimize and maximize, cursor, drag region, IME area,
// move (performDragWithEvent:) and the NSPasteboard
// clipboard. Validation order mirrors the other backends:
// shared checks first, then handle lookup, then the OS
// call. Resize has no public AppKit modal-loop API, so
// window_start_resize validates and reports Unsupported
// (documented in the platform README).

// window_request_frame asks for one Frame delivery at the
// next wait_events (deliverable immediately once
// configured; AppKit has no compositor frame callback to
// pace against, like Windows).
@(require_results)
window_request_frame :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	b.windows[idx].frame_wanted = true
	return nil
}

// window_set_title sets the window title.
@(require_results)
window_set_title :: proc(p: ^Platform, h: Window_Handle, title: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	_ = b
	title_ns := nsstring_from_utf8(title, context.temp_allocator)
	if title_ns == nil {
		return Platform_Error.Os_Failed
	}
	AppKit.Window_setTitle(b.windows[idx].window, title_ns)
	return nil
}

// window_set_size resizes the window content (supported on
// macOS). The result arrives back as Configure through
// windowDidResize:.
@(require_results)
window_set_size :: proc(p: ^Platform, h: Window_Handle, logical_w, logical_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	AppKit.View_setFrameSize(w.view, NS.Size{f64(logical_w), f64(logical_h)})
	return nil
}

@(private)
apply_size_limits_darwin :: proc(w: ^Darwin_Window) -> Error {
	w.fixed = is_fixed_size_darwin(w.min_w, w.min_h, w.max_w, w.max_h)
	w.resizable = w.option_resizable && !w.fixed
	if w.window == nil {
		return Platform_Error.Os_Failed
	}
	min_w := f64(max(w.min_w, 1))
	min_h := f64(max(w.min_h, 1))
	if w.min_w > 0 || w.min_h > 0 {
		AppKit.Window_setContentMinSize(w.window, NS.Size{min_w, min_h})
	}
	if w.max_w > 0 || w.max_h > 0 {
		max_w := f64(w.max_w)
		if w.max_w <= 0 {
			max_w = f64(max(w.logical_w, 1))
		}
		max_h := f64(w.max_h)
		if w.max_h <= 0 {
			max_h = f64(max(w.logical_h, 1))
		}
		AppKit.Window_setContentMaxSize(w.window, NS.Size{max_w, max_h})
	}
	return nil
}

// window_set_min_size records a logical-pixel minimum (0
// clears the axis) via -[NSWindow setContentMinSize:].
@(require_results)
window_set_min_size :: proc(p: ^Platform, h: Window_Handle, min_w, min_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(min_w, min_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.min_w = min_w
	w.min_h = min_h
	return apply_size_limits_darwin(w)
}

// window_set_max_size records a logical-pixel maximum (0
// clears the axis); see window_set_min_size.
@(require_results)
window_set_max_size :: proc(p: ^Platform, h: Window_Handle, max_w, max_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(max_w, max_h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.max_w = max_w
	w.max_h = max_h
	return apply_size_limits_darwin(w)
}

// window_minimize miniaturizes the window.
@(require_results)
window_minimize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	AppKit.Window_miniaturize(b.windows[idx].window, nil)
	return nil
}

// window_toggle_maximize flips zoomed state. A fixed-size
// window (min == max on both axes) declines with
// Unsupported, mirroring the other backends.
@(require_results)
window_toggle_maximize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if w.fixed {
		return Platform_Error.Unsupported
	}
	AppKit.Window_zoom(w.window, nil)
	return nil
}

// window_set_fullscreen toggles full-screen via
// toggleFullScreen: (animated by AppKit; the resulting
// geometry arrives as Configure with the Fullscreen bit
// while on, through windowDidEnter/DidExitFullScreen:).
@(require_results)
window_set_fullscreen :: proc(p: ^Platform, h: Window_Handle, on: bool) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if w.window == nil {
		return Platform_Error.Os_Failed
	}
	if on == w.fullscreen {
		return nil
	}
	w.fullscreen = on
	AppKit.Window_toggleFullScreen(w.window, nil)
	return nil
}

// window_set_cursor records the wanted kind and reinstalls
// cursor rects (AppKit then resolves the cursor itself;
// edge overrides win in custom mode).
@(require_results)
window_set_cursor :: proc(p: ^Platform, h: Window_Handle, kind: Cursor_Kind) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.cursor_want = kind
	AppKit.View_resetCursorRects(w.view)
	return nil
}

// window_set_drag_region sets the custom-titlebar drag
// rectangle in physical pixels. An empty rect disables it.
// mouseDown: in input_darwin.odin swallows presses inside
// and starts the system move after the drag threshold.
@(require_results)
window_set_drag_region :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	w.drag_rect = rect
	w.drag_valid = rect.w > 0 && rect.h > 0
	return nil
}

// window_start_move enters the system window-drag loop
// (performDragWithEvent:) with the retained press event.
// The serial is validated (nonzero press serial) as on
// the other backends; this must run on the owner thread
// while the press is still held. When the initiating
// press was not retained (no press seen), it reports
// Unsupported - AppKit needs the real NSEvent.
@(require_results)
window_start_move :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 {
		return Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	w := &b.windows[idx]
	if w.press_event == nil || u32(serial) != w.press_serial {
		return Platform_Error.Unsupported
	}
	window_perform_drag(w.window, w.press_event)
	return nil
}

// window_start_resize validates like the other backends
// and reports Unsupported: AppKit has no public API to
// enter a modal resize loop for an arbitrary edge (the
// user resizes by dragging edges/corners, which AppKit
// hit-tests itself while Resizable is set).
@(require_results)
window_start_resize :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial, edges: Resize_Edges) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 || card(edges) == 0 {
		return Platform_Error.Bad_Input
	}
	if _, _, lerr := lookup_window_darwin(p, h); lerr != nil {
		return lerr
	}
	return Platform_Error.Unsupported
}

// clipboard_get copies at most len(buf) bytes of the
// general pasteboard's NSStringPboardType text as contract
// UTF-8 (whole runes only). No text is (0, nil). Line
// endings: NSPasteboard text here is LF (the contract
// form); unlike Windows no CRLF conversion applies.
@(require_results)
clipboard_get :: proc(p: ^Platform, h: Window_Handle, buf: []u8) -> (int, Error) {
	if err := check_window(p, h); err != nil {
		return 0, err
	}
	if len(buf) == 0 {
		return 0, Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return 0, lerr
	}
	_ = b
	_ = idx
	pb := AppKit.Pasteboard_generalPasteboard()
	if pb == nil {
		return 0, Platform_Error.Os_Failed
	}
	type_str := nsstring_from_utf8("public.utf8-plain-text", context.temp_allocator)
	if type_str == nil {
		return 0, Platform_Error.Os_Failed
	}
	s := AppKit.Pasteboard_stringForType(pb, type_str)
	if s == nil {
		return 0, nil
	}
	length := nsstring_byte_len(s)
	n := min(length, len(buf))
	if n <= 0 {
		return 0, nil
	}
	cstr := NS.String_UTF8String(s)
	if cstr == nil {
		return 0, nil
	}
	// Whole runes only: back off to the last rune boundary
	// inside the copied prefix.
	txt := string(cstr)[:n]
	cut := darwin_utf8_prefix_len(txt)
	copy(buf, transmute([]u8)txt[:cut])
	return cut, nil
}

// clipboard_set replaces the general pasteboard text
// (clearContents + setString:forType:), capped at 1 MiB
// like the other backends.
@(require_results)
clipboard_set :: proc(p: ^Platform, h: Window_Handle, text: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if len(text) > 1024 * 1024 {
		return Platform_Error.Bad_Input
	}
	b, idx, lerr := lookup_window_darwin(p, h)
	if lerr != nil {
		return lerr
	}
	_ = idx
	_ = b
	pb := AppKit.Pasteboard_generalPasteboard()
	if pb == nil {
		return Platform_Error.Os_Failed
	}
	_ = AppKit.Pasteboard_clearContents(pb)
	type_str := nsstring_from_utf8("public.utf8-plain-text", context.temp_allocator)
	text_ns := nsstring_from_utf8(text, context.temp_allocator)
	if type_str == nil || text_ns == nil {
		return Platform_Error.Os_Failed
	}
	if !AppKit.Pasteboard_setString(pb, text_ns, type_str) {
		return Platform_Error.Os_Failed
	}
	return nil
}

// darwin_utf8_prefix_len returns the longest whole-rune
// prefix length of s (backs off a truncated trailing
// sequence).
@(private, require_results)
darwin_utf8_prefix_len :: proc "contextless" (s: string) -> int {
	n := len(s)
	for n > 0 {
		c := s[n-1]
		if c < 0x80 || c >= 0xC0 {
			break
		}
		n -= 1
	}
	// Validate by rune lengths: walk forward instead for
	// exactness on short buffers (clipboard-sized).
	total := 0
	for total < len(s) {
		c := s[total]
		need := 1
		if c >= 0xF0 {
			need = 4
		} else if c >= 0xE0 {
			need = 3
		} else if c >= 0xC0 {
			need = 2
		}
		if total + need > len(s) {
			break
		}
		total += need
	}
	return total
}

// window_open_popup is not implemented on macOS yet: it
// validates the parent handle and options, looks the
// parent up, then returns Unsupported (the Linux
// xdg_popup backend is the reference implementation).
@(require_results)
window_open_popup :: proc(p: ^Platform, parent: Window_Handle, logical_w, logical_h: i32, opts: Popup_Options, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	_ = intrinsics.objc_find_class("NSPanel")
	if err := check_window(p, parent); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_popup_options(opts); err != nil {
		return 0, err
	}
	if _, _, lerr := lookup_window_darwin(p, parent); lerr != nil {
		return 0, lerr
	}
	return 0, Platform_Error.Unsupported
}
