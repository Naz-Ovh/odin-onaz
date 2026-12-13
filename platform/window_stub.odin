#+build !linux
#+build !windows
#+build !darwin
// Unsupported stub backend for every OS without a real backend
// (macOS today; Linux uses window_linux.odin, Windows uses
// window_windows.odin). Every proc
// returns Unsupported for a valid Platform/handle pair, after the
// same input validation a real backend performs (nil Platform is
// Bad_Input, zero handle is Bad_Handle, bad sizes/buffers carry
// their own errors). That keeps every OS building and testable
// while A2 (window_linux.odin) and W1 (window_windows.odin) are
// written: A2 adds the Linux file and puts !linux on this file,
// W1 adds the Windows file and narrows the tag to !linux plus
// !windows (two #+build lines: comma within one line is OR in
// Odin, separate lines are AND).
// Nothing here touches an OS API.
package platform

// platform_init allocates the Platform with allocator. The stub
// backend keeps nothing behind Platform.backend.
@(require_results)
platform_init :: proc(allocator := context.allocator) -> (^Platform, Error) {
	p, perr := new(Platform, allocator)
	if perr != nil {
		return nil, perr
	}
	p.allocator = allocator
	p.backend = nil
	return p, nil
}

// platform_destroy frees a Platform from platform_init. Nil is a
// no-op. Real backends release the OS connection and every open
// window here; callers close windows first (window_close).
platform_destroy :: proc(p: ^Platform) {
	if p == nil {
		return
	}
	free(p, p.allocator)
}

// window_open always fails Unsupported on the stub, after input
// validation. allocator is the window's own allocator a real
// backend retains for that window's allocations.
@(require_results)
window_open :: proc(p: ^Platform, title: string, logical_w, logical_h: i32, opts: Window_Options = {}, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = title
	_ = allocator
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_options(opts); err != nil {
		return 0, err
	}
	return 0, Platform_Error.Unsupported
}

// window_close is infallible teardown: zero handle, closed window
// and nil Platform are all no-ops. The stub holds nothing.
window_close :: proc(p: ^Platform, h: Window_Handle) {
	_ = p
	_ = h
}

// window_info always fails Unsupported on the stub.
@(require_results)
window_info :: proc(p: ^Platform, h: Window_Handle) -> (Window_Info, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	return {}, Platform_Error.Unsupported
}

// window_present always fails Unsupported on the stub, after
// validating the caller-owned buffer. A real backend copies the
// buffer synchronously (the A1 copy-in assumption, accepted) and
// presents the damage rects clipped to the surface; nil or empty
// damage means the whole surface.
@(require_results)
window_present :: proc(p: ^Platform, h: Window_Handle, buf: Pixel_Buffer, damage: []Rect) -> Error {
	_ = damage
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_pixel_buffer(buf); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// wait_events always fails Unsupported on the stub. A real
// backend blocks in the OS wait (epoll / message loop) for
// timeout_ms (-1 forever, 0 poll), fills one batch, and the
// returned slice and its texts stay valid until the next call.
@(require_results)
wait_events :: proc(p: ^Platform, timeout_ms: i32) -> ([]Event, Error) {
	_ = timeout_ms
	if err := check_platform(p); err != nil {
		return nil, err
	}
	return nil, Platform_Error.Unsupported
}

// wake always fails Unsupported on the stub. A real backend's
// wake is callable from any thread: it writes one byte to a
// wakeup fd (Linux) or posts a wake message (Windows) without
// allocating or taking a lock, so wait_events returns one Wake.
@(require_results)
wake :: proc(p: ^Platform) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// external_wait_register always fails Unsupported on the stub,
// after validating the handle and the platform. A real backend
// adds the object to its one idle wait (Linux epoll, Windows
// MsgWaitForMultipleObjectsEx) and reports it as External_Ready.
@(require_results)
external_wait_register :: proc(p: ^Platform, src: External_Handle, token: u64) -> (External_Wait_Id, Error) {
	_ = token
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_external_handle(src); err != nil {
		return 0, err
	}
	return 0, Platform_Error.Unsupported
}

// external_wait_unregister always fails Unsupported on the stub,
// after validation. A zero id is Bad_Input.
@(require_results)
external_wait_unregister :: proc(p: ^Platform, id: External_Wait_Id) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	if id == 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.Unsupported
}

// window_acquire_draw always fails Unsupported on the stub, after
// validating the handle and the draw options. A real backend
// hands out its next presentable buffer for direct drawing.
@(require_results)
window_acquire_draw :: proc(p: ^Platform, h: Window_Handle, opts: Draw_Options = {}) -> (Draw_Buffer, Error) {
	if err := check_window(p, h); err != nil {
		return {}, err
	}
	if err := check_draw_options(opts); err != nil {
		return {}, err
	}
	return {}, Platform_Error.Unsupported
}

// window_present_draw always fails Unsupported on the stub.
@(require_results)
window_present_draw :: proc(p: ^Platform, h: Window_Handle, damage: []Rect) -> Error {
	_ = damage
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_cancel_draw always fails Unsupported on the stub.
@(require_results)
window_cancel_draw :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_request_frame always fails Unsupported on the stub.
@(require_results)
window_request_frame :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_title always fails Unsupported on the stub.
@(require_results)
window_set_title :: proc(p: ^Platform, h: Window_Handle, title: string) -> Error {
	_ = title
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_size always fails Unsupported on the stub, after
// validating the logical size. The result arrives back as
// Configure; this proc never blocks.
@(require_results)
window_set_size :: proc(p: ^Platform, h: Window_Handle, logical_w, logical_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_min_size always fails Unsupported on the stub. A 0
// axis clears that axis's minimum; negative is Bad_Input.
@(require_results)
window_set_min_size :: proc(p: ^Platform, h: Window_Handle, min_w, min_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(min_w, min_h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_max_size always fails Unsupported on the stub. A 0
// axis clears that axis's maximum; negative is Bad_Input.
@(require_results)
window_set_max_size :: proc(p: ^Platform, h: Window_Handle, max_w, max_h: i32) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_size_limit(max_w, max_h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_minimize always fails Unsupported on the stub.
@(require_results)
window_minimize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_toggle_maximize always fails Unsupported on the stub.
@(require_results)
window_toggle_maximize :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_fullscreen always fails Unsupported on the stub.
@(require_results)
window_set_fullscreen :: proc(p: ^Platform, h: Window_Handle, on: bool) -> Error {
	_ = on
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_cursor always fails Unsupported on the stub.
@(require_results)
window_set_cursor :: proc(p: ^Platform, h: Window_Handle, kind: Cursor_Kind) -> Error {
	_ = kind
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_drag_region always fails Unsupported on the stub.
// rect is physical pixels; an empty rect disables the region.
@(require_results)
window_set_drag_region :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_ime_area always fails Unsupported on the stub. rect
// is the physical-pixel area the IME caret/anchor lives in; an
// empty rect disables it. IME event delivery (preedit/commit) is
// backend policy (A6/U4) on top of this contract.
@(require_results)
window_set_ime_area :: proc(p: ^Platform, h: Window_Handle, rect: Rect) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if err := check_rect(rect); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_set_text_input always fails Unsupported on the stub.
// enabled selects IME (text-input-v3 on Linux) while the window
// holds text focus.
@(require_results)
window_set_text_input :: proc(p: ^Platform, h: Window_Handle, enabled: bool) -> Error {
	_ = enabled
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_start_move always fails Unsupported on the stub. serial
// must be the nonzero Button_Serial of the initiating press.
@(require_results)
window_start_move :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.Unsupported
}

// window_start_resize always fails Unsupported on the stub.
// serial must be nonzero and edges nonempty.
@(require_results)
window_start_resize :: proc(p: ^Platform, h: Window_Handle, serial: Button_Serial, edges: Resize_Edges) -> Error {
	if err := check_window(p, h); err != nil {
		return err
	}
	if serial == 0 || card(edges) == 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.Unsupported
}

// clipboard_get always fails Unsupported on the stub, after
// validation. A real backend copies at most len(buf) bytes and
// returns the count; the buffer is caller-owned.
@(require_results)
clipboard_get :: proc(p: ^Platform, h: Window_Handle, buf: []u8) -> (int, Error) {
	if err := check_window(p, h); err != nil {
		return 0, err
	}
	if len(buf) == 0 {
		return 0, Platform_Error.Bad_Input
	}
	return 0, Platform_Error.Unsupported
}

// clipboard_set always fails Unsupported on the stub.
@(require_results)
clipboard_set :: proc(p: ^Platform, h: Window_Handle, text: string) -> Error {
	_ = text
	if err := check_window(p, h); err != nil {
		return err
	}
	return Platform_Error.Unsupported
}

// window_open_popup always fails Unsupported on the stub, after
// validating the parent handle and the popup options. A real
// backend (Linux xdg_popup today) opens a popup surface and
// returns a normal Window_Handle for it.
@(require_results)
window_open_popup :: proc(p: ^Platform, parent: Window_Handle, logical_w, logical_h: i32, opts: Popup_Options, allocator := context.allocator) -> (Window_Handle, Error) {
	_ = allocator
	if err := check_window(p, parent); err != nil {
		return 0, err
	}
	if err := check_logical_size(logical_w, logical_h); err != nil {
		return 0, err
	}
	if err := check_popup_options(opts); err != nil {
		return 0, err
	}
	return 0, Platform_Error.Unsupported
}