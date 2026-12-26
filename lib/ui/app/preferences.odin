// System preferences for Runner: one watcher, applied to every window.
package app

import plat "onaz:platform"
import "onaz:platform/preferences"
import ui "onaz:ui"

// start_preferences runs once, after the first presented frame, so that
// frame never waits for the system. A failure leaves animations on.
@(private)
start_preferences :: proc(r: ^Runner) {
	if r.preferences_started {
		return
	}
	r.preferences_started = true
	// Not fatal, and Windows keeps the value it read even when it cannot follow it.
	_ = preferences.start(&r.preferences, r.platform, r.allocator)
	if preferences.current(&r.preferences).reduced_motion {
		apply_preferences(r)
	}
}

// handle_external gives the watcher its events and the app all others.
@(private)
handle_external :: proc(r: ^Runner, ev: plat.External_Ready) {
	mine, changed := preferences.handle(&r.preferences, ev)
	if mine {
		if changed {
			apply_preferences(r)
		}
		return
	}
	if r.cb.on_external != nil {
		r.cb.on_external(r, ev.token)
	}
}

// apply_preferences pushes the current value to every open window.
@(private)
apply_preferences :: proc(r: ^Runner) {
	reduced := preferences.current(&r.preferences).reduced_motion
	for w in r.windows {
		if err := ui.context_set_reduced_motion(&w.ctx, reduced); err != nil {
			report_frame_error(r, w, err)
		}
		request_frame(r, w)
	}
}
