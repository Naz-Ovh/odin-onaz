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
	testing.expect(t, window_set_fullscreen(p, h, true) == Error(Platform_Error.Bad_Handle), "set_fullscreen stale handle")
	testing.expect(t, window_set_text_input(p, h, true) == Error(Platform_Error.Bad_Handle), "set_text_input stale handle")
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
	// Draw-in-place present on the real compositor: the slot the
	// copy present left free has never been drawn, so it asks for
	// a full redraw, and the frame goes to the compositor straight
	// from the pool's own pixels (no copy). Only one acquire is
	// issued here: a second one would block until the compositor
	// releases the first buffer, which the alternating-slot tests
	// in draw_linux_test.odin cover headlessly.
	drawn, derr := window_acquire_draw(p, h, {})
	testing.expect(t, derr == nil, "acquire a draw buffer")
	if derr == nil {
		testing.expect(t, drawn.width == pw && drawn.height == ph && drawn.stride == pw, "draw buffer matches the configure")
		testing.expect(t, drawn.scale_permille >= PERMILLE_1X, "draw buffer reports the configure scale")
		testing.expect(t, len(drawn.pixels) == int(pw) * int(ph), "draw buffer is one full frame")
		testing.expect(t, drawn.full_redraw && len(drawn.stale) == 0, "a never-drawn slot asks for a full redraw")
		_, second_err := window_acquire_draw(p, h, {})
		testing.expect(t, second_err == Error(Platform_Error.Bad_Input), "a second acquire while one is out is rejected")
		for i in 0..<len(drawn.pixels) {
			drawn.pixels[i] = 0xff669933
		}
		testing.expect(t, window_present_draw(p, h, nil) == nil, "present the drawn buffer")
		// A present without an acquire is a caller bug, and cancel
		// needs an outstanding draw.
		testing.expect(t, window_present_draw(p, h, nil) == Error(Platform_Error.Bad_Input), "present_draw without acquire")
		testing.expect(t, window_cancel_draw(p, h) == Error(Platform_Error.Bad_Input), "cancel without acquire")
	}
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
	// set_selection needs a seat serial: wait (bounded) for
	// keyboard focus, whose enter event supplies one.
	saw_focus := false
	for attempt in 0 ..< 50 {
		_ = attempt
		if saw_focus {
			break
		}
		batch, berr := wait_events(p, 100)
		testing.expect(t, berr == nil, "wait_events for focus")
		for ev in batch {
			if fc, is_fc := ev.(Focus_Changed); is_fc && fc.window == h && fc.gained {
				saw_focus = true
			}
		}
	}
	testing.expect(t, saw_focus, "keyboard focus arrives")
	clip_text := "onaz-clip-check"
	testing.expect(t, clipboard_set(p, h, clip_text) == nil, "clipboard_set offers text")
	// The selection event for our own offer lands async; poll
	// (bounded) until a get returns exactly our text. Until
	// then get returns whatever selection preceded ours.
	clip_buf: [64]u8
	roundtrip := false
	for attempt in 0 ..< 50 {
		_ = attempt
		if roundtrip {
			break
		}
		batch, berr := wait_events(p, 100)
		testing.expect(t, berr == nil, "wait_events for Clipboard_Data")
		for ev in batch {
			if cd, is_cd := ev.(Clipboard_Data); is_cd && cd.window == h {
				nclip, clip_err := clipboard_get(p, h, clip_buf[:])
				if clip_err == nil && nclip == len(clip_text) && string(clip_buf[:nclip]) == clip_text {
					roundtrip = true
				}
			}
		}
	}
	testing.expect(t, roundtrip, "clipboard_get round-trips own text after Clipboard_Data")

	popup_opts := Popup_Options{anchor_rect = {10, 10, 20, 10}, anchor = .Bottom, gravity = .South, constraints = {.Flip_Y, .Slide_X}}
	pu, pop_err := window_open_popup(p, h, 120, 80, popup_opts)
	testing.expect(t, pop_err == nil && pu != 0, "window_open_popup")
	if pop_err == nil && pu != 0 {
		ppw, pph: i32
		popup_configured := false
		for attempt in 0 ..< 50 {
			_ = attempt
			if popup_configured {
				break
			}
			batch, werr3 := wait_events(p, 100)
			testing.expect(t, werr3 == nil, "wait_events for popup configure")
			for ev in batch {
				if cfg, is_cfg := ev.(Configure); is_cfg && cfg.window == pu {
					ppw, pph = cfg.physical_w, cfg.physical_h
					popup_configured = true
				}
			}
		}
		testing.expect(t, popup_configured && ppw > 0 && pph > 0, "popup Configure arrives")
		prev := make([]u32, int(ppw) * int(pph), context.allocator)
		defer delete(prev)
		for i in 0 ..< len(prev) {
			prev[i] = 0xff114422
		}
		pbuf := Pixel_Buffer{pixels = prev, width = ppw, height = pph, stride = ppw}
		testing.expect(t, window_present(p, pu, pbuf, nil) == nil, "popup present")
		window_close(p, pu)
		_, perr := window_info(p, pu)
		testing.expect(t, perr == Error(Platform_Error.Bad_Handle), "closed popup handle is stale")
	}
	window_close(p, h)
	_, serr := window_info(p, h)
	testing.expect(t, serr == Error(Platform_Error.Bad_Handle), "closed handle is stale")
}

// Two-toplevel live smoke (A5): both windows configure and
// present independently in one Platform; fullscreen toggles on
// one without disturbing the other; text-input enable is
// accepted or Unsupported depending on the compositor manager.
// Skips cleanly without a compositor, like the smoke above.
@(test)
test_linux_two_windows_compositor_smoke :: proc(t: ^testing.T) {
	if _, found := os.lookup_env("WAYLAND_DISPLAY", context.temp_allocator); !found {
		return
	}
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	h1, oerr1 := window_open(p, "onaz two windows 1", 320, 240, {titlebar = .Custom, resizable = true, min_w = 160, min_h = 120})
	testing.expect(t, oerr1 == nil && h1 != 0, "first window_open")
	if oerr1 != nil {
		return
	}
	defer window_close(p, h1)
	h2, oerr2 := window_open(p, "onaz two windows 2", 300, 200, {titlebar = .Custom, resizable = true, min_w = 160, min_h = 100})
	testing.expect(t, oerr2 == nil && h2 != 0, "second window_open")
	if oerr2 != nil {
		return
	}
	defer window_close(p, h2)
	testing.expect(t, h1 != h2, "distinct handles")

	pw1, ph1, pw2, ph2: i32
	got1, got2 := false, false
	for attempt in 0 ..< 50 {
		_ = attempt
		if got1 && got2 {
			break
		}
		batch, werr := wait_events(p, 100)
		testing.expect(t, werr == nil, "wait_events for configures")
		for ev in batch {
			if cfg, is_cfg := ev.(Configure); is_cfg {
				if cfg.window == h1 {
					pw1, ph1 = cfg.physical_w, cfg.physical_h
					got1 = true
				}
				if cfg.window == h2 {
					pw2, ph2 = cfg.physical_w, cfg.physical_h
					got2 = true
				}
			}
		}
	}
	testing.expect(t, got1 && pw1 > 0 && ph1 > 0, "first Configure arrives")
	testing.expect(t, got2 && pw2 > 0 && ph2 > 0, "second Configure arrives")

	pixels1 := make([]u32, int(pw1) * int(ph1), context.allocator)
	defer delete(pixels1)
	for i in 0 ..< len(pixels1) {
		pixels1[i] = 0xff224466
	}
	buf1 := Pixel_Buffer{pixels = pixels1, width = pw1, height = ph1, stride = pw1}
	testing.expect(t, window_present(p, h1, buf1, nil) == nil, "present first window")

	pixels2 := make([]u32, int(pw2) * int(ph2), context.allocator)
	defer delete(pixels2)
	for i in 0 ..< len(pixels2) {
		pixels2[i] = 0xff446622
	}
	buf2 := Pixel_Buffer{pixels = pixels2, width = pw2, height = ph2, stride = pw2}
	testing.expect(t, window_present(p, h2, buf2, nil) == nil, "present second window")

	testing.expect(t, window_set_fullscreen(p, h1, true) == nil, "set_fullscreen on")
	testing.expect(t, window_set_fullscreen(p, h1, false) == nil, "set_fullscreen off")

	terr := window_set_text_input(p, h2, true)
	testing.expect(t, terr == nil || terr == Error(Platform_Error.Unsupported), "set_text_input accepted or Unsupported")
	if terr == nil {
		testing.expect(t, window_set_text_input(p, h2, false) == nil, "set_text_input off")
	}

	info2, ierr2 := window_info(p, h2)
	testing.expect(t, ierr2 == nil && info2.physical_w == pw2 && info2.physical_h == ph2, "second window info stable")

	window_close(p, h1)
	window_close(p, h2)
	_, serr1 := window_info(p, h1)
	testing.expect(t, serr1 == Error(Platform_Error.Bad_Handle), "first handle stale after close")
	_, serr2 := window_info(p, h2)
	testing.expect(t, serr2 == Error(Platform_Error.Bad_Handle), "second handle stale after close")
}