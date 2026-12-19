// Opt-in multi-window Runner built purely on onaz:platform +
// onaz:ui. Applications can call run(&r) for a full idle-safe
// loop, or drive step(&r) from their own loop, or skip Runner
// altogether and use clock.odin / convert.odin / frame.odin.
package app

import "base:runtime"
import "onaz:gfx/canvas"
import plat "onaz:platform"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// Default per-window ui storage slab sizes (override in Window_Spec).
DEFAULT_NODES :: 512
DEFAULT_STRINGS :: 32768
DEFAULT_DAMAGE :: 64
DEFAULT_ANIMS :: 128

// Window_Spec configures one opened window.
Window_Spec :: struct {
	title:        string,
	app_id:       string,
	width:        i32,
	height:       i32,
	min_w:        i32,
	min_h:        i32,
	max_w:        i32,
	max_h:        i32,
	titlebar:     plat.Titlebar,
	resizable:    bool,
	node_cap:     int,
	string_cap:   int,
	damage_cap:   int,
	anim_cap:     int,
	user:         rawptr,
}

// Callbacks plugs application logic into Runner. Every proc is
// optional except build (a nil build emits an empty root column).
Callbacks :: struct {
	user:             rawptr,
	// build emits the widget tree for one frame of win.
	build:            proc(r: ^Runner, win: ^Window) -> ui.Error,
	// post_commit runs after ui.frame_end commits and before
	// present (overlay stamps, pending state apply, caption glyphs).
	// Return true to request another frame.
	post_commit:      proc(r: ^Runner, win: ^Window, surface: ^canvas.Canvas) -> bool,
	// on_input runs before ui.dispatch; return true to consume ev
	// (e.g. open popup menu, global shortcut).
	on_input:         proc(r: ^Runner, win: ^Window, ev: ui.Event) -> bool,
	// drag_rect returns the custom-titlebar drag region (physical px).
	drag_rect:        proc(r: ^Runner, win: ^Window) -> canvas.Rect,
	// on_external handles a registered external-wait fd readiness.
	on_external:      proc(r: ^Runner, token: u64),
	// on_close_request runs on OS close; return true to close win.
	// When nil, close requests mark win.close_pending = true.
	on_close_request: proc(r: ^Runner, win: ^Window) -> bool,
	// on_after_batch runs once after each event batch before closes.
	on_after_batch:   proc(r: ^Runner),
}

// Window is one managed toplevel with caller-independent slabs.
Window :: struct {
	runner:          ^Runner,
	handle:          plat.Window_Handle,
	user:            rawptr,
	ctx:             ui.Context,
	nodes:           []ui.Node,
	strings_a:       []u8,
	strings_b:       []u8,
	damage_store:    []canvas.Rect,
	anims:           []ui.Anim_Entry,
	target:          Frame_Target,
	phys_w:          i32,
	phys_h:          i32,
	logical_w:       i32,
	logical_h:       i32,
	scale_permille:  i32,
	configured:      bool,
	custom_titlebar: bool,
	maximized:       bool,
	close_pending:   bool,
}

// Runner owns one onaz:platform instance (or borrows one when
// external_platform=true) and a set of managed windows.
Runner :: struct {
	allocator:         runtime.Allocator,
	platform:          ^plat.Platform,
	owns_platform:     bool,
	theme:             ^theme.Theme,
	text:              ui.Text_Iface,
	cb:                Callbacks,
	windows:           [dynamic]^Window,
	quit:              bool,
	fatal:             bool,
}

// Runner_Config initializes Runner. Leave platform nil to have
// runner_init create and own one automatically.
Runner_Config :: struct {
	platform: ^plat.Platform,
	theme:    ^theme.Theme,
	text:     ui.Text_Iface,
	cb:       Callbacks,
}

// runner_init prepares a Runner. False on allocation or platform failure.
@(require_results)
runner_init :: proc(r: ^Runner, cfg: Runner_Config, allocator: runtime.Allocator) -> bool {
	if r == nil || cfg.theme == nil {
		return false
	}
	r^ = {}
	r.allocator = allocator
	r.theme = cfg.theme
	r.text = cfg.text
	r.cb = cfg.cb
	r.windows = make([dynamic]^Window, 0, 4, allocator)
	if r.windows == nil {
		r^ = {}
		return false
	}
	if cfg.platform != nil {
		r.platform = cfg.platform
		r.owns_platform = false
	} else {
		p, perr := plat.platform_init(allocator)
		if perr != nil || p == nil {
			delete(r.windows)
			r^ = {}
			return false
		}
		r.platform = p
		r.owns_platform = true
	}
	return true
}

// runner_destroy closes every window and frees Runner storage.
runner_destroy :: proc(r: ^Runner) {
	if r == nil {
		return
	}
	for len(r.windows) > 0 {
		close_window(r, r.windows[len(r.windows) - 1])
	}
	if r.windows != nil {
		delete(r.windows)
	}
	if r.owns_platform && r.platform != nil {
		plat.platform_destroy(r.platform)
	}
	r^ = {}
}

// clipboard_iface returns a ui.Clipboard_Iface backed by win.
@(require_results)
clipboard_iface :: proc(win: ^Window) -> ui.Clipboard_Iface {
	return ui.Clipboard_Iface{ctx = win, get = runner_clip_get, set = runner_clip_set}
}

@(private = "file")
runner_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	w := cast(^Window)ctx
	if w == nil || w.runner == nil || w.runner.platform == nil || w.handle == 0 || len(buf) == 0 {
		return 0, false
	}
	n, err := plat.clipboard_get(w.runner.platform, w.handle, buf)
	return n, err == nil
}

@(private = "file")
runner_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	w := cast(^Window)ctx
	if w == nil || w.runner == nil || w.runner.platform == nil || w.handle == 0 {
		return false
	}
	return plat.clipboard_set(w.runner.platform, w.handle, text) == nil
}

// open_window opens a toplevel, allocates its ui slabs, waits for
// its initial Configure, and requests its first frame.
@(require_results)
open_window :: proc(r: ^Runner, spec: Window_Spec) -> ^Window {
	if r == nil || r.platform == nil || spec.width <= 0 || spec.height <= 0 {
		return nil
	}
	w := new(Window, r.allocator)
	if w == nil {
		return nil
	}
	w.runner = r
	w.user = spec.user
	w.scale_permille = plat.PERMILLE_1X
	ncap := spec.node_cap if spec.node_cap > 0 else DEFAULT_NODES
	scap := spec.string_cap if spec.string_cap > 0 else DEFAULT_STRINGS
	dcap := spec.damage_cap if spec.damage_cap > 0 else DEFAULT_DAMAGE
	acap := spec.anim_cap if spec.anim_cap > 0 else DEFAULT_ANIMS
	w.nodes = make([]ui.Node, ncap, r.allocator)
	w.strings_a = make([]u8, scap, r.allocator)
	w.strings_b = make([]u8, scap, r.allocator)
	w.damage_store = make([]canvas.Rect, dcap, r.allocator)
	w.anims = make([]ui.Anim_Entry, acap, r.allocator)
	if w.nodes == nil || w.strings_a == nil || w.strings_b == nil || w.damage_store == nil || w.anims == nil {
		destroy_window_mem(r, w)
		return nil
	}
	frame_target_init(&w.target, r.allocator)
	ucfg := ui.Config{
		nodes = w.nodes, strings_a = w.strings_a, strings_b = w.strings_b,
		damage = w.damage_store, theme = r.theme, text = r.text,
		anims = w.anims, clipboard = clipboard_iface(w),
	}
	if ui.context_init(&w.ctx, ucfg) != nil {
		destroy_window_mem(r, w)
		return nil
	}
	opts := plat.Window_Options{
		titlebar = spec.titlebar, resizable = spec.resizable, app_id = spec.app_id,
		min_w = spec.min_w, min_h = spec.min_h, max_w = spec.max_w, max_h = spec.max_h,
	}
	handle, werr := plat.window_open(r.platform, spec.title, spec.width, spec.height, opts, r.allocator)
	if werr != nil || handle == 0 {
		destroy_window_mem(r, w)
		return nil
	}
	w.handle = handle
	append(&r.windows, w)
	if !wait_first_configure(r, w) {
		close_window(r, w)
		return nil
	}
	sync_window_chrome(r, w)
	request_frame(r, w)
	return w
}

// close_window closes win's OS handle, removes it from Runner,
// and releases all slabs and fallback buffers.
close_window :: proc(r: ^Runner, w: ^Window) {
	if r == nil || w == nil {
		return
	}
	if r.platform != nil && w.handle != 0 {
		plat.window_close(r.platform, w.handle)
		w.handle = 0
	}
	for i in 0 ..< len(r.windows) {
		if r.windows[i] == w {
			r.windows[i] = r.windows[len(r.windows) - 1]
			pop(&r.windows)
			break
		}
	}
	destroy_window_mem(r, w)
}

@(private = "file")
destroy_window_mem :: proc(r: ^Runner, w: ^Window) {
	frame_target_destroy(&w.target)
	if w.anims != nil { delete(w.anims, r.allocator) }
	if w.damage_store != nil { delete(w.damage_store, r.allocator) }
	if w.strings_b != nil { delete(w.strings_b, r.allocator) }
	if w.strings_a != nil { delete(w.strings_a, r.allocator) }
	if w.nodes != nil { delete(w.nodes, r.allocator) }
	free(w, r.allocator)
}

// find_window locates the open Window for a platform handle.
@(require_results)
find_window :: proc(r: ^Runner, handle: plat.Window_Handle) -> ^Window {
	if r == nil {
		return nil
	}
	for w in r.windows {
		if w.handle == handle {
			return w
		}
	}
	return nil
}

// request_frame asks the platform to schedule one Frame for w.
request_frame :: proc(r: ^Runner, w: ^Window) {
	if r != nil && r.platform != nil && w != nil && w.handle != 0 {
		_ = plat.window_request_frame(r.platform, w.handle)
	}
}

// runner_next_wait_ms computes the idle-safe wait timeout across
// all managed windows (-1 when idle, zero wakeups).
@(require_results)
runner_next_wait_ms :: proc(r: ^Runner, extra_deadline_ms: u64 = 0, has_extra := false) -> i32 {
	if r == nil {
		return -1
	}
	earliest := extra_deadline_ms
	found := has_extra
	for w in r.windows {
		if at, active := ui.context_next_frame_at(&w.ctx); active && (!found || at < earliest) {
			earliest = at
			found = true
		}
	}
	if !found {
		return -1
	}
	return wake_delay_ms(earliest, now_ms())
}

// step runs one wait_events + dispatch/draw + close-collection
// cycle. Pass timeout_override >= 0 to cap wait duration (useful
// when driving Runner from a custom outer loop); pass -2 (default)
// to use the idle-safe runner_next_wait_ms timeout.
@(require_results)
step :: proc(r: ^Runner, timeout_override: i32 = -2) -> bool {
	if r == nil || r.platform == nil || r.quit || r.fatal {
		return false
	}
	wait_ms := runner_next_wait_ms(r)
	if timeout_override >= 0 && (wait_ms < 0 || timeout_override < wait_ms) {
		wait_ms = timeout_override
	}
	batch, err := plat.wait_events(r.platform, wait_ms)
	if err != nil {
		r.fatal = true
		return false
	}
	now := now_ms()
	if len(batch) == 0 {
		if wait_ms >= 0 {
			for w in r.windows {
				if ui.context_tick(&w.ctx, now) {
					request_frame(r, w)
				}
			}
		}
		collect_closes(r)
		return !r.quit && !r.fatal
	}
	for w in r.windows {
		_ = ui.context_tick(&w.ctx, now)
	}
	for ev in batch {
		process_platform_event(r, ev, now)
		if r.fatal {
			break
		}
	}
	if !r.fatal && r.cb.on_after_batch != nil {
		r.cb.on_after_batch(r)
	}
	collect_closes(r)
	return !r.quit && !r.fatal
}

// run loops step(r) until r.quit, r.fatal, or all windows close.
run :: proc(r: ^Runner) -> bool {
	if r == nil {
		return false
	}
	for !r.quit && !r.fatal && len(r.windows) > 0 {
		if !step(r) {
			break
		}
		free_all(context.temp_allocator)
	}
	return !r.fatal
}

@(private = "file")
collect_closes :: proc(r: ^Runner) {
	for i := len(r.windows) - 1; i >= 0; i -= 1 {
		if r.windows[i].close_pending {
			close_window(r, r.windows[i])
		}
	}
}

@(private = "file")
sync_window_chrome :: proc(r: ^Runner, w: ^Window) {
	if info, err := plat.window_info(r.platform, w.handle); err == nil {
		w.custom_titlebar = info.custom_titlebar
		w.maximized = .Maximized in info.state
	}
}

@(private = "file")
apply_window_size :: proc(w: ^Window, lw, lh, pw, ph, scale: i32) -> bool {
	if w == nil || pw <= 0 || ph <= 0 {
		return false
	}
	w.configured = true
	w.phys_w, w.phys_h = pw, ph
	w.logical_w = lw if lw > 0 else pw
	w.logical_h = lh if lh > 0 else ph
	if scale > 0 {
		w.scale_permille = scale
	}
	return true
}

@(private = "file")
wait_first_configure :: proc(r: ^Runner, w: ^Window) -> bool {
	for _ in 0 ..< 100 {
		batch, err := plat.wait_events(r.platform, 50)
		if err != nil {
			return false
		}
		for ev in batch {
			#partial switch e in ev {
			case plat.Configure:
				if e.window == w.handle {
					if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
						return false
					}
					w.maximized = .Maximized in e.state
				}
			case plat.Scale_Changed:
				if e.window == w.handle {
					if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
						return false
					}
				}
			case plat.External_Ready:
				if r.cb.on_external != nil {
					r.cb.on_external(r, e.token)
				}
			}
		}
		if w.configured {
			return true
		}
	}
	return false
}

@(private = "file")
dispatch_ui :: proc(r: ^Runner, w: ^Window, ev: ui.Event) {
	if r.cb.on_input != nil && r.cb.on_input(r, w, ev) {
		request_frame(r, w)
		return
	}
	if _, err := ui.dispatch(&w.ctx, ev); err != nil {
		r.fatal = true
		return
	}
	_ = plat.window_set_cursor(r.platform, w.handle, translate_cursor(ui.cursor_kind(&w.ctx)))
	request_frame(r, w)
}

@(private = "file")
process_platform_event :: proc(r: ^Runner, ev: plat.Event, stamp_ms: u64) {
	if ui_ev, ok := translate_event(ev, stamp_ms); ok {
		if w := window_for_event(r, ev); w != nil {
			dispatch_ui(r, w, ui_ev)
		}
		return
	}
	#partial switch e in ev {
	case plat.Configure:
		if w := find_window(r, e.window); w != nil {
			w.maximized = .Maximized in e.state
			if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
				r.fatal = true
			}
		}
	case plat.Scale_Changed:
		if w := find_window(r, e.window); w != nil {
			if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
				r.fatal = true
			}
		}
	case plat.Frame:
		if w := find_window(r, e.window); w != nil {
			draw_window(r, w)
		}
	case plat.Pointer_Leave:
		if w := find_window(r, e.window); w != nil {
			dispatch_ui(r, w, ui.Pointer_Move{x = -100, y = -100, buttons = 0})
			if !r.fatal {
				dispatch_ui(r, w, ui.Cancel{})
			}
		}
	case plat.File_Drop:
		if w := find_window(r, e.window); w != nil {
			for path in e.paths {
				dispatch_ui(r, w, ui.File_Drop{x = e.x, y = e.y, path = path})
				if r.fatal {
					break
				}
			}
		}
	case plat.Close_Request:
		if w := find_window(r, e.window); w != nil {
			if r.cb.on_close_request == nil || r.cb.on_close_request(r, w) {
				w.close_pending = true
			}
		}
	case plat.External_Ready:
		if r.cb.on_external != nil {
			r.cb.on_external(r, e.token)
		}
	case plat.Wake:
		for w in r.windows {
			request_frame(r, w)
		}
	}
}

@(private = "file")
window_for_event :: proc(r: ^Runner, ev: plat.Event) -> ^Window {
	#partial switch e in ev {
	case plat.Pointer_Enter:
		return find_window(r, e.window)
	case plat.Pointer_Move:
		return find_window(r, e.window)
	case plat.Pointer_Button:
		return find_window(r, e.window)
	case plat.Pointer_Wheel:
		return find_window(r, e.window)
	case plat.Key:
		return find_window(r, e.window)
	case plat.Text_Input:
		return find_window(r, e.window)
	case plat.Focus_Changed:
		return find_window(r, e.window)
	}
	return nil
}

@(private = "file")
draw_window :: proc(r: ^Runner, w: ^Window) {
	if !w.configured || w.phys_w <= 0 || w.phys_h <= 0 {
		return
	}
	sync_window_chrome(r, w)
	lease, ok := frame_acquire(&w.target, r.platform, w.handle, w.phys_w, w.phys_h, w.scale_permille)
	if !ok {
		r.fatal = true
		return
	}
	_ = ui.context_tick(&w.ctx, now_ms())
	if ui.frame_begin(&w.ctx, lease.surface, w.logical_w, w.logical_h, lease.scale) != nil {
		frame_abort(r.platform, w.handle, lease)
		r.fatal = true
		return
	}
	if !frame_prepare_damage(&w.target, &w.ctx, lease) {
		frame_abort(r.platform, w.handle, lease)
		r.fatal = true
		return
	}
	if r.cb.build != nil {
		_ = r.cb.build(r, w)
	} else {
		_ = ui.column(&w.ctx, "root", {grow = 1})
		_ = ui.end(&w.ctx)
	}
	committed, _ := ui.frame_end(&w.ctx)
	if !committed {
		frame_abort(r.platform, w.handle, lease)
		r.fatal = true
		return
	}
	again := false
	if r.cb.post_commit != nil {
		again = r.cb.post_commit(r, w, &lease.surface)
	}
	if r.cb.drag_rect != nil && w.custom_titlebar {
		dr := r.cb.drag_rect(r, w)
		_ = plat.window_set_drag_region(r.platform, w.handle, plat.Rect{x = dr.x, y = dr.y, w = dr.w, h = dr.h})
	}
	if _, pok := frame_present_and_ack(&w.target, r.platform, w.handle, &w.ctx, lease); !pok {
		r.fatal = true
		return
	}
	if again || anim_wake_needed(&w.ctx, now_ms()) {
		request_frame(r, w)
	}
}
