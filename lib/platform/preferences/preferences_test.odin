package preferences

import "core:testing"
import "onaz:platform"

@(test)
test_zero_watcher_is_inert :: proc(t: ^testing.T) {
	w: Watcher
	testing.expect_value(t, current(&w), Preferences{})
	testing.expect_value(t, start(&w, nil), Error.Bad_Input if ODIN_OS == .Linux || ODIN_OS == .Windows || ODIN_OS == .Darwin else Error.Unavailable)
	mine, changed := handle(&w, platform.External_Ready{})
	testing.expect(t, !mine && !changed, "a zero watcher owns no event")
	stop(&w)
	stop(&w)
}
