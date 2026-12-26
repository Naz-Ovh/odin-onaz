// macOS: NSWorkspace, read once at start.
package preferences

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import "onaz:platform"

// Backend holds nothing: changes are not followed on macOS.
Backend :: struct {}

// start reads the value; AppKit is already loaded by the platform.
@(require_results)
start :: proc(w: ^Watcher, p: ^platform.Platform, allocator := context.allocator) -> Error {
	if w == nil || p == nil {
		return .Bad_Input
	}
	w.platform = p
	w.allocator = allocator
	class := cast(^NS.Object)intrinsics.objc_find_class("NSWorkspace")
	workspace := intrinsics.objc_send(^NS.Object, class, "sharedWorkspace")
	if workspace == nil {
		return .Unavailable
	}
	w.value.reduced_motion = bool(intrinsics.objc_send(NS.BOOL, workspace, "accessibilityDisplayShouldReduceMotion"))
	return .None
}

// handle owns no external wait on macOS.
handle :: proc(w: ^Watcher, ev: platform.External_Ready) -> (mine: bool, changed: bool) {
	return false, false
}

// stop clears the watcher.
stop :: proc(w: ^Watcher) {
	if w != nil {
		w^ = {}
	}
}
