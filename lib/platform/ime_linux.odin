package platform

import "onaz:platform/linux/wayland"

// IME via zwp_text_input_v3 (A6): one text-input object per seat,
// enabled on the window that has text focus when the app asked
// for it with window_set_text_input. Client state is
// double-buffered in the protocol: enable/disable and
// set_cursor_rectangle stage pending state and commit applies
// it, so every state change here ends in a commit request and
// the commit count is tracked for done serials. Compositor
// events (preedit_string, commit_string, delete_surrounding_text)
// are also double-buffered: they stage pending state here and
// are applied to the contract on the done event, in protocol
// order (clear old preedit, delete, insert commit, insert new
// preedit). A done whose serial differs from our commit count is
// still applied as normal (the protocol requires applying; only
// client state changes are held back), and the mismatch is
// counted. Surrounding text is never sent: the contract gives
// the backend no surrounding-text/cursor API to send from, and
// the protocol makes it optional (initial state = unsupported).
//
// Contract gap: delete_surrounding_text has no event in the A1
// contract (no delete variant exists, and adding one would break
// exhaustive event switches in consumers). Pending deletions are
// therefore dropped on done and counted in ti_dropped_deletes /
// ti_dropped_bytes for tests and debugging. This is reported to
// the boss in the worker report, not invented around.
//
// While IME is enabled on a window, plain xkb typing for that
// window emits Key without text and no Text_Input (the contract
// states text arrives as Ime_Commit while IME is active); see
// emit_key in input_linux.odin.

IME_TEXT_CAP :: 1024

@(private)
build_cursor_rectangle_message :: proc(m: ^wayland.Message, text_input: u32, x, y, w, h: i32) {
	wayland.message_begin(m, text_input, wayland.ZWP_TEXT_INPUT_V3_REQUEST_SET_CURSOR_RECTANGLE)
	wayland.put_int(m, x)
	wayland.put_int(m, y)
	wayland.put_int(m, w)
	wayland.put_int(m, h)
}

// ime_rect_logical converts the stored physical-pixel IME area
// to surface-local logical coordinates (the space
// set_cursor_rectangle uses), with checked i64 math. A bogus
// scale falls back to 120 (1x), matching pixel_for_fixed.
ime_rect_logical :: proc(rect: Rect, scale120: u32) -> Rect {
	scale: i64 = 120
	if scale120 > 0 && scale120 <= 120 * 16 {
		scale = i64(scale120)
	}
	conv :: proc "contextless" (v: i32, scale: i64) -> i32 {
		num := i64(v) * 120
		if num >= 0 {
			return i32((num + scale / 2) / scale)
		}
		return -i32(((-num) + scale / 2) / scale)
	}
	return {conv(rect.x, scale), conv(rect.y, scale), conv(rect.w, scale), conv(rect.h, scale)}
}

@(private)
reset_ti_pending :: proc(b: ^Linux_Backend) {
	b.ti_preedit_len = 0
	b.ti_preedit_pending = false
	b.ti_preedit_cb = 0
	b.ti_preedit_ce = 0
	b.ti_commit_len = 0
	b.ti_delete_before = 0
	b.ti_delete_after = 0
	b.ti_applied_preedit = false
}

// ensure_text_input creates the per-seat text-input object on
// first use. False when the manager was never bound or the
// create request could not be sent.
@(private, require_results)
ensure_text_input :: proc(b: ^Linux_Backend) -> bool {
	if b.text_input != 0 {
		return true
	}
	if b.text_input_manager == 0 || b.seat == 0 {
		return false
	}
	id, ok := create_child(b, b.text_input_manager, wayland.ZWP_TEXT_INPUT_MANAGER_V3_REQUEST_GET_TEXT_INPUT, b.seat, true)
	if !ok {
		return false
	}
	b.text_input = id
	b.ti_commit_count = 0
	return true
}

// ime_send_commit issues one commit request, applying the staged
// enable/cursor-rectangle state. The count is the serial the
// compositor echoes in done events.
@(private, require_results)
ime_send_commit :: proc(b: ^Linux_Backend) -> bool {
	if b.text_input == 0 {
		return false
	}
	if !request_empty(b, b.text_input, wayland.ZWP_TEXT_INPUT_V3_REQUEST_COMMIT) {
		return false
	}
	b.ti_commit_count += 1
	return true
}

// ime_send_cursor_rectangle stages the window's IME area (when
// set) as the text-input cursor rectangle. An empty area sends
// nothing: the protocol treats committed empty values as
// "unsupported", after which real values may be ignored.
@(private, require_results)
ime_send_cursor_rectangle :: proc(b: ^Linux_Backend, idx: int) -> bool {
	w := &b.windows[idx]
	if w.ime_rect.w <= 0 || w.ime_rect.h <= 0 {
		return true
	}
	logical := ime_rect_logical(w.ime_rect, w.scale)
	m: wayland.Message
	build_cursor_rectangle_message(&m, b.text_input, logical.x, logical.y, logical.w, logical.h)
	return wayland.send(&b.conn, &m) == nil
}

// ime_enable_window enables text input for one window (the
// keyboard/text-focus owner): disable any other window first
// (the protocol allows one enabled text input per seat), stage
// enable plus the cursor rectangle, then commit and flush.
@(private, require_results)
ime_enable_window :: proc(b: ^Linux_Backend, idx: int) -> bool {
	if idx < 0 || idx >= MAX_WINDOWS || !b.windows[idx].occupied {
		return false
	}
	if b.windows[idx].ime_active && b.ti_window == idx {
		return true
	}
	if !ensure_text_input(b) {
		return false
	}
	if b.ti_window >= 0 && b.ti_window != idx && b.windows[b.ti_window].ime_active {
		if !ime_disable_window(b, b.ti_window) {
			return false
		}
	}
	reset_ti_pending(b)
	if !request_empty(b, b.text_input, wayland.ZWP_TEXT_INPUT_V3_REQUEST_ENABLE) {
		return false
	}
	b.windows[idx].ime_active = true
	b.ti_window = idx
	if !ime_send_cursor_rectangle(b, idx) {
		return false
	}
	if !ime_send_commit(b) {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

// ime_disable_window disables text input for one window: stage
// disable, commit, flush, and drop its IME state. Safe to call
// when the window is not the active one (a no-op then).
@(private, require_results)
ime_disable_window :: proc(b: ^Linux_Backend, idx: int) -> bool {
	if idx < 0 || idx >= MAX_WINDOWS {
		return true
	}
	w := &b.windows[idx]
	if !w.ime_active {
		return true
	}
	w.ime_active = false
	if b.ti_window == idx {
		b.ti_window = -1
	}
	reset_ti_pending(b)
	if b.text_input == 0 {
		return true
	}
	if !request_empty(b, b.text_input, wayland.ZWP_TEXT_INPUT_V3_REQUEST_DISABLE) {
		return false
	}
	if !ime_send_commit(b) {
		return false
	}
	return wayland.flush(&b.conn) == nil
}

// ime_apply_done applies the staged preedit/commit/delete state
// for one done event, in protocol order, emitting contract
// events for the text-input-focus window. See the file header
// for the delete_surrounding_text contract gap.
@(private)
ime_apply_done :: proc(b: ^Linux_Backend, serial: u32) {
	if serial != b.ti_commit_count {
		b.ti_serial_mismatches += 1
	}
	b.ti_last_done_serial = serial
	idx := b.ti_window
	has_commit := b.ti_commit_len > 0
	has_delete := b.ti_delete_before > 0 || b.ti_delete_after > 0
	if idx < 0 || idx >= MAX_WINDOWS || !b.windows[idx].occupied {
		reset_ti_pending(b)
		return
	}
	w := &b.windows[idx]
	if b.ti_applied_preedit && (has_commit || has_delete || !b.ti_preedit_pending) {
		_ = queue_push_ime_preedit(b, w.handle, "", -1, -1)
		b.ti_applied_preedit = false
	}
	if has_delete {
		b.ti_dropped_deletes += 1
		b.ti_dropped_bytes += int(min(b.ti_delete_before, u32(max(i32)))) + int(min(b.ti_delete_after, u32(max(i32))))
	}
	if has_commit {
		_ = queue_push_ime_commit(b, w.handle, string(b.ti_commit_buf[:b.ti_commit_len]))
	}
	if b.ti_preedit_pending {
		_ = queue_push_ime_preedit(b, w.handle, string(b.ti_preedit_buf[:b.ti_preedit_len]), b.ti_preedit_cb, b.ti_preedit_ce)
		b.ti_applied_preedit = true
	}
	b.ti_preedit_len = 0
	b.ti_preedit_pending = false
	b.ti_commit_len = 0
	b.ti_delete_before = 0
	b.ti_delete_after = 0
}

// ime_event handles one zwp_text_input_v3 wire event. The caller
// has matched ev.object to the text-input object.
@(private, require_results)
ime_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_ENTER:
		surface_obj, ok := arg_object(ev)
		if !ok {
			return false
		}
		idx := window_idx_for_surface(b, surface_obj)
		if idx < 0 {
			return true
		}
		reset_ti_pending(b)
		b.ti_window = idx
		w := &b.windows[idx]
		if w.want_text_input && b.keyboard_focus == idx && !w.ime_active {
			return ime_enable_window(b, idx)
		}
		return true
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_LEAVE:
		surface_obj, ok := arg_object(ev)
		if !ok {
			return false
		}
		idx := window_idx_for_surface(b, surface_obj)
		if idx >= 0 {
			b.windows[idx].ime_active = false
			if b.ti_window == idx {
				b.ti_window = -1
			}
		}
		reset_ti_pending(b)
		return true
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_PREEDIT_STRING:
		text, rerr := wayland.read_string(&ev.args)
		cb, ok2 := arg_int(ev)
		ce, ok3 := arg_int(ev)
		if rerr != .None || !ok2 || !ok3 {
			return false
		}
		n := min(len(text), IME_TEXT_CAP)
		copy(b.ti_preedit_buf[:], transmute([]byte)text[:n])
		b.ti_preedit_len = n
		b.ti_preedit_cb = cb
		b.ti_preedit_ce = ce
		b.ti_preedit_pending = true
		return true
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_COMMIT_STRING:
		text, rerr := wayland.read_string(&ev.args)
		if rerr != .None {
			return false
		}
		room := IME_TEXT_CAP - b.ti_commit_len
		n := min(len(text), room)
		if n > 0 {
			copy(b.ti_commit_buf[b.ti_commit_len:], transmute([]byte)text[:n])
			b.ti_commit_len += n
		}
		return true
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_DELETE_SURROUNDING_TEXT:
		before, ok1 := arg_uint(ev)
		after, ok2 := arg_uint(ev)
		if !ok1 || !ok2 {
			return false
		}
		b.ti_delete_before = sat_add_u32(b.ti_delete_before, before)
		b.ti_delete_after = sat_add_u32(b.ti_delete_after, after)
		return true
	case wayland.ZWP_TEXT_INPUT_V3_EVENT_DONE:
		serial, ok := arg_uint(ev)
		if !ok {
			return false
		}
		ime_apply_done(b, serial)
		return true
	case:
		// ACTION/LANGUAGE/PREEDIT_HINT (version 2) are not
		// bound here; anything else is ignored, not fatal.
		return true
	}
}

@(private, require_results)
sat_add_u32 :: proc(a: u32, c: u32) -> u32 {
	if max(u32) - a < c {
		return max(u32)
	}
	return a + c
}

// window_set_text_input records whether the window wants IME
// (text-input-v3) while it holds text focus, and applies the
// change now when it does: enabling sends enable + cursor
// rectangle + commit on the seat text-input object, disabling
// sends disable + commit. Unsupported when the compositor
// offered no text-input manager. While enabled, typed text for
// this window arrives as Ime_Preedit/Ime_Commit instead of
// Text_Input. There is no contract proc for surrounding text,
// so none is sent.
@(require_results)
window_set_text_input :: proc(p: ^Platform, h: Window_Handle, enabled: bool) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	if enabled && b.text_input_manager == 0 {
		return Platform_Error.Unsupported
	}
	b.windows[idx].want_text_input = enabled
	if enabled {
		if b.keyboard_focus == idx {
			if !ime_enable_window(b, idx) {
				return Platform_Error.Os_Failed
			}
		}
		return nil
	}
	if b.windows[idx].ime_active {
		if !ime_disable_window(b, idx) {
			return Platform_Error.Os_Failed
		}
	}
	return nil
}