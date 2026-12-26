#+build windows
// Styled paragraph drawing on DirectWrite, mirroring
// draw_styled_linux.odin: each positioned run is
// reshaped at its own style (size, weight, family,
// color; zero color draws black) through dw_shape_run
// and rasterized at that size. Runs come from the
// layout in visual order, so RTL runs draw correctly.
// Ellipsized lines draw truncated, without the
// ellipsis glyph.
package text

import "onaz:gfx/canvas"

import "core:unicode/utf8"

// draw_paragraph_styled paints a laid-out paragraph
// into a canvas at origin (x, y).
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
		if slot < 0 {
			return Text_Error.Face_Failed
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

// shape_styled_slice shapes one run's text at one slot
// with an explicit script/direction, returning
// Shaped_Glyphs on the temp allocator (caller deletes).
@(private, require_results)
shape_styled_slice :: proc(e: ^Engine, sub: string, slot: int, script: Text_Script, rtl: bool, style: Text_Style) -> (out: [dynamic]Shaped_Glyph, err: Error) {
	out = make([dynamic]Shaped_Glyph, context.temp_allocator)
	if len(sub) == 0 {
		return out, nil
	}
	abs := make([dynamic]Abs_Glyph, context.temp_allocator)
	defer delete(abs)
	if serr := dw_shape_run(e, sub, 0, len(sub), slot, script, rtl, style.size_px, style.weight, &abs); serr != nil {
		return out, serr
	}
	for g in abs {
		append(&out, Shaped_Glyph{font = i32(g.font), id = u32(g.id), cluster = u32(g.cluster), advance = g.advance, x_offset = g.x_offset, y_offset = g.y_offset}) or_return
	}
	return out, nil
}
