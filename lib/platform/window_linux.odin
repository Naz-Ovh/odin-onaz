package platform

import "base:runtime"
import "core:os"
import "core:sys/linux"
import "onaz:platform/linux/wayland"
import "onaz:platform/linux/xkb"

// Linux Wayland implementation of the window/event contract in
// window.odin. One backend owns one Wayland connection, one epoll
// instance (display + key-repeat timerfd + wake eventfd), the seat
// pointer/keyboard objects and the xkb state; each open window owns
// its surface/toplevel, shm pools and gesture/cursor state. Helper
// files in this package split the work by responsibility:
// wire_linux.odin (protocol + requests), convert_linux.odin (pure
// conversions), pools_linux.odin (shm buffers+present),
// input_linux.odin (queue, pointer, keyboard, repeat),
// toplevel_linux.odin (configure/scale/decoration wire),
// outputs_linux.odin (wl_output tracking/scale precedence),
// ime_linux.odin (text-input-v3) and touch_linux.odin (touch +
// pointer gestures), cursor_linux.odin + cursor_draw_linux.odin
// (cursor shapes), and events_linux.odin (wait_events/wake).

MAX_WINDOWS :: 8
MIN_WIDTH :: 640
MIN_HEIGHT :: 420
DEFAULT_WIDTH :: 960
DEFAULT_HEIGHT :: 640
APP_ID :: "onaz"
SCRATCH_CAP :: 16384

// Linux_Backend is the per-Platform backend state behind
// Platform.backend. The zero value is valid; platform_init fills
// the focus indices and the allocator. The connection (and epoll,
// timerfd, eventfd, xkb) is opened lazily by the first
// window_open, so platform_init never fails for want of a
// compositor.
Linux_Backend :: struct {
	allocator:          runtime.Allocator,
	conn:               wayland.Connection,
	connected:          bool,
	epoll_fd:           linux.Fd,
	epoll_open:         bool,
	timer:              linux.Fd,
	timer_open:         bool,
	wake_fd:            linux.Fd,
	wake_open:          bool,
	registry:           u32,
	compositor:         u32,
	shm:                u32,
	wm_base:            u32,
	seat:               u32,
	viewporter:         u32,
	scale_manager:      u32,
	decoration_manager: u32,
	cursor_manager:     u32,
	presentation:       u32,
	pres_clock_id:      u32,
	pres_has_clock:     bool,
	pres_feedbacks:     [PRES_FEEDBACK_MAX]Pres_Feedback,
	surface_version:    u32,
	seat_version:       u32,
	seat_caps:          u32,
	pointer:            u32,
	keyboard:           u32,
	data_manager:       u32,
	data_device:        u32,
	outputs:             [MAX_OUTPUTS]Output_Entry,
	text_input_manager:  u32,
	pointer_gestures:    u32,
	text_input:          u32,
	ti_window:           int,
	ti_commit_count:     u32,
	ti_last_done_serial: u32,
	ti_serial_mismatches: int,
	ti_dropped_deletes:  int,
	ti_dropped_bytes:    int,
	ti_preedit_buf:      [IME_TEXT_CAP]byte,
	ti_preedit_len:      int,
	ti_preedit_cb:       i32,
	ti_preedit_ce:       i32,
	ti_preedit_pending:  bool,
	ti_commit_buf:       [IME_TEXT_CAP]byte,
	ti_commit_len:       int,
	ti_delete_before:    u32,
	ti_delete_after:     u32,
	ti_applied_preedit:  bool,
	touch:               u32,
	touch_id:            i32,
	touch_active:        bool,
	touch_window:        int,
	touch_serial:        u32,
	touch_gesture:       bool,
	gesture_swipe:       u32,
	gesture_pinch:       u32,
	swipe_window:        int,
	swipe_active:        bool,
	pinch_window:        int,
	pinch_active:        bool,
	last_serial:         u32,
	offers:             [DATA_OFFER_SLOTS]Data_Offer,
	selection_offer:     u32,
	drop_offer:          u32,
	offer_pending:       u32,
	drop_window:         int,
	receiving:           bool,
	clip_source:         u32,
	clip_text:           []u8,
	clip_writes:         [MAX_CLIP_WRITES]Clip_Write,
	drop_buf:            [DROP_READ_CAP]u8,
	drop_slots:          [2]Drop_Storage,
	batch_paths:         [MAX_DROP_PATHS]string,
	cursor_device:      u32,
	cursor_sent_valid:  bool,
	cursor_serial_sent: u32,
	cursor_shape_sent:  u32,
	cursor_fb:          [CURSOR_FALLBACK_COUNT]Cursor_Buffer,
	xkb:                xkb.Keyboard,
	repeat_rate:        i32,
	repeat_delay:       i32,
	repeat_key:         u32,
	repeating:          bool,
	repeat_window:      int,
	last_key_serial:    u32,
	key_buf:            [128]byte,
	waits:              External_Waits,
	wait_handles:       [EXT_MAX_WAITS]External_Handle,
	queue:              [QUEUE_CAP]Queue_Entry,
	queue_head:         int,
	queue_count:        int,
	batch:              [QUEUE_CAP]Event,
	scratch:            [SCRATCH_CAP]byte,
	scratch_used:       int,
	windows:            [MAX_WINDOWS]Linux_Window,
	pointer_focus:      int,
	keyboard_focus:     int,
	desktop_move_cursor: bool,
}

// Linux_Window is one open toplevel. A closed slot keeps only its
// generation, so a stale Window_Handle never matches again.
Linux_Window :: struct {
	occupied:           bool,
	generation:         u32,
	handle:             Window_Handle,
	surface:            u32,
	viewport:           u32,
	fractional:         u32,
	role:               u32,
	toplevel:           u32,
	is_popup:            bool,
	popup:               u32,
	parent_idx:          int,
	decoration:         u32,
	decoration_mode:    u32,
	callback:           u32,
	callback_time:      u32,
	width:              i32,
	height:             i32,
	pending_width:      i32,
	pending_height:     i32,
	fixed_width:        i32,
	fixed_height:       i32,
	min_w:              i32,
	min_h:              i32,
	max_w:              i32,
	max_h:              i32,
	titlebar_option:    Titlebar,
	resizable:          bool,
	fixed:              bool,
	scale:              u32,
	pending_scale:      u32,
	configured:         bool,
	closed:             bool,
	size_pending:       bool,
	ack_pending:        bool,
	scale_pending:      bool,
	ack_serial:         u32,
	maximized:          bool,
	minimized:          bool,
	frame_pending:      bool,
	callback_ready:     bool,
	ever_presented:     bool,
	frame_wanted:       bool,
	close_delivered:    bool,
	frames:             Frame_Buffers,
	slots:              [FRAME_SLOTS]Buffer_Slot,
	pools:              [FRAME_POOLS_MAX]Pool_Entry,
	current_idx:        int,
	pointer_x:          i32,
	pointer_y:          i32,
	pointer_inside:     bool,
	kbd_focused:        bool,
	enter_serial:       u32,
	drag_rect:          Rect,
	gesture_button:     u32,
	drag_pending:       bool,
	drag_active:        bool,
	drag_serial:        u32,
	drag_press_x:       i32,
	drag_press_y:       i32,
	drag_press_time:    u32,
	has_last_click:     bool,
	last_click_time:    u32,
	last_click_x:       i32,
	last_click_y:       i32,
	cursor_want:        Cursor_Kind,
	ime_rect:           Rect,
	held_buttons:       [4]u32,
	held_count:         int,
	axis_x:             f64,
	axis_y:             f64,
	axis_v120_x:        i32,
	axis_v120_y:        i32,
	axis_v120_seen:     bool,
	axis_source:        u32,
	axis_source_seen:   bool,
	wheel_acc_x:        f64,
	wheel_acc_y:        f64,
	axis_time:          u32,
	timing:             Present_Stats,
	last_logical_w:     i32,
	last_logical_h:     i32,
	last_scale:         u32,
	output_obj:         u32,
	fractional_seen:    bool,
	fractional_scale:   u32,
	pref_seen:          bool,
	pref_scale:         u32,
	fullscreen:         bool,
	want_text_input:    bool,
	ime_active:         bool,
	// Draw-in-place present (draw_linux.odin): the slot reserved
	// by window_acquire_draw, the pool it came from, the stale
	// rects reported to the app (clipped at acquire) and the
	// handle that present submits or cancel drops.
	draw_active:        bool,
	draw_pool:          Pool_Id,
	draw_slot:          int,
	draw_handle:        Buffer_Handle,
	draw_stale:         [POOL_STALE_MAX]Rect,
	draw_stale_n:       int,
	draw_full:          bool,
}

@(private, require_results)
backend_of :: proc(p: ^Platform) -> ^Linux_Backend {
	if p == nil {
		return nil
	}
	return cast(^Linux_Backend)p.backend
}

@(private, require_results)
window_lookup :: proc(b: ^Linux_Backend, h: Window_Handle) -> (int, bool) {
	if b == nil || h == 0 {
		return -1, false
	}
	slot, ok := window_handle_slot(h)
	if !ok || slot >= MAX_WINDOWS {
		return -1, false
	}
	idx := int(slot)
	w := &b.windows[idx]
	if !w.occupied || w.handle != h {
		return -1, false
	}
	return idx, true
}

@(private, require_results)
lookup_window :: proc(p: ^Platform, h: Window_Handle) -> (b: ^Linux_Backend, idx: int, err: Error) {
	b = backend_of(p)
	if b == nil {
		return nil, -1, Platform_Error.Bad_Input
	}
	found, ok := window_lookup(b, h)
	if !ok {
		return b, -1, Platform_Error.Bad_Handle
	}
	return b, found, nil
}

@(private)
close_window_os :: proc(b: ^Linux_Backend, idx: int) {
	if idx < 0 || idx >= MAX_WINDOWS {
		return
	}
	w := &b.windows[idx]
	if !w.occupied {
		return
	}
	// Popups parented here cannot outlive their parent
	// surface; close them first (recursion depth <= slots).
	for i in 0 ..< MAX_WINDOWS {
		if i != idx && b.windows[i].occupied && b.windows[i].is_popup && b.windows[i].parent_idx == idx {
			close_window_os(b, i)
		}
	}
	w = &b.windows[idx]
	pres_release_window(b, idx)
	destroy_all_pools(b, w)
	if b.conn.open {
		if w.decoration != 0 {
			_ = request_empty(b, w.decoration, ZXDG_TOPLEVEL_DECORATION_V1_REQUEST_DESTROY)
		}
		if w.fractional != 0 {
			_ = request_empty(b, w.fractional, WP_FRACTIONAL_SCALE_V1_REQUEST_DESTROY)
		}
		if w.viewport != 0 {
			_ = request_empty(b, w.viewport, WP_VIEWPORT_REQUEST_DESTROY)
		}
		if w.toplevel != 0 {
			_ = request_empty(b, w.toplevel, XDG_TOPLEVEL_REQUEST_DESTROY)
		}
		if w.popup != 0 {
			_ = request_empty(b, w.popup, wayland.XDG_POPUP_REQUEST_DESTROY)
		}
		if w.role != 0 {
			_ = request_empty(b, w.role, XDG_SURFACE_REQUEST_DESTROY)
		}
		if w.surface != 0 {
			_ = request_empty(b, w.surface, WL_SURFACE_REQUEST_DESTROY)
		}
		_ = wayland.flush(&b.conn)
	}
	if b.pointer_focus == idx {
		b.pointer_focus = -1
	}
	if b.keyboard_focus == idx {
		b.keyboard_focus = -1
	}
	if b.repeat_window == idx {
		b.repeat_window = -1
		_ = set_repeat(b, false)
	}
	gen := w.generation
	w^ = {}
	w.generation = gen
	w.current_idx = -1
	w.parent_idx = -1
}

@(private)
close_connection :: proc(b: ^Linux_Backend) {
	if b == nil {
		return
	}
	for i in 0 ..< MAX_WINDOWS {
		close_window_os(b, i)
	}
	cleanup_clipboard(b)
	destroy_cursor_buffers(b)
	destroy_cursor_device(b)
	if b.conn.open {
		if b.text_input != 0 {
			_ = request_empty(b, b.text_input, wayland.ZWP_TEXT_INPUT_V3_REQUEST_DESTROY)
		}
		if b.gesture_swipe != 0 {
			_ = request_empty(b, b.gesture_swipe, wayland.ZWP_POINTER_GESTURE_SWIPE_V1_REQUEST_DESTROY)
		}
		if b.gesture_pinch != 0 {
			_ = request_empty(b, b.gesture_pinch, wayland.ZWP_POINTER_GESTURE_PINCH_V1_REQUEST_DESTROY)
		}
		if b.touch != 0 && b.seat_version >= 3 {
			_ = request_empty(b, b.touch, wayland.WL_TOUCH_REQUEST_RELEASE)
		}
		for i in 0 ..< MAX_OUTPUTS {
			if b.outputs[i].occupied && b.outputs[i].version >= 3 {
				_ = request_empty(b, b.outputs[i].object, wayland.WL_OUTPUT_REQUEST_RELEASE)
			}
		}
		if b.pointer != 0 && b.seat_version >= 3 {
			_ = request_empty(b, b.pointer, WL_POINTER_REQUEST_RELEASE)
		}
		if b.keyboard != 0 && b.seat_version >= 3 {
			_ = request_empty(b, b.keyboard, WL_KEYBOARD_REQUEST_RELEASE)
		}
		if b.cursor_manager != 0 {
			_ = request_empty(b, b.cursor_manager, WP_CURSOR_SHAPE_MANAGER_V1_REQUEST_DESTROY)
		}
		if b.presentation != 0 {
			_ = request_empty(b, b.presentation, WP_PRESENTATION_REQUEST_DESTROY)
		}
		if b.decoration_manager != 0 {
			_ = request_empty(b, b.decoration_manager, ZXDG_DECORATION_MANAGER_V1_REQUEST_DESTROY)
		}
		if b.scale_manager != 0 {
			_ = request_empty(b, b.scale_manager, WP_FRACTIONAL_SCALE_MANAGER_V1_REQUEST_DESTROY)
		}
		if b.viewporter != 0 {
			_ = request_empty(b, b.viewporter, WP_VIEWPORTER_REQUEST_DESTROY)
		}
		if b.wm_base != 0 {
			_ = request_empty(b, b.wm_base, XDG_WM_BASE_REQUEST_DESTROY)
		}
		if b.seat != 0 && b.seat_version >= 5 {
			_ = request_empty(b, b.seat, WL_SEAT_REQUEST_RELEASE)
		}
		_ = wayland.flush(&b.conn)
	}
	close_epoll_fds(b)
	// External registrations die with the epoll set; the fds
	// belong to the app and are never closed here.
	b.waits = {}
	b.wait_handles = {}
	xkb.unload(&b.xkb)
	wayland.close(&b.conn)
	b.connected = false
	b.registry = 0
	b.compositor = 0
	b.shm = 0
	b.wm_base = 0
	b.seat = 0
	b.viewporter = 0
	b.scale_manager = 0
	b.decoration_manager = 0
	b.cursor_manager = 0
	b.presentation = 0
	b.pres_clock_id = 0
	b.pres_has_clock = false
	b.pres_feedbacks = {}
	b.surface_version = 0
	b.seat_version = 0
	b.seat_caps = 0
	b.pointer = 0
	b.keyboard = 0
	b.touch = 0
	b.text_input = 0
	b.text_input_manager = 0
	b.pointer_gestures = 0
	b.gesture_swipe = 0
	b.gesture_pinch = 0
	b.ti_window = -1
	b.touch_window = -1
	b.swipe_window = -1
	b.pinch_window = -1
	b.ti_commit_count = 0
	b.ti_last_done_serial = 0
	b.ti_serial_mismatches = 0
	b.ti_dropped_deletes = 0
	b.ti_dropped_bytes = 0
	for i in 0 ..< MAX_OUTPUTS {
		b.outputs[i] = {}
	}
	reset_ti_pending(b)
	b.cursor_device = 0
	b.pointer_focus = -1
	b.keyboard_focus = -1
	b.drop_window = -1
	b.last_serial = 0
	b.repeating = false
	b.repeat_window = -1
	b.queue_head = 0
	b.queue_count = 0
	b.scratch_used = 0
}

@(private, require_results)
ensure_connected :: proc(b: ^Linux_Backend) -> bool {
	if b.connected {
		return true
	}
	if desktop, found := os.lookup_env("XDG_CURRENT_DESKTOP", context.temp_allocator); found {
		b.desktop_move_cursor = desktop_owns_move_cursor(desktop)
	}
	ok := connect_and_bind_globals(b)
	if ok {
		ok = open_backend_fds(b)
	}
	if !ok {
		close_connection(b)
		return false
	}
	b.connected = true
	return true
}

@(private)
refresh_fixed :: proc(w: ^Linux_Window) {
	w.fixed = w.min_w > 0 && w.max_w == w.min_w && w.min_h > 0 && w.max_h == w.min_h
	w.resizable = !w.fixed
}

// platform_init allocates a Platform and its Linux backend with
// allocator. Connecting to a compositor is deferred to the first
// window_open, so init succeeds with no Wayland session.
@(require_results)
platform_init :: proc(allocator := context.allocator) -> (^Platform, Error) {
	p, perr := new(Platform, allocator)
	if perr != nil {
		return nil, perr
	}
	b, berr := new(Linux_Backend, allocator)
	if berr != nil {
		free(p, allocator)
		return nil, berr
	}
	b.allocator = allocator
	b.pointer_focus = -1
	b.keyboard_focus = -1
	b.drop_window = -1
	b.repeat_window = -1
	b.ti_window = -1
	b.touch_window = -1
	b.swipe_window = -1
	b.pinch_window = -1
	b.repeat_rate = 25
	b.repeat_delay = 600
	for i in 0 ..< MAX_WINDOWS {
		b.windows[i].current_idx = -1
	}
	p.allocator = allocator
	p.backend = b
	return p, nil
}

// platform_destroy closes every open window, releases the
// connection, epoll, timerfd, eventfd and xkb state, and frees
// the Platform and backend with the platform allocator. Nil is a
// no-op; callers close windows first (window_close).
platform_destroy :: proc(p: ^Platform) {
	if p == nil {
		return
	}
	b := backend_of(p)
	if b != nil {
		close_connection(b)
		free(b, p.allocator)
	}
	free(p, p.allocator)
}

// window_open connects lazily, binds globals, creates the
// toplevel and commits an empty surface. The first Configure
// arrives through wait_events; window_present before it reports
// Not_Configured. opts.app_id (or APP_ID "onaz" when empty) is
// sent as the xdg app_id.
@(require_results)
window_open :: proc(p: ^Platform, title: string, logical_w, logical_h: i32, opts: Window_Options = {}, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_options(opts); err != nil {
		return 0, err
	}
	b := backend_of(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	idx := -1
	for i in 0 ..< MAX_WINDOWS {
		if !b.windows[i].occupied {
			idx = i
			break
		}
	}
	if idx < 0 {
		return 0, Platform_Error.Os_Failed
	}
	if !ensure_connected(b) {
		return 0, Platform_Error.Os_Failed
	}
	w := &b.windows[idx]
	gen := w.generation
	w^ = {}
	if gen == 0 {
		gen = 1
	}
	w.generation = gen
	w.current_idx = -1
	w.handle = make_window_handle(gen, u32(idx))
	if w.handle == 0 {
		w^ = {}
		w.generation = gen
		w.current_idx = -1
		return 0, Platform_Error.Os_Failed
	}
	w.min_w = opts.min_w
	w.min_h = opts.min_h
	w.max_w = opts.max_w
	w.max_h = opts.max_h
	refresh_fixed(w)
	w.width, w.height = clamp_configure_size(logical_w, logical_h, logical_w, logical_h, opts.min_w, opts.min_h)
	w.pending_width, w.pending_height = w.width, w.height
	if w.fixed {
		w.fixed_width, w.fixed_height = w.width, w.height
	}
	w.scale = PERMILLE_1X120
	w.pending_scale = PERMILLE_1X120
	w.titlebar_option = opts.titlebar
	w.cursor_want = .Default
	if init(&w.frames, w.slots[:], FRAME_BUFFERS_PER_POOL) != .None {
		w^ = {}
		w.generation = gen
		w.current_idx = -1
		return 0, Platform_Error.Os_Failed
	}
	w.occupied = true
	if !create_toplevel_role(b, w, title, opts.app_id) {
		close_window_os(b, idx)
		return 0, Platform_Error.Os_Failed
	}
	return w.handle, nil
}

// window_close destroys the window surface and pools. Zero
// handle, stale handle and nil Platform are no-ops. The slot
// generation advances so stale handles never match again.
window_close :: proc(p: ^Platform, h: Window_Handle) {
	if p == nil || h == 0 {
		return
	}
	b := backend_of(p)
	widx, ok := window_lookup(b, h)
	if !ok {
		return
	}
	w := &b.windows[widx]
	gen := w.generation + 1
	if gen > 0xFFFF {
		gen = 1
	}
	close_window_os(b, widx)
	b.windows[widx].generation = gen
}

// window_info reports the latest acked logical/physical size and
// scale, the compositor state bits, whether the negotiated
// titlebar is custom (no server-side decoration), and keyboard
// focus.
@(require_results)
window_info :: proc(p: ^Platform, h: Window_Handle) -> (Window_Info, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	b, idx, lerr := lookup_window(p, h)
	if lerr != nil {
		return {}, lerr
	}
	w := &b.windows[idx]
	info: Window_Info
	info.logical_w = w.width
	info.logical_h = w.height
	if entry := current_entry(w); entry != nil {
		info.physical_w = entry.pixel_width
		info.physical_h = entry.pixel_height
	} else {
		info.physical_w, info.physical_h = physical_size_for(w.width, w.height, w.scale)
	}
	info.scale_permille = scale_permille_for(w.scale)
	if w.maximized {
		info.state += {.Maximized}
	}
	if w.minimized {
		info.state += {.Minimized}
	}
	if w.fullscreen {
		info.state += {.Fullscreen}
	}
	info.custom_titlebar = window_custom_titlebar(w)
	info.focused = w.kbd_focused
	return info, nil
}

