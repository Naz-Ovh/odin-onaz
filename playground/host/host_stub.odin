#+build !linux
package host

import "onaz:canvas"

// Host is the unsupported-platform stub. The zero value is valid.
Host :: struct {
	_unused: bool,
}

// open always fails on this platform.
@(require_results)
open :: proc(h: ^Host, title: string, width, height: i32) -> bool {
	_ = h
	_ = title
	_ = width
	_ = height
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
