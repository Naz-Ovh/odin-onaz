// Recorded-stream tests for term parser, cell screen and diff renderer.
package term

import "core:fmt"
import "core:os"
import "core:testing"

@(private)
bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private)
expect_key :: proc(t: ^testing.T, ev: Event, code: Key_Code, mods: Modifiers = {}) -> Key_Event {
	kev, ok := ev.(Key_Event)
	testing.expect(t, ok, "expected Key_Event")
	if !ok {
		return {}
	}
	testing.expect_value(t, kev.code, code)
	if code == .Char {
		// Modifier and rune checks are done by callers.
	} else {
		testing.expect_value(t, kev.mods, mods)
	}
	return kev
}

@(test)
test_grapheme_widths :: proc(t: ^testing.T) {
	testing.expect_value(t, grapheme_width("a"), 1)
	testing.expect_value(t, grapheme_width("中"), 2)
	testing.expect_value(t, grapheme_width("😀"), 2)
	testing.expect_value(t, grapheme_width("e\u0301"), 1)
	testing.expect_value(t, grapheme_width("🇺🇸"), 2)
	testing.expect_value(t, text_width("a中😀"), 5)
	testing.expect_value(t, grapheme_width(""), 0)
}

@(test)
test_screen_wide_glyph_editing :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 6, 2), Error.None)
	defer screen_destroy(&s)
	testing.expect_value(t, s.width, 6)
	testing.expect_value(t, s.height, 2)
	testing.expect_value(t, len(s.front), 12)
	testing.expect_value(t, len(s.back), 12)

	testing.expect_value(t, screen_print_str(&s, 0, 0, "A中B"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), "A")
	testing.expect_value(t, int(s.back[0].width), 1)
	testing.expect_value(t, cell_text(&s.back[1]), "中")
	testing.expect_value(t, int(s.back[1].width), 2)
	testing.expect_value(t, int(s.back[2].width), 0)
	testing.expect_value(t, int(s.back[2].len), 0)
	testing.expect_value(t, cell_text(&s.back[3]), "B")
	testing.expect_value(t, cell_text(&s.front[0]), " ")

	// Overwriting the lead half repairs the continuation cell.
	testing.expect_value(t, screen_set_cell(&s, 1, 0, "X"), Error.None)
	testing.expect_value(t, cell_text(&s.back[1]), "X")
	testing.expect_value(t, int(s.back[1].width), 1)
	testing.expect_value(t, cell_text(&s.back[2]), " ")
	testing.expect_value(t, int(s.back[2].width), 1)

	// Overwriting the continuation half repairs the old leading cell.
	testing.expect_value(t, screen_print_str(&s, 0, 0, "中"), Error.None)
	testing.expect_value(t, int(s.back[1].width), 0)
	testing.expect_value(t, screen_set_cell(&s, 1, 0, "Y"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), " ")
	testing.expect_value(t, int(s.back[0].width), 1)
	testing.expect_value(t, cell_text(&s.back[1]), "Y")

	// Wrapping and clipping stay inside the screen.
	testing.expect_value(t, screen_clear(&s), Error.None)
}

@(test)
test_screen_print_wrap_and_resize :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 4, 2), Error.None)
	defer screen_destroy(&s)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "abcde"), Error.None)
	testing.expect_value(t, cell_text(&s.back[3]), "d")
	testing.expect_value(t, cell_text(&s.back[4]), "e")
	testing.expect_value(t, screen_clear(&s), Error.None)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "abcd\nX"), Error.None)
	testing.expect_value(t, cell_text(&s.back[4]), "X")
	testing.expect_value(t, screen_set_cell(&s, 9, 9, "z"), Error.Invalid_Argument)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "\nX"), Error.None)
	testing.expect_value(t, cell_text(&s.back[4]), "X")
	old_front := raw_data(s.front)
	testing.expect_value(t, screen_resize(&s, 4, 2), Error.None)
	testing.expect_value(t, raw_data(s.front), old_front)
	testing.expect_value(t, screen_resize(&s, 3, 1), Error.None)
	testing.expect_value(t, len(s.front), 3)
	testing.expect_value(t, s.invalidate, true)
	testing.expect_value(t, screen_resize(&s, 0, 1), Error.Invalid_Size)
}

@(test)
test_render_diff_minimal_and_sync :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 4, 1), Error.None)
	defer screen_destroy(&s)
	out: [128]u8
	// A fresh blank frame with default options is zero bytes.
	n0, e0 := render_diff(&s, out[:], Render_Options{sync_output = true})
	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, n0, 0)

	testing.expect_value(t, screen_print_str(&s, 0, 0, "hi"), Error.None)
	opts := Render_Options{sync_output = true, cursor_visible = true, cursor_x = 3, cursor_y = 0}
	n, err := render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, n > 0)
	frame1 := string(out[:n])
	testing.expect(t, len(frame1) >= 16)
	testing.expect_value(t, frame1[:8], "\x1b[?2026h")
	testing.expect_value(t, frame1[len(frame1) - 8:], "\x1b[?2026l")
	testing.expect(t, contains_str(frame1, "hi"))

	// Unchanged frame emits nothing, even with sync output.
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 0)

	// Only the changed cell is emitted on a delta frame.
	testing.expect_value(t, screen_set_cell(&s, 3, 0, "!"), Error.None)
	opts.sync_output = false
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame2 := string(out[:n])
	testing.expect(t, contains_str(frame2, "!"))
	testing.expect(t, !contains_str(frame2, "hi"))
	testing.expect(t, n < 24)

	// Invalidate forces all cells back out.
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 0)
	screen_invalidate(&s)
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, n > 0)
	n, _ = render_diff(&s, out[:], opts)
	testing.expect_value(t, n, 0)
}

@(private)
contains_str :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(haystack) {
		return false
	}
	for i in 0 ..= len(haystack) - len(needle) {
		if haystack[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

@(test)
test_render_style_delta_and_too_small :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 5, 1), Error.None)
	defer screen_destroy(&s)
	red := Color{kind = .Index, r = 1}
	bold_red := Style{fg = red, flags = {.Bold}}
	testing.expect_value(t, screen_set_cell(&s, 0, 0, "A", bold_red), Error.None)
	out: [256]u8
	opts := Render_Options{cursor_visible = false}
	n, err := render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame1 := string(out[:n])
	testing.expect(t, contains_str(frame1, "31"))
	testing.expect(t, contains_str(frame1, "A"))
	testing.expect(t, contains_str(frame1, "\x1b[?25l"))

	// Small output must fail without swapping or corrupting front.
	testing.expect_value(t, screen_clear(&s), Error.None)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "world"), Error.None)
	small: [4]u8
	n, err = render_diff(&s, small[:], opts)
	testing.expect_value(t, err, Error.Output_Too_Small)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, cell_text(&s.front[0]), "A")
	testing.expect_value(t, cell_text(&s.back[0]), "w")

	// A later fitting render still emits the same delta.
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame2 := string(out[:n])
	testing.expect(t, contains_str(frame2, "world"))
	testing.expect_value(t, cell_text(&s.front[0]), "w")

	// Style transition emits RGB color and attribute deltas.
	rgb := Color{kind = .RGB, r = 255, g = 0, b = 0}
	bg := Color{kind = .RGB, r = 0, g = 0, b = 255}
	styled := Style{fg = rgb, bg = bg, flags = {.Italic}}
	testing.expect_value(t, screen_set_cell(&s, 0, 0, "w", styled), Error.None)
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame3 := string(out[:n])
	testing.expect(t, contains_str(frame3, "38;2;255;0;0"))
	testing.expect(t, contains_str(frame3, "48;2;0;0;255"))
	testing.expect(t, contains_str(frame3, "3"))
}

@(test)
test_render_wide_diff_and_cursor :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 4, 1), Error.None)
	defer screen_destroy(&s)
	out: [256]u8
	opts := Render_Options{cursor_visible = true, cursor_x = 0, cursor_y = 0}
	testing.expect_value(t, screen_print_str(&s, 0, 0, "中"), Error.None)
	n, err := render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, cell_text(&s.front[0]), "中")
	testing.expect_value(t, int(s.front[1].width), 0)

	testing.expect_value(t, screen_set_cell(&s, 0, 0, "文"), Error.None)
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame := string(out[:n])
	testing.expect(t, contains_str(frame, "文"))

	// Narrow overwrite clears the old continuation instead of corrupting wide glyphs.
	testing.expect_value(t, screen_set_cell(&s, 0, 0, "A"), Error.None)
	n, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	frame = string(out[:n])
	testing.expect(t, contains_str(frame, "A"))
	testing.expect_value(t, cell_text(&s.front[1]), " ")

	// Showing the cursor moves it; unchanged visible cursor emits nothing.
	show_opts := Render_Options{cursor_visible = true, cursor_x = 2, cursor_y = 0}
	n, err = render_diff(&s, out[:], show_opts)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, contains_str(string(out[:n]), "\x1b[1;3H"))
	n, err = render_diff(&s, out[:], show_opts)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 0)
}

@(private)
parse_one :: proc(t: ^testing.T, p: ^Parser, s: string) -> (Event, int) {
	ev, n, ok := parser_next(p, bytes_of(s))
	testing.expect(t, ok, "expected complete parsed event")
	return ev, n
}

@(test)
test_parser_keys_and_controls :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	ok: bool
	ev, n := parse_one(t, &p, "a")
	testing.expect_value(t, n, 1)
	kev := expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('a'))

	ev, _ = parse_one(t, &p, "\r")
	expect_key(t, ev, .Enter)
	ev, _ = parse_one(t, &p, "\n")
	expect_key(t, ev, .Enter)
	ev, _ = parse_one(t, &p, "\t")
	expect_key(t, ev, .Tab)
	ev, _ = parse_one(t, &p, "\x7f")
	expect_key(t, ev, .Backspace)
	ev, _ = parse_one(t, &p, "\x1b")
	expect_key(t, ev, .Escape)
	ev, _ = parse_one(t, &p, "\x03")
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('c'))
	testing.expect_value(t, kev.mods, Modifiers{.Ctrl})
	ev, n = parse_one(t, &p, "\x1bx")
	testing.expect_value(t, n, 2)
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('x'))
	testing.expect_value(t, kev.mods, Modifiers{.Alt})

	// OSC is consumed and ignored before the next key.
	ev, n = parse_one(t, &p, "\x1b]0;title\x07z")
	testing.expect_value(t, n, len("\x1b]0;title\x07z"))
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('z'))

	// UTF-8 runes, including chunked bytes.
	ev, n = parse_one(t, &p, "中")
	testing.expect_value(t, n, 3)
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune(0x4E2D))

	part1 := []u8{0xE4}
	ev, n, ok = parser_next(&p, part1)
	testing.expect(t, !ok)
	testing.expect_value(t, n, 1)
	part2 := []u8{0xB8, 0xAD}
	n, ok = 0, false
	ev, n, ok = parser_next(&p, part2)
	testing.expect(t, ok)
	testing.expect_value(t, n, 2)
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune(0x4E2D))
}

@(test)
test_parser_arrows_ss3_and_modifiers :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	cases := []struct {
		seq:  string,
		code: Key_Code,
		mods: Modifiers,
	}{
		{"\x1b[A", .Up, {}},
		{"\x1b[B", .Down, {}},
		{"\x1b[C", .Right, {}},
		{"\x1b[D", .Left, {}},
		{"\x1b[H", .Home, {}},
		{"\x1b[F", .End, {}},
		{"\x1bOA", .Up, {}},
		{"\x1bOB", .Down, {}},
		{"\x1bOP", .F1, {}},
		{"\x1b[15~", .F5, {}},
		{"\x1b[5~", .Page_Up, {}},
		{"\x1b[6~", .Page_Down, {}},
		{"\x1b[3~", .Delete, {}},
		{"\x1b[1;5A", .Up, {.Ctrl}},
		{"\x1b[1;2B", .Down, {.Shift}},
		{"\x1b[1;6C", .Right, {.Shift, .Ctrl}},
		{"\x1b[15;2~", .F5, {.Shift}},
		{"\x1b[Z", .Tab, {.Shift}},
	}
	for c in cases {
		ev, n := parse_one(t, &p, c.seq)
		testing.expect_value(t, n, len(c.seq))
		expect_key(t, ev, c.code, c.mods)
	}

	// Incomplete CSI persisted across chunks, then completed.
	ev, n, ok := parser_next(&p, bytes_of("\x1b[1;5"))
	testing.expect(t, !ok)
	testing.expect_value(t, n, len("\x1b[1;5"))
	ev, n, ok = parser_next(&p, bytes_of("A"))
	testing.expect(t, ok)
	testing.expect_value(t, n, 1)
	expect_key(t, ev, .Up, Modifiers{.Ctrl})
}

@(test)
test_parser_kitty_mouse_paste :: proc(t: ^testing.T) {
	p: Parser
	parser_init(&p)
	n: int
	ok: bool
	ev, _ := parse_one(t, &p, "\x1b[97;5u")
	kev := expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('a'))
	testing.expect_value(t, kev.mods, Modifiers{.Ctrl})

	ev, _ = parse_one(t, &p, "\x1b[97;5:3u")
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.release, true)
	testing.expect_value(t, kev.mods, Modifiers{.Ctrl})

	ev, _ = parse_one(t, &p, "\x1b[97;1:2u")
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.repeat, true)

	ev, _ = parse_one(t, &p, "\x1b[57352;1u")
	expect_key(t, ev, .Up)
	ev, _ = parse_one(t, &p, "\x1b[57364;2u")
	expect_key(t, ev, .F1, Modifiers{.Shift})
	ev, _ = parse_one(t, &p, "\x1b[57344u")
	expect_key(t, ev, .Escape)

	mouse_cases := []struct {
		seq:    string,
		x, y:   int,
		button: u8,
		mods:   Modifiers,
		kind:   Mouse_Kind,
	}{
		{"\x1b[<0;10;20M", 9, 19, 0, {}, .Press},
		{"\x1b[<0;10;20m", 9, 19, 0, {}, .Release},
		{"\x1b[<32;5;6M", 4, 5, 0, {}, .Drag},
		{"\x1b[<35;5;6M", 4, 5, 3, {}, .Move},
		{"\x1b[<64;1;1M", 0, 0, 0, {}, .Scroll_Up},
		{"\x1b[<65;1;1M", 0, 0, 1, {}, .Scroll_Down},
		{"\x1b[<4;2;3M", 1, 2, 0, {.Shift}, .Press},
	}
	for c in mouse_cases {
		mev_raw, consumed := parse_one(t, &p, c.seq)
		testing.expect_value(t, consumed, len(c.seq))
		mev, mok := mev_raw.(Mouse_Event)
		testing.expect(t, mok, "expected Mouse_Event")
		if mok {
			testing.expect_value(t, mev.x, c.x)
			testing.expect_value(t, mev.y, c.y)
			testing.expect_value(t, mev.button, c.button)
			testing.expect_value(t, mev.mods, c.mods)
			testing.expect_value(t, mev.kind, c.kind)
		}
	}

	// Single-chunk paste borrows directly from the feed buffer.
	feed := bytes_of("\x1b[200~hello\n\x1bx\x1b[201~")
	ev, n, ok = parser_next(&p, feed)
	testing.expect(t, ok)
	testing.expect_value(t, n, len(feed))
	pev, pok := ev.(Paste_Event)
	testing.expect(t, pok, "expected Paste_Event")
	if pok {
		testing.expect_value(t, string(pev.data), "hello\n\x1bx")
		testing.expect(t, raw_data(pev.data) == raw_data(feed[6:]), "paste data must borrow feed")
	}

	// Paste can follow a key in the same chunk.
	mixed := bytes_of("a\x1b[200~xy\x1b[201~")
	ev, n, ok = parser_next(&p, mixed)
	testing.expect(t, ok)
	testing.expect_value(t, n, 1)
	kev = expect_key(t, ev, .Char)
	testing.expect_value(t, kev.r, rune('a'))
	ev, n, ok = parser_next(&p, mixed[1:])
	testing.expect(t, ok)
	testing.expect_value(t, n, len(mixed) - 1)
	pev, pok = ev.(Paste_Event)
	testing.expect(t, pok)
	if pok {
		testing.expect_value(t, string(pev.data), "xy")
		testing.expect(t, raw_data(pev.data) == raw_data(mixed[1:][6:]))
	}

	// Cross-chunk paste, including a terminator split across chunks.
	_, n, ok = parser_next(&p, bytes_of("\x1b[200~abc\x1b[20"))
	testing.expect(t, !ok)
	testing.expect_value(t, n, len("\x1b[200~abc\x1b[20"))
	ev, n, ok = parser_next(&p, bytes_of("1~"))
	testing.expect(t, ok)
	testing.expect_value(t, n, 2)
	pev, pok = ev.(Paste_Event)
	testing.expect(t, pok)
	if pok {
		testing.expect_value(t, string(pev.data), "abc")
	}

	// Empty paste in one chunk.
	empty_feed := bytes_of("\x1b[200~\x1b[201~")
	ev, n, ok = parser_next(&p, empty_feed)
	testing.expect(t, ok)
	testing.expect_value(t, n, len(empty_feed))
	pev, pok = ev.(Paste_Event)
	testing.expect(t, pok)
	if pok {
		testing.expect_value(t, len(pev.data), 0)
	}
}

@(test)
test_parser_truncated_and_fuzz :: proc(t: ^testing.T) {
	samples := []string{
		"\x1b", "\x1b[", "\x1b[1", "\x1b[1;", "\x1b[1;5", "\x1b[1;5A",
		"\x1b[<", "\x1b[<0;1;2", "\x1b[<0;1;2M", "\x1b[200~",
		"\x1b]0;title", "\x1b(", "\x1bO", "\x1b[97;", "\x1b[97;5:",
	}
	for sample in samples {
		for cut in 0 ..= len(sample) {
			part := sample[:cut]
			p: Parser
			parser_init(&p)
			ev, n, ok := parser_next(&p, bytes_of(part))
			_ = ev
			testing.expect(t, n >= 0 && n <= len(part))
			testing.expect(t, ok == false || n > 0)
		}
	}

	p: Parser
	parser_init(&p)
	seed: u32 = 0x12345678
	next_rand :: proc(s: ^u32) -> u32 {
		x := s^
		x ~= x << 13
		x ~= x >> 17
		x ~= x << 5
		s^ = x
		return x
	}
	specials := []u8{0x1b, '[', ']', 'O', ';', ':', '<', '>', '~', 'M', 'm', 'u', '2', '0', '1', 0x07, '\\'}
	for _ in 0 ..< 100_000 {
		length := int(next_rand(&seed) % 28)
		buf: [32]u8
		for i in 0 ..< length {
			r := next_rand(&seed)
			if r % 3 == 0 {
				buf[i] = specials[int(r >> 4) % len(specials)]
			} else {
				buf[i] = u8(r >> 8)
			}
		}
		chunk := buf[:length]
		guard := 0
		for len(chunk) > 0 && guard < 80 {
			guard += 1
			ev, n, ok := parser_next(&p, chunk)
			_ = ev
			testing.expect(t, n >= 0 && n <= len(chunk))
			if n == 0 {
				testing.expect(t, !ok)
				break
			}
			chunk = chunk[n:]
		}
	}
}

@(private)
find_fuzz_corpus_dir :: proc() -> (string, bool) {
	for cand in ([3]string{"lib/term/testdata/fuzz", "term/testdata/fuzz", "testdata/fuzz"}) {
		fi, err := os.stat(cand, context.allocator)
		if err == nil {
			ok := fi.type == .Directory
			os.file_info_delete(fi, context.allocator)
			if ok {
				return cand, true
			}
		}
	}
	return "", false
}

@(private)
fuzz_feed_whole :: proc(t: ^testing.T, data: []u8) {
	p: Parser
	parser_init(&p)
	rest := data
	guard := 0
	for len(rest) > 0 && guard < len(data) * 4 + 64 {
		guard += 1
		_, n, ok := parser_next(&p, rest)
		if n < 0 || n > len(rest) {
			testing.expectf(t, false, "invalid consumed %d for chunk %d", n, len(rest))
			return
		}
		if ok && n == 0 {
			testing.expectf(t, false, "ok event consumed zero bytes")
			return
		}
		if n == 0 {
			return
		}
		rest = rest[n:]
	}
}

@(private)
fuzz_feed_bytes :: proc(t: ^testing.T, data: []u8) {
	p: Parser
	parser_init(&p)
	for _, i in data {
		chunk := data[i:i + 1]
		guard := 0
		for len(chunk) > 0 && guard < 4 {
			guard += 1
			_, n, ok := parser_next(&p, chunk)
			if n < 0 || n > len(chunk) {
				testing.expectf(t, false, "invalid byte consumed %d", n)
				return
			}
			if ok && n == 0 {
				testing.expectf(t, false, "ok event consumed zero bytes on byte %d", i)
				return
			}
			if n == 0 {
				break
			}
			chunk = chunk[n:]
		}
	}
}

@(test)
test_parser_fuzz_corpus :: proc(t: ^testing.T) {
	dir, found := find_fuzz_corpus_dir()
	if !found {
		testing.expect(t, false, "fuzz corpus directory not found")
		return
	}
	infos, derr := os.read_all_directory_by_path(dir, context.allocator)
	if derr != nil {
		testing.expectf(t, false, "read fuzz dir: %v", derr)
		return
	}
	defer os.file_info_slice_delete(infos, context.allocator)
	seen := 0
	total := 0
	for fi in infos {
		if fi.type != .Regular {
			continue
		}
		path := fmt.aprintf("%s/%s", dir, fi.name)
		data, rerr := os.read_entire_file(path, context.allocator)
		delete(path)
		if rerr != nil {
			testing.expectf(t, false, "read seed %s: %v", fi.name, rerr)
			continue
		}
		seen += 1
		total += len(data)
		fuzz_feed_whole(t, data)
		fuzz_feed_bytes(t, data)
		delete(data)
	}
	testing.expectf(t, seen >= 20 && seen <= 30, "unexpected fuzz corpus count %d", seen)
	testing.expectf(t, total < 32 * 1024, "fuzz corpus too large: %d bytes", total)
}

@(test)
test_screen_ascii_fast_path_and_wide_repair :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 10, 2), Error.None)
	defer screen_destroy(&s)

	// Fast ASCII path keeps tab stops, wrapping and clipping identical.
	testing.expect_value(t, screen_print_str(&s, 0, 0, "\tX"), Error.None)
	testing.expect_value(t, cell_text(&s.back[7]), " ")
	testing.expect_value(t, cell_text(&s.back[8]), "X")
	testing.expect_value(t, screen_print_str(&s, -1, 1, "abc"), Error.None)
	testing.expect_value(t, cell_text(&s.back[10]), "b")
	testing.expect_value(t, cell_text(&s.back[11]), "c")

	// Combining clusters still take the grapheme path and stay one cell.
	testing.expect_value(t, screen_print_str(&s, 0, 0, "e\u0301"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), "e\u0301")
	testing.expect_value(t, int(s.back[0].width), 1)

	// ASCII print repairs wide-glyph partners on both sides.
	testing.expect_value(t, screen_clear(&s), Error.None)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "中"), Error.None)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "A"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), "A")
	testing.expect_value(t, cell_text(&s.back[1]), " ")
	testing.expect_value(t, screen_print_str(&s, 0, 0, "中"), Error.None)
	testing.expect_value(t, screen_print_str(&s, 1, 0, "B"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), " ")
	testing.expect_value(t, cell_text(&s.back[1]), "B")
}

@(test)
test_cell_glyph_truncation_keeps_utf8_boundary :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 2, 1), Error.None)
	defer screen_destroy(&s)
	builder := make([dynamic]u8)
	defer delete(builder)
	append(&builder, 'e')
	for _ in 0 ..< 24 {
		append(&builder, 0xCC, 0x81)
	}
	testing.expect_value(t, screen_set_cell(&s, 0, 0, string(builder[:])), Error.None)
	c := &s.back[0]
	testing.expect(t, int(c.len) <= CELL_TEXT_CAP, "cell text capped")
	testing.expect(t, int(c.len) > 0, "cell keeps prefix")
	testing.expect(t, int(c.len) & 1 == 1, "truncation lands on code point boundary")
	testing.expect_value(t, cell_text(c), string(builder[:int(c.len)]))
}

@(test)
test_render_diff_keeps_buffers_mirrored :: proc(t: ^testing.T) {
	s: Screen
	testing.expect_value(t, screen_init(&s, 4, 2), Error.None)
	defer screen_destroy(&s)
	out: [256]u8
	opts := Render_Options{cursor_visible = true, cursor_x = 0, cursor_y = 0}
	testing.expect_value(t, screen_print_str(&s, 0, 0, "ab"), Error.None)
	_, err := render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(s.front) {
		testing.expect(t, cell_equal(&s.front[i], &s.back[i]), "mirrored after changed frame")
	}
	// Cursor-only work still leaves both exposed buffers equal.
	opts.cursor_x = 2
	_, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(s.front) {
		testing.expect(t, cell_equal(&s.front[i], &s.back[i]), "mirrored after cursor frame")
	}
	// Invalidate path also mirrors all cells.
	screen_invalidate(&s)
	_, err = render_diff(&s, out[:], opts)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(s.front) {
		testing.expect(t, cell_equal(&s.front[i], &s.back[i]), "mirrored after invalidate")
	}
}

@(test)
test_screen_print_crlf_and_ascii_prefix_match_grapheme_path :: proc(t: ^testing.T) {
	inputs := [10]string{
		"ab\r\ncd\nX",
		"\r\nA",
		"\rA\nB\rC",
		"a\tb\r\ncdefghij",
		"\r\n",
		"x\r\n中y",
		"ab e\u0301\r\nz",
		"x\n\ry",
		"abc中def",
		"ab\x01cd",
	}
	origins := [3]int{0, -1, 2}
	for input in inputs {
		for ox in origins {
			fast, ref: Screen
			testing.expect_value(t, screen_init(&fast, 8, 3), Error.None)
			testing.expect_value(t, screen_init(&ref, 8, 3), Error.None)
			testing.expect_value(t, screen_print_str(&fast, ox, 0, input), Error.None)
			testing.expect_value(t, screen_print_graphemes(&ref, input, Style{}, ox, ox, 0), Error.None)
			for i in 0 ..< len(ref.back) {
				testing.expect(t, cell_equal(&fast.back[i], &ref.back[i]), "ascii fast path matches grapheme path")
			}
			screen_destroy(&fast)
			screen_destroy(&ref)
		}
	}

	// CRLF stays the original one zero-width grapheme: ignored, not a line break.
	s: Screen
	testing.expect_value(t, screen_init(&s, 8, 2), Error.None)
	defer screen_destroy(&s)
	testing.expect_value(t, screen_print_str(&s, 0, 0, "ab\r\ncd"), Error.None)
	testing.expect_value(t, cell_text(&s.back[0]), "a")
	testing.expect_value(t, cell_text(&s.back[1]), "b")
	testing.expect_value(t, cell_text(&s.back[2]), "c")
	testing.expect_value(t, cell_text(&s.back[3]), "d")
	testing.expect_value(t, cell_text(&s.back[8]), " ")
}
