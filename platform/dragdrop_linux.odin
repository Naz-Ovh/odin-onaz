package platform

import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Drag-and-drop receive path (A3): wl_data_device enter/
// motion/leave/drop and wl_data_offer/wl_data_source event
// handling on top of the clipboard core in
// clipboard_linux.odin. Enter/motion map to Pointer_Move
// and leave to Pointer_Leave (the contract has no
// drag-hover event); drop reads text/uri-list through the
// bounded receive in clipboard_linux.odin and queues
// File_Drop with decoded file:// paths.

// queue_push_file_drop parses data as a URI list straight
// into the next queue entry's bounded path storage and
// queues File_Drop for win_idx at (x, y). False (nothing
// queued) on a full queue or any parse failure.
@(private, require_results)
queue_push_file_drop :: proc(b: ^Linux_Backend, win_idx: int, data: []u8, x: i32, y: i32) -> bool {
	if win_idx < 0 || win_idx >= MAX_WINDOWS || b.queue_count >= QUEUE_CAP {
		return false
	}
	slot := -1
	for cand in 0 ..< len(b.drop_slots) {
		busy := false
		for qi in 0 ..< b.queue_count {
			queued := &b.queue[(b.queue_head + qi) % QUEUE_CAP]
			if queued.path_count > 0 && queued.drop_slot == cand {
				busy = true
				break
			}
		}
		if !busy {
			slot = cand
			break
		}
	}
	if slot < 0 {
		return false
	}
	idx := (b.queue_head + b.queue_count) % QUEUE_CAP
	entry := &b.queue[idx]
	storage := &b.drop_slots[slot]
	count, _, ok := parse_uri_list(data, storage.bytes[:], storage.paths[:])
	if !ok || count == 0 {
		return false
	}
	entry.path_count = count
	entry.drop_slot = slot
	entry.text_len = 0
	entry.ev = Event(File_Drop{window = b.windows[win_idx].handle, x = x, y = y, paths = storage.paths[:count]})
	b.queue_count += 1
	return true
}

// handle_drop_receive reads text/uri-list from the drop
// offer, queues File_Drop, then finishes and destroys the
// offer as the protocol requires after a drop.
@(private)
handle_drop_receive :: proc(b: ^Linux_Backend) {
	offer_idx := offer_find(b, b.drop_offer)
	win_idx := b.drop_window
	x, y: i32 = 0, 0
	if win_idx >= 0 && win_idx < MAX_WINDOWS {
		x = b.windows[win_idx].pointer_x
		y = b.windows[win_idx].pointer_y
	}
	if offer_idx >= 0 && offer_has_mime(&b.offers[offer_idx], CLIPBOARD_MIME_URI_LIST) && win_idx >= 0 {
		n, ok := receive_offer_bytes(b, b.drop_offer, CLIPBOARD_MIME_URI_LIST, b.drop_buf[:])
		if ok && n > 0 {
			_ = queue_push_file_drop(b, win_idx, b.drop_buf[:n], x, y)
		}
	}
	if offer_idx >= 0 {
		_ = request_empty(b, b.drop_offer, wayland.WL_DATA_OFFER_REQUEST_FINISH)
		offer_destroy_at(b, offer_idx)
	}
	_ = wayland.flush(&b.conn)
}

@(private, require_results)
drop_move_event :: proc(b: ^Linux_Backend, x_fixed: i32, y_fixed: i32) -> bool {
	idx := b.drop_window
	if idx < 0 || idx >= MAX_WINDOWS || !b.windows[idx].occupied {
		return true
	}
	w := &b.windows[idx]
	w.pointer_x = pixel_for_fixed(x_fixed, w.scale)
	w.pointer_y = pixel_for_fixed(y_fixed, w.scale)
	return queue_push(b, Event(Pointer_Move{
		window = w.handle, x = w.pointer_x, y = w.pointer_y,
		buttons = {}, mods = platform_modifiers_for(xkb.modifiers(&b.xkb)),
	}))
}

@(private, require_results)
data_device_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case wayland.WL_DATA_DEVICE_EVENT_DATA_OFFER:
		id, ok := arg_object(ev)
		if !ok {
			return false
		}
		idx := offer_alloc(b, id)
		if idx >= 0 {
			b.offer_pending = id
		}
		return true
	case wayland.WL_DATA_DEVICE_EVENT_ENTER:
		serial, ok1 := arg_uint(ev)
		surface_obj, ok2 := arg_object(ev)
		x, ok3 := arg_int(ev)
		y, ok4 := arg_int(ev)
		offer_id, ok5 := arg_object(ev)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 {
			return false
		}
		b.last_serial = serial
		if offer_alloc(b, offer_id) >= 0 {
			b.drop_offer = offer_id
			b.offer_pending = offer_id
		}
		b.drop_window = window_idx_for_surface(b, surface_obj)
		return drop_move_event(b, x, y)
	case wayland.WL_DATA_DEVICE_EVENT_MOTION:
		_, ok1 := arg_uint(ev)
		x, ok2 := arg_int(ev)
		y, ok3 := arg_int(ev)
		if !ok1 || !ok2 || !ok3 {
			return false
		}
		return drop_move_event(b, x, y)
	case wayland.WL_DATA_DEVICE_EVENT_LEAVE:
		idx := b.drop_window
		b.drop_offer = 0
		b.drop_window = -1
		if idx >= 0 && idx < MAX_WINDOWS && b.windows[idx].occupied {
			return queue_push(b, Event(Pointer_Leave{window = b.windows[idx].handle}))
		}
		return true
	case wayland.WL_DATA_DEVICE_EVENT_DROP:
		handle_drop_receive(b)
		// The compositor sends leave after drop; drop_window
		// stays set so that leave still emits Pointer_Leave.
		return true
	case wayland.WL_DATA_DEVICE_EVENT_SELECTION:
		id, ok := arg_object(ev)
		if !ok {
			return false
		}
		if b.selection_offer != 0 && b.selection_offer != id {
			if old := offer_find(b, b.selection_offer); old >= 0 {
				offer_destroy_at(b, old)
			}
		}
		if id != 0 {
			_ = offer_alloc(b, id)
			b.selection_offer = id
		} else {
			b.selection_offer = 0
		}
		if h := clipboard_data_window(b); h != 0 {
			_ = queue_push(b, Event(Clipboard_Data{window = h}))
		}
		return true
	case:
		return true
	}
}

@(private, require_results)
data_offer_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	if ev.opcode == wayland.WL_DATA_OFFER_EVENT_OFFER {
		mime, merr := wayland.read_string(&ev.args)
		if merr != .None {
			return false
		}
		if idx := offer_find(b, b.offer_pending); idx >= 0 {
			offer_store_mime(&b.offers[idx], mime)
		}
	}
	return true
}

@(private, require_results)
data_source_event :: proc(b: ^Linux_Backend, ev: ^wayland.Event) -> bool {
	switch ev.opcode {
	case wayland.WL_DATA_SOURCE_EVENT_SEND:
		_, merr := wayland.read_string(&ev.args)
		if merr != .None {
			return false
		}
		fd, ferr := wayland.take_fd(&b.conn)
		if ferr != nil {
			return false
		}
		start_clip_write(b, fd)
		return true
	case wayland.WL_DATA_SOURCE_EVENT_CANCELLED:
		destroy_clip_source(b)
		return wayland.flush(&b.conn) == nil
	case:
		return true
	}
}

