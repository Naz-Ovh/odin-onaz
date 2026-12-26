#+build !linux
#+build !windows
#+build !darwin
// Other systems: no source of preferences.
package preferences

import "onaz:platform"

// Backend holds nothing here.
Backend :: struct {}

// start reports that there is nothing to read.
@(require_results)
start :: proc(w: ^Watcher, p: ^platform.Platform, allocator := context.allocator) -> Error {
	return .Unavailable
}

// handle owns no external wait here.
handle :: proc(w: ^Watcher, ev: platform.External_Ready) -> (mine: bool, changed: bool) {
	return false, false
}

// stop clears the watcher.
stop :: proc(w: ^Watcher) {
	if w != nil {
		w^ = {}
	}
}
