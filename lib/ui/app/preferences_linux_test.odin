#+build linux
package app

import "core:testing"
import plat "onaz:platform"

@(private = "file")
fail_external :: proc(r: ^Runner, token: u64) {
	(cast(^bool)r.cb.user)^ = true
}

@(test)
test_watcher_events_stay_in_the_runner :: proc(t: ^testing.T) {
	leaked: bool
	r: Runner
	r.cb.user = &leaked
	r.cb.on_external = fail_external
	r.preferences.backend.wait_id = 3
	handle_external(&r, plat.External_Ready{id = 3})
	testing.expect(t, !leaked, "the app never sees the watcher's event")
}
