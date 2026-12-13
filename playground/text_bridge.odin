// Real-font bridge from onaz:ui.Text_Iface to onaz:gfx/text engines.
//
// ui asks for device-pixel measure/draw/metrics at a Text_Style size;
// this bridge keeps one regular and one bold text.Engine, resizes the
// chosen engine when the requested pixel size changes, and forwards
// to text.measure / text.draw / text.metrics. Glyph blending inside
// text.draw goes through canvas.blend_mask/blend_bitmap, which honour
// canvas.clip, so text is clipped exactly like every other widget
// paint: this bridge never resets the canvas clip. Italic requests
// fall back to the regular face (onaz:gfx/text has no italic engine).
package main

import text "onaz:gfx/text"
import ui "onaz:ui"
import "onaz:gfx/canvas"

// FALLBACK_FONT_PX is used when ui passes a non-positive style size
// (it normally passes the scaled theme font size, 13 at 1x).
FALLBACK_FONT_PX :: 13

// Text_Bridge owns the two font engines. The zero value is valid and
// unloaded; call load_text_bridge before handing out its Text_Iface.
Text_Bridge :: struct {
	regular:     text.Engine,
	bold_engine: text.Engine,
	regular_px:  i32,
	bold_px:     i32,
	loaded:      bool,
}

// load_text_bridge opens the regular and bold-preferring engines.
// On failure both engines are unloaded again and the Text_Error that
// stopped loading (for example Unsupported off Linux) is returned.
@(require_results)
load_text_bridge :: proc(b: ^Text_Bridge) -> text.Error {
	if b.loaded {
		return nil
	}
	b^ = {}
	if err := text.load(&b.regular); err != nil {
		text.unload(&b.regular)
		return err
	}
	if err := text.load_bold(&b.bold_engine); err != nil {
		text.unload(&b.regular)
		text.unload(&b.bold_engine)
		return err
	}
	b.loaded = true
	return nil
}

// unload_text_bridge releases both engines and resets the bridge.
unload_text_bridge :: proc(b: ^Text_Bridge) {
	text.unload(&b.regular)
	text.unload(&b.bold_engine)
	b^ = {}
}

// text_iface builds the ui.Text_Iface backed by this bridge.
// step_cluster stays nil: ui falls back to UTF-8 rune stepping.
text_iface :: proc(b: ^Text_Bridge) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = rawptr(b),
		measure = bridge_measure,
		draw = bridge_draw,
		metrics = bridge_metrics,
	}
}

// bridge_engine picks the regular or bold engine for a style and
// grows/shrinks it to style.size_px when that size changed.
@(require_results)
bridge_engine :: proc(b: ^Text_Bridge, style: ui.Text_Style) -> (^text.Engine, text.Error) {
	size := style.size_px
	if size <= 0 {
		size = FALLBACK_FONT_PX
	}
	if style.bold {
		if b.bold_px != size {
			if err := text.set_pixel_size(&b.bold_engine, size); err != nil {
				return nil, err
			}
			b.bold_px = size
		}
		return &b.bold_engine, nil
	}
	if b.regular_px != size {
		if err := text.set_pixel_size(&b.regular, size); err != nil {
			return nil, err
		}
		b.regular_px = size
	}
	return &b.regular, nil
}

// bridge_measure returns the shaped width and the line height.
bridge_measure :: proc(ctx: rawptr, str: string, style: ui.Text_Style) -> (w, h: i32, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded {
		return 0, 0, ui.Ui_Error.Text_Failed
	}
	engine, eerr := bridge_engine(b, style)
	if eerr != nil {
		return 0, 0, ui.Ui_Error.Text_Failed
	}
	width, merr := text.measure(engine, str)
	if merr != nil {
		return 0, 0, ui.Ui_Error.Text_Failed
	}
	_, _, line_h := text.metrics(engine)
	if line_h <= 0 {
		line_h = style.size_px
	}
	return width, line_h, nil
}

// bridge_draw paints str at (x, baseline), clipped by the canvas
// clip rect (honoured inside text.draw) and truncated at max_w.
bridge_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (w: i32, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded || c == nil {
		return 0, ui.Ui_Error.Text_Failed
	}
	engine, eerr := bridge_engine(b, style)
	if eerr != nil {
		return 0, ui.Ui_Error.Text_Failed
	}
	width, derr := text.draw(engine, c, x, baseline, str, color, max_w)
	if derr != nil {
		return 0, ui.Ui_Error.Text_Failed
	}
	return width, nil
}

// bridge_metrics returns ascent, positive descent and line height.
// A resize failure falls back to proportions of the requested size;
// the following measure/draw call still reports the real error.
bridge_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (ascent, descent, line_h: i32) {
	b := cast(^Text_Bridge)ctx
	size := style.size_px
	if size <= 0 {
		size = FALLBACK_FONT_PX
	}
	if b == nil || !b.loaded {
		return size * 4 / 5, size / 5, size * 6 / 5
	}
	engine, eerr := bridge_engine(b, style)
	if eerr != nil {
		return size * 4 / 5, size / 5, size * 6 / 5
	}
	return text.metrics(engine)
}
