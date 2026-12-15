// Real-font bridge from onaz:ui.Text_Iface to onaz:gfx/text engines
// for tools/setup_demo.
package main

import "base:runtime"
import "onaz:gfx/canvas"
import text "onaz:gfx/text"
import ui "onaz:ui"

FALLBACK_FONT_PX :: 13

Text_Bridge :: struct {
	regular:       text.Engine,
	bold_engine:   text.Engine,
	regular_px:    i32,
	bold_px:       i32,
	loaded:        bool,
	alloc:         runtime.Allocator,
	lay:           text.Paragraph_Layout,
	lay_owned:     bool,
	lay_hash:      u64,
	lay_len:       int,
	lay_size:      i32,
	lay_bold:      bool,
	lay_italic:    bool,
	lay_max_w:     i32,
	lay_max_lines: i32,
	lay_align:     ui.Align,
	lay_ellipsis:  bool,
}

@(require_results)
load_text_bridge :: proc(b: ^Text_Bridge) -> text.Error {
	if b.loaded {
		return nil
	}
	b^ = {}
	b.alloc = context.allocator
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

unload_text_bridge :: proc(b: ^Text_Bridge) {
	if b.lay_owned {
		lay := b.lay
		bridge_delete_layout(&lay, b.alloc)
	}
	text.unload(&b.regular)
	text.unload(&b.bold_engine)
	b^ = {}
}

text_iface :: proc(b: ^Text_Bridge) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = rawptr(b),
		measure = bridge_measure,
		draw = bridge_draw,
		metrics = bridge_metrics,
		layout = bridge_layout,
		caret = bridge_caret,
		offset_for_point = bridge_offset,
		selection_rects = bridge_selection,
	}
}

bridge_align :: proc(a: ui.Align) -> text.Align {
	switch a {
	case .Center:
		return .Center
	case .End:
		return .End
	case .Start, .Stretch:
		return .Start
	}
	return .Start
}

bridge_para_opts :: proc(opts: ui.Para_Opts) -> text.Paragraph_Opts {
	return text.Paragraph_Opts{
		max_width = opts.max_w,
		max_lines = int(opts.max_lines),
		align = bridge_align(opts.align),
		ellipsis = opts.ellipsis,
	}
}

bridge_hash64 :: proc(str: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(str) {
		h ~= u64(str[i])
		h *= 0x100000001b3
	}
	h ~= u64(len(str)) + 0x9e3779b97f4a7c15
	h ~= h >> 29
	h *= 0xbf58476d1ce4e5b9
	h ~= h >> 32
	return h
}

bridge_make_layout :: proc(b: ^Text_Bridge, str: string, style: ui.Text_Style, opts: ui.Para_Opts) -> (text.Paragraph_Layout, bool) {
	hash := bridge_hash64(str)
	if b.lay_owned && b.lay_hash == hash && b.lay_len == len(str) &&
	   b.lay_size == style.size_px && b.lay_bold == bridge_bold(style) &&
	   b.lay_italic == style.italic && b.lay_max_w == opts.max_w &&
	   b.lay_max_lines == opts.max_lines && b.lay_align == opts.align &&
	   b.lay_ellipsis == opts.ellipsis {
		return b.lay, true
	}
	engine, eerr := bridge_engine(b, style)
	if eerr != nil {
		return {}, false
	}
	lay, lerr := text.layout_paragraph(engine, str, bridge_para_opts(opts), b.alloc)
	if lerr != nil {
		return {}, false
	}
	if b.lay_owned {
		old := b.lay
		bridge_delete_layout(&old, b.alloc)
	}
	b.lay = lay
	b.lay_owned = true
	b.lay_hash = hash
	b.lay_len = len(str)
	b.lay_size = style.size_px
	b.lay_bold = bridge_bold(style)
	b.lay_italic = style.italic
	b.lay_max_w = opts.max_w
	b.lay_max_lines = opts.max_lines
	b.lay_align = opts.align
	b.lay_ellipsis = opts.ellipsis
	return lay, true
}

bridge_delete_layout :: proc(lay: ^text.Paragraph_Layout, alloc: runtime.Allocator) {
	saved := context.allocator
	context.allocator = alloc
	text.delete_paragraph_layout(lay)
	context.allocator = saved
}

bridge_layout :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, out: []ui.Para_Line) -> (count: int, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded {
		return 0, ui.Ui_Error.Text_Failed
	}
	lay, ok := bridge_make_layout(b, str, style, opts)
	if !ok {
		return 0, ui.Ui_Error.Text_Failed
	}
	engine, _ := bridge_engine(b, style)
	ew: i32 = 0
	if engine != nil {
		w, _ := text.measure(engine, "…")
		ew = w
	}
	count = len(lay.lines)
	if count == 0 && len(str) == 0 {
		count = 1
		if len(out) > 0 {
			out[0] = ui.Para_Line{}
		}
		return count, nil
	}
	for i in 0 ..< min(count, len(out)) {
		l := lay.lines[i]
		width := l.width
		if l.ellipsized {
			width = max(0, width - ew)
		}
		out[i] = ui.Para_Line{start = l.start, end = l.end, width = width, x = l.x, ellipsized = l.ellipsized}
	}
	return count, nil
}

bridge_caret :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, off: i32, downstream: bool) -> (x, y, h, line: i32, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded {
		return 0, 0, 0, 0, ui.Ui_Error.Text_Failed
	}
	lay, ok := bridge_make_layout(b, str, style, opts)
	if !ok {
		return 0, 0, 0, 0, ui.Ui_Error.Text_Failed
	}
	aff := text.Caret_Affinity.Downstream if downstream else text.Caret_Affinity.Upstream
	pos, cerr := text.caret_position_in_layout(lay, int(off), aff)
	if cerr != nil {
		return 0, 0, 0, 0, ui.Ui_Error.Text_Failed
	}
	return pos.x, pos.y, pos.height, i32(pos.line), nil
}

bridge_offset :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, x, y: i32) -> (off: i32, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded {
		return 0, ui.Ui_Error.Text_Failed
	}
	lay, ok := bridge_make_layout(b, str, style, opts)
	if !ok {
		return 0, ui.Ui_Error.Text_Failed
	}
	v, oerr := text.offset_for_point_in_layout(lay, x, y)
	if oerr != nil {
		return 0, ui.Ui_Error.Text_Failed
	}
	return i32(v), nil
}

bridge_selection :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, lo, hi: i32, out: []canvas.Rect) -> (count: int, err: ui.Error) {
	b := cast(^Text_Bridge)ctx
	if b == nil || !b.loaded {
		return 0, ui.Ui_Error.Text_Failed
	}
	lay, ok := bridge_make_layout(b, str, style, opts)
	if !ok {
		return 0, ui.Ui_Error.Text_Failed
	}
	sel_buf: [64]text.Selection_Rect
	sel := sel_buf[:]
	n, serr := text.selection_rects_in_layout(lay, int(lo), int(hi), sel)
	if serr != nil && serr != text.Text_Error.Buffer_Too_Small {
		return 0, ui.Ui_Error.Text_Failed
	}
	count = n
	for i in 0 ..< min(count, len(out), len(sel)) {
		r := sel[i]
		out[i] = canvas.Rect{r.x, r.y, r.width, r.height}
	}
	return count, nil
}

bridge_bold :: proc(style: ui.Text_Style) -> bool {
	if style.weight != 0 {
		return style.weight >= 600
	}
	return style.bold
}

@(require_results)
bridge_engine :: proc(b: ^Text_Bridge, style: ui.Text_Style) -> (^text.Engine, text.Error) {
	size := style.size_px
	if size <= 0 {
		size = FALLBACK_FONT_PX
	}
	if bridge_bold(style) {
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
