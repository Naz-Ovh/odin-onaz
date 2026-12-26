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
package text_bridge

import "base:intrinsics"
import "base:runtime"
import text "onaz:gfx/text"
import ui "onaz:ui"
import "onaz:gfx/canvas"

// FALLBACK_FONT_PX is used when ui passes a non-positive style size
// (it normally passes the scaled theme font size, 13 at 1x).
@(private)
FALLBACK_FONT_PX :: 13

// Bridge owns the two font engines. The zero value is valid and
// unloaded; call load before handing out its Text_Iface.
Bridge :: struct {
	regular:     text.Engine,
	bold_engine: text.Engine,
	regular_px:  i32,
	bold_px:     i32,
	loaded:      bool,
	// One-entry paragraph layout cache (PF2): layout, caret,
	// offset and selection calls for the same paragraph share
	// one shaped layout instead of re-shaping per call. The
	// cached layout is allocated with alloc (set at load) and
	// released on replace/unload; callers borrow it and must
	// not delete it. Key: seeded 128-bit text hash + length,
	// style and opts.
	alloc:         runtime.Allocator,
	lay:           text.Paragraph_Layout,
	lay_owned:     bool,
	lay_hash:      u64,
	lay_hash2:     u64,
	lay_len:       int,
	lay_size:      i32,
	lay_bold:      bool,
	lay_italic:    bool,
	lay_max_w:     i32,
	lay_max_lines: i32,
	lay_align:     ui.Align,
	lay_ellipsis:  bool,
}

// load opens the regular and bold-preferring engines.
// On failure both engines are unloaded again and the Text_Error that
// stopped loading (for example Unsupported off Linux) is returned.
@(require_results)
load :: proc(b: ^Bridge, allocator := context.allocator) -> text.Error {
	if b.loaded {
		return nil
	}
	b^ = {}
	b.alloc = allocator
	if err := text.load(&b.regular, allocator); err != nil {
		text.unload(&b.regular)
		return err
	}
	if err := text.load_bold(&b.bold_engine, allocator); err != nil {
		text.unload(&b.regular)
		text.unload(&b.bold_engine)
		return err
	}
	b.loaded = true
	return nil
}

// unload releases both engines and resets the bridge.
unload :: proc(b: ^Bridge) {
	if b.lay_owned {
		lay := b.lay
		bridge_delete_layout(&lay, b.alloc)
	}
	text.unload(&b.regular)
	text.unload(&b.bold_engine)
	b^ = {}
}

// iface builds the ui.Text_Iface backed by this bridge.
// The paragraph procs (U5) forward to onaz:gfx/text paragraph
// layout with bidi and hit testing; layouts are built on the
// temp allocator and released before returning, so hosts must
// free the temp allocator per frame as with the shaping
// scratch. step_cluster stays nil: ui falls back to UTF-8 rune
// stepping.
iface :: proc(b: ^Bridge) -> ui.Text_Iface {
	return ui.Text_Iface{
		ctx = rawptr(b),
		measure = bridge_measure,
		draw = bridge_draw,
		metrics = bridge_metrics,
		cap_height = bridge_cap_height,
		layout = bridge_layout,
		caret = bridge_caret,
		offset_for_point = bridge_offset,
		selection_rects = bridge_selection,
	}
}

// bridge_align converts ui alignment to text alignment.
@(private)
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

// bridge_para_opts converts ui paragraph options.
@(private)
bridge_para_opts :: proc(opts: ui.Para_Opts) -> text.Paragraph_Opts {
	return text.Paragraph_Opts{
		max_width = opts.max_w,
		max_lines = int(opts.max_lines),
		align = bridge_align(opts.align),
		ellipsis = opts.ellipsis,
	}
}

// bridge_hash_mix64 is the splitmix64 avalanche finalizer.
@(private, require_results)
bridge_hash_mix64 :: proc(z_in: u64) -> u64 {
	z := z_in
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

// bridge_hash128 returns a seeded 128-bit key for str (two independent hashes);
// a hit needs both 64-bit halves, while the gfx engine compares exact bytes.
@(private, require_results)
bridge_hash128 :: proc(b: ^Bridge, str: string) -> (u64, u64) {
	p := u64(uintptr(b))
	h1 := p * 0x9e3779b97f4a7c15 ~ 0x243f6a8885a308d3
	h2 := p * 0xc2b2ae3d27d4eb4f ~ 0x13198a2e03707344
	n := len(str)
	h1 ~= u64(n) * 0x9e3779b97f4a7c15
	h2 ~= u64(n) * 0xc2b2ae3d27d4eb4f
	if n >= 8 {
		i := 0
		for i + 8 <= n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(str[i:])))
			h1 = (h1 ~ w) * 0x9e3779b185ebca87
			h1 ~= h1 >> 29
			h2 = (h2 ~ (w * 0xbf58476d1ce4e5b9)) * 0xc2b2ae3d27d4eb4f
			h2 ~= h2 >> 31
			i += 8
		}
		if i < n {
			w := intrinsics.unaligned_load(cast(^u64)rawptr(raw_data(str[n - 8:])))
			h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
			h1 ~= h1 >> 31
			h2 = (h2 ~ (w * 0x94d049bb133111eb)) * 0x9e3779b185ebca87
			h2 ~= h2 >> 29
		}
	} else if n >= 4 {
		a := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(str)))
		bb := intrinsics.unaligned_load(cast(^u32)rawptr(raw_data(str[n - 4:])))
		w := u64(a) | (u64(bb) << 32)
		h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
		h1 ~= h1 >> 31
		h2 = (h2 ~ (w * 0x9e3779b97f4a7c15)) * 0xc2b2ae3d27d4eb4f
		h2 ~= h2 >> 29
	} else if n > 0 {
		w := u64(str[0])
		if n > 1 {
			w |= u64(str[1]) << 8
		}
		if n > 2 {
			w |= u64(str[2]) << 16
		}
		h1 = (h1 ~ w) * 0xc2b2ae3d27d4eb4f
		h1 ~= h1 >> 31
		h2 = (h2 ~ (w * 0x9e3779b97f4a7c15)) * 0xc2b2ae3d27d4eb4f
		h2 ~= h2 >> 29
	}
	return bridge_hash_mix64(h1), bridge_hash_mix64(h2)
}

// bridge_make_layout returns the shaped layout for (str, style,
// opts), borrowed from the one-entry cache: callers must not
// delete it. A miss shapes fresh with the bridge allocator and
// replaces the cached entry.
@(private)
bridge_make_layout :: proc(b: ^Bridge, str: string, style: ui.Text_Style, opts: ui.Para_Opts) -> (text.Paragraph_Layout, bool) {
	hash, hash2 := bridge_hash128(b, str)
	if b.lay_owned && b.lay_hash == hash && b.lay_hash2 == hash2 && b.lay_len == len(str) &&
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
	b.lay_hash2 = hash2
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

// bridge_delete_layout releases a layout allocated with alloc:
// delete_paragraph_layout releases with the ambient allocator,
// so swap in alloc for the delete (restored immediately).
@(private)
bridge_delete_layout :: proc(lay: ^text.Paragraph_Layout, alloc: runtime.Allocator) {
	saved := context.allocator
	context.allocator = alloc
	text.delete_paragraph_layout(lay)
	context.allocator = saved
}

// bridge_layout fills ui lines from a gfx paragraph layout.
// Line widths exclude the ellipsis glyph (the ui draws it);
// empty text still reports one empty line like the fallback.
@(private)
bridge_layout :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, out: []ui.Para_Line) -> (count: int, err: ui.Error) {
	b := cast(^Bridge)ctx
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
	for i in 0..<min(count, len(out)) {
		l := lay.lines[i]
		width := l.width
		if l.ellipsized {
			width = max(0, width - ew)
		}
		out[i] = ui.Para_Line{start = l.start, end = l.end, width = width, x = l.x, ellipsized = l.ellipsized}
	}
	return count, nil
}

// bridge_caret maps an offset through caret_position_in_layout.
@(private)
bridge_caret :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, off: i32, downstream: bool) -> (x, y, h, line: i32, err: ui.Error) {
	b := cast(^Bridge)ctx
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

// bridge_offset maps a point through offset_for_point_in_layout.
@(private)
bridge_offset :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, x, y: i32) -> (off: i32, err: ui.Error) {
	b := cast(^Bridge)ctx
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

// bridge_selection converts selection rects, counting past the
// output buffer like the core fallback.
@(private)
bridge_selection :: proc(ctx: rawptr, str: string, style: ui.Text_Style, opts: ui.Para_Opts, lo, hi: i32, out: []canvas.Rect) -> (count: int, err: ui.Error) {
	b := cast(^Bridge)ctx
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
	for i in 0..<min(count, len(out), len(sel)) {
		r := sel[i]
		out[i] = canvas.Rect{r.x, r.y, r.width, r.height}
	}
	return count, nil
}

// bridge_bold resolves a text request to an engine face: an
// explicit weight wins (>= 600 takes the bold face, the
// 550-class requests stay on the regular face), otherwise the
// bold flag decides, exactly as before weights existed.
@(private)
bridge_bold :: proc(style: ui.Text_Style) -> bool {
	if style.weight != 0 {
		return style.weight >= 600
	}
	return style.bold
}

// bridge_engine picks the regular or bold engine for a style and
// grows/shrinks it to style.size_px when that size changed.
@(require_results)
@(private)
bridge_engine :: proc(b: ^Bridge, style: ui.Text_Style) -> (^text.Engine, text.Error) {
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

// bridge_measure returns the shaped width and the line height.
@(private)
bridge_measure :: proc(ctx: rawptr, str: string, style: ui.Text_Style) -> (w, h: i32, err: ui.Error) {
	b := cast(^Bridge)ctx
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
@(private)
bridge_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, style: ui.Text_Style, color: canvas.Color, max_w: i32) -> (w: i32, err: ui.Error) {
	b := cast(^Bridge)ctx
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
@(private)
bridge_metrics :: proc(ctx: rawptr, style: ui.Text_Style) -> (ascent, descent, line_h: i32) {
	b := cast(^Bridge)ctx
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

// bridge_cap_height returns the capital height the engine keeps per size;
// zero after a resize failure, which centres the line box instead.
@(private)
bridge_cap_height :: proc(ctx: rawptr, style: ui.Text_Style) -> i32 {
	b := cast(^Bridge)ctx
	if b == nil || !b.loaded {
		return 0
	}
	engine, eerr := bridge_engine(b, style)
	if eerr != nil {
		return 0
	}
	return text.cap_height(engine)
}
