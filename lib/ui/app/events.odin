// Platform event translation and ui dispatch for Runner.
package app

import plat "onaz:platform"
import ui "onaz:ui"

// dispatch_ui feeds one ui event to win. Returns false when the
// window was closed or the event failed (the caller must stop
// touching win).
@(private)
dispatch_ui :: proc(r: ^Runner, w: ^Window, ev: ui.Event) -> bool {
	if r.cb.on_input != nil && r.cb.on_input(r, w, ev) {
		if !window_live(r, w) {
			return false
		}
		request_frame(r, w)
		return true
	}
	if !window_live(r, w) {
		return false
	}
	if _, err := ui.dispatch(&w.ctx, ev); err != nil {
		report_frame_error(r, w, err)
		return false
	}
	if !window_live(r, w) {
		return false
	}
	_ = plat.window_set_cursor(r.platform, w.handle, translate_cursor(ui.cursor_kind(&w.ctx)))
	request_frame(r, w)
	return true
}

@(private)
process_platform_event :: proc(r: ^Runner, ev: plat.Event, stamp_ms: u64) {
	if ui_ev, ok := translate_event(ev, stamp_ms); ok {
		if w := window_for_event(r, ev); w != nil {
			_ = dispatch_ui(r, w, ui_ev)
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
			draw_window(r, w, e.time_ns, e.refresh_ns)
		}
	case plat.Pointer_Leave:
		if w := find_window(r, e.window); w != nil {
			_ = dispatch_ui(r, w, ui.Pointer_Move{x = -100, y = -100, buttons = 0})
			if window_live(r, w) {
				_ = dispatch_ui(r, w, ui.Cancel{})
			}
		}
	case plat.File_Drop:
		if w := find_window(r, e.window); w != nil {
			for path in e.paths {
				if !dispatch_ui(r, w, ui.File_Drop{x = e.x, y = e.y, path = path}) {
					break
				}
				if !window_live(r, w) {
					break
				}
			}
		}
	case plat.Close_Request:
		if w := find_window(r, e.window); w != nil {
			if r.cb.on_close_request == nil || r.cb.on_close_request(r, w) {
				if window_live(r, w) {
					w.close_pending = true
				}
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
