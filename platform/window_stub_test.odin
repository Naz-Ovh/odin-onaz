#+build !linux
#+build !windows
#+build !darwin

package platform

import "core:testing"

// Stub-backend tests: only compiled where window_stub.odin builds
// (every OS except Linux and Windows). On Linux the real backend
// replaces Unsupported with Os_Failed/Bad_Handle behaviour,
// covered by window_linux_test.odin. Input-validation precedence
// is shared and stays in window_test.odin where it is not
// stub-specific.

@(test)
test_stub_returns_unsupported :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h := Window_Handle(0x0001_0001)
	pixels := [4]u32{1, 2, 3, 4}
	buf := Pixel_Buffer{pixels = pixels[:], width = 2, height = 2, stride = 2}
	scratch: [8]u8
	_, oerr := window_open(p, "x", 800, 600)
	testing.expect(t, oerr == Error(Platform_Error.Unsupported), "window_open stub")
	_, ierr := window_info(p, h)
	testing.expect(t, ierr == Error(Platform_Error.Unsupported), "window_info stub")
	testing.expect(t, window_present(p, h, buf, nil) == Error(Platform_Error.Unsupported), "present stub")
	testing.expect(t, window_present(p, h, buf, []Rect{{0, 0, 1, 1}}) == Error(Platform_Error.Unsupported), "present with damage stub")
	_, werr := wait_events(p, -1)
	testing.expect(t, werr == Error(Platform_Error.Unsupported), "wait_events stub")
	testing.expect(t, wake(p) == Error(Platform_Error.Unsupported), "wake stub")
	testing.expect(t, window_request_frame(p, h) == Error(Platform_Error.Unsupported), "request_frame stub")
	testing.expect(t, window_set_title(p, h, "y") == Error(Platform_Error.Unsupported), "set_title stub")
	testing.expect(t, window_set_size(p, h, 640, 480) == Error(Platform_Error.Unsupported), "set_size stub")
	testing.expect(t, window_set_min_size(p, h, 0, 0) == Error(Platform_Error.Unsupported), "set_min_size stub")
	testing.expect(t, window_set_max_size(p, h, 0, 0) == Error(Platform_Error.Unsupported), "set_max_size stub")
	testing.expect(t, window_minimize(p, h) == Error(Platform_Error.Unsupported), "minimize stub")
	testing.expect(t, window_toggle_maximize(p, h) == Error(Platform_Error.Unsupported), "toggle_maximize stub")
	testing.expect(t, window_set_fullscreen(p, h, true) == Error(Platform_Error.Unsupported), "set_fullscreen stub")
	testing.expect(t, window_set_text_input(p, h, true) == Error(Platform_Error.Unsupported), "set_text_input stub")
	testing.expect(t, window_set_cursor(p, h, .Text) == Error(Platform_Error.Unsupported), "set_cursor stub")
	testing.expect(t, window_set_drag_region(p, h, {0, 0, 10, 10}) == Error(Platform_Error.Unsupported), "drag_region stub")
	testing.expect(t, window_set_ime_area(p, h, {0, 0, 10, 10}) == Error(Platform_Error.Unsupported), "ime_area stub")
	testing.expect(t, window_start_move(p, h, 7) == Error(Platform_Error.Unsupported), "start_move stub")
	testing.expect(t, window_start_resize(p, h, 7, {.Bottom, .Right}) == Error(Platform_Error.Unsupported), "start_resize stub")
	_, cerr := clipboard_get(p, h, scratch[:])
	testing.expect(t, cerr == Error(Platform_Error.Unsupported), "clipboard_get stub")
	testing.expect(t, clipboard_set(p, h, "x") == Error(Platform_Error.Unsupported), "clipboard_set stub")
	window_close(p, h)
}

@(test)
test_stub_input_validation :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h := Window_Handle(0x0001_0001)
	// Validation wins over Unsupported, identically in a real
	// backend: bad logical size, bad limits, bad buffer, zero
	// serial, empty edges, empty clipboard buffer.
	_, oerr := window_open(p, "x", 0, 600)
	testing.expect(t, oerr == Error(Platform_Error.Bad_Input), "open zero width")
	_, oerr2 := window_open(p, "x", 800, 600, {min_w = -1})
	testing.expect(t, oerr2 == Error(Platform_Error.Bad_Input), "open negative min")
	_, oerr3 := window_open(p, "x", 800, 600, {min_w = 900, max_w = 100})
	testing.expect(t, oerr3 == Error(Platform_Error.Bad_Input), "open min above max")
	testing.expect(t, window_set_size(p, h, -1, 10) == Error(Platform_Error.Bad_Input), "set_size negative")
	testing.expect(t, window_set_min_size(p, h, -1, 0) == Error(Platform_Error.Bad_Input), "set_min_size negative")
	testing.expect(t, window_start_move(p, h, 0) == Error(Platform_Error.Bad_Input), "start_move zero serial")
	testing.expect(t, window_start_resize(p, h, 7, {}) == Error(Platform_Error.Bad_Input), "start_resize no edges")
	bad := Pixel_Buffer{width = 2, height = 2, stride = 2}
	testing.expect(t, window_present(p, h, bad, nil) == Error(Platform_Error.Bad_Buffer), "present nil pixels")
	pixels := [2]u32{1, 2}
	short := Pixel_Buffer{pixels = pixels[:], width = 2, height = 2, stride = 2}
	testing.expect(t, window_present(p, h, short, nil) == Error(Platform_Error.Bad_Buffer), "present short buffer")
	_, cerr := clipboard_get(p, h, nil)
	testing.expect(t, cerr == Error(Platform_Error.Bad_Input), "clipboard_get empty buffer")
}

