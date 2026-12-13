package host

import "onaz:gfx/canvas"
import "onaz:platform/linux/wayland"

// Toplevel wire builders and exported window controls. Builders
// are shared by the gesture paths so wire tests exercise the
// exact bytes sent: move is (seat, serial), resize is
// (seat, serial, edges), matching xdg-shell.

@(private)
build_pair_message :: proc(m: ^wayland.Message, object: u32, opcode: u16, a, b: i32) {
	wayland.message_begin(m, object, opcode)
	wayland.put_int(m, a)
	wayland.put_int(m, b)
}

@(private)
build_move_message :: proc(m: ^wayland.Message, toplevel: u32, seat: u32, serial: u32) {
	wayland.message_begin(m, toplevel, XDG_TOPLEVEL_REQUEST_MOVE)
	wayland.put_object(m, seat)
	wayland.put_uint(m, serial)
}

@(private)
build_resize_message :: proc(m: ^wayland.Message, toplevel: u32, seat: u32, serial: u32, edges: u32) {
	wayland.message_begin(m, toplevel, XDG_TOPLEVEL_REQUEST_RESIZE)
	wayland.put_object(m, seat)
	wayland.put_uint(m, serial)
	wayland.put_uint(m, edges)
}

@(private)
build_set_mode_message :: proc(m: ^wayland.Message, decoration: u32, mode: u32) {
	wayland.message_begin(m, decoration, ZXDG_TOPLEVEL_DECORATION_V1_REQUEST_SET_MODE)
	wayland.put_uint(m, mode)
}

// custom_titlebar reports the actual negotiated result: true
// when no server-side decoration is active (custom requested,
// manager unavailable, or the compositor answered with a
// non-server mode), including configure-only transitions.
@(require_results)
custom_titlebar :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened {
		return false
	}
	return h.decoration == 0 || h.decoration_mode != DECORATION_MODE_SERVER_SIDE
}

// maximized reports the last compositor configure state.
@(require_results)
maximized :: proc(h: ^Host) -> bool {
	return h != nil && h.opened && h.maximized
}

@(private, require_results)
send_toplevel_message :: proc(h: ^Host, m: ^wayland.Message) -> bool {
	if wayland.send(&h.conn, m) != nil {
		return false
	}
	return wayland.flush(&h.conn) == nil
}

// minimize asks the compositor to minimize. set_minimized is
// xdg_toplevel opcode 13 since the first xdg-shell version.
// Fixed windows can minimize.
@(require_results)
minimize :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened || h.closed || h.toplevel == 0 {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_MINIMIZED)
	return send_toplevel_message(h, &m)
}

// toggle_maximize flips maximized state. Fixed-size windows
// (resizable=false) decline with false and send nothing.
@(require_results)
toggle_maximize :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened || h.closed || h.toplevel == 0 || !h.resizable {
		return false
	}
	m: wayland.Message
	opcode: u16 = XDG_TOPLEVEL_REQUEST_SET_MAXIMIZED
	if h.maximized {
		opcode = XDG_TOPLEVEL_REQUEST_UNSET_MAXIMIZED
	}
	wayland.message_begin(&m, h.toplevel, opcode)
	return send_toplevel_message(h, &m)
}

// set_drag_region sets the custom-titlebar drag rectangle in
// canvas (device) pixels, from the inspector after a draw.
// Negative extents clamp to zero (no drag region).
set_drag_region :: proc(h: ^Host, rect: canvas.Rect) {
	if h == nil {
		return
	}
	r := rect
	if r.w < 0 {
		r.w = 0
	}
	if r.h < 0 {
		r.h = 0
	}
	h.drag_rect = r
}

@(private, require_results)
double_click_at :: proc(h: ^Host, time_ms: u32, x, y: i32) -> bool {
	if !h.has_last_click {
		return false
	}
	dt := time_ms - h.last_click_time
	dx := x - h.last_click_x
	dy := y - h.last_click_y
	if dx < 0 {
		dx = -dx
	}
	if dy < 0 {
		dy = -dy
	}
	return dt <= 500 && dx <= 10 && dy <= 10
}
