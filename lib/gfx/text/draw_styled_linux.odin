#+build linux
package text

import "onaz:gfx/canvas"
import "core:unicode/utf8"

// draw_paragraph_styled paints a laid-out paragraph (from
// layout_paragraph or layout_paragraph_styled) into a canvas at
// origin (x, y) (the layout's top-left). Each positioned run is
// reshaped at its own style (size, weight, family, color; a
// zero color draws black) and rasterized at that size. Runs
// come from the layout in visual order, so RTL runs draw
// correctly. Ellipsized lines draw their truncated runs without
// the ellipsis glyph; draw U+2026 with draw() where wanted, as
// with layout_into. Source glyphs come from the temp allocator.
@(require_results)
draw_paragraph_styled :: proc(e: ^Engine, c: ^canvas.Canvas, text: string, layout: Paragraph_Layout, x, y: i32) -> Error {
	if !e.loaded {
		return Text_Error.Shape_Failed
	}
	for run in layout.runs {
		if run.line < 0 || run.line >= len(layout.lines) {
			continue
		}
		if run.run.start < 0 || run.run.end > len(text) || run.run.start >= run.run.end {
			continue
		}
		sub := text[run.run.start:run.run.end]
		style := resolved_style(run.style, e.px)
		styled := run.style.size_px != 0 || run.style.weight != 0 || len(run.style.family) > 0 || run.style.italic
		first_r, _ := utf8.decode_rune_in_string(sub)
		slot := choose_font(e, first_r, 0, -1)
		if styled {
			slot = choose_font_styled(e, first_r, 0, -1, style)
		}
		script := Text_Script(u32(run.run.script))
		glyphs, serr := shape_styled_slice(e, sub, slot, script, run.level % 2 == 1, style)
		if serr != nil {
			delete(glyphs)
			return serr
		}
		color := run.style.color
		if color == 0 {
			color = canvas.Color(0xff000000)
		}
		baseline := y + layout.lines[run.line].baseline_y
		pen: i32
		for g in glyphs {
			if derr := draw_glyph(e, c, x + run.x, baseline, pen, g, color, style.size_px, style.weight); derr != nil {
				delete(glyphs)
				return derr
			}
			pen += g.advance
		}
		delete(glyphs)
	}
	return nil
}

// shape_styled_slice shapes one run's text at one slot with an
// explicit script/direction when the layout resolved a script
// (guessing otherwise, as for emoji). Advances and offsets are
// scaled for color strikes to the style size. The result is
// allocated on the temp allocator; the caller deletes it.
@(private, require_results)
shape_styled_slice :: proc(e: ^Engine, sub: string, slot: int, script: Text_Script, rtl: bool, style: Text_Style) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	out = make([dynamic]Shaped_Glyph, context.temp_allocator)
	if len(sub) == 0 {
		return out, nil
	}
	if !open_font(e, slot) {
		return out, Text_Error.Face_Failed
	}
	if !ensure_font_px(e, slot, int(style.size_px)) || !ensure_var_weight(e, slot, style.weight) {
		return out, Text_Error.Face_Failed
	}
	font := &e.fonts[slot]
	e.hb.hb_buffer_clear_contents(e.buffer)
	e.hb.hb_buffer_add_utf8(e.buffer, raw_data(sub), i32(len(sub)), 0, i32(len(sub)))
	if script != .Unknown && e.hb.hb_buffer_set_script != nil && e.hb.hb_buffer_set_direction != nil {
		e.hb.hb_buffer_set_script(e.buffer, script_tag(script))
		e.hb.hb_buffer_set_direction(e.buffer, HB_DIRECTION_RTL if rtl else HB_DIRECTION_LTR)
	} else {
		e.hb.hb_buffer_guess_segment_properties(e.buffer)
	}
	e.hb.hb_shape(font.hb, e.buffer, nil, 0)
	count: u32
	infos := e.hb.hb_buffer_get_glyph_infos(e.buffer, &count)
	positions := e.hb.hb_buffer_get_glyph_positions(e.buffer, &count)
	if count > 0 && (infos == nil || positions == nil) {
		return out, Text_Error.Shape_Failed
	}
	for i in 0 ..< int(count) {
		p := positions[i]
		g := Shaped_Glyph {
			i32(slot),
			infos[i].codepoint,
			infos[i].cluster,
			p.x_advance,
			p.x_offset,
			p.y_offset,
		}
		if font.color && font.strike_px > 0 {
			g.advance = i32(i64(g.advance) * i64(style.size_px) / i64(font.strike_px))
			g.x_offset = i32(i64(g.x_offset) * i64(style.size_px) / i64(font.strike_px))
			g.y_offset = i32(i64(g.y_offset) * i64(style.size_px) / i64(font.strike_px))
		}
		append(&out, g) or_return
	}
	return out, nil
}
