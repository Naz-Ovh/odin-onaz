#+build linux

package platform

import "core:os"
import "core:testing"

// Headless validation precedence on the real Linux backend: the
// same input errors as the stub win over handle lookup, a stale
// handle is Bad_Handle from every fallible proc, and a Platform
// that never connected reports Unsupported from wait_events/wake
// instead of blocking. No compositor needed.
@(test)
test_linux_validation_and_stale_handle :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h := Window_Handle(0x0001_0001)
	scratch: [8]u8
	_, oerr := window_open(p, "x", 0, 600)
	testing.expect(t, oerr == Error(Platform_Error.Bad_Input), "open zero width")
	_, oerr2 := window_open(p, "x", 800, 600, {min_w = -1})
	testing.expect(t, oerr2 == Error(Platform_Error.Bad_Input), "open negative min")
	testing.expect(t, window_set_size(p, h, -1, 10) == Error(Platform_Error.Bad_Input), "set_size negative wins over stale handle")
	testing.expect(t, window_start_move(p, h, 0) == Error(Platform_Error.Bad_Input), "start_move zero serial")
	testing.expect(t, window_start_resize(p, h, 7, {}) == Error(Platform_Error.Bad_Input), "start_resize no edges")
	bad := Pixel_Buffer{width = 2, height = 2, stride = 2}
	testing.expect(t, window_present(p, h, bad, nil) == Error(Platform_Error.Bad_Buffer), "present bad buffer wins over stale handle")
	_, cerr := clipboard_get(p, h, nil)
	testing.expect(t, cerr == Error(Platform_Error.Bad_Input), "clipboard_get empty buffer")
	_, cerr2 := clipboard_get(p, h, scratch[:])
	testing.expect(t, cerr2 == Error(Platform_Error.Bad_Handle), "clipboard_get stale handle")
	testing.expect(t, clipboard_set(p, h, "x") == Error(Platform_Error.Bad_Handle), "clipboard_set stale handle")
	_, ierr := window_info(p, h)
	testing.expect(t, ierr == Error(Platform_Error.Bad_Handle), "info stale handle")
	testing.expect(t, window_set_title(p, h, "y") == Error(Platform_Error.Bad_Handle), "set_title stale handle")
	_, werr := wait_events(p, 0)
	testing.expect(t, werr == Error(Platform_Error.Unsupported), "wait_events unconnected")
	testing.expect(t, wake(p) == Error(Platform_Error.Unsupported), "wake unconnected")
}

// Compositor smoke test: skipped cleanly when WAYLAND_DISPLAY is
// unset. Opens a real window, waits for its first Configure,
// presents one solid frame, exercises the setters and wake, and
// closes it (stale handle then rejected).
@(test)
test_linux_window_compositor_smoke :: proc(t: ^testing.T) {
	if _, found := os.lookup_env("WAYLAND_DISPLAY", context.temp_allocator); !found {
		return
	}
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h, oerr := window_open(p, "onaz platform test", 320, 240, {titlebar = .Custom, resizable = true, min_w = 160, min_h = 120})
	testing.expect(t, oerr == nil && h != 0, "window_open connects")
	if oerr != nil {
		return
	}
	defer window_close(p, h)
	pw: i32
	ph: i32
	configured := false
	for attempt in 0 ..< 50 {
		_ = attempt
		batch, werr := wait_events(p, 100)
		testing.expect(t, werr == nil, "wait_events for configure")
		for ev in batch {
			if cfg, is_cfg := ev.(Configure); is_cfg && cfg.window == h {
				pw, ph = cfg.physical_w, cfg.physical_h
				configured = true
			}
		}
		if configured {
			break
		}
	}
	testing.expect(t, configured && pw > 0 && ph > 0, "first Configure arrives")
	info, ierr := window_info(p, h)
	testing.expect(t, ierr == nil && info.physical_w == pw && info.physical_h == ph, "info matches configure")
	testing.expect(t, info.scale_permille >= PERMILLE_1X, "scale at least 1x")
	testing.expect(t, window_set_title(p, h, "onaz platform test 2") == nil, "set_title")
	testing.expect(t, window_set_drag_region(p, h, {0, 0, 160, 32}) == nil, "set_drag_region")
	testing.expect(t, window_set_ime_area(p, h, {8, 8, 100, 20}) == nil, "set_ime_area stores area")
	testing.expect(t, window_set_cursor(p, h, .Pointer) == nil, "set_cursor before enter is a no-op success")
	testing.expect(t, window_request_frame(p, h) == nil, "request_frame")
	pixels := make([]u32, int(pw) * int(ph), context.allocator)
	defer delete(pixels)
	for i in 0 ..< len(pixels) {
		pixels[i] = 0xff336699
	}
	buf := Pixel_Buffer{pixels = pixels, width = pw, height = ph, stride = pw}
	testing.expect(t, window_present(p, h, buf, nil) == nil, "present solid frame")
	testing.expect(t, wake(p) == nil, "wake connected")
	saw_wake := false
	for attempt in 0 ..< 10 {
		_ = attempt
		batch, werr2 := wait_events(p, 0)
		testing.expect(t, werr2 == nil, "poll after wake")
		for ev in batch {
			if _, is_wake := ev.(Wake); is_wake {
				saw_wake = true
			}
		}
		if saw_wake {
			break
		}
	}
	testing.expect(t, saw_wake, "Wake delivered after wake()")
	empty_buf: [0]u8
	_, cerr := clipboard_get(p, h, empty_buf[:])
	testing.expect(t, cerr == Error(Platform_Error.Bad_Input), "clipboard_get empty buffer on real window")
	small: [4]u8
	_, cerr2 := clipboard_get(p, h, small[:])
	testing.expect(t, cerr2 == Error(Platform_Error.Unsupported), "clipboard_get unsupported in A2")
	window_close(p, h)
	_, serr := window_info(p, h)
	testing.expect(t, serr == Error(Platform_Error.Bad_Handle), "closed handle is stale")
}
