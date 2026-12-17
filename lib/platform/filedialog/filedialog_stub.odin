#+build !linux
#+build !windows
#+build !darwin
package filedialog

// Unsupported-platform stub: same API, every start fails.
// Selected only where no linux/windows/darwin backend exists.

backend_init :: proc(d: ^Dialogs) -> Error {
	_ = d
	return Dialog_Error.None
}

backend_destroy :: proc(d: ^Dialogs) {
	_ = d
}

backend_start :: proc(d: ^Dialogs, slot: int, req: Request) -> Error {
	_ = d
	_ = slot
	_ = req
	return Dialog_Error.Unsupported
}

backend_poll :: proc(d: ^Dialogs) {
	_ = d
}

backend_cancel :: proc(d: ^Dialogs, slot: int) -> bool {
	_ = d
	_ = slot
	return false
}

backend_wait :: proc(d: ^Dialogs, h: Handle, timeout_ms: i32) -> bool {
	_ = d
	_ = h
	_ = timeout_ms
	return false
}
