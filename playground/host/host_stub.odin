#+build !linux
package host

import "onaz:gfx/canvas"
import "onaz:ui"

// Host is the unsupported-platform stub. The zero value is valid.
Host :: struct {
	_unused: bool,
}

// open always fails on this platform.
@(require_results)
open :: proc(h: ^Host, title: string, width, height: i32, options: Window_Options = {titlebar = .Custom, resizable = true}) -> bool {
	_ = h
	_ = title
	_ = width
_ = height
	_ = options
	return false
}

// close is a no-op on this platform.
close :: proc(h: ^Host) {
	_ = h
}

// request_frame is a no-op on this platform.
request_frame :: proc(h: ^Host) {
	_ = h
}

// next always reports a fatal error on this platform.
@(require_results)
next :: proc(h: ^Host) -> (Event, bool) {
	_ = h
	return {}, false
}

// next_timeout always reports a fatal error on this platform.
@(require_results)
next_timeout :: proc(h: ^Host, timeout_ms: i32) -> (Event, bool) {
	_ = h
	_ = timeout_ms
	return {}, false
}

// begin never yields a canvas on this platform.
@(require_results)
begin :: proc(h: ^Host) -> (canvas.Canvas, bool) {
	_ = h
	return {}, false
}

// present always fails on this platform.
@(require_results)
present :: proc(h: ^Host) -> bool {
	_ = h
	return false
}

// set_cursor is a no-op success on this platform.
@(require_results)
set_cursor :: proc(h: ^Host, kind: ui.Cursor_Kind) -> bool {
	_ = h
	_ = kind
	return true
}
// custom_titlebar is false on this platform.
@(require_results)
custom_titlebar :: proc(h: ^Host) -> bool {
	_ = h
	return false
}

// maximized is false on this platform.
@(require_results)
maximized :: proc(h: ^Host) -> bool {
	_ = h
	return false
}

// minimize always fails on this platform.
@(require_results)
minimize :: proc(h: ^Host) -> bool {
	_ = h
	return false
}

// toggle_maximize always fails on this platform.
@(require_results)
toggle_maximize :: proc(h: ^Host) -> bool {
	_ = h
	return false
}

// set_drag_region is a no-op on this platform.
set_drag_region :: proc(h: ^Host, rect: canvas.Rect) {
	_ = h
	_ = rect
}
