package main

import "core:testing"
import "onaz:gfx/canvas"
import text "onaz:gfx/text"
import ui "onaz:ui"

@(test)
test_bridge_measure_draw_and_clip :: proc(t: ^testing.T) {
	bridge: Text_Bridge
	err := load_text_bridge(&bridge)
	if err != nil {
		// Fontless or unsupported hosts: loading must fail cleanly
		// (never partially loaded) instead of breaking the test.
		testing.expect(t, !bridge.loaded)
		testing.expect(t, err == text.Text_Error.Unsupported ||
			err == text.Text_Error.Library_Missing ||
			err == text.Text_Error.Symbol_Missing ||
			err == text.Text_Error.Fontconfig_Failed ||
			err == text.Text_Error.No_Fonts)
		return
	}
	defer unload_text_bridge(&bridge)

	th := ui.Text_Style{size_px = 16}
	w, h, merr := bridge_measure(rawptr(&bridge), "Hello", th)
	testing.expect(t, merr == nil)
	testing.expect(t, w > 0 && h > 0)

	bw, _, berr := bridge_measure(rawptr(&bridge), "Hello", ui.Text_Style{size_px = 16, bold = true})
	testing.expect(t, berr == nil)
	testing.expect(t, bw > 0)

	ascent, descent, line_h := bridge_metrics(rawptr(&bridge), th)
	testing.expect(t, ascent > 0 && descent >= 0 && line_h >= ascent)

	pixels := make([]u32, 48 * 24, context.allocator)
	defer delete(pixels)
	c := canvas.canvas_make(pixels, 48, 24, 48)
	// Clip to a small corner: glyphs must paint only inside it.
	canvas.set_clip(&c, {0, 0, 12, 24})
	dw, derr := bridge_draw(rawptr(&bridge), &c, 0, 18, "Hello", th, canvas.rgba(255, 255, 255, 255), 1000)
	testing.expect(t, derr == nil)
	testing.expect(t, dw > 0)
	painted_in := false
	painted_out := false
	for y in 0 ..< 24 {
		for x in 0 ..< 48 {
			if pixels[y * 48 + x] != 0 {
				if x < 12 {
					painted_in = true
				} else {
					painted_out = true
				}
			}
		}
	}
	testing.expect(t, painted_in, "glyphs paint inside the clip")
	testing.expect(t, !painted_out, "glyphs clipped outside the clip rect")
}

@(test)
test_bridge_paragraph_wrap_and_hit :: proc(t: ^testing.T) {
	bridge: Text_Bridge
	err := load_text_bridge(&bridge)
	if err != nil {
		testing.expect(t, !bridge.loaded)
		return
	}
	defer unload_text_bridge(&bridge)
	style := ui.Text_Style{size_px = 16}
	text := "one two three four five six seven"
	out: [16]ui.Para_Line
	count, lerr := bridge_layout(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, out[:])
	testing.expect(t, lerr == nil && count > 1, "paragraph layout wraps via gfx/text")
	testing.expect(t, out[0].end > out[0].start && out[0].width > 0, "first line has content")
	_, _, line_h := bridge_metrics(rawptr(&bridge), style)
	off, oerr := bridge_offset(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, 2, line_h + 2)
	testing.expect(t, oerr == nil, "offset_for_point succeeds")
	testing.expect(t, off > i32(out[0].end), "point below line 1 hits a later line")
	cx, cy, ch, line, cerr := bridge_caret(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, i32(out[1].start), true)
	testing.expect(t, cerr == nil && line >= 1 && ch > 0 && cy >= line_h, "caret on line 2 reports its line")
	_ = cx
	rects: [8]canvas.Rect
	scount, serr := bridge_selection(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, 0, 10, rects[:])
	testing.expect(t, serr == nil && scount >= 1, "selection rects over wrapped text")
	// Ellipsis truncation through the real backend.
	count2, _ := bridge_layout(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90, max_lines = 1, ellipsis = true}, out[:])
	testing.expect(t, count2 == 1 && out[0].ellipsized, "max_lines ellipsizes through gfx/text")
}
