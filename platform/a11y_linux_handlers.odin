#+build linux
package platform

import "core:strings"
import ui "onaz:ui"
import dbus "onaz:platform/linux/dbus"

// AT-SPI method handlers (M3): one Object_Handler per
// interface, all answered from the-latest snapshot by
// object-path -> node-id decoding. The dbus server routes
// method calls here (dispatch_pending in the linux wait);
// bodies are built with the wire writer and replied with
// reply_to. Handlers never block: every answer is a pure
// snapshot read or a ui.a11y_invoke between frames (the
// wait loop only dispatches between frames).

// a11y_atspi_id_of_path decodes the node id from an object
// path suffix /node/<id> (0 when malformed).
@(require_results)
a11y_atspi_id_of_path :: proc(path: string) -> ui.A11y_Id {
	slash := strings.last_index_byte(path, '/')
	if slash < 0 || slash + 1 >= len(path) {
		return 0
	}
	tail := path[slash + 1:]
	v: u64 = 0
	for ch in transmute([]u8)tail {
		if ch < '0' || ch > '9' {
			return 0
		}
		v = v * 10 + u64(ch - '0')
	}
	return ui.A11y_Id(v)
}

// a11y_atspi_node resolves a message path to its snapshot
// entry (false when stale).
@(private, require_results)
a11y_atspi_node :: proc(b: ^A11y_Bridge, msg: ^dbus.Message) -> (ui.A11y_Node, bool) {
	if b == nil || msg.path == nil {
		return {}, false
	}
	id := a11y_atspi_id_of_path(msg.path.?)
	if id == 0 {
		return {}, false
	}
	return a11y_bridge_find(b, id)
}

// a11y_atspi_msg_str reads a Maybe-string header field.
@(private, require_results)
a11y_atspi_msg_str :: proc(m: Maybe(string)) -> string {
	return m.? if m != nil else ""
}

// a11y_atspi_reply writes body with sig and returns true.
@(private, require_results)
a11y_atspi_reply :: proc(conn: ^dbus.Connection, msg: ^dbus.Message, sig: string, w: ^dbus.Writer) -> bool {
	_ = dbus.reply_to(conn, msg, sig, dbus.writer_bytes(w))
	return true
}

// a11y_atspi_error replies an error and returns true.
@(private, require_results)
a11y_atspi_error :: proc(conn: ^dbus.Connection, msg: ^dbus.Message, name, text: string) -> bool {
	_ = dbus.send_error_reply(conn, msg, name, text)
	return true
}

// ---- Accessible --------------------------------------------

a11y_atspi_accessible_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale accessible object")
	}
	switch member {
	case "GetChildren", "GetChildAtIndex", "GetParent", "GetApplication":
		return a11y_atspi_accessible_tree(b, conn, msg, e, member)
	case "GetIndexInParent":
		return a11y_atspi_reply_i32(conn, msg, i32(a11y_child_index(a11y_bridge_snapshot(b), e.id)))
	case "GetRole":
		return a11y_atspi_reply_u32(conn, msg, u32(a11y_atspi_role(e.role)))
	case "GetState":
		return a11y_atspi_accessible_state(b, conn, msg, e)
	case "GetName":
		return a11y_atspi_reply_string(conn, msg, e.name)
	case "GetDescription":
		return a11y_atspi_reply_string(conn, msg, e.description)
	case "GetLocalizedRoleName":
		return a11y_atspi_reply_string(conn, msg, ui.a11y_role_name(e.role))
	case "GetAttributes":
		return a11y_atspi_accessible_attrs(b, conn, msg)
	case "GetNChildren", "GetChildCount":
		return a11y_atspi_reply_u32(conn, msg, u32(max(e.child_count, 0)))
	case:
		return false
	}
}

// a11y_atspi_accessible_tree answers the (so)-returning
// Accessible queries (children/parent/application).
@(private, require_results)
a11y_atspi_accessible_tree :: proc(b: ^A11y_Bridge, conn: ^dbus.Connection, msg: ^dbus.Message, e: ui.A11y_Node, member: string) -> bool {
	st := a11y_linux_state_for(b)
	alloc := b.cfg.allocator
	switch member {
	case "GetChildren":
		snap := a11y_bridge_snapshot(b)
		kids: [128]ui.A11y_Id
		n := a11y_children(snap, e.id, kids[:])
		w := dbus.writer_make(alloc)
		len_pos, start := dbus.w_array_begin(&w, 8)
		for i in 0..<n {
			dbus.w_align(&w, 8)
			dbus.w_string(&w, a11y_linux_bus_name(conn))
			kp := a11y_linux_node_path(st.app_path, kids[i], alloc)
			dbus.w_string(&w, kp)
			delete(kp, alloc)
		}
		dbus.w_array_end(&w, len_pos, start)
		handled := a11y_atspi_reply(conn, msg, "a(so)", &w)
		delete(w.buf)
		return handled
	case "GetChildAtIndex":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		snap := a11y_bridge_snapshot(b)
		child_id, found := a11y_child_at(snap, e.id, int(idx))
		w := dbus.writer_make(alloc)
		dbus.w_align(&w, 8)
		dbus.w_string(&w, a11y_linux_bus_name(conn))
		if found {
			p := a11y_linux_node_path(st.app_path, child_id, alloc)
			dbus.w_string(&w, p)
			delete(p, alloc)
		} else {
			dbus.w_string(&w, st.app_path)
		}
		handled := a11y_atspi_reply(conn, msg, "(so)", &w)
		delete(w.buf)
		return handled
	case "GetParent":
		w := dbus.writer_make(alloc)
		dbus.w_align(&w, 8)
		dbus.w_string(&w, a11y_linux_bus_name(conn))
		if e.parent != 0 {
			p := a11y_linux_node_path(st.app_path, e.parent, alloc)
			dbus.w_string(&w, p)
			delete(p, alloc)
		} else {
			dbus.w_string(&w, st.app_path)
		}
		handled := a11y_atspi_reply(conn, msg, "(so)", &w)
		delete(w.buf)
		return handled
	case "GetApplication":
		w := dbus.writer_make(alloc)
		dbus.w_align(&w, 8)
		dbus.w_string(&w, a11y_linux_bus_name(conn))
		dbus.w_string(&w, st.app_path)
		handled := a11y_atspi_reply(conn, msg, "(so)", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// a11y_atspi_accessible_state answers GetState (au).
@(private, require_results)
a11y_atspi_accessible_state :: proc(b: ^A11y_Bridge, conn: ^dbus.Connection, msg: ^dbus.Message, e: ui.A11y_Node) -> bool {
	_ = b
	states: [32]i32
	n := a11y_atspi_states(e, states[:])
	w := dbus.writer_make(b.cfg.allocator)
	len_pos, start := dbus.w_array_begin(&w, 4)
	for i in 0..<n {
		dbus.w_u32(&w, u32(states[i]))
	}
	dbus.w_array_end(&w, len_pos, start)
	handled := a11y_atspi_reply(conn, msg, "au", &w)
	delete(w.buf)
	return handled
}

// a11y_atspi_accessible_attrs answers GetAttributes (empty).
@(private, require_results)
a11y_atspi_accessible_attrs :: proc(b: ^A11y_Bridge, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	w := dbus.writer_make(b.cfg.allocator)
	len_pos, start := dbus.w_array_begin(&w, 8)
	dbus.w_array_end(&w, len_pos, start)
	handled := a11y_atspi_reply(conn, msg, "a{ss}", &w)
	delete(w.buf)
	return handled
}

@(private, require_results)
a11y_atspi_reply_i32 :: proc(conn: ^dbus.Connection, msg: ^dbus.Message, v: i32) -> bool {
	w := dbus.writer_make(conn.allocator)
	dbus.w_i32(&w, v)
	handled := a11y_atspi_reply(conn, msg, "i", &w)
	delete(w.buf)
	return handled
}

@(private, require_results)
a11y_atspi_reply_u32 :: proc(conn: ^dbus.Connection, msg: ^dbus.Message, v: u32) -> bool {
	w := dbus.writer_make(conn.allocator)
	dbus.w_u32(&w, v)
	handled := a11y_atspi_reply(conn, msg, "u", &w)
	delete(w.buf)
	return handled
}

@(private, require_results)
a11y_atspi_reply_string :: proc(conn: ^dbus.Connection, msg: ^dbus.Message, v: string) -> bool {
	w := dbus.writer_make(conn.allocator)
	dbus.w_string(&w, v)
	handled := a11y_atspi_reply(conn, msg, "s", &w)
	delete(w.buf)
	return handled
}

// a11y_linux_bus_name returns the a11y-bus unique name of
// the serving connection (reference to a (so) element).
@(private, require_results)
a11y_linux_bus_name :: proc(conn: ^dbus.Connection) -> string {
	if conn == nil {
		return ""
	}
	return conn.unique_name
}

// ---- Component ---------------------------------------------

a11y_atspi_component_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale component object")
	}
	alloc := b.cfg.allocator
	x, y, wpx, hpx := a11y_node_abs_bounds(b, e)
	switch member {
	case "GetPosition":
		r := dbus.reader_make(msg.body)
		coord_type := dbus.r_u32(&r)
		_ = coord_type
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(x))
		dbus.w_i32(&w, i32(y))
		handled := a11y_atspi_reply(conn, msg, "ii", &w)
		delete(w.buf)
		return handled
	case "GetSize":
		r := dbus.reader_make(msg.body)
		_ = dbus.r_u32(&r)
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(wpx))
		dbus.w_i32(&w, i32(hpx))
		handled := a11y_atspi_reply(conn, msg, "ii", &w)
		delete(w.buf)
		return handled
	case "GetExtents":
		r := dbus.reader_make(msg.body)
		_ = dbus.r_u32(&r)
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(x))
		dbus.w_i32(&w, i32(y))
		dbus.w_i32(&w, i32(wpx))
		dbus.w_i32(&w, i32(hpx))
		handled := a11y_atspi_reply(conn, msg, "iiii", &w)
		delete(w.buf)
		return handled
	case "GetLayer":
		w := dbus.writer_make(alloc)
		dbus.w_u32(&w, 1) // ATSPI_LAYER_WIDGET? 1 = WINDOW layer in spec (0 unknown)
		handled := a11y_atspi_reply(conn, msg, "u", &w)
		delete(w.buf)
		return handled
	case "GetAlpha":
		w := dbus.writer_make(alloc)
		dbus.w_f64(&w, 1.0)
		handled := a11y_atspi_reply(conn, msg, "d", &w)
		delete(w.buf)
		return handled
	case "Contains":
		r := dbus.reader_make(msg.body)
		px := dbus.r_i32(&r)
		py := dbus.r_i32(&r)
		_ = dbus.r_u32(&r)
		inside := i64(px) >= x && i64(px) < x + wpx && i64(py) >= y && i64(py) < y + hpx
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, inside)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case "GrabFocus":
		ok2, _ := a11y_bridge_invoke(b, e.id, .Focus)
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, ok2)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// ---- Action --------------------------------------------------

a11y_atspi_action_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale action object")
	}
	alloc := b.cfg.allocator
	switch member {
	case "GetActionName":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		names: [4]string
		n := a11y_atspi_action_names(e, names[:])
		w := dbus.writer_make(alloc)
		if idx >= 0 && int(idx) < n {
			dbus.w_string(&w, names[idx])
		} else {
			dbus.w_string(&w, "")
		}
		handled := a11y_atspi_reply(conn, msg, "s", &w)
		delete(w.buf)
		return handled
	case "GetActionDescription":
		w := dbus.writer_make(alloc)
		dbus.w_string(&w, "")
		handled := a11y_atspi_reply(conn, msg, "s", &w)
		delete(w.buf)
		return handled
	case "GetKeyBinding":
		w := dbus.writer_make(alloc)
		dbus.w_string(&w, "")
		handled := a11y_atspi_reply(conn, msg, "s", &w)
		delete(w.buf)
		return handled
	case "GetNActions":
		names: [4]string
		n := a11y_atspi_action_names(e, names[:])
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(n))
		handled := a11y_atspi_reply(conn, msg, "i", &w)
		delete(w.buf)
		return handled
	case "DoAction":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		names: [4]string
		n := a11y_atspi_action_names(e, names[:])
		done := false
		if idx >= 0 && int(idx) < n {
			switch names[idx] {
			case "click":
				done, _ = a11y_bridge_invoke(b, e.id, .Press)
			case "toggle":
				done, _ = a11y_bridge_invoke(b, e.id, .Toggle)
			case "expand":
				done, _ = a11y_bridge_invoke(b, e.id, .Expand)
			case "setValue":
				done, _ = a11y_bridge_invoke(b, e.id, .Set_Value, e.value_text, e.value_num)
			case:
			}
		}
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, done)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// ---- Value ---------------------------------------------------

a11y_atspi_value_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale value object")
	}
	alloc := b.cfg.allocator
	switch member {
	case "GetCurrentValue":
		w := dbus.writer_make(alloc)
		dbus.w_f64(&w, f64(e.value_num))
		handled := a11y_atspi_reply(conn, msg, "d", &w)
		delete(w.buf)
		return handled
	case "GetMinimumValue":
		w := dbus.writer_make(alloc)
		dbus.w_f64(&w, f64(e.min_val))
		handled := a11y_atspi_reply(conn, msg, "d", &w)
		delete(w.buf)
		return handled
	case "GetMaximumValue":
		w := dbus.writer_make(alloc)
		dbus.w_f64(&w, f64(e.max_val))
		handled := a11y_atspi_reply(conn, msg, "d", &w)
		delete(w.buf)
		return handled
	case "GetMinimumIncrement":
		w := dbus.writer_make(alloc)
		dbus.w_f64(&w, f64(e.step_val))
		handled := a11y_atspi_reply(conn, msg, "d", &w)
		delete(w.buf)
		return handled
	case "SetCurrentValue":
		r := dbus.reader_make(msg.body)
		v := dbus.r_f64(&r)
		done, _ := a11y_bridge_invoke(b, e.id, .Set_Value, "", f32(v))
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, done)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// ---- Text ----------------------------------------------------

a11y_atspi_text_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale text object")
	}
	alloc := b.cfg.allocator
	text := e.value_text
	switch member {
	case "GetText":
		r := dbus.reader_make(msg.body)
		start := dbus.r_i32(&r)
		end := dbus.r_i32(&r)
		s := a11y_text_slice(text, int(start), int(end))
		w := dbus.writer_make(alloc)
		dbus.w_string(&w, s)
		handled := a11y_atspi_reply(conn, msg, "s", &w)
		delete(w.buf)
		return handled
	case "GetCharacterAtOffset":
		r := dbus.reader_make(msg.body)
		off := dbus.r_i32(&r)
		s := a11y_text_char(text, int(off))
		w := dbus.writer_make(alloc)
		dbus.w_string(&w, s)
		handled := a11y_atspi_reply(conn, msg, "s", &w)
		delete(w.buf)
		return handled
	case "GetCharacterCount":
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(a11y_text_len(text)))
		handled := a11y_atspi_reply(conn, msg, "i", &w)
		delete(w.buf)
		return handled
	case "GetSelection":
		r := dbus.reader_make(msg.body)
		_ = dbus.r_i32(&r)
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, 0)
		dbus.w_i32(&w, 0)
		handled := a11y_atspi_reply(conn, msg, "ii", &w)
		delete(w.buf)
		return handled
	case "SetTextContents":
		r := dbus.reader_make(msg.body)
		s := dbus.r_string(&r)
		_, _ = a11y_bridge_invoke(b, e.id, .Set_Value, s, 0)
		ew := dbus.writer_make(alloc)
		handled := a11y_atspi_reply(conn, msg, "", &ew)
		delete(ew.buf)
		return handled
	case "GetCaretOffset":
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, 0)
		handled := a11y_atspi_reply(conn, msg, "i", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// ---- Selection -----------------------------------------------

a11y_atspi_selection_handler :: proc(user: rawptr, conn: ^dbus.Connection, msg: ^dbus.Message) -> bool {
	b := cast(^A11y_Bridge)user
	e, ok := a11y_atspi_node(b, msg)
	member := a11y_atspi_msg_str(msg.member)
	if !ok {
		return a11y_atspi_error(conn, msg, dbus.ERR_FAILED, "stale selection object")
	}
	st := a11y_linux_state_for(b)
	alloc := b.cfg.allocator
	switch member {
	case "GetNSelectedChildren":
		snap := a11y_bridge_snapshot(b)
		n := 0
		for c in snap {
			if c.parent == e.id && .Selected in c.states {
				n += 1
			}
		}
		w := dbus.writer_make(alloc)
		dbus.w_i32(&w, i32(n))
		handled := a11y_atspi_reply(conn, msg, "i", &w)
		delete(w.buf)
		return handled
	case "GetSelectedChild":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		snap := a11y_bridge_snapshot(b)
		found_id: ui.A11y_Id = 0
		seen := 0
		for c in snap {
			if c.parent == e.id && .Selected in c.states {
				if seen == int(idx) {
					found_id = c.id
					break
				}
				seen += 1
			}
		}
		w := dbus.writer_make(alloc)
		dbus.w_align(&w, 8)
		dbus.w_string(&w, a11y_linux_bus_name(conn))
		if found_id != 0 {
			p := a11y_linux_node_path(st.app_path, found_id, alloc)
			dbus.w_string(&w, p)
			delete(p, alloc)
		} else {
			dbus.w_string(&w, st.app_path)
		}
		handled := a11y_atspi_reply(conn, msg, "(so)", &w)
		delete(w.buf)
		return handled
	case "SelectChild":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		snap := a11y_bridge_snapshot(b)
		child_id, found := a11y_child_at(snap, e.id, int(idx))
		done := false
		if found {
			done, _ = a11y_bridge_invoke(b, child_id, .Press)
			if !done {
				child_entry, cok := a11y_bridge_find(b, child_id)
				if cok {
					done, _ = a11y_bridge_invoke(b, child_id, .Set_Value, child_entry.value_text, child_entry.value_num)
				}
			}
		}
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, done)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case "ClearSelection":
		ew := dbus.writer_make(alloc)
		handled := a11y_atspi_reply(conn, msg, "", &ew)
		delete(ew.buf)
		return handled
	case "IsSelectedChild":
		r := dbus.reader_make(msg.body)
		idx := dbus.r_i32(&r)
		snap := a11y_bridge_snapshot(b)
		child_id, found := a11y_child_at(snap, e.id, int(idx))
		sel := false
		if found {
			if ce, cok := a11y_bridge_find(b, child_id); cok {
				sel = .Selected in ce.states
			}
		}
		w := dbus.writer_make(alloc)
		dbus.w_bool(&w, sel)
		handled := a11y_atspi_reply(conn, msg, "b", &w)
		delete(w.buf)
		return handled
	case:
		return false
	}
}

// ---- text helpers (byte offsets; AT-SPI uses character
// offsets - for UTF-8 the bridge reports byte slices that
// land on rune boundaries, the common Orca expectation) ---

@(private, require_results)
a11y_text_len :: proc(s: string) -> int {
	n := 0
	for i := 0; i < len(s); {
		n += 1
		i += a11y_utf8_step(s[i:])
	}
	return n
}

@(private, require_results)
a11y_utf8_step :: proc(s: string) -> int {
	if len(s) == 0 {
		return 0
	}
	c := s[0]
	if c < 0x80 {
		return 1
	}
	if c < 0xC0 {
		return 1
	}
	if c < 0xE0 {
		return 2 if len(s) >= 2 else 1
	}
	if c < 0xF0 {
		return 3 if len(s) >= 3 else 1
	}
	return 4 if len(s) >= 4 else 1
}

@(private, require_results)
a11y_text_slice :: proc(s: string, start_in, end_in: int) -> string {
	start := start_in
	end := end_in
	if start < 0 {
		start = 0
	}
	if end < 0 || end > a11y_text_len(s) {
		end = a11y_text_len(s)
	}
	if end <= start {
		return ""
	}
	// Convert character offsets to byte offsets.
	bstart, bend := 0, len(s)
	ci := 0
	bi := 0
	for bi < len(s) {
		if ci == start {
			bstart = bi
		}
		if ci == end {
			bend = bi
			break
		}
		bi += a11y_utf8_step(s[bi:])
		ci += 1
	}
	if ci == end && bend == len(s) {
		bend = len(s)
	}
	if bstart > bend {
		return ""
	}
	return s[bstart:bend]
}

@(private, require_results)
a11y_text_char :: proc(s: string, off: int) -> string {
	return a11y_text_slice(s, off, off + 1)
}
