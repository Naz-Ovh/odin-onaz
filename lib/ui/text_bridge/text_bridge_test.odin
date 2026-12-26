#+build !js
package text_bridge

import "core:testing"
import "onaz:gfx/canvas"
import text "onaz:gfx/text"
import ui "onaz:ui"

@(test)
test_bridge_measure_draw_and_clip :: proc(t: ^testing.T) {
	bridge: Bridge
	err := load(&bridge)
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
	defer unload(&bridge)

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
	bridge: Bridge
	err := load(&bridge)
	if err != nil {
		testing.expect(t, !bridge.loaded)
		return
	}
	defer unload(&bridge)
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
	off, oerr = bridge_offset(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, 0, line_h / 2)
	testing.expect(t, oerr == nil && off == 0, "point on line 1 hits line 1")
	off, oerr = bridge_offset(rawptr(&bridge), text, style, ui.Para_Opts{max_w = 90}, 0, line_h + line_h / 2)
	testing.expect(t, oerr == nil && off == i32(out[1].start), "point on line 2 hits line 2")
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

@(test)
test_bridge_layout_128bit_key :: proc(t: ^testing.T) {
	bridge: Bridge
	err := load(&bridge)
	if err != nil {
		return
	}
	defer unload(&bridge)
	style := ui.Text_Style{size_px = 16}
	opts := ui.Para_Opts{max_w = 10000}
	out: [4]ui.Para_Line
	count_a, aerr := bridge_layout(rawptr(&bridge), "iiii", style, opts, out[:])
	testing.expect(t, aerr == nil && count_a > 0, "first layout")
	width_a := out[0].width
	key_b, _ := bridge_hash128(&bridge, "WWWW")
	bridge.lay_hash = key_b // leave lay_hash2 from "iiii"
	count_b, berr := bridge_layout(rawptr(&bridge), "WWWW", style, opts, out[:])
	testing.expect(t, berr == nil && count_b > 0, "second layout")
	testing.expect(t, out[0].width != width_a, "only one colliding hash half does not hit")
	// The 128-bit hash is alignment-independent and sensitive to one byte.
	src: [160]u8
	for i in 0 ..< len(src) {
		src[i] = u8((i * 17 + 3) & 0xff)
	}
	for n in ([8]int{0, 1, 3, 4, 7, 8, 9, 100}) {
		base_a, base_b := bridge_hash128(&bridge, string(src[:n]))
		unaligned: [160 + 16]u8
		for off in 0 ..< 16 {
			copy(unaligned[off:off + n], src[:n])
			a, b := bridge_hash128(&bridge, string(unaligned[off:off + n]))
			testing.expect(t, a == base_a && b == base_b, "bridge hash same at every alignment")
		}
	}
	for n in 1 ..< 101 {
		base_buf: [128]u8
		change_buf: [128]u8
		for i in 0 ..< n {
			base_buf[i] = u8((i * 41 + n * 5) & 0xff)
		}
		base_a, base_b := bridge_hash128(&bridge, string(base_buf[:n]))
		for pos in 0 ..< n {
			copy(change_buf[:n], base_buf[:n])
			change_buf[pos] ~= 1
			a, b := bridge_hash128(&bridge, string(change_buf[:n]))
			if a == base_a && b == base_b {
				testing.expectf(t, false, "bridge hash collision at len %d pos %d", n, pos)
				return
			}
		}
	}
	for n in ([2]int{1025, 10000}) {
		buf := make([]u8, n, context.allocator)
		for &b in buf {
			b = 'a'
		}
		c1, lerr1 := bridge_layout(rawptr(&bridge), string(buf), style, ui.Para_Opts{max_w = 90000}, out[:])
		c2, lerr2 := bridge_layout(rawptr(&bridge), string(buf), style, ui.Para_Opts{max_w = 90000}, out[:])
		testing.expect(t, lerr1 == nil && lerr2 == nil && c1 == c2 && c1 > 0, "long paragraph layouts cached and equal")
		testing.expect_value(t, bridge.lay_len, n)
		delete(buf, context.allocator)
	}
	testing.expect(t, true, "bridge hash passed")
}

// A line's layout width must match how it is drawn, or the engine cuts a
// wrapped line with an ellipsis although it fits.
@(test)
test_bridge_wrapped_lines_draw_as_wide_as_their_layout :: proc(t: ^testing.T) {
	bridge: Bridge
	if err := load(&bridge); err != nil {
		testing.expect(t, !bridge.loaded)
		return
	}
	defer unload(&bridge)
	style := ui.Text_Style{size_px = 13}
	text := "A wrapped label reflows to the width it is given, grows taller instead of clipping, and stops at three lines with an ellipsis when the text runs long."
	out: [32]ui.Para_Line
	for width in i32(80) ..< 700 {
		count, err := bridge_layout(rawptr(&bridge), text, style, ui.Para_Opts{max_w = width}, out[:])
		testing.expect(t, err == nil && count <= len(out), "layout")
		for l in out[:count] {
			drawn, _, merr := bridge_measure(rawptr(&bridge), text[l.start:l.end], style)
			testing.expect(t, merr == nil, "measure")
			testing.expectf(t, abs(drawn - l.width) <= 1, "width %v: %q is laid out %v px wide and drawn %v px wide", width, text[l.start:l.end], l.width, drawn)
		}
	}
}
