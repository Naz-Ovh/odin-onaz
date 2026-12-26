// Package preferences reads the desktop's accessibility preferences and
// follows their changes through the platform's single idle wait. Linux
// asks the XDG settings portal, Windows uses SystemParametersInfoW, and
// macOS reads NSWorkspace once. A missing source leaves the zero value.
package preferences

import "base:runtime"
import "onaz:platform"

// Preferences is what the user asked the system for; zero is no request.
Preferences :: struct {
	reduced_motion: bool,
}

// Error says why changes are not followed; no value is fatal to an app.
Error :: enum u8 {
	None,
	Bad_Input,
	Unavailable,
	Out_Of_Memory,
	Limit_Reached,
	Os_Failed,
}

// Watcher follows the preferences of one Platform; zero is not started.
Watcher :: struct {
	value:     Preferences,
	platform:  ^platform.Platform,
	allocator: runtime.Allocator,
	backend:   Backend,
}

// current returns the last value read; zero before any answer.
@(require_results)
current :: proc(w: ^Watcher) -> Preferences {
	if w == nil {
		return {}
	}
	return w.value
}
