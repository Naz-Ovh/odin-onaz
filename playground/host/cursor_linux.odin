package host

import "core:sys/linux"
import "onaz:ui"
import "onaz:platform/linux/wayland"

// Cursor support: native wp_cursor_shape when the compositor
// offers it, with procedural shm cursor surfaces as fallback.
// The device is created lazily on first pointer enter, after
// the surface and its pools already exist.

CURSOR_SIZE :: 32
CURSOR_FALLBACK_COUNT :: 14

fallback_shape :: proc(slot: int) -> u32 {
	switch slot {
	case 1:
		return SHAPE_POINTER
	case 2:
		return SHAPE_TEXT
	case 3:
		return SHAPE_GRABBING
	case 4:
		return SHAPE_N_RESIZE
	case 5:
		return SHAPE_S_RESIZE
	case 6:
		return SHAPE_E_RESIZE
	case 7:
		return SHAPE_W_RESIZE
	case 8:
		return SHAPE_NE_RESIZE
	case 9:
		return SHAPE_NW_RESIZE
	case 10:
		return SHAPE_SE_RESIZE
	case 11:
		return SHAPE_SW_RESIZE
	case 12:
		return SHAPE_COL_RESIZE
	case 13:
		return SHAPE_ROW_RESIZE
	case:
		return SHAPE_DEFAULT
	}
}

Cursor_Buffer :: struct {
	surface:  u32,
	pool:     u32,
	buffer:   u32,
	pixels:   rawptr,
	bytes:    uint,
	memfd:    linux.Fd,
	memfd_open: bool,
	created:  bool,
}

@(private, require_results)
fallback_slot :: proc(shape: u32) -> int {
	switch shape {
	case SHAPE_POINTER:
		return 1
	case SHAPE_TEXT:
		return 2
	case SHAPE_GRABBING:
		return 3
	case SHAPE_N_RESIZE:
		return 4
	case SHAPE_S_RESIZE:
		return 5
	case SHAPE_E_RESIZE:
		return 6
	case SHAPE_W_RESIZE:
		return 7
	case SHAPE_NE_RESIZE:
		return 8
	case SHAPE_NW_RESIZE:
		return 9
	case SHAPE_SE_RESIZE:
		return 10
	case SHAPE_SW_RESIZE:
		return 11
	case SHAPE_COL_RESIZE:
		return 12
	case SHAPE_ROW_RESIZE:
		return 13
	case:
		return 0
	}
}

@(private, require_results)
cursor_hotspot :: proc(shape: u32) -> (i32, i32) {
	switch shape {
	case SHAPE_POINTER:
		return 10, 3
	case SHAPE_DEFAULT:
		return 4, 2
	case:
		return 16, 16
	}
}

@(private)
invalidate_cursor_cache :: proc(h: ^Host) {
	h.cursor_sent_valid = false
	h.cursor_serial_sent = 0
}

@(private)
note_pointer_leave :: proc(h: ^Host) {
	h.enter_serial = 0
	invalidate_cursor_cache(h)
}

@(private, require_results)
cursor_needs_send :: proc(h: ^Host, shape: u32, serial: u32) -> bool {
	if serial == 0 {
		return false
	}
	return !h.cursor_sent_valid || h.cursor_shape_sent != shape || h.cursor_serial_sent != serial
}

@(private)
destroy_cursor_device :: proc(h: ^Host) {
	if h.cursor_device != 0 {
		_ = request_empty(h, h.cursor_device, WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_DESTROY)
		h.cursor_device = 0
	}
	invalidate_cursor_cache(h)
}

// create_cursor_device lazily creates the per-pointer shape
// device. Opcodes follow protocol_linux (manager get_pointer
// is 1, destroy is 0), matching the FDM backend: an earlier
// attempt used opcode 0 here and the following wl_shm pool
// creation was then rejected by the compositor (verified with
// a scratch probe: opcode 1 succeeds, opcode 0 reproduces the
// create_pool rejection). No ids are skipped.
@(private, require_results)
create_cursor_device :: proc(h: ^Host) -> bool {
	if h.cursor_device != 0 || h.cursor_manager == 0 || h.pointer == 0 {
		return true
	}
	id, ok := create_child(h, h.cursor_manager, WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_GET_POINTER, h.pointer, true)
	if !ok {
		return false
	}
	h.cursor_device = id
	invalidate_cursor_cache(h)
	return true
}

@(private)
build_set_shape_message :: proc(m: ^wayland.Message, device: u32, serial: u32, shape: u32) {
	wayland.message_begin(m, device, WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_SET_SHAPE)
	wayland.put_uint(m, serial)
	wayland.put_uint(m, shape)
}

@(private, require_results)
apply_native_cursor :: proc(h: ^Host, shape: u32) -> bool {
	if !cursor_needs_send(h, shape, h.enter_serial) {
		return true
	}
	m: wayland.Message
	build_set_shape_message(&m, h.cursor_device, h.enter_serial, shape)
	if wayland.send(&h.conn, &m) != nil {
		invalidate_cursor_cache(h)
		return false
	}
	h.cursor_shape_sent = shape
	h.cursor_serial_sent = h.enter_serial
	h.cursor_sent_valid = true
	if wayland.flush(&h.conn) != nil {
		invalidate_cursor_cache(h)
		return false
	}
	return true
}

@(private)
destroy_cursor_buffer_entry :: proc(h: ^Host, entry: ^Cursor_Buffer) {
	if entry.buffer != 0 {
		_ = request_empty(h, entry.buffer, WL_BUFFER_REQUEST_DESTROY)
	}
	if entry.pool != 0 {
		_ = request_empty(h, entry.pool, WL_SHM_POOL_REQUEST_DESTROY)
	}
	if entry.surface != 0 {
		_ = request_empty(h, entry.surface, WL_SURFACE_REQUEST_DESTROY)
	}
	if entry.pixels != nil {
		_ = linux.munmap(entry.pixels, entry.bytes)
	}
	if entry.memfd_open {
		_ = linux.close(entry.memfd)
	}
	entry^ = {}
}

@(private)
destroy_cursor_buffers :: proc(h: ^Host) {
	for &entry in h.cursor_fb {
		destroy_cursor_buffer_entry(h, &entry)
	}
}

@(private, require_results)
create_cursor_buffer :: proc(h: ^Host, slot: int) -> bool {
	entry := &h.cursor_fb[slot]
	if entry.created {
		return true
	}
	ok := false
	defer if !ok {
		destroy_cursor_buffer_entry(h, entry)
	}
	surface, sok := create_child(h, h.compositor, WL_COMPOSITOR_REQUEST_CREATE_SURFACE, 0, false)
	if !sok {
		return false
	}
	entry.surface = surface
	size := CURSOR_SIZE * CURSOR_SIZE * 4
	fd, fe := linux.memfd_create("onaz-cursor", {.CLOEXEC})
	if fe != nil {
		return false
	}
	entry.memfd = fd
	entry.memfd_open = true
	if e := linux.ftruncate(fd, i64(size)); e != nil {
		return false
	}
	p, me := linux.mmap(0, uint(size), {.READ, .WRITE}, {.SHARED}, fd, 0)
	if me != nil {
		return false
	}
	entry.pixels = p
	entry.bytes = uint(size)
	draw_cursor_pixels(([^]u32)(p)[:CURSOR_SIZE * CURSOR_SIZE], fallback_shape(slot))
	pool_id, perr := wayland.new_id(&h.conn)
	if perr != nil {
		return false
	}
	entry.pool = pool_id
	dup, de := linux.dup(fd)
	if de != nil {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, h.shm, WL_SHM_REQUEST_CREATE_POOL)
	wayland.put_new_id(&m, pool_id)
	if !wayland.put_fd(&m, i32(dup)) {
		_ = linux.close(dup)
		return false
	}
	wayland.put_int(&m, i32(size))
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	buf_id, berr := wayland.new_id(&h.conn)
	if berr != nil {
		return false
	}
	entry.buffer = buf_id
	wayland.message_begin(&m, pool_id, WL_SHM_POOL_REQUEST_CREATE_BUFFER)
	wayland.put_new_id(&m, buf_id)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, CURSOR_SIZE)
	wayland.put_int(&m, CURSOR_SIZE)
	wayland.put_int(&m, CURSOR_SIZE * 4)
	wayland.put_uint(&m, SHM_FORMAT_ARGB8888)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, surface, WL_SURFACE_REQUEST_ATTACH)
	wayland.put_object(&m, buf_id)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, surface, WL_SURFACE_REQUEST_DAMAGE_BUFFER)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, CURSOR_SIZE)
	wayland.put_int(&m, CURSOR_SIZE)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	if !request_empty(h, surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	entry.created = true
	ok = true
	return true
}

@(private, require_results)
apply_fallback_cursor :: proc(h: ^Host, shape: u32) -> bool {
	if !cursor_needs_send(h, shape, h.enter_serial) {
		return true
	}
	slot := fallback_slot(shape)
	if !create_cursor_buffer(h, slot) {
		return false
	}
	hx, hy := cursor_hotspot(shape)
	m: wayland.Message
	wayland.message_begin(&m, h.pointer, WL_POINTER_REQUEST_SET_CURSOR)
	wayland.put_uint(&m, h.enter_serial)
	wayland.put_object(&m, h.cursor_fb[slot].surface)
	wayland.put_int(&m, hx)
	wayland.put_int(&m, hy)
	if wayland.send(&h.conn, &m) != nil {
		invalidate_cursor_cache(h)
		return false
	}
	h.cursor_shape_sent = shape
	h.cursor_serial_sent = h.enter_serial
	h.cursor_sent_valid = true
	if wayland.flush(&h.conn) != nil {
		invalidate_cursor_cache(h)
		return false
	}
	return true
}

@(private, require_results)
apply_cursor_shape :: proc(h: ^Host, shape: u32) -> bool {
	if !h.pointer_inside || h.enter_serial == 0 {
		return true
	}
	if h.cursor_device == 0 && h.cursor_manager != 0 {
		if !create_cursor_device(h) {
			return false
		}
	}
	if h.cursor_device != 0 {
		return apply_native_cursor(h, shape)
	}
	return apply_fallback_cursor(h, shape)
}

// Mutter overrides the pointer during a native move. A client grab
// shape would become visible only as the compositor returns focus.
// XDG_CURRENT_DESKTOP is a colon-separated list, e.g. ubuntu:GNOME.
@(private)
desktop_owns_move_cursor :: proc(desktop: string) -> bool {
	start := 0
	for i in 0..=len(desktop) {
		if i == len(desktop) || desktop[i] == ':' {
			if desktop[start:i] == "GNOME" {
				return true
			}
			start = i + 1
		}
	}
	return false
}

@(private, require_results)
apply_effective_cursor :: proc(h: ^Host) -> bool {
	if !h.pointer_inside || h.enter_serial == 0 {
		return true
	}
	mask: u32 = 0
	custom := custom_titlebar(h)
	if custom && h.resizable && !h.drag_active && !h.drag_pending {
		cw, ch := canvas_size(h)
		mask = resize_edge_mask(h.pointer_x, h.pointer_y, cw, ch, h.maximized)
	}
	grabbing := h.drag_active && !h.desktop_move_cursor
	shape := effective_shape(h.cursor_want, mask, grabbing, custom)
	return apply_cursor_shape(h, shape)
}

// set_cursor records the UI hover kind and applies it now when
// the pointer is inside. Native shapes win; undecorated edge
// and title overrides apply first. True on no-op, false only
// on a fatal connection error.
@(require_results)
set_cursor :: proc(h: ^Host, kind: ui.Cursor_Kind) -> bool {
	if h == nil {
		return false
	}
	if !h.opened {
		return true
	}
	h.cursor_want = kind
	return apply_effective_cursor(h)
}
