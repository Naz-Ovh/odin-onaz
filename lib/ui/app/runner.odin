// Opt-in multi-window Runner built purely on onaz:platform +
// onaz:ui. Applications can call run(&r) for a full idle-safe
// loop, or drive step(&r) from their own loop, or skip Runner
// altogether and use clock.odin / convert.odin / frame.odin.
package app

import "base:runtime"
import "onaz:gfx/canvas"
import plat "onaz:platform"
import "onaz:platform/preferences"
import ui "onaz:ui"
import theme "onaz:ui/theme"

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
	// on_frame_error is told once for each failed frame or failed
	// ui event. When nil, errors go to context.logger once per
	// change of error instead of once per frame.
	on_frame_error:   proc(r: ^Runner, win: ^Window, err: ui.Error),
}

// Runner owns one onaz:platform instance (or borrows one when
// external_platform=true) and a set of managed windows.
Runner :: struct {
	allocator:     runtime.Allocator,
	platform:      ^plat.Platform,
	owns_platform: bool,
	theme:         ^theme.Theme,
	text:          ui.Text_Iface,
	cb:            Callbacks,
	windows:       [dynamic]^Window,
	quit:          bool,
	fatal:         bool,
	logged_error:        ui.Error,
	logged_error_window: plat.Window_Handle,
	preferences:         preferences.Watcher,
	preferences_started: bool,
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
	preferences.stop(&r.preferences)
	if r.owns_platform && r.platform != nil {
		plat.platform_destroy(r.platform)
	}
	r^ = {}
}

// runner_next_wait_ms computes the idle-safe wait timeout across
// all managed windows (-1 when idle, zero wakeups).
@(require_results)
runner_next_wait_ms :: proc(r: ^Runner, extra_deadline_ms: u64 = 0, has_extra := false) -> i32 {
	return runner_next_wait_ms_at_ns(r, now_ns(), extra_deadline_ms * 1_000_000, has_extra)
}

// runner_next_wait_ms_at_ns computes the wait timeout against an
// explicit nanosecond clock (pure for tests and custom loops).
@(require_results)
@(private)
runner_next_wait_ms_at_ns :: proc(r: ^Runner, current_ns: u64, extra_deadline_ns: u64 = 0, has_extra := false) -> i32 {
	if r == nil {
		return -1
	}
	earliest := extra_deadline_ns
	found := has_extra
	for w in r.windows {
		if at, active := ui.context_next_frame_at_ns(&w.ctx); active && (!found || at < earliest) {
			earliest = at
			found = true
		}
	}
	if !found {
		return -1
	}
	return wake_delay_ms_ns(earliest, current_ns)
}

// runner_next_wait_ms_at computes the wait timeout against an
// explicit millisecond clock (backward-compatible wrapper).
@(require_results)
@(private)
runner_next_wait_ms_at :: proc(r: ^Runner, current_ms: u64, extra_deadline_ms: u64 = 0, has_extra := false) -> i32 {
	return runner_next_wait_ms_at_ns(r, current_ms * 1_000_000, extra_deadline_ms * 1_000_000, has_extra)
}

// clear_logged_error forgets the last logged error for w's handle.
@(private)
clear_logged_error :: proc(r: ^Runner, w: ^Window) {
	if r != nil && w != nil && r.logged_error_window == w.handle {
		r.logged_error = nil
	}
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
	tick_ns := now_ns()
	now := tick_ns / 1_000_000
	if len(batch) == 0 {
		if wait_ms >= 0 {
			for w in r.windows {
				if ui.context_tick_ns(&w.ctx, tick_ns) {
					request_frame(r, w)
				}
			}
		}
		collect_closes(r)
		return !r.quit && !r.fatal
	}
	for w in r.windows {
		_ = ui.context_tick_ns(&w.ctx, tick_ns)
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
