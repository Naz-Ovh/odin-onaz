// Frame acquisition, build/commit, error recovery, and present
// lifecycle for Runner windows.
package app

import "core:log"
import plat "onaz:platform"
import ui "onaz:ui"

// Frame_Attempt is one ui build attempt against an acquired lease.
// committed=false means the frame rolled back and the lease must be
// aborted; committed=true with err != nil still committed (build or
// paint reported an error) and should be presented.
Frame_Attempt :: struct {
	committed: bool,
	err:       ui.Error,
}

// frame_attempt_ns ticks in ns, begins, prepares damage, builds,
// and ends one ui frame on lease.
@(private)
@(require_results)
frame_attempt_ns :: proc(r: ^Runner, w: ^Window, lease: Frame_Lease, tick_ns: u64, refresh_ns: u64 = 0) -> Frame_Attempt {
	if refresh_ns > 0 {
		ui.context_set_frame_interval_ns(&w.ctx, refresh_ns)
	}
	_ = ui.context_tick_ns(&w.ctx, tick_ns)
	if err := ui.frame_begin(&w.ctx, lease.surface, w.logical_w, w.logical_h, lease.scale); err != nil {
		return Frame_Attempt{committed = false, err = err}
	}
	prep_failed := !frame_prepare_damage(&w.target, &w.ctx, lease)
	return finish_frame_attempt(r, w, prep_failed)
}

// frame_attempt ticks, begins, prepares damage, builds, and ends
// one ui frame on lease at host time now (ms).
@(private)
@(require_results)
frame_attempt :: proc(r: ^Runner, w: ^Window, lease: Frame_Lease, now: u64) -> Frame_Attempt {
	return frame_attempt_ns(r, w, lease, now * 1_000_000, 0)
}

// finish_frame_attempt runs the build and frame_end for an open
// frame. A damage-preparation failure still builds normally so a
// committed frame never replaces the tree with an empty one.
@(private)
@(require_results)
finish_frame_attempt :: proc(r: ^Runner, w: ^Window, prep_failed: bool) -> Frame_Attempt {
	build_err: ui.Error = nil
	if r.cb.build != nil {
		build_err = r.cb.build(r, w)
	} else {
		build_err = ui.column(&w.ctx, "root", {grow = 1})
		if eerr := ui.end(&w.ctx); eerr != nil && build_err == nil {
			build_err = eerr
		}
	}
	committed, ferr := ui.frame_end(&w.ctx)
	if prep_failed {
		err := ferr
		if committed {
			needs_ack := ui.context_needs_ack(&w.ctx)
			aerr := ui.context_present_ack(&w.ctx, false)
			if needs_ack && err == nil {
				err = aerr
			}
		} else if err == nil {
			err = build_err
		}
		if err == nil {
			err = ui.Ui_Error.Bad_Input
		}
		return Frame_Attempt{committed = false, err = err}
	}
	if !committed {
		err := ferr
		if err == nil {
			err = build_err
		}
		return Frame_Attempt{committed = false, err = err}
	}
	err := build_err
	if err == nil {
		err = ferr
	}
	return Frame_Attempt{committed = true, err = err}
}

// abort_failed_frame cancels the acquired lease, marks the whole
// surface for repaint, and reports err.
@(private)
abort_failed_frame :: proc(r: ^Runner, w: ^Window, lease: Frame_Lease, err: ui.Error) {
	frame_abort(r.platform, w.handle, lease)
	first := err
	if derr := ui.context_damage_all(&w.ctx); derr != nil && first == nil {
		first = derr
	}
	if first == nil {
		first = ui.Ui_Error.Bad_Input
	}
	report_frame_error(r, w, first)
}

// report_frame_error tells on_frame_error, else logs once per
// change of error.
@(private)
report_frame_error :: proc(r: ^Runner, w: ^Window, err: ui.Error) {
	if err == nil {
		return
	}
	if r.cb.on_frame_error != nil {
		r.cb.on_frame_error(r, w, err)
		return
	}
	if r.logged_error_window == w.handle && r.logged_error == err {
		return
	}
	r.logged_error_window = w.handle
	r.logged_error = err
	log.errorf("onaz:ui/app: ui error: %v", err)
}

@(private)
draw_window :: proc(r: ^Runner, w: ^Window, time_ns: u64 = 0, refresh_ns: u64 = 0) {
	if !w.configured || w.phys_w <= 0 || w.phys_h <= 0 {
		return
	}
	sync_window_chrome(r, w)
	lease, ok := frame_acquire(&w.target, r.platform, w.handle, w.phys_w, w.phys_h, w.scale_permille)
	if !ok {
		r.fatal = true
		return
	}
	tick_ns := time_ns if time_ns > 0 else now_ns()
	attempt := frame_attempt_ns(r, w, lease, tick_ns, refresh_ns)
	if !attempt.committed {
		abort_failed_frame(r, w, lease, attempt.err)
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
	start_preferences(r)
	retry := again || anim_wake_needed_ns(&w.ctx, now_ns())
	if attempt.err == nil {
		clear_logged_error(r, w)
		if retry {
			request_frame(r, w)
		}
		return
	}
	handle := w.handle
	report_frame_error(r, w, attempt.err)
	if retry && !r.quit && !r.fatal && handle != 0 {
		if live := find_window(r, handle); live != nil && !live.close_pending {
			request_frame(r, live)
		}
	}
}
