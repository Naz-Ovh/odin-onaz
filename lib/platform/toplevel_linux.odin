package platform

import "onaz:platform/linux/wayland"

// Toplevel wire builders, role creation, and the surface/toplevel
// wire events: configure (size/state), surface configure ack,
// decoration mode, fractional/preferred scale, frame callback and
// buffer release. Builders are shared by the gesture paths so wire
// tests exercise the exact bytes sent: move is (seat, serial),
// resize is (seat, serial, edges), matching xdg-shell.

@(private)
build_pair_message :: proc(m: ^wayland.Message, object: u32, opcode: u16, a, c: i32) {
	wayland.message_begin(m, object, opcode)
	wayland.put_int(m, a)
	wayland.put_int(m, c)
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

// window_custom_titlebar reports the actual negotiated result:
// true when no server-side decoration is active (custom
// requested, manager unavailable, or the compositor answered
// with a non-server mode), including configure-only transitions.
// An unoccupied window reports false.
@(private, require_results)
window_custom_titlebar :: proc(w: ^Linux_Window) -> bool {
	if w == nil || !w.occupied {
		return false
	}
	return w.decoration == 0 || w.decoration_mode != DECORATION_MODE_SERVER_SIDE
}

@(private, require_results)
send_toplevel_message :: proc(b: ^Linux_Backend, m: ^wayland.Message) -> bool {
	if wayland.send(&b.conn, m) != nil {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

// send_minimize asks the compositor to minimize (opcode 13).
@(private, require_results)
send_minimize :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if w == nil || !w.occupied || w.closed || w.toplevel == 0 {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MINIMIZED)
	return send_toplevel_message(b, &m)
}

// send_toggle_maximize flips maximized state. Fixed-size windows
// decline with false and send nothing.
@(private, require_results)
send_toggle_maximize :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if w == nil || !w.occupied || w.closed || w.toplevel == 0 || w.fixed {
		return false
	}
	m: wayland.Message
	opcode: u16 = XDG_TOPLEVEL_REQUEST_SET_MAXIMIZED
	if w.maximized {
		opcode = XDG_TOPLEVEL_REQUEST_UNSET_MAXIMIZED
	}
	wayland.message_begin(&m, w.toplevel, opcode)
	return send_toplevel_message(b, &m)
}

@(private)
build_fullscreen_message :: proc(m: ^wayland.Message, toplevel: u32, on: bool, output: u32) {
	if on {
		wayland.message_begin(m, toplevel, XDG_TOPLEVEL_REQUEST_SET_FULLSCREEN)
		wayland.put_object(m, output)
	} else {
		wayland.message_begin(m, toplevel, XDG_TOPLEVEL_REQUEST_UNSET_FULLSCREEN)
	}
}

// send_fullscreen asks the compositor to fullscreen (on the
// window's current output, or the compositor's choice when it
// has none) or to leave fullscreen. The state change itself
// arrives back through configure.
@(private, require_results)
send_fullscreen :: proc(b: ^Linux_Backend, w: ^Linux_Window, on: bool) -> bool {
	if w == nil || !w.occupied || w.closed || w.toplevel == 0 {
		return false
	}
	m: wayland.Message
	build_fullscreen_message(&m, w.toplevel, on, w.output_obj)
	return send_toplevel_message(b, &m)
}

@(private, require_results)
double_click_at :: proc(w: ^Linux_Window, time_ms: u32, x, y: i32) -> bool {
	if !w.has_last_click {
		return false
	}
	dt := time_ms - w.last_click_time
	dx := x - w.last_click_x
	dy := y - w.last_click_y
	if dx < 0 {
		dx = -dx
	}
	if dy < 0 {
		dy = -dy
	}
	return dt <= 500 && dx <= 10 && dy <= 10
}

// window_idx_for_object finds the occupied window owning a
// surface-role object id (surface/role/toplevel/decoration/
// fractional/callback). -1 when none does (stale ids are dropped).
@(private, require_results)
window_idx_for_object :: proc(b: ^Linux_Backend, object: u32) -> int {
	if object == 0 {
		return -1
	}
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if !w.occupied {
			continue
		}
		if object == w.surface || object == w.role || object == w.toplevel ||
		   object == w.decoration || object == w.fractional || (w.is_popup && object == w.popup) || (w.callback != 0 && object == w.callback) {
			return i
		}
	}
	return -1
}

@(private, require_results)
window_idx_for_surface :: proc(b: ^Linux_Backend, surface: u32) -> int {
	if surface == 0 {
		return -1
	}
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.surface == surface {
			return i
		}
	}
	return -1
}

// create_toplevel_role builds surface/viewport/fractional/role/
// toplevel (+decoration when offered), sets title/app_id/sizes,
// requests the titlebar mode, refreshes seat devices and commits.
@(private, require_results)
create_toplevel_role :: proc(b: ^Linux_Backend, w: ^Linux_Window, title: string, app_id := "") -> bool {
	surface, sok := create_child(b, b.compositor, WL_COMPOSITOR_REQUEST_CREATE_SURFACE, 0, false)
	if !sok {
		return false
	}
	w.surface = surface
	if b.viewporter != 0 {
		vp, vok := create_child(b, b.viewporter, WP_VIEWPORTER_REQUEST_GET_VIEWPORT, w.surface, true)
		if !vok {
			return false
		}
		w.viewport = vp
	}
	if b.scale_manager != 0 && w.viewport != 0 {
		fr, fok := create_child(b, b.scale_manager, WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_GET_FRACTIONAL_SCALE, w.surface, true)
		if !fok {
			return false
		}
		w.fractional = fr
	}
	role, rok := create_child(b, b.wm_base, XDG_WM_BASE_REQUEST_GET_XDG_SURFACE, w.surface, true)
	if !rok {
		return false
	}
	w.role = role
	toplevel, tok := create_child(b, w.role, XDG_SURFACE_REQUEST_GET_TOPLEVEL, 0, false)
	if !tok {
		return false
	}
	w.toplevel = toplevel
	m: wayland.Message
	wayland.message_begin(&m, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_TITLE)
	wayland.put_string(&m, title)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	id := app_id if len(app_id) > 0 else APP_ID
	wayland.message_begin(&m, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_APP_ID)
	wayland.put_string(&m, id)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	if w.fixed {
		if !request_pair(b, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE, w.fixed_width, w.fixed_height) {
			return false
		}
		if !request_pair(b, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MAX_SIZE, w.fixed_width, w.fixed_height) {
			return false
		}
	} else if w.min_w > 0 || w.min_h > 0 {
		if !request_pair(b, w.toplevel, XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE, w.min_w, w.min_h) {
			return false
		}
	}
	if b.decoration_manager != 0 {
		dec, dok := create_child(b, b.decoration_manager, ZXDG_DECORATION_MANAGER_V1_REQUEST_GET_TOPLEVEL_DECORATION, w.toplevel, true)
		if !dok {
			return false
		}
		w.decoration = dec
		requested_mode: u32 = DECORATION_MODE_SERVER_SIDE if w.titlebar_option == .Native else DECORATION_MODE_CLIENT_SIDE
		dm: wayland.Message
		build_set_mode_message(&dm, w.decoration, requested_mode)
		if wayland.send(&b.conn, &dm) != nil {
			return false
		}
		w.decoration_mode = requested_mode
	}
	if !update_capabilities(b, b.seat_caps) {
		return false
	}
	if !request_empty(b, w.surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	if wayland.flush(&b.conn) != nil {
		return false
	}
	return true
}

@(private, require_results)
note_preferred_scale :: proc(b: ^Linux_Backend, w: ^Linux_Window, scale120: u32) -> bool {
	if scale120 == 0 || scale120 > 120 * 16 {
		return true
	}
	w.pending_scale = scale120
	if !w.configured {
		w.scale = scale120
		return true
	}
	if scale120 != w.scale {
		w.scale_pending = true
		if !w.ack_pending && !w.size_pending {
			_, fatal := complete_pending(b, w)
			return !fatal
		}
	}
	return true
}

@(private, require_results)
configure_toplevel :: proc(b: ^Linux_Backend, w: ^Linux_Window, ev: ^wayland.Event) -> bool {
	_ = b
	cw, ok1 := arg_int(ev)
	ch, ok2 := arg_int(ev)
	states, se := wayland.read_array(&ev.args)
	if !ok1 || !ok2 || se != .None {
		return false
	}
	maximized := false
	fullscreen := false
	minimized := false
	for i in 0 ..< len(states) / 4 {
		state := u32(states[i * 4]) | u32(states[i * 4 + 1]) << 8 | u32(states[i * 4 + 2]) << 16 | u32(states[i * 4 + 3]) << 24
		// xdg states: 1 maximized, 2 fullscreen, 4 minimized.
		if state == 1 {
			maximized = true
		}
		if state == 2 {
			fullscreen = true
		}
		if state == 4 {
			minimized = true
		}
	}
	if w.maximized != maximized {
		w.maximized = maximized
		w.frame_wanted = true
	}
	if w.fullscreen != fullscreen {
		w.fullscreen = fullscreen
		w.frame_wanted = true
	}
	if w.minimized != minimized {
		w.minimized = minimized
		w.frame_wanted = true
	}
	new_w, new_h := fixed_configure_size(cw, ch, w.pending_width, w.pending_height, w.min_w, w.min_h, w.resizable, w.fixed_width, w.fixed_height)
	w.pending_width, w.pending_height = new_w, new_h
	if new_w != w.width || new_h != w.height {
		w.size_pending = true
	}
	return true
}

@(private, require_results)
handle_surface_wire :: proc(b: ^Linux_Backend, idx: int, ev: ^wayland.Event) -> bool {
	w := &b.windows[idx]
	if ev.object == w.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CONFIGURE {
		return configure_toplevel(b, w, ev)
	}
	if ev.object == w.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CONFIGURE_BOUNDS {
		_, ok1 := arg_int(ev)
		_, ok2 := arg_int(ev)
		return ok1 && ok2
	}
	if ev.object == w.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CLOSE {
		w.closed = true
		w.ack_pending = false
		w.size_pending = false
		w.scale_pending = false
		w.frame_wanted = false
		if b.repeat_window == idx {
			b.repeat_window = -1
			_ = set_repeat(b, false)
		}
		if w.current_idx >= 0 && w.current_idx < FRAME_POOLS_MAX {
			entry := &w.pools[w.current_idx]
			if entry.id != 0 {
				_ = retire_pool(&w.frames, entry.id)
			}
		}
		if !w.close_delivered {
			w.close_delivered = true
			_ = queue_push(b, Event(Close_Request{window = w.handle}))
		}
		return true
	}
	if ev.object == w.role && ev.opcode == XDG_SURFACE_EVENT_CONFIGURE {
		serial, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if w.configured && !w.ack_pending && !w.size_pending && !w.scale_pending {
			return request_uint(b, w.role, XDG_SURFACE_REQUEST_ACK_CONFIGURE, serial)
		}
		w.ack_pending = true
		w.ack_serial = serial
		_, fatal := complete_pending(b, w)
		return !fatal
	}
	if ev.object == w.surface && ev.opcode == WL_SURFACE_EVENT_ENTER {
		return surface_output_enter(b, w, ev)
	}
	if ev.object == w.surface && ev.opcode == WL_SURFACE_EVENT_LEAVE {
		return surface_output_leave(b, w, ev)
	}
	if w.decoration != 0 && ev.object == w.decoration && ev.opcode == ZXDG_TOPLEVEL_DECORATION_V1_EVENT_CONFIGURE {
		mode, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if mode != w.decoration_mode {
			w.decoration_mode = mode
			w.frame_wanted = true
		}
		return true
	}
	if w.fractional != 0 && ev.object == w.fractional && ev.opcode == WP_FRACTIONAL_SCALE_V1_EVENT_PREFERRED_SCALE {
		scale, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if scale == 0 || scale > 120 * 16 {
			return true
		}
		w.fractional_scale = scale
		w.fractional_seen = true
		return refresh_window_scale(b, w)
	}
	if ev.object == w.surface && ev.opcode == WL_SURFACE_EVENT_PREFERRED_BUFFER_SCALE && w.fractional == 0 {
		scale, ok := arg_int(ev)
		if !ok {
			return false
		}
		if scale > 0 && scale <= 16 {
			w.pref_scale = u32(scale) * 120
			w.pref_seen = true
			return refresh_window_scale(b, w)
		}
		return true
	}
	if w.callback != 0 && ev.object == w.callback && ev.opcode == WL_CALLBACK_EVENT_DONE {
		time_ms, ok := arg_uint(ev)
		if !ok {
			return false
		}
		w.callback_time = time_ms
		w.callback = 0
		w.frame_pending = false
		w.callback_ready = true
		return true
	}
	return true
}

// handle_wire_event routes one wire event: registry/seat and the
// seat devices first, then the owning window's surface wire, then
// buffer releases (resolved through that window's pools).
@(private, require_results)
handle_wire_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	if b.registry != 0 && ev.object == b.registry && ev.opcode == wayland.REGISTRY_GLOBAL {
		g, ge := wayland.read_global(ev)
		if ge != .None {
			return false
		}
		return bind_global(b, g)
	}
	if b.registry != 0 && ev.object == b.registry && ev.opcode == wayland.REGISTRY_GLOBAL_REMOVE {
		name, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return output_remove_by_name(b, name)
	}
	if b.wm_base != 0 && ev.object == b.wm_base && ev.opcode == XDG_WM_BASE_EVENT_PING {
		serial, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return request_uint(b, b.wm_base, XDG_WM_BASE_REQUEST_PONG, serial)
	}
	if b.seat != 0 && ev.object == b.seat && ev.opcode == WL_SEAT_EVENT_CAPABILITIES {
		caps, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return update_capabilities(b, caps)
	}
	if b.pointer != 0 && ev.object == b.pointer {
		return pointer_event(b, ev)
	}
	if b.keyboard != 0 && ev.object == b.keyboard {
		return keyboard_event(b, ev)
	}
	if b.data_device != 0 && ev.object == b.data_device {
		return data_device_event(b, ev)
	}
	if b.clip_source != 0 && ev.object == b.clip_source {
		return data_source_event(b, ev)
	}
	if offer_find(b, ev.object) >= 0 {
		return data_offer_event(b, ev)
	}
	if pidx := popup_idx_for_object(b, ev.object); pidx >= 0 {
		return popup_event(b, pidx, ev)
	}
	if b.text_input != 0 && ev.object == b.text_input {
		return ime_event(b, ev)
	}
	if b.touch != 0 && ev.object == b.touch {
		return touch_event(b, ev)
	}
	if (b.gesture_swipe != 0 && ev.object == b.gesture_swipe) || (b.gesture_pinch != 0 && ev.object == b.gesture_pinch) {
		return gesture_event(b, ev)
	}
	if oidx := output_idx_for_object(b, ev.object); oidx >= 0 {
		return output_event(b, &b.outputs[oidx], ev)
	}
	if b.presentation != 0 && ev.object == b.presentation {
		return presentation_event(b, ev)
	}
	if fslot := pres_feedback_find(b, ev.object); fslot >= 0 {
		return presentation_feedback_event(b, fslot, ev)
	}
	// Buffer releases (opcode 0) share their opcode with the
	// configure events, so only a real pool buffer object is a
	// release; anything else falls through to surface handling.
	if ev.opcode == WL_BUFFER_EVENT_RELEASE {
		for i in 0 ..< MAX_WINDOWS {
			w := &b.windows[i]
			if !w.occupied {
				continue
			}
			bidx, slot, found := buffer_entry_for_object(w, ev.object)
			if found {
				return handle_buffer_release(b, w, bidx, slot)
			}
		}
	}
	idx := window_idx_for_object(b, ev.object)
	if idx < 0 {
		return true
	}
	return handle_surface_wire(b, idx, ev)
}
