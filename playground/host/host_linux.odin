package host

import "base:runtime"
import "core:os"
import "core:sys/linux"
import "onaz:canvas"
import "onaz:ui"
import plat "onaz:platform"
import "onaz:wayland"
import "onaz:xkb"

TAG_DISPLAY :: 1
TAG_REPEAT :: 2
MIN_WIDTH :: 640
MIN_HEIGHT :: 420
DEFAULT_WIDTH :: 960
DEFAULT_HEIGHT :: 640
APP_ID :: "onaz-playground"

// Host is the caller-owned Linux window host. The zero value is
// valid and safe to close; open fills it in place.
Host :: struct {
	opened:           bool,
	allocator:        runtime.Allocator,
	conn:             wayland.Connection,
	epoll_fd:         linux.Fd,
	epoll_open:       bool,
	timer:            linux.Fd,
	timer_open:       bool,
	registry:         u32,
	compositor:       u32,
	shm:              u32,
	wm_base:          u32,
	seat:             u32,
	viewporter:       u32,
	scale_manager:    u32,
	decoration_manager: u32,
	cursor_manager:     u32,
	surface_version:  u32,
	seat_version:     u32,
	seat_caps:        u32,
	surface:          u32,
	viewport:         u32,
	fractional:       u32,
	role:             u32,
	toplevel:         u32,
	decoration:       u32,
	decoration_mode:  u32,
	callback:         u32,
	cursor_device:    u32,
	pointer:          u32,
	keyboard:         u32,
	width:            i32,
	height:           i32,
	pending_width:    i32,
	pending_height:   i32,
	scale:            u32,
	pending_scale:    u32,
	configured:       bool,
	closed:           bool,
	size_pending:     bool,
	ack_pending:      bool,
	scale_pending:    bool,
	ack_serial:       u32,
	maximized:        bool,
	frame_pending:    bool,
	callback_ready:   bool,
	ever_presented:   bool,
	frame_wanted:     bool,
	quit_pending:     bool,
	drawing_handle:   plat.Buffer_Handle,
	frames:           plat.Frame_Buffers,
	slots:            [FRAME_SLOTS]plat.Buffer_Slot,
	pools:            [FRAME_POOLS_MAX]Pool_Entry,
	current_idx:      int,
	pointer_x:        i32,
	pointer_y:        i32,
	pointer_inside:   bool,
	kbd_focus:        bool,
	gesture_button:   u32,
	titlebar_option:  Titlebar,
	resizable:        bool,
	fixed_width:      i32,
	fixed_height:     i32,
	drag_rect:        canvas.Rect,
	has_last_click:   bool,
	last_click_time:  u32,
	last_click_x:     i32,
	last_click_y:     i32,
	drag_pending:     bool,
	drag_active:      bool,
	desktop_move_cursor: bool,
	drag_serial:      u32,
	drag_press_x:     i32,
	drag_press_y:     i32,
	drag_press_time:  u32,
	enter_serial:     u32,
	cursor_want:      ui.Cursor_Kind,
	cursor_sent_valid: bool,
	cursor_serial_sent: u32,
	cursor_shape_sent: u32,
	cursor_fb:         [CURSOR_FALLBACK_COUNT]Cursor_Buffer,
	held_buttons:     [4]u32,
	held_count:       int,
	xkb:              xkb.Keyboard,
	repeat_rate:      i32,
	repeat_delay:     i32,
	repeat_key:       u32,
	repeating:        bool,
	axis_x:           f64,
	axis_y:           f64,
	wheel_acc_x:      f64,
	wheel_acc_y:      f64,
	queue:            [QUEUE_CAP]Queue_Entry,
	queue_head:       int,
	queue_count:      int,
	key_buf:          [128]byte,
}

@(private, require_results)
arg_uint :: proc(ev: ^wayland.Event) -> (u32, bool) {
	v, err := wayland.read_uint(&ev.args)
	return v, err == .None
}

@(private, require_results)
arg_int :: proc(ev: ^wayland.Event) -> (i32, bool) {
	v, err := wayland.read_int(&ev.args)
	return v, err == .None
}

@(private, require_results)
arg_object :: proc(ev: ^wayland.Event) -> (u32, bool) {
	v, err := wayland.read_object(&ev.args)
	return v, err == .None
}

@(private, require_results)
request_empty :: proc(h: ^Host, object: u32, opcode: u16) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	return wayland.send(&h.conn, &m) == nil
}

@(private, require_results)
request_uint :: proc(h: ^Host, object: u32, opcode: u16, value: u32) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	wayland.put_uint(&m, value)
	return wayland.send(&h.conn, &m) == nil
}

@(private, require_results)
request_pair :: proc(h: ^Host, object: u32, opcode: u16, a, b: i32) -> bool {
	m: wayland.Message
	build_pair_message(&m, object, opcode, a, b)
	return wayland.send(&h.conn, &m) == nil
}

@(private, require_results)
request_quad :: proc(h: ^Host, object: u32, opcode: u16, a, b, c, d: i32) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	wayland.put_int(&m, a)
	wayland.put_int(&m, b)
	wayland.put_int(&m, c)
	wayland.put_int(&m, d)
	return wayland.send(&h.conn, &m) == nil
}

@(private, require_results)
create_child :: proc(h: ^Host, parent: u32, opcode: u16, arg: u32, has_arg: bool) -> (u32, bool) {
	id, err := wayland.new_id(&h.conn)
	if err != nil {
		return 0, false
	}
	m: wayland.Message
	wayland.message_begin(&m, parent, opcode)
	wayland.put_new_id(&m, id)
	if has_arg {
		wayland.put_object(&m, arg)
	}
	if wayland.send(&h.conn, &m) != nil {
		return 0, false
	}
	return id, true
}

@(private, require_results)
bind_global :: proc(h: ^Host, g: wayland.Global) -> bool {
	target: ^u32
	version: u32
	switch g.interface {
	case WL_COMPOSITOR_INTERFACE:
		target = &h.compositor
		version = 6
	case WL_SHM_INTERFACE:
		target = &h.shm
		version = 1
	case WL_SEAT_INTERFACE:
		target = &h.seat
		version = 7
	case XDG_WM_BASE_INTERFACE:
		target = &h.wm_base
		version = 6
	case WP_VIEWPORTER_INTERFACE:
		target = &h.viewporter
		version = 1
	case WP_FRACTIONAL_SCALE_MANAGER_V1_INTERFACE:
		target = &h.scale_manager
		version = 1
	case ZXDG_DECORATION_MANAGER_V1_INTERFACE:
		target = &h.decoration_manager
		version = 1
	case WP_CURSOR_SHAPE_MANAGER_V1_INTERFACE:
		target = &h.cursor_manager
		version = 1
	case:
		return true
	}
	if target^ != 0 {
		return true
	}
	version = min(version, g.version)
	id, err := wayland.bind(&h.conn, h.registry, g.name, g.interface, version)
	if err != nil {
		return false
	}
	target^ = id
	if target == &h.compositor {
		h.surface_version = version
	}
	if target == &h.seat {
		h.seat_version = version
	}
	return true
}

@(private, require_results)
connect_and_bind_globals :: proc(h: ^Host) -> bool {
	if wayland.connect(&h.conn, h.allocator) != nil {
		return false
	}
	registry_id, rerr := wayland.get_registry(&h.conn)
	if rerr != nil {
		return false
	}
	h.registry = registry_id
	sync_id, serr := wayland.sync(&h.conn)
	if serr != nil {
		return false
	}
	if wayland.flush(&h.conn) != nil {
		return false
	}
	done := false
	for !done {
		if wayland.wait_readable(&h.conn, 1000) != nil {
			return false
		}
		if _, re := wayland.read_events(&h.conn); re != nil {
			return false
		}
		for {
			ev, ev_ok, ee := wayland.next_event(&h.conn)
			if ee != nil {
				return false
			}
			if !ev_ok {
				break
			}
			if ev.object == sync_id {
				done = true
			} else if ev.object == h.registry && ev.opcode == wayland.REGISTRY_GLOBAL {
				g, ge := wayland.read_global(&ev)
				if ge != .None || !bind_global(h, g) {
					return false
				}
			} else if ev.object == h.seat && ev.opcode == WL_SEAT_EVENT_CAPABILITIES {
				caps, cok := arg_uint(&ev)
				if !cok || !update_capabilities(h, caps) {
					return false
				}
			}
		}
	}
	if h.compositor == 0 || h.surface_version < 4 || h.shm == 0 || h.seat == 0 || h.wm_base == 0 {
		return false
	}
	return true
}

@(private, require_results)
open_epoll_timer :: proc(h: ^Host) -> bool {
	efd, ee := linux.epoll_create1({.FDCLOEXEC})
	if ee != nil {
		return false
	}
	h.epoll_fd = efd
	h.epoll_open = true
	ready := linux.EPoll_Event{events = {.IN}, data = {u64 = TAG_DISPLAY}}
	if linux.epoll_ctl(efd, .ADD, h.conn.fd, &ready) != nil {
		return false
	}
	tfd, tfe := linux.timerfd_create(.MONOTONIC, {.NONBLOCK, .CLOEXEC})
	if tfe != nil {
		return false
	}
	h.timer = tfd
	h.timer_open = true
	ready.data.u64 = TAG_REPEAT
	if linux.epoll_ctl(efd, .ADD, h.timer, &ready) != nil {
		return false
	}
	if xkb.load(&h.xkb) != nil {
		return false
	}
	return true
}

@(private, require_results)
create_toplevel_role :: proc(h: ^Host, title: string) -> bool {
	surface, sok2 := create_child(h, h.compositor, WL_COMPOSITOR_REQUEST_CREATE_SURFACE, 0, false)
	if !sok2 {
		return false
	}
	h.surface = surface
	if h.viewporter != 0 {
		vp, vok := create_child(h, h.viewporter, WP_VIEWPORTER_REQUEST_GET_VIEWPORT, h.surface, true)
		if !vok {
			return false
		}
		h.viewport = vp
	}
	if h.scale_manager != 0 && h.viewport != 0 {
		fr, fok := create_child(h, h.scale_manager, WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_GET_FRACTIONAL_SCALE, h.surface, true)
		if !fok {
			return false
		}
		h.fractional = fr
	}
	role, rok2 := create_child(h, h.wm_base, XDG_WM_BASE_REQUEST_GET_XDG_SURFACE, h.surface, true)
	if !rok2 {
		return false
	}
	h.role = role
	toplevel, tok := create_child(h, h.role, XDG_SURFACE_REQUEST_GET_TOPLEVEL, 0, false)
	if !tok {
		return false
	}
	h.toplevel = toplevel
	title_text := title if len(title) > 0 else "Onaz Playground"
	m: wayland.Message
	wayland.message_begin(&m, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_TITLE)
	wayland.put_string(&m, title_text)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_APP_ID)
	wayland.put_string(&m, APP_ID)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	if h.resizable {
		if !request_pair(h, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE, MIN_WIDTH, MIN_HEIGHT) {
			return false
		}
	} else {
		if !request_pair(h, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE, h.fixed_width, h.fixed_height) {
			return false
		}
		if !request_pair(h, h.toplevel, XDG_TOPLEVEL_REQUEST_SET_MAX_SIZE, h.fixed_width, h.fixed_height) {
			return false
		}
	}
	if h.decoration_manager != 0 {
		dec, dok := create_child(h, h.decoration_manager, ZXDG_DECORATION_MANAGER_V1_REQUEST_GET_TOPLEVEL_DECORATION, h.toplevel, true)
		if !dok {
			return false
		}
		h.decoration = dec
		requested_mode: u32 = DECORATION_MODE_SERVER_SIDE if h.titlebar_option == .Native else DECORATION_MODE_CLIENT_SIDE
		dm: wayland.Message
		build_set_mode_message(&dm, h.decoration, requested_mode)
		if wayland.send(&h.conn, &dm) != nil {
			return false
		}
		h.decoration_mode = requested_mode
	}
	if !update_capabilities(h, h.seat_caps) {
		return false
	}
	if !request_empty(h, h.surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	if wayland.flush(&h.conn) != nil {
		return false
	}
	return true
}

@(private, require_results)
wait_first_configure :: proc(h: ^Host) -> bool {
	start, te := linux.clock_gettime(.MONOTONIC)
	if te != nil {
		return false
	}
	for !h.configured {
		now, ce := linux.clock_gettime(.MONOTONIC)
		if ce != nil {
			return false
		}
		elapsed := (i64(now.time_sec) - i64(start.time_sec)) * 1000 + (i64(now.time_nsec) - i64(start.time_nsec)) / 1000000
		if elapsed >= 1000 {
			return false
		}
		we := wayland.wait_readable(&h.conn, i32(1000 - elapsed))
		if we != nil {
			return false
		}
		if _, re := wayland.read_events(&h.conn); re != nil {
			return false
		}
		for {
			ev, ev_ok, ee2 := wayland.next_event(&h.conn)
			if ee2 != nil {
				return false
			}
			if !ev_ok {
				break
			}
			if !handle_wire_event(h, &ev) {
				return false
			}
		}
		if wayland.flush(&h.conn) != nil {
			return false
		}
		if h.closed || h.quit_pending {
			return false
		}
	}
	return true
}

// open connects, negotiates globals (including server-side
// decorations when offered), creates the toplevel, and waits a
// bounded second for its first configure.
@(require_results)
open :: proc(h: ^Host, title: string, width, height: i32, options: Window_Options = {titlebar = .Custom, resizable = true}) -> bool {
	if h == nil || h.opened {
		return false
	}
	h^ = {}
	h.allocator = context.allocator
	h.current_idx = -1
	h.width, h.height = clamp_configure_size(width, height, DEFAULT_WIDTH, DEFAULT_HEIGHT, MIN_WIDTH, MIN_HEIGHT)
	h.pending_width, h.pending_height = h.width, h.height
	h.scale = 120
	h.pending_scale = 120
	h.titlebar_option = options.titlebar
	if desktop, found := os.lookup_env("XDG_CURRENT_DESKTOP", context.temp_allocator); found {
		h.desktop_move_cursor = desktop_owns_move_cursor(desktop)
	}
	h.resizable = options.resizable
	h.fixed_width = h.width
	h.fixed_height = h.height
	h.drag_rect = {0, 0, TITLE_REGION_W, TITLE_REGION_H}
	h.repeat_rate = 25
	h.repeat_delay = 600
	if plat.init(&h.frames, h.slots[:], FRAME_BUFFERS_PER_POOL) != .None {
		return false
	}
	h.opened = true
	if !connect_and_bind_globals(h) {
		close(h)
		return false
	}
	if !open_epoll_timer(h) {
		close(h)
		return false
	}
	if !create_toplevel_role(h, title) {
		close(h)
		return false
	}
	if !wait_first_configure(h) {
		close(h)
		return false
	}
	return true
}

// close releases every owned object. A zero or unopened host is
// a no-op. Held shm buffers are destroyed here only because the
// surface and connection are going away (teardown).
close :: proc(h: ^Host) {
	if h == nil || !h.opened {
		return
	}
	destroy_all_pools(h)
	destroy_cursor_buffers(h)
	if h.conn.open {
		if h.decoration != 0 {
			_ = request_empty(h, h.decoration, ZXDG_TOPLEVEL_DECORATION_V1_REQUEST_DESTROY)
		}
		if h.fractional != 0 {
			_ = request_empty(h, h.fractional, WP_FRACTIONAL_SCALE_V1_REQUEST_DESTROY)
		}
		if h.viewport != 0 {
			_ = request_empty(h, h.viewport, WP_VIEWPORT_REQUEST_DESTROY)
		}
		if h.toplevel != 0 {
			_ = request_empty(h, h.toplevel, XDG_TOPLEVEL_REQUEST_DESTROY)
		}
		if h.role != 0 {
			_ = request_empty(h, h.role, XDG_SURFACE_REQUEST_DESTROY)
		}
		if h.surface != 0 {
			_ = request_empty(h, h.surface, WL_SURFACE_REQUEST_DESTROY)
		}
		destroy_cursor_device(h)
		if h.pointer != 0 && h.seat_version >= 3 {
			_ = request_empty(h, h.pointer, WL_POINTER_REQUEST_RELEASE)
		}
		if h.keyboard != 0 && h.seat_version >= 3 {
			_ = request_empty(h, h.keyboard, WL_KEYBOARD_REQUEST_RELEASE)
		}
		if h.cursor_manager != 0 {
			_ = request_empty(h, h.cursor_manager, WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_DESTROY)
		}
		if h.decoration_manager != 0 {
			_ = request_empty(h, h.decoration_manager, ZXDG_DECORATION_MANAGER_V1_REQUEST_DESTROY)
		}
		if h.scale_manager != 0 {
			_ = request_empty(h, h.scale_manager, WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_DESTROY)
		}
		if h.viewporter != 0 {
			_ = request_empty(h, h.viewporter, WP_VIEWPORTER_REQUEST_DESTROY)
		}
		if h.wm_base != 0 {
			_ = request_empty(h, h.wm_base, XDG_WM_BASE_REQUEST_DESTROY)
		}
		if h.seat != 0 && h.seat_version >= 5 {
			_ = request_empty(h, h.seat, WL_SEAT_REQUEST_RELEASE)
		}
		_ = wayland.flush(&h.conn)
	}
	if h.timer_open {
		_ = linux.close(h.timer)
	}
	if h.epoll_open {
		_ = linux.close(h.epoll_fd)
	}
	xkb.unload(&h.xkb)
	wayland.close(&h.conn)
	h^ = {}
}

// request_frame asks for one Frame delivery. It is safe to call
// repeatedly; exactly one Frame follows per request.
request_frame :: proc(h: ^Host) {
	if h != nil && h.opened && !h.closed {
		h.frame_wanted = true
	}
}

@(private, require_results)
frame_deliverable :: proc(h: ^Host) -> bool {
	if !h.frame_wanted || !h.configured || h.closed || h.size_pending || h.ack_pending || h.scale_pending {
		return false
	}
	if h.drawing_handle.token != 0 || !buffer_free(h) {
		return false
	}
	if h.ever_presented && !h.callback_ready {
		return false
	}
	return true
}

// next blocks until input, a deliverable Frame, or Quit. A false
// return is fatal; the caller closes the host.
@(require_results)
next :: proc(h: ^Host) -> (Event, bool) {
	if h == nil || !h.opened {
		return {}, false
	}
	for {
		if ev, ok := queue_pop(h); ok {
			return ev, true
		}
		if h.quit_pending {
			return Event{kind = .Quit}, true
		}
		if frame_deliverable(h) {
			h.frame_wanted = false
			h.callback_ready = false
			return Event{kind = .Frame}, true
		}
		if h.ack_pending || h.scale_pending {
			done, fatal := complete_pending(h)
			if fatal {
				return {}, false
			}
			if done {
				continue
			}
		}
		// Drain already-read wire events before reading the
		// socket again; pause at QUEUE_PAUSE queued entries so
		// the caller makes progress and nothing is lost.
		drained := false
		for {
			ev, ev_ok, ee := wayland.next_event(&h.conn)
			if ee != nil {
				return {}, false
			}
			if !ev_ok {
				break
			}
			drained = true
			if !handle_wire_event(h, &ev) {
				return {}, false
			}
			if h.queue_count >= QUEUE_PAUSE || h.quit_pending {
				break
			}
		}
		if drained && wayland.flush(&h.conn) != nil {
			return {}, false
		}
		if h.queue_count > 0 || h.quit_pending {
			continue
		}
		if frame_deliverable(h) {
			continue
		}
		if drained && (h.ack_pending || h.scale_pending) {
			continue
		}
		ready: [8]linux.EPoll_Event
		n, e := linux.epoll_wait(h.epoll_fd, raw_data(ready[:]), len(ready), -1)
		if e == .EINTR {
			continue
		}
		if e != nil {
			return {}, false
		}
		for i in 0 ..< int(n) {
			switch ready[i].data.u64 {
			case TAG_REPEAT:
				if !read_repeat(h) {
					return {}, false
				}
			case TAG_DISPLAY:
				if _, re := wayland.read_events(&h.conn); re != nil {
					return {}, false
				}
			case:
			}
		}
	}
}

// begin acquires a free buffer for a full-canvas render.
@(require_results)
begin :: proc(h: ^Host) -> (canvas.Canvas, bool) {
	if h == nil || !h.opened || h.closed || !h.configured || h.size_pending || h.ack_pending || h.scale_pending {
		return {}, false
	}
	if h.drawing_handle.token != 0 {
		return {}, false
	}
	entry := current_entry(h)
	if entry == nil {
		return {}, false
	}
	hh, ferr := plat.acquire(&h.frames)
	if ferr != .None || hh.pool != entry.id || hh.slot >= FRAME_BUFFERS_PER_POOL {
		if ferr == .None {
			_ = plat.cancel(&h.frames, hh)
		}
		return {}, false
	}
	// Bounds proof: create_pool_os rejects pixel counts above
	// 268435455 and maps 2 buffers page-aligned; entry dims were
	// checked positive by current_entry and hh.slot < 2 above, so
	// base+count stays inside the mapping and is 4-byte aligned.
	count := int(entry.pixel_width) * int(entry.pixel_height)
	base := int(hh.slot) * count
	pixels := ([^]u32)(entry.pixels)[base:][:count]
	h.drawing_handle = hh
	return canvas.canvas_make(pixels, entry.pixel_width, entry.pixel_height, entry.pixel_width), true
}

@(private, require_results)
send_window_geometry :: proc(h: ^Host) -> bool {
	if h.role == 0 || h.width <= 0 || h.height <= 0 {
		return true
	}
	return request_quad(h, h.role, XDG_SURFACE_REQUEST_SET_WINDOW_GEOMETRY, 0, 0, h.width, h.height)
}

@(private, require_results)
preflight_present :: proc(h: ^Host) -> bool {
	if h.viewport != 0 {
		if !request_pair(h, h.viewport, WP_VIEWPORT_REQUEST_SET_DESTINATION, h.width, h.height) {
			return false
		}
	} else if h.surface_version >= 3 {
		scale := h.scale / 120
		if scale == 0 {
			scale = 1
		}
		if !request_uint(h, h.surface, WL_SURFACE_REQUEST_SET_BUFFER_SCALE, scale) {
			return false
		}
	}
	return send_window_geometry(h)
}

@(private, require_results)
present_after_submit :: proc(h: ^Host, entry: ^Pool_Entry, slot: int) -> bool {
	m: wayland.Message
	wayland.message_begin(&m, h.surface, WL_SURFACE_REQUEST_ATTACH)
	wayland.put_object(&m, entry.buffers[slot])
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	wayland.message_begin(&m, h.surface, WL_SURFACE_REQUEST_DAMAGE_BUFFER)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, 0)
	wayland.put_int(&m, entry.pixel_width)
	wayland.put_int(&m, entry.pixel_height)
	if wayland.send(&h.conn, &m) != nil {
		return false
	}
	id, ok := create_child(h, h.surface, WL_SURFACE_REQUEST_FRAME, 0, false)
	if !ok {
		return false
	}
	h.callback = id
	h.frame_pending = true
	h.callback_ready = false
	h.ever_presented = true
	if !request_empty(h, h.surface, WL_SURFACE_REQUEST_COMMIT) {
		return false
	}
	return wayland.flush(&h.conn) == nil
}

// present commits the buffer drawn by begin. Preflight runs
// while the buffer is Drawing (failure cancels safely); submit
// marks it Held BEFORE attach/commit may hit the wire, and any
// error after submit leaves it Held until release or teardown.
@(require_results)
present :: proc(h: ^Host) -> bool {
	if h == nil || !h.opened || h.drawing_handle.token == 0 {
		return false
	}
	hh := h.drawing_handle
	h.drawing_handle = {}
	idx := pool_entry_by_id(h, hh.pool)
	if idx < 0 || hh.slot >= FRAME_BUFFERS_PER_POOL {
		return false
	}
	entry := &h.pools[idx]
	if entry.pixels == nil {
		return false
	}
	slot := int(hh.slot)
	if h.size_pending || h.ack_pending || h.scale_pending || h.closed {
		_ = plat.cancel(&h.frames, hh)
		entry.slot_free[slot] = true
		reclaim_drained_pools(h)
		return false
	}
	if !preflight_present(h) {
		_ = plat.cancel(&h.frames, hh)
		entry.slot_free[slot] = true
		reclaim_drained_pools(h)
		return false
	}
	serr := plat.submit(&h.frames, hh)
	if serr != .None {
		if serr == .Pool_Retired {
			_ = plat.cancel(&h.frames, hh)
			entry.slot_free[slot] = true
			reclaim_drained_pools(h)
		}
		return false
	}
	entry.submitted[slot] = hh
	entry.slot_free[slot] = false
	return present_after_submit(h, entry, slot)
}
