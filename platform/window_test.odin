package platform

import "core:testing"

@(test)
test_platform_init_destroy_two_instances :: proc(t: ^testing.T) {
	p1, e1 := platform_init()
	testing.expect(t, e1 == nil && p1 != nil, "first platform_init")
	p2, e2 := platform_init()
	testing.expect(t, e2 == nil && p2 != nil, "second platform_init")
	testing.expect(t, p1 != p2, "two Platforms are distinct instances")
	platform_destroy(p1)
	platform_destroy(p2)
	platform_destroy(nil)
}

@(test)
test_zero_handle_rejected :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	pixels := [4]u32{1, 2, 3, 4}
	buf := Pixel_Buffer{pixels = pixels[:], width = 2, height = 2, stride = 2}
	scratch: [8]u8
	// Zero handle is Bad_Handle from every fallible proc that
	// takes one, and it wins over stub Unsupported.
	testing.expect(t, window_present(p, 0, buf, nil) == Error(Platform_Error.Bad_Handle), "present zero handle")
	_, ierr := window_info(p, 0)
	testing.expect(t, ierr == Error(Platform_Error.Bad_Handle), "info zero handle")
	testing.expect(t, window_set_title(p, 0, "x") == Error(Platform_Error.Bad_Handle), "set_title zero handle")
	testing.expect(t, window_set_size(p, 0, 0, 0) == Error(Platform_Error.Bad_Handle), "set_size zero handle")
	testing.expect(t, window_set_cursor(p, 0, .Pointer) == Error(Platform_Error.Bad_Handle), "set_cursor zero handle")
	testing.expect(t, window_start_move(p, 0, 7) == Error(Platform_Error.Bad_Handle), "start_move zero handle")
	testing.expect(t, window_start_resize(p, 0, 7, {.Left}) == Error(Platform_Error.Bad_Handle), "start_resize zero handle")
	testing.expect(t, window_request_frame(p, 0) == Error(Platform_Error.Bad_Handle), "request_frame zero handle")
	_, cerr := clipboard_get(p, 0, scratch[:])
	testing.expect(t, cerr == Error(Platform_Error.Bad_Handle), "clipboard_get zero handle")
	testing.expect(t, clipboard_set(p, 0, "x") == Error(Platform_Error.Bad_Handle), "clipboard_set zero handle")
	window_close(p, 0)
}

@(test)
test_nil_platform_rejected :: proc(t: ^testing.T) {
	testing.expect(t, wake(nil) == Error(Platform_Error.Bad_Input), "wake nil platform")
	_, werr := wait_events(nil, -1)
	testing.expect(t, werr == Error(Platform_Error.Bad_Input), "wait_events nil platform")
	_, oerr := window_open(nil, "x", 10, 10)
	testing.expect(t, oerr == Error(Platform_Error.Bad_Input), "window_open nil platform")
}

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

@(test)
test_event_variants_construct :: proc(t: ^testing.T) {
	h := Window_Handle(0x0001_0005)
	paths := [1]string{"dropped.txt"}
	events := [16]Event{
		Configure{window = h, logical_w = 800, logical_h = 600, physical_w = 1600, physical_h = 1200, scale_permille = 2000, state = {.Maximized}},
		Scale_Changed{window = h, logical_w = 800, logical_h = 600, physical_w = 800, physical_h = 600, scale_permille = 1000},
		Frame{window = h, time_ms = 42},
		Pointer_Enter{window = h, x = 1, y = 2, buttons = {.Left}, mods = {.Shift}, serial = 9, time_ms = 43},
		Pointer_Leave{window = h},
		Pointer_Move{window = h, x = 3, y = 4, buttons = {.Left, .Right}, mods = {.Ctrl}, time_ms = 44},
		Pointer_Button{window = h, button = .Back, x = 5, y = 6, pressed = true, mods = {.Alt}, serial = 11, time_ms = 45},
		Pointer_Button{window = h, button = .Forward, x = 5, y = 6, pressed = false, serial = 12, time_ms = 46},
		Pointer_Wheel{window = h, x = 7, y = 8, dx = 120, dy = -240, mods = {.Ctrl, .Shift}, precise = true, time_ms = 47},
		Key{window = h, code = .A, raw = 30, pressed = true, repeat = false, mods = {.Ctrl}, text = "a", serial = 13, time_ms = 48},
		Text_Input{window = h, text = "hello"},
		Ime_Preedit{window = h, text = "kon", cursor_begin = 1, cursor_end = 3},
		Ime_Commit{window = h, text = "kon"},
		Focus_Changed{window = h, gained = true},
		Close_Request{window = h},
		File_Drop{window = h, x = 9, y = 10, paths = paths[:]},
	}
	// Clipboard_Data and Wake are constructed separately so the
	// batch above stays one literal per variant count.
	extra := [2]Event{Clipboard_Data{window = h}, Wake{}}
	hidden := Ime_Preedit{window = h, text = "", cursor_begin = -1, cursor_end = -1}
	testing.expect(t, len(events) == 16 && len(extra) == 2, "event batch sizes")
	zero: Event
	testing.expect(t, zero == nil, "zero Event is nil union")
	_, is_wake := extra[1].(Wake)
	testing.expect(t, is_wake, "Wake variant constructs")
	wheel, is_wheel := events[8].(Pointer_Wheel)
	testing.expect(t, is_wheel && wheel.precise && wheel.dx == 120 && wheel.time_ms == 47, "wheel fields")
	testing.expect(t, .Ctrl in wheel.mods && .Shift in wheel.mods, "wheel mods")
	btn, is_btn := events[6].(Pointer_Button)
	testing.expect(t, is_btn && btn.button == .Back && btn.time_ms == 45, "button fields")
	pre, is_pre := events[11].(Ime_Preedit)
	testing.expect(t, is_pre && pre.cursor_begin == 1 && pre.cursor_end == 3, "preedit range")
	testing.expect(t, hidden.cursor_begin == -1 && hidden.cursor_end == -1, "preedit hide caret")
	key, is_key := events[9].(Key)
	testing.expect(t, is_key && key.code == .A && key.text == "a" && key.time_ms == 48, "key fields")
}

@(test)
test_window_handle_encoding :: proc(t: ^testing.T) {
	h := make_window_handle(3, 4)
	testing.expect(t, h != 0, "made handle nonzero")
	testing.expect_value(t, window_handle_generation(h), u32(3))
	slot, ok := window_handle_slot(h)
	testing.expect(t, ok && slot == 4, "slot round-trips")
	testing.expect(t, make_window_handle(0, 0) == 0, "generation zero rejected")
	testing.expect(t, make_window_handle(1, 0xFFFF) == 0, "slot overflow rejected")
}