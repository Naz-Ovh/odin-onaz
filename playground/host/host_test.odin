package host

import "core:testing"
import "onaz:gfx/canvas"
import plat "onaz:platform"
import "onaz:ui"

// The Wayland-side pure logic (key mapping to the portable
// vocabulary, text suppression, edges, scale math, cursor
// shapes, drag state machine, wire builders) moved to
// onaz:platform and is tested there (platform/*_linux_test.odin).
// These tests cover the remaining host surface: zero-host
// safety, the platform->ui translation rules that reproduce the
// old host behaviour, the translation queue, and the window
// control guards.

@(test)
test_wake_delay_and_frame_at :: proc(t: ^testing.T) {
	testing.expect_value(t, wake_delay_ms(1000, 1000), i32(0))
	testing.expect_value(t, wake_delay_ms(900, 1000), i32(0))
	testing.expect_value(t, wake_delay_ms(1016, 1000), i32(16))
	testing.expect_value(t, wake_delay_ms(u64(max(i32)) + 5000, 0), max(i32))
	h: Host
	testing.expect(t, !request_frame_at(&h, 1000, 1000), "zero host requests nothing")
}

@(test)
test_zero_host_safe :: proc(t: ^testing.T) {
	h: Host
	close(&h)
	request_frame(&h)
	_, ok := next(&h)
	testing.expect(t, !ok, "zero host next must fail")
	_, bok := begin(&h)
	testing.expect(t, !bok, "zero host begin must fail")
	testing.expect(t, !present(&h), "zero host present must fail")
	testing.expect(t, !custom_titlebar(&h), "zero host not custom")
	testing.expect(t, !maximized(&h), "zero host not maximized")
	testing.expect(t, set_cursor(&h, .Pointer), "zero host cursor is a no-op success")
}

@(test)
test_ui_key_mapping :: proc(t: ^testing.T) {
	code, known := ui_key_code_for(.Tab, {})
	testing.expect(t, known && code == .Tab, "tab maps")
	code2, known2 := ui_key_code_for(.Tab, {.Shift})
	testing.expect(t, known2 && code2 == .Tab, "shift-tab maps to tab (shift flag rides in mods)")
	code3, known3 := ui_key_code_for(.Enter, {})
	testing.expect(t, known3 && code3 == .Enter, "enter maps")
	code4, known4 := ui_key_code_for(.Space, {})
	testing.expect(t, known4 && code4 == .Space, "space maps")
	code_a, plain_a := ui_key_code_for(.A, {})
	testing.expect(t, plain_a && code_a == .A, "plain a now maps (full key coverage)")
	code5, ctrl_a := ui_key_code_for(.A, {.Ctrl})
	testing.expect(t, ctrl_a && code5 == .A, "ctrl+a maps")
	code6, ctrl_shift_a := ui_key_code_for(.A, {.Ctrl, .Shift})
	testing.expect(t, ctrl_shift_a && code6 == .A, "ctrl+shift+a maps")
	pairs := [3]plat.Key_Code{.C, .X, .V}
	codes := [3]ui.Key_Code{.C, .X, .V}
	for i in 0..<3 {
		c, k := ui_key_code_for(pairs[i], {.Ctrl})
		testing.expect(t, k && c == codes[i], "ctrl chord maps")
		c2, kp := ui_key_code_for(pairs[i], {.Shift})
		testing.expect(t, kp && c2 == codes[i], "shift-only letter maps (mods ride separately)")
	}
	code_f1, f1 := ui_key_code_for(.F1, {})
	testing.expect(t, f1 && code_f1 == .F1, "F1 maps")
	code_d, digit := ui_key_code_for(.Digit_1, {})
	testing.expect(t, digit && code_d == .Digit_1, "digits map (text still flows via Text_Input)")
}

@(test)
test_ui_button_and_held_mask :: proc(t: ^testing.T) {
	left, lok := ui_button_number(.Left)
	testing.expect(t, lok && left == 1, "left is button 1")
	right, rok := ui_button_number(.Right)
	testing.expect(t, rok && right == 3, "right is button 3")
	middle, mok := ui_button_number(.Middle)
	testing.expect(t, mok && middle == 2, "middle is button 2")
	_, bok := ui_button_number(.Back)
	testing.expect(t, !bok, "back dropped as before")
	_, fok := ui_button_number(.Forward)
	testing.expect(t, !fok, "forward dropped as before")
	_, ook := ui_button_number(.Other)
	testing.expect(t, !ook, "other dropped")
	testing.expect_value(t, held_mask({.Left, .Right}), i32(5))
	testing.expect_value(t, held_mask({.Middle}), i32(2))
	testing.expect_value(t, held_mask({}), i32(0))
}

@(test)
test_clamp_and_cursor_map :: proc(t: ^testing.T) {
	w, h := clamp_configure_size(0, 0, 960, 640, 320, 200)
	testing.expect_value(t, w, i32(960))
	testing.expect_value(t, h, i32(640))
	w2, h2 := clamp_configure_size(100, 100, 960, 640, 320, 200)
	testing.expect_value(t, w2, i32(320))
	testing.expect_value(t, h2, i32(200))
	testing.expect_value(t, plat_cursor_for_ui(.Default), plat.Cursor_Kind.Default)
	testing.expect_value(t, plat_cursor_for_ui(.Pointer), plat.Cursor_Kind.Pointer)
	testing.expect_value(t, plat_cursor_for_ui(.Text), plat.Cursor_Kind.Text)
	testing.expect_value(t, plat_cursor_for_ui(.Col_Resize), plat.Cursor_Kind.Col_Resize)
	testing.expect_value(t, plat_cursor_for_ui(.Row_Resize), plat.Cursor_Kind.Row_Resize)
}

@(test)
test_queue_text_move_and_pop :: proc(t: ^testing.T) {
	h: Host
	_ = queue_push_text(&h, " ")
	_ = queue_push_move(&h, ui.Pointer_Move{x = 1, y = 2})
	_ = queue_push_move(&h, ui.Pointer_Move{x = 3, y = 4})
	testing.expect_value(t, h.queue_count, 2)
	ev, _ := queue_pop(&h)
	txt, is_text := ev.input.(ui.Text_Input)
	testing.expect(t, is_text && string(txt.bytes) == " ", "text queued first with copied bytes")
	ev2, _ := queue_pop(&h)
	mv, is_move := ev2.input.(ui.Pointer_Move)
	testing.expect(t, is_move && mv.x == 3 && mv.y == 4, "moves coalesce to latest")
}

@(test)
test_window_options_zero :: proc(t: ^testing.T) {
	zero: Window_Options
	testing.expect_value(t, zero.titlebar, Titlebar.Custom)
	testing.expect(t, !zero.resizable, "zero options are not resizable until open defaults them")
}

@(test)
test_window_control_guards :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, !toggle_maximize(&h), "zero toggle declines")
	testing.expect(t, !minimize(&h), "zero minimize declines")
	set_drag_region(&h, {5, 6, -10, 40})
	testing.expect_value(t, h.drag_rect.w, i32(0))
	testing.expect_value(t, h.drag_rect.h, i32(40))
	set_drag_region(&h, {0, 0, 300, 36})
	testing.expect_value(t, h.drag_rect, canvas.Rect{0, 0, 300, 36})
	h.opened = true
	h.resizable = false
	testing.expect(t, !toggle_maximize(&h), "fixed toggle declines")
	testing.expect(t, !minimize(&h), "minimize needs a platform window")
	h.custom_cached = true
	testing.expect(t, custom_titlebar(&h), "custom cache reports negotiated mode")
	h.maximized_cached = true
	testing.expect(t, maximized(&h), "maximized cache reports configure state")
}

@(test)
test_translate_batch_reproduces_old_stream :: proc(t: ^testing.T) {
	h: Host
	h.opened = true
	h.allocator = context.allocator
	win := plat.Window_Handle(0x0001_0001)
	batch := []plat.Event{
		plat.Configure{window = win, logical_w = 640, logical_h = 480, physical_w = 640, physical_h = 480, scale_permille = 1000, state = {.Maximized}},
		plat.Key{window = win, code = .A, raw = 38, pressed = true, mods = {.Ctrl}, serial = 5, time_ms = 100},
		plat.Key{window = win, code = .A, raw = 38, pressed = true, mods = {}, serial = 6, time_ms = 110, text = "a"},
		plat.Text_Input{window = win, text = "a"},
		plat.Key{window = win, code = .Space, raw = 65, pressed = true, serial = 7, time_ms = 120, text = " "},
		plat.Text_Input{window = win, text = " "},
		plat.Pointer_Button{window = win, button = .Right, x = 10, y = 20, pressed = true, serial = 8, time_ms = 130},
		plat.Pointer_Button{window = win, button = .Back, x = 10, y = 20, pressed = true, serial = 9, time_ms = 140},
		plat.Pointer_Leave{window = win},
		plat.Close_Request{window = win},
	}
	testing.expect(t, process_batch(&h, batch), "batch translates")
	testing.expect(t, h.configured && h.phys_w == 640 && h.phys_h == 480, "configure sizes the canvas buffer")
	testing.expect(t, h.maximized_cached, "configure maximized state cached")
	defer {
		close(&h)
	}
	ev, _ := queue_pop(&h)
	k, is_key := ev.input.(ui.Key)
	testing.expect(t, is_key && k.code == .A && k.down && k.ctrl, "ctrl+a is a ui Key")
	ev, _ = queue_pop(&h)
	ka, is_ka := ev.input.(ui.Key)
	testing.expect(t, is_ka && ka.code == .A && ka.down && !ka.ctrl, "plain a is now a ui Key too")
	ev, _ = queue_pop(&h)
	// Plain-a Text_Input follows its Key.
	txt, is_text := ev.input.(ui.Text_Input)
	testing.expect(t, is_text && string(txt.bytes) == "a", "plain a is text only")
	ev, _ = queue_pop(&h)
	k2, is_key2 := ev.input.(ui.Key)
	testing.expect(t, is_key2 && k2.code == .Space && k2.down, "space is a ui Key")
	ev, _ = queue_pop(&h)
	txt2, is_text2 := ev.input.(ui.Text_Input)
	testing.expect(t, is_text2 && string(txt2.bytes) == " ", "space also inserts text")
	ev, _ = queue_pop(&h)
	down, is_down := ev.input.(ui.Pointer_Down)
	testing.expect(t, is_down && down.button == 3 && down.x == 10 && down.serial == 8, "right press is ui button 3 (back dropped)")
	ev, _ = queue_pop(&h)
	mv, is_move := ev.input.(ui.Pointer_Move)
	testing.expect(t, is_move && mv.x == -100 && mv.y == -100, "leave moves off-surface first")
	ev, _ = queue_pop(&h)
	_, is_cancel := ev.input.(ui.Cancel)
	testing.expect(t, is_cancel, "leave then cancels, never a synthesized up")
	ev, _ = queue_pop(&h)
	testing.expect(t, ev.kind == .Quit, "close request is Quit")
	_, more := queue_pop(&h)
	testing.expect(t, !more, "batch fully drained")
}

@(test)
test_next_timeout_zero_host_and_timer_kind :: proc(t: ^testing.T) {
	h: Host
	timeouts := [3]i32{-1, 0, 250}
	for timeout_ms in timeouts {
		_, ok := next_timeout(&h, timeout_ms)
		testing.expect(t, !ok, "zero host next_timeout must fail")
	}
	ev := Event{kind = .Timer}
	testing.expect(t, ev.kind == .Timer && ev.kind != .Input && ev.kind != .Frame && ev.kind != .Quit, "Timer is its own event kind")
}

@(test)
test_translate_ime_events :: proc(t: ^testing.T) {
	h: Host
	h.opened = true
	h.allocator = context.allocator
	win := plat.Window_Handle(0x0001_0001)
	batch := []plat.Event{
		plat.Ime_Preedit{window = win, text = "ka", cursor_begin = 1, cursor_end = 1},
		plat.Ime_Preedit{window = win, text = "", cursor_begin = -1, cursor_end = -1},
		plat.Ime_Commit{window = win, text = "ka"},
	}
	testing.expect(t, process_batch(&h, batch), "ime batch translates")
	defer close(&h)
	ev, _ := queue_pop(&h)
	pre, is_pre := ev.input.(ui.Ime_Preedit)
	testing.expect(t, is_pre && string(pre.bytes) == "ka" && pre.cursor_begin == 1 && pre.cursor_end == 1, "preedit forwarded with cursors")
	ev, _ = queue_pop(&h)
	clear_pre, is_clear := ev.input.(ui.Ime_Preedit)
	testing.expect(t, is_clear && len(clear_pre.bytes) == 0 && clear_pre.cursor_begin == -1, "clear preedit forwarded")
	ev, _ = queue_pop(&h)
	com, is_com := ev.input.(ui.Ime_Commit)
	testing.expect(t, is_com && string(com.bytes) == "ka", "commit forwarded")
	_, more := queue_pop(&h)
	testing.expect(t, !more, "ime batch drained")
	// sync_ime_area on a zero host is a safe no-op.
	sync_ime_area(&h, canvas.Rect{10, 10, 2, 12}, true)
}

@(test)
test_translate_long_ime_commit_chunks :: proc(t: ^testing.T) {
	h: Host
	h.opened = true
	h.allocator = context.allocator
	win := plat.Window_Handle(0x0001_0001)
	// 1500 ASCII bytes + a multibyte tail: exceeds one queue
	// entry (HOST_TEXT_CAP) and must arrive whole in chunks.
	long_text: [1600]byte
	for i in 0..<1500 {
		long_text[i] = byte('a' + i % 26)
	}
	copy(long_text[1500:], "éé")
	text := string(long_text[:1504])
	batch := []plat.Event{plat.Ime_Commit{window = win, text = text}}
	testing.expect(t, process_batch(&h, batch), "long commit translates")
	defer close(&h)
	got: [1600]byte
	gl := 0
	chunks := 0
	for {
		ev, ok := queue_pop(&h)
		if !ok {
			break
		}
		com, is_com := ev.input.(ui.Ime_Commit)
		testing.expect(t, is_com, "every chunk is an Ime_Commit")
		gl += copy(got[gl:], com.bytes)
		chunks += 1
	}
	testing.expect(t, chunks >= 3, "commit split into multiple chunks")
	testing.expect(t, string(got[:gl]) == text, "chunks reassemble to the whole commit")
}
