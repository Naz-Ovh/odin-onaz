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
