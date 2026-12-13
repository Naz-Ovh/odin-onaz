package platform

import "onaz:platform/linux/wayland"

// wl_output tracking (A5): every bound output keeps its registry
// name, current integer scale, compositor-space position (the
// geometry x/y) and current mode size, so a window's current
// output is known at all times. wl_surface enter/leave events set
// the per-window output; when the effective scale changes, the
// shared pending-scale path rebuffers and queues Scale_Changed
// (or Configure when the size also changed), exactly like a
// preferred-scale change from the compositor.
//
// Effective scale precedence (brief A5): wp_fractional_scale when
// bound and it has reported, else wl_surface
// preferred_buffer_scale (surface version 6) when reported, else
// the current output's integer scale, else the scale already in
// use. effective_scale120 is the pure rule; refresh_window_scale
// applies it through note_preferred_scale.

MAX_OUTPUTS :: 16
OUTPUT_NAME_CAP :: 64

// Output_Entry is one bound wl_output. A removed output clears
// its slot; windows that pointed at it keep their last scale
// until an enter or preferred-scale event says otherwise.
Output_Entry :: struct {
	occupied:    bool,
	object:      u32,
	global_name: u32,
	version:     u32,
	scale:       i32,
	x:           i32,
	y:           i32,
	mode_w:      i32,
	mode_h:      i32,
	name_len:    int,
	name:        [OUTPUT_NAME_CAP]byte,
}

@(private, require_results)
output_idx_for_object :: proc(b: ^Linux_Backend, object: u32) -> int {
	if b == nil || object == 0 {
		return -1
	}
	for i in 0 ..< MAX_OUTPUTS {
		entry := &b.outputs[i]
		if entry.occupied && entry.object == object {
			return i
		}
	}
	return -1
}

@(private, require_results)
output_by_object :: proc(b: ^Linux_Backend, object: u32) -> ^Output_Entry {
	idx := output_idx_for_object(b, object)
	if idx < 0 {
		return nil
	}
	return &b.outputs[idx]
}

// effective_scale120 picks the winning scale candidate in 120ths
// (see the precedence in the file header). Bogus candidates (0 or
// above 16x) never win; with no candidate at all the current
// scale stands, or 1x when even that is bogus.
effective_scale120 :: proc(fractional_seen: bool, fractional120: u32, pref_seen: bool, pref120: u32, output_scale: i32, current120: u32) -> u32 {
	if fractional_seen && fractional120 > 0 && fractional120 <= 120 * 16 {
		return fractional120
	}
	if pref_seen && pref120 > 0 && pref120 <= 120 * 16 {
		return pref120
	}
	if output_scale > 0 && output_scale <= 16 {
		return u32(output_scale) * 120
	}
	if current120 > 0 && current120 <= 120 * 16 {
		return current120
	}
	return SCALE120_1X
}

// refresh_window_scale recomputes the window's effective scale
// from its tracked sources and applies it through the shared
// pending-scale path (a no-op when nothing changed).
@(private, require_results)
refresh_window_scale :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if b == nil || w == nil || !w.occupied {
		return true
	}
	output_scale: i32
	if entry := output_by_object(b, w.output_obj); entry != nil {
		output_scale = entry.scale
	}
	eff := effective_scale120(w.fractional_seen, w.fractional_scale, w.pref_seen, w.pref_scale, output_scale, w.scale)
	return note_preferred_scale(b, w, eff)
}

// bind_output binds one advertised wl_output (version 4 at most,
// for the name event) and opens a tracking slot. A full table
// skips the bind: the compositor then never sends enter events
// for that output, and windows fall back to their last scale.
@(private, require_results)
bind_output :: proc(b: ^Linux_Backend, g: wayland.Global) -> bool {
	for i in 0 ..< MAX_OUTPUTS {
		if b.outputs[i].occupied {
			continue
		}
		version := min(g.version, u32(4))
		id, err := wayland.bind(&b.conn, b.registry, g.name, g.interface, version)
		if err != nil {
			return false
		}
		entry := &b.outputs[i]
		entry^ = {occupied = true, object = id, global_name = g.name, version = version, scale = 1}
		return true
	}
	return true
}

// output_remove_by_name drops the output advertised under a
// registry name (global_remove): the slot clears, the object is
// released when its version allows, and windows on it lose their
// current output without a scale change.
@(private, require_results)
output_remove_by_name :: proc(b: ^Linux_Backend, name: u32) -> bool {
	if b == nil || name == 0 {
		return true
	}
	for i in 0 ..< MAX_OUTPUTS {
		entry := &b.outputs[i]
		if !entry.occupied || entry.global_name != name {
			continue
		}
		object := entry.object
		version := entry.version
		entry^ = {}
		for j in 0 ..< MAX_WINDOWS {
			if b.windows[j].output_obj == object {
				b.windows[j].output_obj = 0
			}
		}
		if object != 0 && version >= 3 {
			return request_empty(b, object, wayland.WL_OUTPUT_REQUEST_RELEASE)
		}
		return true
	}
	return true
}

// output_event applies one wl_output wire event to its tracking
// entry. A scale change refreshes every window currently on the
// output; fractional/preferred scales still win by precedence.
@(private, require_results)
output_event :: proc(b: ^Linux_Backend, entry: ^Output_Entry, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case wayland.WL_OUTPUT_EVENT_GEOMETRY:
		x, ok1 := arg_int(ev)
		y, ok2 := arg_int(ev)
		_, ok3 := arg_int(ev)
		_, ok4 := arg_int(ev)
		_, ok5 := arg_int(ev)
		_, merr1 := wayland.read_string(&ev.args)
		_, merr2 := wayland.read_string(&ev.args)
		_, ok6 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 || merr1 != .None || merr2 != .None {
			return false
		}
		entry.x = x
		entry.y = y
		return true
	case wayland.WL_OUTPUT_EVENT_MODE:
		flags, ok1 := arg_uint(ev)
		width, ok2 := arg_int(ev)
		height, ok3 := arg_int(ev)
		_, ok4 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 {
			return false
		}
		if flags&wayland.WL_OUTPUT_MODE_CURRENT != 0 && width > 0 && height > 0 {
			entry.mode_w = width
			entry.mode_h = height
		}
		return true
	case wayland.WL_OUTPUT_EVENT_DONE:
		return true
	case wayland.WL_OUTPUT_EVENT_SCALE:
		factor, ok := arg_int(ev)
		if !ok {
			return false
		}
		if factor <= 0 || factor > 16 {
			return true
		}
		entry.scale = factor
		for i in 0 ..< MAX_WINDOWS {
			w := &b.windows[i]
			if w.occupied && w.output_obj == entry.object {
				if !refresh_window_scale(b, w) {
					return false
				}
			}
		}
		return true
	case wayland.WL_OUTPUT_EVENT_NAME:
		name, rerr := wayland.read_string(&ev.args)
		if rerr != .None {
			return false
		}
		n := min(len(name), OUTPUT_NAME_CAP - 1)
		copy(entry.name[:], transmute([]byte)name[:n])
		entry.name_len = n
		return true
	case wayland.WL_OUTPUT_EVENT_DESCRIPTION:
		_, rerr := wayland.read_string(&ev.args)
		return rerr == .None
	case:
		return true
	}
}

// surface_output_enter records the output a surface entered and
// refreshes its scale (the output-scale fallback may now win, or
// stop winning, per the precedence rule).
@(private, require_results)
surface_output_enter :: proc(b: ^Linux_Backend, w: ^Linux_Window, ev: ^wayland.Event) -> bool {
	object, ok := arg_object(ev)
	if !ok {
		return false
	}
	w.output_obj = object
	return refresh_window_scale(b, w)
}

// surface_output_leave forgets the output when the surface left
// it. The last scale stands until the next enter or
// preferred-scale event.
@(private, require_results)
surface_output_leave :: proc(b: ^Linux_Backend, w: ^Linux_Window, ev: ^wayland.Event) -> bool {
	object, ok := arg_object(ev)
	if !ok {
		return false
	}
	if w.output_obj == object {
		w.output_obj = 0
	}
	return true
}