#+build linux
#+private
package text

import "onaz:gfx/canvas"
import "core:os"
import "core:strings"
import "core:testing"

DEJAVU_REG :: "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"
DEJAVU_BOLD :: "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"

// load_styled_engine loads an engine or reports false so the
// test skips cleanly when the system libraries are absent.
@(private)
load_styled_engine :: proc(e: ^Engine) -> bool {
	return load(e) == nil
}

// test_register_font_file_memory registers DejaVu by path and by
// caller-owned bytes (loaded from /usr/share/fonts at test time,
// skipped when missing), and proves a styled span naming the
// family shapes with the registered face, ahead of fontconfig.
@(test)
test_register_font_file_memory :: proc(t: ^testing.T) {
	if !os.exists(DEJAVU_REG) {
		return
	}
	e: Engine
	if !load_styled_engine(&e) {
		return
	}
	defer unload(&e)

	file_id, ferr := register_font_file(&e, "TestSansFile", DEJAVU_REG, 400)
	testing.expect_value(t, ferr, nil)
	if ferr != nil {
		return
	}
	testing.expect_value(t, int(file_id), len(e.fonts) - 1)
	slot := &e.fonts[int(file_id)]
	testing.expect_value(t, slot.kind, Font_Kind.Registered_File)
	testing.expect_value(t, slot.family, "TestSansFile")
	testing.expect_value(t, slot.weight, i16(400))
	testing.expect(t, slot.face != nil && slot.opened)

	data, rerr := os.read_entire_file_from_path(DEJAVU_REG, context.allocator)
	testing.expect(t, rerr == nil)
	if rerr != nil {
		return
	}
	defer delete(data)
	mem_id, merr := register_font_memory(&e, "TestSansMem", data, 400)
	testing.expect_value(t, merr, nil)
	if merr != nil {
		return
	}
	testing.expect_value(t, e.fonts[int(mem_id)].kind, Font_Kind.Registered_Memory)
	// The engine stores the caller's slice as-is (documented
	// caller-owned lifetime); it must not copy it.
	testing.expect(t, raw_data(e.fonts[int(mem_id)].data) == raw_data(data))

	plain := [1]Styled_Span{{0, 5, {family = "TestSansFile", size_px = 16}}}
	lay, lerr := layout_paragraph_styled(&e, "Hello", plain[:], {})
	testing.expect_value(t, lerr, nil)
	if lerr == nil {
		defer delete_paragraph_layout(&lay)
		testing.expect_value(t, len(lay.runs), 1)
		if len(lay.runs) == 1 {
			testing.expect_value(t, lay.runs[0].run.font, file_id)
			testing.expect_value(t, lay.runs[0].style.size_px, i32(16))
			testing.expect_value(t, lay.runs[0].style.family, "TestSansFile")
		}
	}

	mem_span := [1]Styled_Span{{0, 5, {family = "TestSansMem", size_px = 16}}}
	lay2, lerr2 := layout_paragraph_styled(&e, "Hello", mem_span[:], {})
	testing.expect_value(t, lerr2, nil)
	if lerr2 == nil {
		defer delete_paragraph_layout(&lay2)
		if len(lay2.runs) == 1 {
			testing.expect_value(t, lay2.runs[0].run.font, mem_id)
		} else {
			testing.expect(t, false)
		}
	}

	// Invalid registrations change nothing.
	n_fonts := len(e.fonts)
	_, berr := register_font_file(&e, "TestSansFile", DEJAVU_REG, 99)
	testing.expect(t, berr == Error(Text_Error.Bad_Style))
	_, berr = register_font_file(&e, "bad:name", DEJAVU_REG, 400)
	testing.expect(t, berr == Error(Text_Error.Bad_Style))
	_, berr = register_font_file(&e, "TestSansFile", "", 400)
	testing.expect(t, berr == Error(Text_Error.Face_Failed))
	_, berr = register_font_memory(&e, "TestSansMem", nil, 400)
	testing.expect(t, berr == Error(Text_Error.Face_Failed))
	testing.expect_value(t, len(e.fonts), n_fonts)
}

// test_styled_weight_selection: nearest registered face wins by
// weight; a variable face follows the wght axis exactly, and
// the default one-line path pins it back to its home weight.
@(test)
test_styled_weight_selection :: proc(t: ^testing.T) {
	if !os.exists(DEJAVU_REG) || !os.exists(DEJAVU_BOLD) {
		return
	}
	e: Engine
	if !load_styled_engine(&e) {
		return
	}
	defer unload(&e)

	reg_id, rerr := register_font_file(&e, "TestWeight", DEJAVU_REG, 400)
	testing.expect_value(t, rerr, nil)
	bold_id, berr := register_font_file(&e, "TestWeight", DEJAVU_BOLD, 700)
	testing.expect_value(t, berr, nil)
	if rerr != nil || berr != nil {
		return
	}

	bold_span := [1]Styled_Span{{0, 5, {family = "TestWeight", weight = 700, size_px = 16}}}
	lay, lerr := layout_paragraph_styled(&e, "Hello", bold_span[:], {})
	testing.expect_value(t, lerr, nil)
	if lerr == nil {
		defer delete_paragraph_layout(&lay)
		if len(lay.runs) == 1 {
			testing.expect_value(t, lay.runs[0].run.font, bold_id)
		} else {
			testing.expect(t, len(lay.runs) >= 1)
		}
	}
	light_span := [1]Styled_Span{{0, 5, {family = "TestWeight", weight = 300, size_px = 16}}}
	lay2, lerr2 := layout_paragraph_styled(&e, "Hello", light_span[:], {})
	testing.expect_value(t, lerr2, nil)
	if lerr2 == nil {
		defer delete_paragraph_layout(&lay2)
		if len(lay2.runs) == 1 {
			testing.expect_value(t, lay2.runs[0].run.font, reg_id)
		}
	}

	var_path := ""
	for cand in ([3]string{
		"/usr/share/fonts/truetype/ubuntu/Ubuntu[wght].ttf",
		"/usr/share/fonts/truetype/ubuntu/Ubuntu[wdth,wght].ttf",
		"/usr/share/fonts/truetype/ubuntu/UbuntuSans[wdth,wght].ttf"}) {
		if os.exists(cand) {
			var_path = cand
			break
		}
	}
	if len(var_path) == 0 {
		return
	}
	var_id, verr := register_font_file(&e, "TestVar", var_path, 400)
	testing.expect_value(t, verr, nil)
	if verr != nil {
		return
	}
	vslot := &e.fonts[int(var_id)]
	if !vslot.has_wght {
		return // font has no wght axis on this system; nearest-face above covers weights
	}
	testing.expect(t, vslot.wght_min <= 100 && vslot.wght_max >= 900)
	w400_span := [1]Styled_Span{{0, 6, {family = "TestVar", weight = 400, size_px = 16}}}
	w900_span := [1]Styled_Span{{0, 6, {family = "TestVar", weight = 900, size_px = 16}}}
	lay4, e4 := layout_paragraph_styled(&e, "MMMMMM", w400_span[:], {})
	testing.expect_value(t, e4, nil)
	lay9, e9 := layout_paragraph_styled(&e, "MMMMMM", w900_span[:], {})
	testing.expect_value(t, e9, nil)
	if e4 == nil && e9 == nil {
		defer delete_paragraph_layout(&lay4)
		defer delete_paragraph_layout(&lay9)
		testing.expect_value(t, len(lay4.lines), 1)
		testing.expect_value(t, len(lay9.lines), 1)
		if len(lay4.lines) == 1 && len(lay9.lines) == 1 {
			testing.expect(t, lay9.lines[0].width != lay4.lines[0].width)
		}
		// The 900 layout left the axis at 900; the default path
		// pins it back to the slot's home weight (400).
		testing.expect_value(t, vslot.cur_wght, i32(900))
		_, merr := measure(&e, "MMMMMM")
		testing.expect_value(t, merr, nil)
		testing.expect_value(t, vslot.cur_wght, i32(400))
	}
}

// test_fontconfig_weight_query: an unregistered family+weight
// span resolves through an on-demand fontconfig query.
@(test)
test_fontconfig_weight_query :: proc(t: ^testing.T) {
	e: Engine
	if !load_styled_engine(&e) {
		return
	}
	defer unload(&e)
	has_dejavu := false
	for font in e.fonts {
		if font.file != nil && strings.contains(string(font.file), "DejaVuSans.ttf") {
			has_dejavu = true
		}
	}
	if !has_dejavu {
		return
	}
	span := [1]Styled_Span{{0, 5, {family = "DejaVu Sans", weight = 700, size_px = 16}}}
	lay, err := layout_paragraph_styled(&e, "Hello", span[:], {})
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	if len(lay.runs) >= 1 {
		slot := &e.fonts[int(lay.runs[0].run.font)]
		testing.expect(t, strings.contains(string(slot.file), "Bold"))
	}
}

// test_styled_mixed_sizes_and_draw: one paragraph mixes 16px and
// 36px spans; per-line heights follow the larger run, and the
// styled draw paints run colors at run sizes.
@(test)
test_styled_mixed_sizes_and_draw :: proc(t: ^testing.T) {
	e: Engine
	if !load_styled_engine(&e) {
		return
	}
	defer unload(&e)
	text := "AB\nAB"
	spans := [2]Styled_Span{
		{0, 2, {size_px = 16}},
		{3, 5, {size_px = 36}},
	}
	lay, err := layout_paragraph_styled(&e, text, spans[:], {})
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	defer delete_paragraph_layout(&lay)
	testing.expect_value(t, len(lay.lines), 2)
	if len(lay.lines) == 2 {
		testing.expect(t, lay.lines[1].height > lay.lines[0].height)
		testing.expect_value(t, lay.height, lay.lines[0].height + lay.lines[1].height)
		expected_delta := lay.lines[0].height + lay.lines[1].ascent - lay.lines[0].ascent
		testing.expect_value(t, lay.lines[1].baseline_y - lay.lines[0].baseline_y, expected_delta)
	}
	if len(lay.runs) >= 2 {
		testing.expect_value(t, lay.runs[0].style.size_px, i32(16))
		testing.expect_value(t, lay.runs[len(lay.runs) - 1].style.size_px, i32(36))
	}

	pixels: [220 * 140]u32
	cv := canvas.canvas_make(pixels[:], 220, 140, 220)
	canvas.clear(&cv, canvas.Color(0xffffffff))
	red := canvas.Color(0xffff0000)
	one := "AB"
	red_span := [1]Styled_Span{{0, 2, {size_px = 36, color = red}}}
	lay2, err2 := layout_paragraph_styled(&e, one, red_span[:], {})
	testing.expect_value(t, err2, nil)
	if err2 == nil {
		defer delete_paragraph_layout(&lay2)
		draw_err := draw_paragraph_styled(&e, &cv, one, lay2, 4, 4)
		testing.expect_value(t, draw_err, nil)
	}
	reddish := false
	for p in pixels {
		if p != 0xffffffff && ((p >> 16) & 255) > ((p >> 8) & 255) + 40 {
			reddish = true
		}
	}
	testing.expect(t, reddish)
}
