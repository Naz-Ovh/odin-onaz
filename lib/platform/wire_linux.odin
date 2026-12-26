package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Protocol constants for the Linux Wayland backend. Codes follow the
// xdg-shell, zxdgv1 decoration, wp_viewporter, and fractional
// scale protocols; the decoration codes are isolated here so a
// compositor without the manager simply never binds them.

WL_CALLBACK_EVENT_DONE :: 0

WL_COMPOSITOR_INTERFACE :: "wl_compositor"
WL_COMPOSITOR_REQUEST_CREATE_SURFACE :: 0

WL_SHM_INTERFACE :: "wl_shm"
WL_SHM_REQUEST_CREATE_POOL :: 0
WL_SHM_POOL_REQUEST_CREATE_BUFFER :: 0
WL_SHM_POOL_REQUEST_DESTROY :: 1

WL_BUFFER_REQUEST_DESTROY :: 0
WL_BUFFER_EVENT_RELEASE :: 0

WL_SURFACE_REQUEST_DESTROY :: 0
WL_SURFACE_REQUEST_ATTACH :: 1
WL_SURFACE_REQUEST_FRAME :: 3
WL_SURFACE_REQUEST_COMMIT :: 6
WL_SURFACE_REQUEST_SET_BUFFER_SCALE :: 8
WL_SURFACE_REQUEST_DAMAGE_BUFFER :: 9
WL_SURFACE_EVENT_ENTER :: 0
WL_SURFACE_EVENT_LEAVE :: 1
WL_SURFACE_EVENT_PREFERRED_BUFFER_SCALE :: 2

WL_SEAT_INTERFACE :: "wl_seat"
WL_SEAT_REQUEST_GET_POINTER :: 0
WL_SEAT_REQUEST_GET_KEYBOARD :: 1
WL_SEAT_REQUEST_GET_TOUCH :: 2
WL_SEAT_REQUEST_RELEASE :: 3
WL_SEAT_EVENT_CAPABILITIES :: 0

WL_POINTER_REQUEST_RELEASE :: 1
WL_POINTER_EVENT_ENTER :: 0
WL_POINTER_EVENT_LEAVE :: 1
WL_POINTER_EVENT_MOTION :: 2
WL_POINTER_EVENT_BUTTON :: 3
WL_POINTER_EVENT_AXIS :: 4
WL_POINTER_EVENT_FRAME :: 5
WL_POINTER_EVENT_AXIS_SOURCE :: 6
WL_POINTER_EVENT_AXIS_STOP :: 7
WL_POINTER_EVENT_AXIS_DISCRETE :: 8
WL_POINTER_EVENT_AXIS_VALUE120 :: 9
WL_POINTER_EVENT_AXIS_RELATIVE_DIRECTION :: 10

POINTER_AXIS_SOURCE_WHEEL :: 0
POINTER_AXIS_SOURCE_FINGER :: 1
POINTER_AXIS_SOURCE_CONTINUOUS :: 2
POINTER_AXIS_SOURCE_WHEEL_TILT :: 3

WL_KEYBOARD_REQUEST_RELEASE :: 0
WL_KEYBOARD_EVENT_KEYMAP :: 0
WL_KEYBOARD_EVENT_ENTER :: 1
WL_KEYBOARD_EVENT_LEAVE :: 2
WL_KEYBOARD_EVENT_KEY :: 3
WL_KEYBOARD_EVENT_MODIFIERS :: 4
WL_KEYBOARD_EVENT_REPEAT_INFO :: 5

XDG_WM_BASE_INTERFACE :: "xdg_wm_base"
XDG_WM_BASE_REQUEST_DESTROY :: 0
XDG_WM_BASE_REQUEST_GET_XDG_SURFACE :: 2
XDG_WM_BASE_REQUEST_PONG :: 3
XDG_WM_BASE_EVENT_PING :: 0

XDG_SURFACE_REQUEST_DESTROY :: 0
XDG_SURFACE_REQUEST_GET_TOPLEVEL :: 1
XDG_SURFACE_REQUEST_SET_WINDOW_GEOMETRY :: 3
XDG_SURFACE_REQUEST_ACK_CONFIGURE :: 4
XDG_SURFACE_EVENT_CONFIGURE :: 0

XDG_TOPLEVEL_REQUEST_DESTROY :: 0
XDG_TOPLEVEL_REQUEST_SET_TITLE :: 2
XDG_TOPLEVEL_REQUEST_SET_APP_ID :: 3
XDG_TOPLEVEL_REQUEST_SET_MAX_SIZE :: 7
XDG_TOPLEVEL_REQUEST_SET_MAXIMIZED :: 9
XDG_TOPLEVEL_REQUEST_UNSET_MAXIMIZED :: 10
XDG_TOPLEVEL_REQUEST_SET_MINIMIZED :: 13
XDG_TOPLEVEL_REQUEST_SET_FULLSCREEN :: 11
XDG_TOPLEVEL_REQUEST_UNSET_FULLSCREEN :: 12
XDG_TOPLEVEL_REQUEST_MOVE :: 5
XDG_TOPLEVEL_REQUEST_RESIZE :: 6
XDG_TOPLEVEL_REQUEST_SET_MIN_SIZE :: 8
XDG_TOPLEVEL_EVENT_CONFIGURE :: 0
XDG_TOPLEVEL_EVENT_CLOSE :: 1
XDG_TOPLEVEL_EVENT_CONFIGURE_BOUNDS :: 2

WP_VIEWPORTER_INTERFACE :: "wp_viewporter"
WP_VIEWPORTER_REQUEST_DESTROY :: 0
WP_VIEWPORTER_REQUEST_GET_VIEWPORT :: 1
WP_VIEWPORT_REQUEST_DESTROY :: 0
WP_VIEWPORT_REQUEST_SET_DESTINATION :: 2

WP_FRACTIONAL_SCALE_MANAGER_V1_INTERFACE :: "wp_fractional_scale_manager_v1"
WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_DESTROY :: 0
WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_GET_FRACTIONAL_SCALE :: 1
WP_FRACTIONAL_SCALE_V1_REQUEST_DESTROY :: 0
WP_FRACTIONAL_SCALE_V1_EVENT_PREFERRED_SCALE :: 0

ZXDG_DECORATION_MANAGER_V1_INTERFACE :: "zxdg_decoration_manager_v1"
ZXDG_DECORATION_MANAGER_V1_REQUEST_DESTROY :: 0
ZXDG_DECORATION_MANAGER_V1_REQUEST_GET_TOPLEVEL_DECORATION :: 1
ZXDG_TOPLEVEL_DECORATION_V1_REQUEST_DESTROY :: 0
ZXDG_TOPLEVEL_DECORATION_V1_REQUEST_SET_MODE :: 1
ZXDG_TOPLEVEL_DECORATION_V1_EVENT_CONFIGURE :: 0

DECORATION_MODE_CLIENT_SIDE :: 1
DECORATION_MODE_SERVER_SIDE :: 2


WP_CURSOR_SHAPE_MANAGER_V1_INTERFACE :: "wp_cursor_shape_manager_v1"
WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_DESTROY :: 0
WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_GET_POINTER :: 1
WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_DESTROY :: 0
WP_CURSOR_SHAPE_DEVICE_V1_REQUEST_SET_SHAPE :: 1
WL_POINTER_REQUEST_SET_CURSOR :: 0

WP_PRESENTATION_INTERFACE :: "wp_presentation"
WP_PRESENTATION_REQUEST_DESTROY :: 0
WP_PRESENTATION_REQUEST_FEEDBACK :: 1
WP_PRESENTATION_EVENT_CLOCK_ID :: 0
WP_PRESENTATION_FEEDBACK_EVENT_SYNC_OUTPUT :: 0
WP_PRESENTATION_FEEDBACK_EVENT_PRESENTED :: 1
WP_PRESENTATION_FEEDBACK_EVENT_DISCARDED :: 2

SHM_FORMAT_ARGB8888 :: 0
SEAT_CAPABILITY_POINTER :: 1
SEAT_CAPABILITY_KEYBOARD :: 2
SEAT_CAPABILITY_TOUCH :: 4
KEYMAP_FORMAT_XKB_V1 :: 1
INPUT_STATE_PRESSED :: 1
POINTER_AXIS_VERTICAL :: 0
POINTER_AXIS_HORIZONTAL :: 1
BUTTON_LEFT :: 0x110
BUTTON_RIGHT :: 0x111
BUTTON_MIDDLE :: 0x112


TAG_DISPLAY :: 1
TAG_REPEAT :: 2
TAG_WAKE :: 3
// TAG_EXTERNAL_BASE + slot: one app-registered fd each
// (external_linux.odin). The block sits above the clipboard
// write tags (TAG_CLIP_WRITE_BASE = 100) and is disjoint from
// them because EXT_MAX_WAITS is far smaller than 100.
TAG_EXTERNAL_BASE :: 200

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
request_empty :: proc(b: ^Linux_Backend, object: u32, opcode: u16) -> bool {
	if object == 0 {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	return wayland.send(&b.conn, &m) == nil
}

@(private, require_results)
request_uint :: proc(b: ^Linux_Backend, object: u32, opcode: u16, value: u32) -> bool {
	if object == 0 {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	wayland.put_uint(&m, value)
	return wayland.send(&b.conn, &m) == nil
}

@(private, require_results)
request_pair :: proc(b: ^Linux_Backend, object: u32, opcode: u16, a, c: i32) -> bool {
	if object == 0 {
		return false
	}
	m: wayland.Message
	build_pair_message(&m, object, opcode, a, c)
	return wayland.send(&b.conn, &m) == nil
}

@(private, require_results)
request_quad :: proc(b: ^Linux_Backend, object: u32, opcode: u16, a, c, d, e: i32) -> bool {
	if object == 0 {
		return false
	}
	m: wayland.Message
	wayland.message_begin(&m, object, opcode)
	wayland.put_int(&m, a)
	wayland.put_int(&m, c)
	wayland.put_int(&m, d)
	wayland.put_int(&m, e)
	return wayland.send(&b.conn, &m) == nil
}

@(private, require_results)
create_child :: proc(b: ^Linux_Backend, parent: u32, opcode: u16, arg: u32, has_arg: bool) -> (u32, bool) {
	if parent == 0 {
		return 0, false
	}
	id, err := wayland.new_id(&b.conn)
	if err != nil {
		return 0, false
	}
	m: wayland.Message
	wayland.message_begin(&m, parent, opcode)
	wayland.put_new_id(&m, id)
	if has_arg {
		wayland.put_object(&m, arg)
	}
	if wayland.send(&b.conn, &m) != nil {
		return 0, false
	}
	return id, true
}

@(private, require_results)
bind_global :: proc(b: ^Linux_Backend, g: wayland.Global) -> bool {
	if g.interface == wayland.WL_OUTPUT_INTERFACE {
		return bind_output(b, g)
	}
	target: ^u32
	version: u32
	switch g.interface {
	case WL_COMPOSITOR_INTERFACE:
		target = &b.compositor
		version = 6
	case WL_SHM_INTERFACE:
		target = &b.shm
		version = 1
	case WL_SEAT_INTERFACE:
		target = &b.seat
		version = 8
	case XDG_WM_BASE_INTERFACE:
		target = &b.wm_base
		version = 6
	case WP_VIEWPORTER_INTERFACE:
		target = &b.viewporter
		version = 1
	case WP_FRACTIONAL_SCALE_MANAGER_V1_INTERFACE:
		target = &b.scale_manager
		version = 1
	case ZXDG_DECORATION_MANAGER_V1_INTERFACE:
		target = &b.decoration_manager
		version = 1
	case wayland.WL_DATA_DEVICE_MANAGER_INTERFACE:
		target = &b.data_manager
		version = 3
	case WP_CURSOR_SHAPE_MANAGER_V1_INTERFACE:
		target = &b.cursor_manager
		version = 1
	case wayland.ZWP_TEXT_INPUT_MANAGER_V3_INTERFACE:
		target = &b.text_input_manager
		version = 1
	case wayland.ZWP_POINTER_GESTURES_V1_INTERFACE:
		target = &b.pointer_gestures
		version = 2
	case WP_PRESENTATION_INTERFACE:
		target = &b.presentation
		version = 2
	case:
		return true
	}
	if target^ != 0 {
		return true
	}
	version = min(version, g.version)
	id, err := wayland.bind(&b.conn, b.registry, g.name, g.interface, version)
	if err != nil {
		return false
	}
	target^ = id
	if target == &b.compositor {
		b.surface_version = version
	}
	if target == &b.seat {
		b.seat_version = version
	}
	return true
}

@(private, require_results)
connect_and_bind_globals :: proc(b: ^Linux_Backend) -> bool {
	if wayland.connect(&b.conn, b.allocator) != nil {
		return false
	}
	registry_id, rerr := wayland.get_registry(&b.conn)
	if rerr != nil {
		return false
	}
	b.registry = registry_id
	sync_id, serr := wayland.sync(&b.conn)
	if serr != nil {
		return false
	}
	if wayland.flush(&b.conn) != nil {
		return false
	}
	done := false
	for !done {
		if wayland.wait_readable(&b.conn, 1000) != nil {
			return false
		}
		if _, re := wayland.read_events(&b.conn); re != nil {
			return false
		}
		for {
			ev, ev_ok, ee := wayland.next_event(&b.conn)
			if ee != nil {
				return false
			}
			if !ev_ok {
				break
			}
			if ev.object == sync_id {
				done = true
			} else if ev.object == b.registry && ev.opcode == wayland.REGISTRY_GLOBAL {
				g, ge := wayland.read_global(&ev)
				if ge != .None || !bind_global(b, g) {
					return false
				}
			} else if ev.object == b.registry && ev.opcode == wayland.REGISTRY_GLOBAL_REMOVE {
				name, nok := arg_uint(&ev)
				if !nok || !output_remove_by_name(b, name) {
					return false
				}
			} else if oidx := output_idx_for_object(b, ev.object); oidx >= 0 {
				if !output_event(b, &b.outputs[oidx], &ev) {
					return false
				}
			} else if ev.object == b.seat && ev.opcode == WL_SEAT_EVENT_CAPABILITIES {
				caps, cok := arg_uint(&ev)
				if !cok || !update_capabilities(b, caps) {
					return false
				}
			}
		}
	}
	if b.compositor == 0 || b.surface_version < 4 || b.shm == 0 || b.seat == 0 || b.wm_base == 0 {
		return false
	}
	return true
}

// close_epoll_fds closes the epoll instance, the key-repeat
// timerfd and the wake eventfd. It is the failure path of
// ensure_epoll and part of connection teardown; app-registered
// external fds are never closed here (they belong to the app).
@(private)
close_epoll_fds :: proc(b: ^Linux_Backend) {
	if b.timer_open {
		_ = linux.close(b.timer)
		b.timer_open = false
	}
	if b.wake_open {
		_ = linux.close(b.wake_fd)
		b.wake_open = false
	}
	if b.epoll_open {
		_ = linux.close(b.epoll_fd)
		b.epoll_open = false
	}
}

// ensure_epoll creates the epoll instance, the key-repeat
// timerfd and the wake eventfd, and registers the two internal
// fds. It needs no Wayland connection, so an app can register an
// external wait (external_wait_register) and block in one wait
// before it opens its first window. Any failure closes what it
// opened and leaves epoll_open false.
@(private, require_results)
ensure_epoll :: proc(b: ^Linux_Backend) -> bool {
	if b.epoll_open {
		return true
	}
	efd, ee := linux.epoll_create1({.FDCLOEXEC})
	if ee != nil {
		return false
	}
	b.epoll_fd = efd
	b.epoll_open = true
	tfd, tfe := linux.timerfd_create(.MONOTONIC, {.NONBLOCK, .CLOEXEC})
	if tfe != nil {
		close_epoll_fds(b)
		return false
	}
	b.timer = tfd
	b.timer_open = true
	ready := linux.EPoll_Event{events = {.IN}, data = {u64 = TAG_REPEAT}}
	if linux.epoll_ctl(efd, .ADD, b.timer, &ready) != nil {
		close_epoll_fds(b)
		return false
	}
	wfd, we := linux.eventfd(0, {.NONBLOCK, .CLOEXEC})
	if we != nil {
		close_epoll_fds(b)
		return false
	}
	b.wake_fd = wfd
	b.wake_open = true
	ready.data.u64 = TAG_WAKE
	if linux.epoll_ctl(efd, .ADD, b.wake_fd, &ready) != nil {
		close_epoll_fds(b)
		return false
	}
	return true
}

// open_backend_fds opens the wait machinery (ensure_epoll),
// adds the Wayland display fd to it and loads xkb. Any failure
// leaves the partially opened fds for the caller's connection
// teardown to close.
@(private, require_results)
open_backend_fds :: proc(b: ^Linux_Backend) -> bool {
	if !ensure_epoll(b) {
		return false
	}
	ready := linux.EPoll_Event{events = {.IN}, data = {u64 = TAG_DISPLAY}}
	if linux.epoll_ctl(b.epoll_fd, .ADD, b.conn.fd, &ready) != nil {
		return false
	}
	if xkb.load(&b.xkb) != nil {
		return false
	}
	return true
}
