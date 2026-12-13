package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"

// Wayland clipboard and drag-and-drop (A3) for the Linux
// backend, on wl_data_device_manager version 3 (the first
// version with wl_data_offer.finish, used after drops). The
// backend owns the offered text (a bounded copy, replaced
// wholesale by each clipboard_set) and answers wl_data_source
// send requests from the epoll loop: a write is attempted
// once immediately, and any remainder is driven by EPOLLOUT
// registrations (TAG_CLIP_WRITE_BASE + slot) so the loop
// never blocks on a slow reader. Reads (clipboard_get and
// drop receive) poll the display fd and the pipe read end
// against one bounded deadline, draining display events
// into the queue meanwhile. Primary selection (zwp) is not
// implemented: the contract has no primary-selection proc,
// and adding one is a separate contract decision.
//
// Drag hover mapping: the contract has no drag-enter/motion
// event, so data-device enter/motion emit Pointer_Move for
// the target window and leave emits Pointer_Leave (the UI
// can highlight the drop target but cannot distinguish a
// drag hover from a real pointer hover).

CLIPBOARD_MAX_BYTES :: 1 << 20
CLIPBOARD_GET_TIMEOUT_MS :: 500
DATA_OFFER_SLOTS :: 4
MAX_OFFER_MIMES :: 16
OFFER_MIME_CAP :: 64
MAX_CLIP_WRITES :: 4
TAG_CLIP_WRITE_BASE :: 100
DROP_READ_CAP :: 65536
MAX_DROP_PATHS :: 16
DROP_PATH_BYTES_CAP :: 4096

CLIPBOARD_MIME_UTF8 :: "text/plain;charset=utf-8"
CLIPBOARD_MIME_UTF8_STRING :: "UTF8_STRING"
CLIPBOARD_MIME_PLAIN :: "text/plain"
CLIPBOARD_MIME_URI_LIST :: "text/uri-list"

// Data_Offer is one compositor offer (selection or drop)
// with its advertised mimes copied into bounded storage.
Data_Offer :: struct {
	id:         u32,
	occupied:   bool,
	mime_count: int,
	mime_lens:  [MAX_OFFER_MIMES]int,
	mime_bytes: [MAX_OFFER_MIMES][OFFER_MIME_CAP]u8,
}

// Clip_Write is one in-flight wl_data_source send: the fd
// handed over by the compositor, the offset written so far,
// and a private copy of the text being served (freed with
// the slot, so replacing the clipboard cannot corrupt a
// write already in flight).
Clip_Write :: struct {
	active:   bool,
	in_epoll: bool,
	fd:       linux.Fd,
	offset:   int,
	data:     []u8,
}

// Drop_Storage is one rotating slot holding a queued
// File_Drop's decoded paths. Two slots alternate; a slot
// still referenced by a queued entry is never reused, so
// queued events cannot be overwritten by the next drop.
Drop_Storage :: struct {
	bytes: [DROP_PATH_BYTES_CAP]u8,
	paths: [MAX_DROP_PATHS]string,
}

@(private, require_results)
offer_mime_strings :: proc(o: ^Data_Offer, out: []string) -> int {
	n := min(o.mime_count, len(out))
	for i in 0 ..< n {
		out[i] = string(o.mime_bytes[i][:o.mime_lens[i]])
	}
	return n
}

@(private, require_results)
offer_has_mime :: proc(o: ^Data_Offer, mime: string) -> bool {
	for i in 0 ..< o.mime_count {
		if string(o.mime_bytes[i][:o.mime_lens[i]]) == mime {
			return true
		}
	}
	return false
}

@(private, require_results)
offer_find :: proc(b: ^Linux_Backend, id: u32) -> int {
	if id == 0 {
		return -1
	}
	for &o, i in b.offers {
		if o.occupied && o.id == id {
			return i
		}
	}
	return -1
}

@(private)
offer_store_mime :: proc(o: ^Data_Offer, mime: string) {
	if o.mime_count >= MAX_OFFER_MIMES || len(mime) > OFFER_MIME_CAP {
		return
	}
	n := copy(o.mime_bytes[o.mime_count][:], transmute([]byte)mime)
	o.mime_lens[o.mime_count] = n
	o.mime_count += 1
}

@(private, require_results)
offer_alloc :: proc(b: ^Linux_Backend, id: u32) -> int {
	if existing := offer_find(b, id); existing >= 0 {
		return existing
	}
	for i in 0 ..< DATA_OFFER_SLOTS {
		if !b.offers[i].occupied {
			b.offers[i].id = id
			b.offers[i].occupied = true
			b.offers[i].mime_count = 0
			return i
		}
	}
	for i in 0 ..< DATA_OFFER_SLOTS {
		o := &b.offers[i]
		if o.id != b.selection_offer && o.id != b.drop_offer && o.id != b.offer_pending {
			_ = request_empty(b, o.id, wayland.WL_DATA_OFFER_REQUEST_DESTROY)
			b.offers[i] = {}
			b.offers[i].id = id
			b.offers[i].occupied = true
			return i
		}
	}
	return -1
}

@(private)
offer_destroy_at :: proc(b: ^Linux_Backend, idx: int) {
	if idx < 0 || idx >= DATA_OFFER_SLOTS {
		return
	}
	o := &b.offers[idx]
	if o.occupied {
		_ = request_empty(b, o.id, wayland.WL_DATA_OFFER_REQUEST_DESTROY)
		if b.selection_offer == o.id {
			b.selection_offer = 0
		}
		if b.drop_offer == o.id {
			b.drop_offer = 0
		}
		if b.offer_pending == o.id {
			b.offer_pending = 0
		}
	}
	o^ = {}
}

@(private, require_results)
ensure_data_device :: proc(b: ^Linux_Backend) -> bool {
	if b.data_device != 0 {
		return true
	}
	if b.data_manager == 0 || b.seat == 0 {
		return false
	}
	id, ok := create_child(b, b.data_manager, wayland.WL_DATA_DEVICE_MANAGER_REQUEST_GET_DATA_DEVICE, b.seat, true)
	if !ok {
		return false
	}
	b.data_device = id
	return true
}

@(private, require_results)
clip_serial_for :: proc(b: ^Linux_Backend, win_idx: int) -> u32 {
	if b.last_key_serial != 0 {
		return b.last_key_serial
	}
	if b.last_serial != 0 {
		return b.last_serial
	}
	if win_idx >= 0 && win_idx < MAX_WINDOWS {
		return b.windows[win_idx].enter_serial
	}
	return 0
}

@(private)
free_clip_text :: proc(b: ^Linux_Backend) {
	if b.clip_text != nil {
		delete(b.clip_text, b.allocator)
		b.clip_text = nil
	}
}

@(private)
destroy_clip_source :: proc(b: ^Linux_Backend) {
	if b.clip_source != 0 {
		_ = request_empty(b, b.clip_source, wayland.WL_DATA_SOURCE_REQUEST_DESTROY)
		b.clip_source = 0
	}
	free_clip_text(b)
}

@(private)
clip_write_finish :: proc(b: ^Linux_Backend, idx: int) {
	w := &b.clip_writes[idx]
	if !w.active {
		return
	}
	if w.in_epoll && b.epoll_open {
		_ = linux.epoll_ctl(b.epoll_fd, .DEL, w.fd, nil)
	}
	_ = linux.close(w.fd)
	if w.data != nil {
		delete(w.data, b.allocator)
	}
	w^ = {}
}

// clip_write_try writes as much as the pipe accepts right
// now. True while the slot stays active (registered with
// epoll for the remainder); false once finished or failed.
@(private, require_results)
clip_write_try :: proc(b: ^Linux_Backend, idx: int) -> bool {
	w := &b.clip_writes[idx]
	for w.offset < len(w.data) {
		n, e := linux.write(w.fd, w.data[w.offset:])
		if e == .EINTR {
			continue
		}
		if e == .EAGAIN {
			if !w.in_epoll && b.epoll_open {
				ready := linux.EPoll_Event{events = {.OUT}, data = {u64 = TAG_CLIP_WRITE_BASE + u64(idx)}}
				if linux.epoll_ctl(b.epoll_fd, .ADD, w.fd, &ready) != nil {
					clip_write_finish(b, idx)
					return false
				}
				w.in_epoll = true
			}
			return true
		}
		if e != nil || n <= 0 {
			clip_write_finish(b, idx)
			return false
		}
		w.offset += n
	}
	clip_write_finish(b, idx)
	return false
}

@(private, require_results)
clip_write_ready :: proc(b: ^Linux_Backend, idx: int) -> bool {
	if idx < 0 || idx >= MAX_CLIP_WRITES || !b.clip_writes[idx].active {
		return true
	}
	_ = clip_write_try(b, idx)
	return true
}

// start_clip_write takes ownership of fd (a compositor pipe
// write end) and serves the current clipboard text into it
// without blocking: one immediate attempt, then epoll.
@(private)
start_clip_write :: proc(b: ^Linux_Backend, fd: linux.Fd) {
	idx := -1
	for i in 0 ..< MAX_CLIP_WRITES {
		if !b.clip_writes[i].active {
			idx = i
			break
		}
	}
	if idx < 0 || len(b.clip_text) == 0 {
		_ = linux.close(fd)
		return
	}
	data := make([]u8, len(b.clip_text), b.allocator)
	if data == nil {
		_ = linux.close(fd)
		return
	}
	copy(data, b.clip_text)
	_ = linux.fcntl(fd, .SETFL, linux.Open_Flags{.NONBLOCK})
	w := &b.clip_writes[idx]
	w^ = {}
	w.active = true
	w.fd = fd
	w.data = data
	_ = clip_write_try(b, idx)
}

@(private)
cleanup_clipboard :: proc(b: ^Linux_Backend) {
	for i in 0 ..< MAX_CLIP_WRITES {
		clip_write_finish(b, i)
	}
	destroy_clip_source(b)
	for i in 0 ..< DATA_OFFER_SLOTS {
		offer_destroy_at(b, i)
	}
	if b.data_device != 0 {
		_ = request_empty(b, b.data_device, wayland.WL_DATA_DEVICE_REQUEST_RELEASE)
		b.data_device = 0
	}
	b.data_manager = 0
	b.selection_offer = 0
	b.drop_offer = 0
	b.offer_pending = 0
	b.drop_window = -1
	b.receiving = false
}

// receive_offer_bytes asks the compositor for mime from
// offer_id and reads the answer into dst against one
// CLIPBOARD_GET_TIMEOUT_MS deadline. Display events that
// arrive meanwhile are drained into the queue (this is how
// a wl_data_source send for our own clipboard is served
// while we wait). Returns the byte count and whether a
// usable payload arrived (EOF, full buffer, or any bytes
// before the deadline). Nested receives are refused.
@(private, require_results)
receive_offer_bytes :: proc(b: ^Linux_Backend, offer_id: u32, mime: string, dst: []u8) -> (int, bool) {
	if offer_id == 0 || b.receiving || len(dst) == 0 {
		return 0, false
	}
	b.receiving = true
	defer b.receiving = false
	fds: [2]linux.Fd
	if linux.pipe2(&fds, {.NONBLOCK, .CLOEXEC}) != nil {
		return 0, false
	}
	read_fd := fds[0]
	write_fd := fds[1]
	defer _ = linux.close(read_fd)
	m: wayland.Message
	wayland.message_begin(&m, offer_id, wayland.WL_DATA_OFFER_REQUEST_RECEIVE)
	wayland.put_string(&m, mime)
	if !wayland.put_fd(&m, i32(write_fd)) {
		_ = linux.close(write_fd)
		return 0, false
	}
	if wayland.send(&b.conn, &m) != nil || wayland.flush(&b.conn) != nil {
		return 0, false
	}
	start, sok := monotonic_ms()
	if !sok {
		return 0, false
	}
	total := 0
	eof := false
	for !eof {
		now, nok := monotonic_ms()
		if !nok {
			break
		}
		remaining := i64(CLIPBOARD_GET_TIMEOUT_MS) - (now - start)
		if remaining <= 0 {
			break
		}
		poll_fds := [2]linux.Poll_Fd{{fd = b.conn.fd, events = {.IN}}, {fd = read_fd, events = {.IN}}}
		ready, perr := linux.poll(poll_fds[:], i32(remaining))
		if perr == .EINTR {
			continue
		}
		if perr != nil || ready == 0 {
			break
		}
		if .IN in poll_fds[0].revents || .HUP in poll_fds[0].revents {
			if _, rerr := wayland.read_events(&b.conn); rerr != nil {
				break
			}
			if _, dok := drain_read_events(b); !dok {
				break
			}
		}
		if .HUP in poll_fds[1].revents && .IN not_in poll_fds[1].revents {
			eof = true
			break
		}
		if .IN in poll_fds[1].revents {
			n, rerr := linux.read(read_fd, dst[total:])
			if rerr == .EINTR || rerr == .EAGAIN {
				continue
			}
			if rerr != nil {
				break
			}
			if n == 0 {
				eof = true
				break
			}
			total += n
			if total >= len(dst) {
				break
			}
		}
	}
	return total, eof || total > 0
}

// clipboard_data_window picks the window a Clipboard_Data
// event names: keyboard focus first, then pointer focus,
// then the first open window (0 when none is open).
@(private, require_results)
clipboard_data_window :: proc(b: ^Linux_Backend) -> Window_Handle {
	if b.keyboard_focus >= 0 && b.keyboard_focus < MAX_WINDOWS && b.windows[b.keyboard_focus].occupied {
		return b.windows[b.keyboard_focus].handle
	}
	if b.pointer_focus >= 0 && b.pointer_focus < MAX_WINDOWS && b.windows[b.pointer_focus].occupied {
		return b.windows[b.pointer_focus].handle
	}
	for i in 0 ..< MAX_WINDOWS {
		if b.windows[i].occupied {
			return b.windows[i].handle
		}
	}
	return 0
}

// clipboard_set replaces the selection with text, offered
// as text/plain;charset=utf-8, UTF8_STRING and text/plain.
// The text is copied (bounded by CLIPBOARD_MAX_BYTES); the
// previous source is destroyed only after the new selection
// is stored, so a send arriving early always finds text.
@(require_results)
clipboard_set :: proc(p: ^Platform, h: Window_Handle, text: string) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return lerr
	}
	if len(text) > CLIPBOARD_MAX_BYTES {
		return Platform_Error.Bad_Input
	}
	if !ensure_data_device(b) {
		return Platform_Error.Unsupported
	}
	fresh := make([]u8, len(text), b.allocator)
	if fresh == nil && len(text) > 0 {
		return Platform_Error.Os_Failed
	}
	copy(fresh, transmute([]byte)text)
	source_id, sok := create_child(b, b.data_manager, wayland.WL_DATA_DEVICE_MANAGER_REQUEST_CREATE_DATA_SOURCE, 0, false)
	if !sok {
		if fresh != nil {
			delete(fresh, b.allocator)
		}
		return Platform_Error.Os_Failed
	}
	mimes := [3]string{CLIPBOARD_MIME_UTF8, CLIPBOARD_MIME_UTF8_STRING, CLIPBOARD_MIME_PLAIN}
	for mime in mimes {
		m: wayland.Message
		wayland.message_begin(&m, source_id, wayland.WL_DATA_SOURCE_REQUEST_OFFER)
		wayland.put_string(&m, mime)
		if wayland.send(&b.conn, &m) != nil {
			_ = request_empty(b, source_id, wayland.WL_DATA_SOURCE_REQUEST_DESTROY)
			if fresh != nil {
				delete(fresh, b.allocator)
			}
			return Platform_Error.Os_Failed
		}
	}
	destroy_clip_source(b)
	b.clip_text = fresh
	b.clip_source = source_id
	msg: wayland.Message
	wayland.message_begin(&msg, b.data_device, wayland.WL_DATA_DEVICE_REQUEST_SET_SELECTION)
	wayland.put_object(&msg, source_id)
	wayland.put_uint(&msg, clip_serial_for(b, idx))
	if wayland.send(&b.conn, &msg) != nil || wayland.flush(&b.conn) != nil {
		return Platform_Error.Os_Failed
	}
	return nil
}

// clipboard_get copies at most len(buf) bytes of the
// current selection's preferred text mime into buf and
// returns the count. No selection, or no text mime on it,
// is (0, nil), matching the Windows backend.
@(require_results)
clipboard_get :: proc(p: ^Platform, h: Window_Handle, buf: []u8) -> (int, Error) {
	if err := check_window(p, h); err != nil {
		return 0, err
	}
	if len(buf) == 0 {
		return 0, Platform_Error.Bad_Input
	}
	b, _, lerr := lookup_window(p, h)
	if lerr != nil {
		return 0, lerr
	}
	if !ensure_data_device(b) || b.selection_offer == 0 {
		return 0, nil
	}
	offer_idx := offer_find(b, b.selection_offer)
	if offer_idx < 0 {
		return 0, nil
	}
	mimes: [MAX_OFFER_MIMES]string
	n_mimes := offer_mime_strings(&b.offers[offer_idx], mimes[:])
	pick_idx, has_text := pick_text_mime(mimes[:n_mimes])
	if !has_text {
		return 0, nil
	}
	n, ok := receive_offer_bytes(b, b.selection_offer, mimes[pick_idx], buf)
	if !ok && n == 0 {
		return 0, Platform_Error.Os_Failed
	}
	return n, nil
}
