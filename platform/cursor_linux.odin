package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"

// Cursor support: native wp_cursor_shape when the compositor
// offers it, with procedural shm cursor surfaces as fallback.
// The device is created lazily on first pointer enter. The
// shape device and fallback surfaces are per-pointer (backend
// state); the wanted kind and enter serial are per window.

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
	surface:    u32,
	pool:       u32,
	buffer:     u32,
	pixels:     rawptr,
	bytes:      uint,
	memfd:      linux.Fd,
	memfd_open: bool,
	created:    bool,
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
invalidate_cursor_cache :: proc(b: ^Linux_Backend) {
	b.cursor_sent_valid = false
	b.cursor_serial_sent = 0
}

@(private)
note_pointer_leave :: proc(b: ^Linux_Backend, w: ^Linux_Window) {
	w.enter_serial = 0
	invalidate_cursor_cache(b)
}

@(private, require_results)
cursor_needs_send :: proc(b: ^Linux_Backend, shape: u32, serial: u32) -> bool {
	if serial == 0 {
		return false
	}
	return !b.cursor_sent_valid || b.cursor_shape_sent != shape || b.cursor_serial_sent != serial
}

@(private)
destroy_cursor_device :: proc(b: ^Linux_Backend) {
	if b.cursor_device != 0 {
		_ = request_empty(b, b.cursor_device, WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_DESTROY)
		b.cursor_device = 0
	}
	invalidate_cursor_cache(b)
}

// create_cursor_device lazily creates the per-pointer shape
// device. Manager get_pointer is opcode 1 (destroy is 0),
// matching the FDM backend: an earlier attempt used opcode 0
// here and the following wl_shm pool creation was then rejected
// by the compositor (verified with a scratch probe).
@(private, require_results)
create_cursor_device :: proc(b: ^Linux_Backend) -> bool {
	if b.cursor_device != 0 || b.cursor_manager == 0 || b.pointer == 0 {
		return true
	}
	id, ok := create_child(b, b.cursor_manager, WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_GET_POINTER, b.pointer, true)
	if !ok {
		return false
	}
	b.cursor_device = id
	invalidate_cursor_cache(b)
	return true
}

@(private)
build_set_shape_message :: proc(m: ^wayland.Message, device: u32, serial: u32, shape: u32) {
	wayland.message_begin(m, device, WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_SET_SHAPE)
	wayland.put_uint(m, serial)
	wayland.put_uint(m, shape)
}

@(private, require_results)
apply_native_cursor :: proc(b: ^Linux_Backend, w: ^Linux_Window, shape: u32) -> bool {
	if !cursor_needs_send(b, shape, w.enter_serial) {
		return true
	}
	m: wayland.Message
	build_set_shape_message(&m, b.cursor_device, w.enter_serial, shape)
	if wayland.send(&b.conn, &m) != nil {
		invalidate_cursor_cache(b)
		return false
	}
	b.cursor_shape_sent = shape
	b.cursor_serial_sent = w.enter_serial
	b.cursor_sent_valid = true
	if wayland.flush(&b.conn) != nil {
		invalidate_cursor_cache(b)
		return false
	}
	return true
}

@(private)
destroy_cursor_buffer_entry :: proc(b: ^Linux_Backend, entry: ^Cursor_Buffer) {
	if entry.buffer != 0 {
		_ = request_empty(b, entry.buffer, WL_BUFFER_REQUEST_DESTROY)
	}
	if entry.pool != 0 {
		_ = request_empty(b, entry.pool, WL_SHM_POOL_REQUEST_DESTROY)
	}
	if entry.surface != 0 {
		_ = request_empty(b, entry.surface, WL_SURFACE_REQUEST_DESTROY)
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
destroy_cursor_buffers :: proc(b: ^Linux_Backend) {
	for &entry in b.cursor_fb {
		destroy_cursor_buffer_entry(b, &entry)
	}
}

@(private, require_results)
create_cursor_buffer :: proc(b: ^Linux_Backend, slot: int) -> bool {
	entry := &b.cursor_fb[slot]
	if entry.created {
		return true
	}
	ok := false
	defer if !ok {
		destroy_cursor_buffer_entry(b, entry)
	}
	surface, sok := create_child(b, b.compositor, WL_COMPOSITOR_REQUEST_CREATE_SURFACE, 0, false)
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
	pool_id, perr := wayland.new_id(&b.conn)
	if perr != nil {
		return false
	}
	entry.pool = pool_id
	dup, de := linux.dup(fd)
	if de != nil {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, b.shm, WL_SHM_REQUEST_CREATE_POOL)
	wayland.put_new_id(&m, pool_id)
	if !wayland.put_fd(&m, i32(dup)) {
		_ = linux.close(dup)
		return false
	}
	wayland.put_int(&m, i32(size))
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	buf_id, berr := wayland.new_id(&b.conn)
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
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, surface, WL_SURFACE_REQUEST_ATTACH)
	wayland.put_object(&m, buf_id)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, surface, WL_SURFACE_REQUEST_DAMAGE_BUFFER)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, CURSOR_SIZE)
	wayland.put_int(&m, CURSOR_SIZE)
	if wayland.send(&b.conn, &m) != nil {
		return false
	}
	if !request_empty(b, surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	entry.created = true
	ok = true
	return true
}

@(private, require_results)
apply_fallback_cursor :: proc(b: ^Linux_Backend, w: ^Linux_Window, shape: u32) -> bool {
	if !cursor_needs_send(b, shape, w.enter_serial) {
		return true
	}
	slot := fallback_slot(shape)
	if !create_cursor_buffer(b, slot) {
		return false
	}
	hx, hy := cursor_hotspot(shape)
	m: wayland.Message
	wayland.message_begin(&m, b.pointer, WL_POINTER_REQUEST_SET_CURSOR)
	wayland.put_uint(&m, w.enter_serial)
	wayland.put_object(&m, b.cursor_fb[slot].surface)
	wayland.put_int(&m, hx)
	wayland.put_int(&m, hy)
	if wayland.send(&b.conn, &m) != nil {
		invalidate_cursor_cache(b)
		return false
	}
	b.cursor_shape_sent = shape
	b.cursor_serial_sent = w.enter_serial
	b.cursor_sent_valid = true
	if wayland.flush(&b.conn) != nil {
		invalidate_cursor_cache(b)
		return false
	}
	return true
}

@(private, require_results)
apply_cursor_shape :: proc(b: ^Linux_Backend, w: ^Linux_Window, shape: u32) -> bool {
	if !w.pointer_inside || w.enter_serial == 0 {
		return true
	}
	if b.cursor_device == 0 && b.cursor_manager != 0 {
		if !create_cursor_device(b) {
			return false
		}
	}
	if b.cursor_device != 0 {
		return apply_native_cursor(b, w, shape)
	}
	return apply_fallback_cursor(b, w, shape)
}

// Mutter overrides the pointer during a native move. A client
// grab shape would become visible only as the compositor returns
// focus. XDG_CURRENT_DESKTOP is a colon-separated list, e.g.
// ubuntu:GNOME.
@(private, require_results)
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

// apply_effective_cursor applies the window's wanted kind with
// the custom-titlebar overrides (edge resize, then grabbing
// during an active drag unless the desktop owns the move cursor).
@(private, require_results)
apply_effective_cursor :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	if !w.pointer_inside || w.enter_serial == 0 {
		return true
	}
	edges: Resize_Edges
	custom := window_custom_titlebar(w)
	if custom && w.resizable && !w.drag_active && !w.drag_pending {
		cw, ch := canvas_size(w)
		edges = resize_edges_for_point(w.pointer_x, w.pointer_y, cw, ch, w.maximized)
	}
	grabbing := w.drag_active && !b.desktop_move_cursor
	shape := effective_shape(w.cursor_want, edges, grabbing, custom)
	return apply_cursor_shape(b, w, shape)
}
