package host

import plat "onaz:platform"
import "onaz:platform/linux/wayland"

// Surface, toplevel, decoration, scale, callback, and buffer
// release wire events for the single surface.

@(private, require_results)
note_preferred_scale :: proc(h: ^Host, scale120: u32) -> bool {
	if scale120 == 0 || scale120 > 120 * 16 {
		return true
	}
	h.pending_scale = scale120
	if !h.configured {
		h.scale = scale120
		return true
	}
	if scale120 != h.scale {
		h.scale_pending = true
		if !h.ack_pending && !h.size_pending {
			_, fatal := complete_pending(h)
			return !fatal
		}
	}
	return true
}

@(private, require_results)
configure_toplevel :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	w, ok1 := arg_int(ev)
	hh, ok2 := arg_int(ev)
	states, se := wayland.read_array(&ev.args)
	if !ok1 || !ok2 || se != .None {
		return false
	}
	maximized := false
	for i in 0 ..< len(states) / 4 {
		state := u32(states[i * 4]) | u32(states[i * 4 + 1]) << 8 | u32(states[i * 4 + 2]) << 16 | u32(states[i * 4 + 3]) << 24
		if state == 1 || state == 2 {
			maximized = true
		}
	}
	if h.maximized != maximized {
		h.maximized = maximized
		h.frame_wanted = true
	}
	new_w, new_h := fixed_configure_size(w, hh, h.pending_width, h.pending_height, MIN_WIDTH, MIN_HEIGHT, h.resizable, h.fixed_width, h.fixed_height)
	h.pending_width, h.pending_height = new_w, new_h
	if new_w != h.width || new_h != h.height {
		h.size_pending = true
	}
	return true
}

@(private, require_results)
handle_surface_wire :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	if ev.object == h.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CONFIGURE {
		return configure_toplevel(h, ev)
	}
	if ev.object == h.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CONFIGURE_BOUNDS {
		_, ok1 := arg_int(ev)
		_, ok2 := arg_int(ev)
		return ok1 && ok2
	}
	if ev.object == h.toplevel && ev.opcode == XDG_TOPLEVEL_EVENT_CLOSE {
		h.closed = true
		h.quit_pending = true
		h.ack_pending = false
		h.size_pending = false
		h.scale_pending = false
		h.frame_wanted = false
		_ = set_repeat(h, false)
		if h.current_idx >= 0 && h.current_idx < FRAME_POOLS_MAX {
			entry := &h.pools[h.current_idx]
			if entry.id != 0 {
				_ = plat.retire_pool(&h.frames, entry.id)
			}
		}
		return true
	}
	if ev.object == h.role && ev.opcode == XDG_SURFACE_EVENT_CONFIGURE {
		serial, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if h.configured && !h.ack_pending && !h.size_pending && !h.scale_pending {
			return request_uint(h, h.role, XDG_SURFACE_REQUEST_ACK_CONFIGURE, serial)
		}
		h.ack_pending = true
		h.ack_serial = serial
		_, fatal := complete_pending(h)
		return !fatal
	}
	if h.decoration != 0 && ev.object == h.decoration && ev.opcode == ZXDG_TOPLEVEL_DECORATION_V1_EVENT_CONFIGURE {
		mode, ok := arg_uint(ev)
		if !ok {
			return false
		}
		if mode != h.decoration_mode {
			h.decoration_mode = mode
			h.frame_wanted = true
		}
		return true
	}
	if h.fractional != 0 && ev.object == h.fractional && ev.opcode == WP_FRACTIONAL_SCALE_V1_EVENT_PREFERRED_SCALE {
		scale, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return note_preferred_scale(h, scale)
	}
	if ev.object == h.surface && ev.opcode == WL_SURFACE_EVENT_PREFERRED_BUFFER_SCALE && h.fractional == 0 {
		scale, ok := arg_int(ev)
		if !ok {
			return false
		}
		if scale > 0 && scale <= 16 {
			return note_preferred_scale(h, u32(scale) * 120)
		}
		return true
	}
	if h.callback != 0 && ev.object == h.callback && ev.opcode == WL_CALLBACK_EVENT_DONE {
		h.callback = 0
		h.frame_pending = false
		h.callback_ready = true
		return true
	}
	if ev.opcode == WL_BUFFER_EVENT_RELEASE {
		idx, slot, found := buffer_entry_for_object(h, ev.object)
		if found {
			return handle_buffer_release(h, idx, slot)
		}
		return true
	}
	return true
}

@(private, require_results)
handle_wire_event :: proc(h: ^Host, ev: ^wayland.Event) -> bool {
	if h.registry != 0 && ev.object == h.registry && ev.opcode == wayland.REGISTRY_GLOBAL {
		g, ge := wayland.read_global(ev)
		if ge != .None {
			return false
		}
		return bind_global(h, g)
	}
	if ev.object == h.wm_base && h.wm_base != 0 && ev.opcode == XDG_WM_BASE_EVENT_PING {
		serial, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return request_uint(h, h.wm_base, XDG_WM_BASE_REQUEST_PONG, serial)
	}
	if ev.object == h.seat && h.seat != 0 && ev.opcode == WL_SEAT_EVENT_CAPABILITIES {
		caps, ok := arg_uint(ev)
		if !ok {
			return false
		}
		return update_capabilities(h, caps)
	}
	if h.pointer != 0 && ev.object == h.pointer {
		return pointer_event(h, ev)
	}
	if h.keyboard != 0 && ev.object == h.keyboard {
		return keyboard_event(h, ev)
	}
	return handle_surface_wire(h, ev)
}
