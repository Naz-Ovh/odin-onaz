#+build linux
package platform

import ui "onaz:ui"
import dbus "onaz:platform/linux/dbus"

// AT-SPI event emission + dispatch glue (M3).
//
// Event.Object wire shape (verified live against GTK +
// busctl monitor on this desktop): signal per source
// object path, Interface org.a11y.atspi.Event.Object,
// Member ChildrenChanged/StateChanged/PropertyChange/
// TextChanged, body "siiva{sv}" = (type s, detail1 i,
// detail2 i, any_data v, attributes a{sv}).
//
// Dispatch: the backend wait loop (events_linux.odin) must
// call a11y_linux_poll_dispatch(b, timeout) so both bus
// connections are polled without a thread:
//   - session bus: PropertiesChanged -> enable/disable
//   - a11y bus: method calls -> handlers above, errors
// The host registers the a11y fd with external_wait too;
// readiness wakes wait_events and the host calls
// a11y_bridge_poll_linux(b) once per batch (see README).

// a11y_linux_call invokes a method on conn with a writer
// body built by fill (nil fill = empty body), returning the
// reply body bytes (borrowed from the message pool) or nil
// on error. Used for the session-bus GetAddress/Get calls.
@(private, require_results)
a11y_linux_call :: proc(conn: ^dbus.Connection, dest, path, iface, member, sig: string, fill: proc(w: ^dbus.Writer)) -> []u8 {
	alloc := conn.allocator
	if alloc.procedure == nil {
		alloc = context.allocator
	}
	w := dbus.writer_make(alloc)
	if fill != nil {
		fill(&w)
	}
	rep, err := dbus.call_method(conn, dest, path, iface, member, sig, dbus.writer_bytes(&w), 1500)
	delete(w.buf)
	if err != nil || rep.is_error {
		return nil
	}
	return rep.message.body
}

// a11y_bridge_flush_linux raises Event.Object signals from
// the latest change list and (re)serves the tree. Call once
// per committed frame after a11y_bridge_flush, between
// frames. Also handles focus movement and window moves.
a11y_bridge_flush_linux :: proc(b: ^A11y_Bridge) {
	if b == nil || !b.enabled {
		return
	}
	st := a11y_linux_state_for(b)
	if st == nil || !st.a11y_open {
		return
	}
	ch := a11y_bridge_flush(b)
	snap := a11y_bridge_snapshot(b)
	a11y_linux_serve_tree(b, st)
	for entry in ch.entries {
		e, found := a11y_bridge_find(b, entry.id)
		kind := a11y_atspi_events_for(entry, e)
		switch kind {
		case .None:
		case .Children_Changed:
			// detail1 = child index (added) / -1 unknown,
			// any_data = the child (so); source = parent.
			parent_id := entry.parent
			det := a11y_atspi_children_detail(snap, entry.id)
			a11y_linux_emit_children(b, st, parent_id, det, entry.id, entry.kind == .Added)
		case .State_Changed:
			a11y_linux_emit_state_changed(b, st, e)
		case .Name_Changed:
			a11y_linux_emit_property(b, st, e, "name")
		case .Value_Changed:
			a11y_linux_emit_property(b, st, e, "value")
			a11y_linux_emit_value_changed(b, st, e)
		case .Text_Changed:
			a11y_linux_emit_text_changed(b, st, e)
			a11y_linux_emit_property(b, st, e, "text")
		case .Property_Changed:
			a11y_linux_emit_property(b, st, e, "")
		}
		_ = found
	}
	if ch.focus_changed {
		if ch.prev_focus != 0 {
			if pe, pok := a11y_bridge_find(b, ch.prev_focus); pok {
				a11y_linux_emit_focus(b, st, pe, false)
			}
		}
		if ch.focus != 0 {
			if fe, fok := a11y_bridge_find(b, ch.focus); fok {
				a11y_linux_emit_focus(b, st, fe, true)
			}
		}
	}
	if a11y_bridge_moved(b) {
		// Bounds-only change: re-emit state-changed on root
		// so clients re-read Component extents.
		if len(snap) > 0 {
			a11y_linux_emit_state_changed(b, st, snap[0])
		}
	}
}

// a11y_linux_emit_event sends one Event.Object signal on
// the SOURCE object's path (verified live against GTK:
// Path=/org/a11y/atspi/accessible/<n>, Interface=
// org.a11y.atspi.Event.Object, Member=<kind>,
// MESSAGE "siiva{sv}": type string, detail1, detail2,
// any_data variant, a{sv} attributes (empty here)).
@(private)
a11y_linux_emit_event :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, source_id: ui.A11y_Id, member, typ: string, detail1, detail2: i32, any_sig: string, any_val: dbus.Value) {
	alloc := b.cfg.allocator
	path := a11y_linux_node_path(st.app_path, source_id, alloc)
	w := dbus.writer_make(alloc)
	dbus.w_string(&w, typ)
	dbus.w_i32(&w, detail1)
	dbus.w_i32(&w, detail2)
	boxed := new(dbus.Value, alloc)
	boxed^ = any_val
	_ = dbus.write_value(&w, "v", dbus.Variant_Value{sig = any_sig, val = boxed})
	free(boxed, alloc)
	// trailing a{sv} (empty attributes)
	len_pos, start := dbus.w_array_begin(&w, 8)
	dbus.w_array_end(&w, len_pos, start)
	_ = dbus.send_signal(&st.a11y, "", path, ATSPI_EVENT_OBJECT_IFACE, member, "siiva{sv}", dbus.writer_bytes(&w), 0)
	delete(w.buf)
	delete(path, alloc)
}

// a11y_linux_timestamp is retained for shape parity (the
// wire carries no timestamp member in siiva{sv}).
@(private, require_results)
a11y_linux_timestamp :: proc() -> u32 {
	return 0
}

// a11y_linux_emit_children: ChildrenChanged ("add"/"remove",
// detail1 = child index, any_data (so) = child reference).
@(private)
a11y_linux_emit_children :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, parent_id: ui.A11y_Id, detail1: i32, child_id: ui.A11y_Id, added: bool) {
	if parent_id == 0 {
		return
	}
	alloc := b.cfg.allocator
	fields := make([]dbus.Value, 2, alloc)
	fields[0] = a11y_linux_bus_name(&st.a11y)
	child_path := a11y_linux_node_path(st.app_path, child_id, alloc)
	fields[1] = child_path
	a11y_linux_emit_event(b, st, parent_id, "ChildrenChanged", added ? "add" : "remove", detail1, 0, "(so)", dbus.Struct_Value{fields = fields[:]})
	delete(child_path, alloc)
	delete(fields, alloc)
}

// a11y_linux_emit_state_changed: StateChanged per bit.
@(private)
a11y_linux_emit_state_changed :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, e: ui.A11y_Node) {
	if .Focused in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "focused", 0, 1, "i", i32(1))
	}
	if .Checked in e.states || .Mixed in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "checked", 0, 1, "i", i32(1))
	}
	if .Selected in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "selected", 0, 1, "i", i32(1))
	}
	if .Expanded in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "expanded", 0, 1, "i", i32(1))
	}
	if .Disabled in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "enabled", 0, 0, "i", i32(0))
	}
	if .Pressed in e.states {
		a11y_linux_emit_event(b, st, e.id, "StateChanged", "pressed", 0, 1, "i", i32(1))
	}
}

// a11y_linux_emit_property: PropertyChange (name/text/...).
@(private)
a11y_linux_emit_property :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, e: ui.A11y_Node, name: string) {
	a11y_linux_emit_event(b, st, e.id, "PropertyChange", name, 0, 0, "i", i32(0))
}

// a11y_linux_emit_value_changed: ValueChanged (AT-SPI has
// no dedicated member; clients re-read via Value interface.
// Emitted as PropertyChange "value" for parity).
@(private)
a11y_linux_emit_value_changed :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, e: ui.A11y_Node) {
	a11y_linux_emit_event(b, st, e.id, "PropertyChange", "value", 0, 0, "d", f64(e.value_num))
}

// a11y_linux_emit_text_changed: TextChanged (insert/delete
// via detail1 0=insert).
@(private)
a11y_linux_emit_text_changed :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, e: ui.A11y_Node) {
	a11y_linux_emit_event(b, st, e.id, "TextChanged", "insert", 0, 0, "s", e.value_text)
}

// a11y_linux_emit_focus: StateChanged focused on/off.
@(private)
a11y_linux_emit_focus :: proc(b: ^A11y_Bridge, st: ^A11y_Linux_State, e: ui.A11y_Node, gained: bool) {
	a11y_linux_emit_event(b, st, e.id, "StateChanged", "focused", 0, gained ? i32(1) : i32(0), "i", gained ? i32(1) : i32(0))
}

// a11y_bridge_poll_linux drains both bus connections once
// (non-blocking): session status changes enable/disable the
// snapshot; a11y method calls are answered by the handlers.
// Call after wait_events returns (the host registers both
// fds as external waits, or tags TAG_A11Y_BUS in the
// backend epoll - see README wiring note).
a11y_bridge_poll_linux :: proc(b: ^A11y_Bridge) {
	st := a11y_linux_state_for(b)
	if st == nil {
		return
	}
	if st.session_open {
		_, _ = dbus.poll_read(&st.session)
		// PropertiesChanged signals: read IsEnabled again
		// (cheap, authoritative) and toggle the snapshot.
		_ = dbus.dispatch_pending(&st.session)
		now_on := a11y_linux_read_status(st)
		if now_on && !st.last_seen_status {
			st.last_seen_status = true
			_ = a11y_linux_on_screen_reader(b, st)
		} else if !now_on && st.last_seen_status {
			st.last_seen_status = false
			a11y_bridge_disable(b)
		}
	}
	if st.a11y_open {
		_, _ = dbus.poll_read(&st.a11y)
		_ = dbus.dispatch_pending(&st.a11y)
	}
}

// a11y_linux_status_changed parses a PropertiesChanged
// signal body for IsEnabled (used by the signal handler
// path when the host routes signals itself).
@(private, require_results)
a11y_linux_status_changed :: proc(body: []u8) -> (enabled: bool, seen: bool) {
	r := dbus.reader_make(body)
	iface := dbus.r_string(&r)
	if !r.ok || iface != "org.a11y.Status" {
		return false, false
	}
	// a{sv}: read the dict; look for IsEnabled=b.
	_ = dbus.r_u32(&r) // array byte length (advisory)
	// Entries are structs {s v}; iterate to end conservatively.
	for r.pos < len(r.buf) {
		if !dbus.r_align(&r, 8) || !r.ok {
			break
		}
		name := dbus.r_string(&r)
		if !r.ok {
			break
		}
		if name == "IsEnabled" {
			_ = dbus.r_signature(&r)
			return dbus.r_bool(&r), true
		}
		if !dbus.skip_variant(&r) {
			break
		}
	}
	return false, false
}

