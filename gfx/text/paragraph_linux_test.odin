#+build linux
// Linux backend paragraph layout over the real HarfBuzz path.
#+private
package text

import "core:testing"

// test_paragraph_linux verifies layout_paragraph end to end on the
// loaded engine: hard breaks, wrapping, Bengali and ellipsis.
@(test)
test_paragraph_linux :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)
	_, _, line_h := metrics(&e)

	text := "ab\ncd"
	lay, lerr := layout_paragraph(&e, text, {})
	testing.expect_value(t, lerr, nil)
	if lerr == nil {
		defer delete_paragraph_layout(&lay)
		testing.expect_value(t, len(lay.lines), 2)
		if len(lay.lines) == 2 {
			testing.expect_value(t, text[lay.lines[0].start:lay.lines[0].end], "ab")
			testing.expect_value(t, text[lay.lines[1].start:lay.lines[1].end], "cd")
			testing.expect(t, lay.lines[0].width > 0)
			testing.expect_value(t, lay.height, i32(2) * line_h)
		}
	}

	w_hello, merr := measure(&e, "hello")
	testing.expect_value(t, merr, nil)
	w_world, werr2 := measure(&e, "world")
	testing.expect_value(t, werr2, nil)
	hw := "hello world"
	wrapped, werr := layout_paragraph(&e, hw, {max_width = w_hello + w_world})
	testing.expect_value(t, werr, nil)
	if werr == nil {
		defer delete_paragraph_layout(&wrapped)
		testing.expect_value(t, len(wrapped.lines), 2)
		if len(wrapped.lines) == 2 {
			testing.expect_value(t, hw[wrapped.lines[0].start:wrapped.lines[0].end], "hello")
			testing.expect_value(t, hw[wrapped.lines[1].start:wrapped.lines[1].end], "world")
		}
	}

	bangla, berr := layout_paragraph(&e, "বাংলা", {max_width = 10000})
	testing.expect_value(t, berr, nil)
	if berr == nil {
		defer delete_paragraph_layout(&bangla)
		testing.expect_value(t, len(bangla.lines), 1)
		if len(bangla.lines) == 1 {
			testing.expect(t, bangla.lines[0].width > 0)
			testing.expect_value(t, bangla.lines[0].run_count, len(bangla.runs))
		}
	}

	ell, eerr2 := layout_paragraph(&e, "hello world again", {max_width = w_hello + w_world, max_lines = 1, ellipsis = true})
	testing.expect_value(t, eerr2, nil)
	if eerr2 == nil {
		defer delete_paragraph_layout(&ell)
		testing.expect_value(t, len(ell.lines), 1)
		testing.expect(t, ell.truncated)
		if len(ell.lines) == 1 {
			testing.expect(t, ell.lines[0].ellipsized)
			testing.expect(t, ell.lines[0].width <= w_hello + w_world)
		}
	}
}

// test_paragraph_linux_bidi_hit verifies the itemized HarfBuzz
// path end to end: Arabic runs carry level 1 and the Arabic
// script, Bengali level 0/Bengali, and hit testing over the stored
// clusters maps the visual right edge of an Arabic line to
// logical offset 0. Emoji (scriptless, guessed) still lays out.
@(test)
test_paragraph_linux_bidi_hit :: proc(t: ^testing.T) {
	e: Engine
	err := load(&e)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer unload(&e)
	testing.expect_value(t, set_pixel_size(&e, 16), nil)

	arabic, aerr := layout_paragraph(&e, "ابج", {})
	testing.expect_value(t, aerr, nil)
	if aerr == nil {
		defer delete_paragraph_layout(&arabic)
		testing.expect_value(t, len(arabic.lines), 1)
		found := false
		for r in arabic.runs {
			if r.level == 1 && r.run.script == Script_Id(u32(Text_Script.Arabic)) {
				found = true
			}
		}
		testing.expect(t, found)
		caret0, cerr := caret_position_in_layout(arabic, 0, .Downstream)
		testing.expect_value(t, cerr, nil)
		caret_end, _ := caret_position_in_layout(arabic, 6, .Downstream)
		testing.expect(t, caret0.x > caret_end.x)
		off, oerr := offset_for_point_in_layout(arabic, caret0.x - 1, 2)
		testing.expect_value(t, oerr, nil)
		testing.expect_value(t, off, 0)
	}

	bangla, berr := layout_paragraph(&e, "বাংলা", {})
	testing.expect_value(t, berr, nil)
	if berr == nil {
		defer delete_paragraph_layout(&bangla)
		found := false
		for r in bangla.runs {
			if r.level == 0 && r.run.script == Script_Id(u32(Text_Script.Bengali)) {
				found = true
			}
		}
		testing.expect(t, found)
	}

	mixed, merr := layout_paragraph(&e, "abc ابج 123 def", {})
	testing.expect_value(t, merr, nil)
	if merr == nil {
		defer delete_paragraph_layout(&mixed)
		saw_rtl, saw_num := false, false
		for r in mixed.runs {
			if r.level == 1 {
				saw_rtl = true
			}
			if r.level == 2 {
				saw_num = true
			}
		}
		testing.expect(t, saw_rtl && saw_num)
	}

	emoji, emerr := layout_paragraph(&e, "a 😀 b", {})
	testing.expect_value(t, emerr, nil)
	if emerr == nil {
		defer delete_paragraph_layout(&emoji)
		testing.expect(t, len(emoji.lines) == 1 && emoji.lines[0].width > 0)
	}
}
