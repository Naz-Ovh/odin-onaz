// Loading animations, the async waiting button state and the
// drag-and-drop file picker. All painting for these widgets
// lives here so paint.odin stays under its line cap; dispatch
// handlers for Drop_Hover/Drop_Leave/File_Drop also live here
// (dispatch.odin routes the portable events to them).
//
// Node storage is reused per kind (size_of(ui.Node) must not
// grow; see node.odin and list_table.odin):
//   Spinner:     c_phase phase, c_cols Loading_Kind, c_size
//                logical size, c_bg colour (0 = theme.accent),
//                c_text label.
//   Button:      c_value loading flag, c_cols Loading_Kind,
//                c_phase phase, c_ph loading_label ("" = label).
//   File_Picker: c_text selected path, c_ph display placeholder
//                (placeholder plus optional " (accept)" hint),
//                edit segment browse_label, c_value drag-over,
//                c_vertical folder, c_gap_x/c_gap_y pending drop
//                byte offset/length in the committed half,
//                pending_act = browse, pending_text = clear,
//                pending_tab_set = dropped path pending.
package ui

import "core:math"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// Loading_Kind selects a loading animation style. The zero
// value Spinner keeps bare opts working.
Loading_Kind :: enum {
	Spinner,
	Dots,
	Pulse,
}

// Spinner_Opts styles ui.spinner. size is logical px (<= 0
// defaults to 16); color == 0 uses theme.accent; label paints
// to the right of the animation when non-empty. phase is
// supplied per frame to spinner() and wraps cleanly.
Spinner_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	kind:   Loading_Kind,
	size:   i32,
	label:  string,
	color:  canvas.Color,
	hidden: bool,
	grow:   i32,
	align:  Align,
}

// File_Picker_Opts styles ui.file_picker. placeholder shows
// when no path is selected ("" defaults to the drop prompt);
// accept, when non-empty, appends a " (accept)" hint to the
// placeholder; browse_label defaults to "Browse"; folder marks
// a directory picker (stored, informational).
File_Picker_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	placeholder:  string,
	accept:       string,
	browse_label: string,
	folder:       bool,
	disabled:     bool,
	hidden:       bool,
	name:         string,
	grow:         i32,
	align:        Align,
}

// File_Picker_Result reports one committed frame of picker
// interaction. dropped_path is packed into the staging string
// half during the build, so it stays valid until the next
// frame overwrites that half; copy it to adopt it.
File_Picker_Result :: struct {
	browse_clicked: bool,
	cleared:        bool,
	dropped:        bool,
	dropped_path:   string,
	// Press behind browse_clicked/cleared (see List_Result).
	button:         i32,
	clicks:         i32,
}

loading_kind_from_int :: proc(v: i32) -> Loading_Kind {
	switch v {
	case 1:
		return .Dots
	case 2:
		return .Pulse
	}
	return .Spinner
}

fade_color :: proc(col: canvas.Color, pct: u32) -> canvas.Color {
	if pct >= 100 {
		return col
	}
	return shade(col, pct, 100)
}

// record_loading_indicator records one loading animation centred
// in rect (device px) into l, driven by phase wrapped into [0, 1).
record_loading_indicator :: proc(l: ^dl.List, rect: canvas.Rect, kind: Loading_Kind, phase: f32, color: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	ph := prog_phase_wrap(phase)
	if !dl.push_clip(l, rect) {
		return
	}
	defer { _ = dl.pop_clip(l) }
	switch kind {
	case .Spinner:
		record_spinner_arc(l, rect, ph, color)
	case .Dots:
		record_dots(l, rect, ph, color)
	case .Pulse:
		record_pulse(l, rect, ph, color)
	}
}

record_spinner_arc :: proc(l: ^dl.List, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	side := f32(min(rect.w, rect.h))
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	width := f32(max(1, min(rect.w, rect.h) / 8))
	r := side / 2 - width / 2 - 0.5
	if r <= 0 {
		return
	}
	dl.stroke_circle(l, cx, cy, r, width, fade_color(color, 22))
	start := -math.PI / 2 + ph * 2 * math.PI
	sweep := f32(1.5) * math.PI
	pts: [33][2]f32
	for i in 0..<33 {
		a := start + sweep * f32(i) / 32
		pts[i] = {cx + math.cos(a) * r, cy + math.sin(a) * r}
	}
	dl.stroke_polyline(l, pts[:], width, color)
}

record_dots :: proc(l: ^dl.List, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	side := f32(min(rect.w, rect.h))
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	base_r := side / 6
	if base_r <= 0 {
		return
	}
	spacing := base_r * 2 + max(f32(1), side / 16)
	total := spacing * 2 + base_r * 2
	if total > f32(rect.w) {
		spacing = (f32(rect.w) - base_r * 2) / 2
		if spacing < base_r {
			spacing = base_r
		}
	}
	x0 := cx - spacing
	for i in 0..<3 {
		local := prog_phase_wrap(ph + f32(i) / 3)
		wave := 1 - abs(local - 0.5) * 2
		rr := base_r * (0.75 + 0.5 * wave)
		col := fade_color(color, u32(35 + 65 * wave))
		dl.fill_circle(l, x0 + f32(i) * spacing, cy, rr, col)
	}
}

record_pulse :: proc(l: ^dl.List, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	max_r := f32(min(rect.w, rect.h)) / 2 - 0.5
	if max_r <= 0 {
		return
	}
	width := f32(max(1, min(rect.w, rect.h) / 8))
	dl.fill_circle(l, cx, cy, max_r * 0.38, color)
	for k in 0..<2 {
		lp := prog_phase_wrap(ph + f32(k) * 0.5)
		rr := max_r * (0.42 + 0.55 * lp)
		col := fade_color(color, u32(85 * (1 - lp)))
		dl.stroke_circle(l, cx, cy, rr, width, col)
	}
}

// paint_loading_indicator draws one loading animation centred
// in rect (device px), driven by phase wrapped into [0, 1).
// Zero allocation; all styles paint at every phase.
paint_loading_indicator :: proc(c: ^canvas.Canvas, rect: canvas.Rect, kind: Loading_Kind, phase: f32, color: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 || u32(color) >> 24 == 0 {
		return
	}
	ph := prog_phase_wrap(phase)
	// Smooth edges must stay inside the box, because only the box is
	// repainted for the next step of the animation.
	base_clip := c.clip
	c.clip = canvas.intersect(base_clip, rect)
	defer c.clip = base_clip
	switch kind {
	case .Spinner:
		paint_spinner_arc(c, rect, ph, color)
	case .Dots:
		paint_dots(c, rect, ph, color)
	case .Pulse:
		paint_pulse(c, rect, ph, color)
	}
}

paint_spinner_arc :: proc(c: ^canvas.Canvas, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	side := f32(min(rect.w, rect.h))
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	width := f32(max(1, min(rect.w, rect.h) / 8))
	r := side / 2 - width / 2 - 0.5
	if r <= 0 {
		return
	}
	canvas.stroke_circle(c, cx, cy, r, width, fade_color(color, 22))
	start := -math.PI / 2 + ph * 2 * math.PI
	sweep := f32(1.5) * math.PI
	pts: [33][2]f32
	for i in 0..<33 {
		a := start + sweep * f32(i) / 32
		pts[i] = {cx + math.cos(a) * r, cy + math.sin(a) * r}
	}
	canvas.stroke_polyline(c, pts[:], width, color)
}

paint_dots :: proc(c: ^canvas.Canvas, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	side := f32(min(rect.w, rect.h))
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	base_r := side / 6
	if base_r <= 0 {
		return
	}
	spacing := base_r * 2 + max(f32(1), side / 16)
	total := spacing * 2 + base_r * 2
	if total > f32(rect.w) {
		spacing = (f32(rect.w) - base_r * 2) / 2
		if spacing < base_r {
			spacing = base_r
		}
	}
	x0 := cx - spacing
	for i in 0..<3 {
		local := prog_phase_wrap(ph + f32(i) / 3)
		wave := 1 - abs(local - 0.5) * 2
		rr := base_r * (0.75 + 0.5 * wave)
		col := fade_color(color, u32(35 + 65 * wave))
		canvas.fill_circle(c, x0 + f32(i) * spacing, cy, rr, col)
	}
}

paint_pulse :: proc(c: ^canvas.Canvas, rect: canvas.Rect, ph: f32, color: canvas.Color) {
	cx := f32(rect.x) + f32(rect.w) / 2
	cy := f32(rect.y) + f32(rect.h) / 2
	max_r := f32(min(rect.w, rect.h)) / 2 - 0.5
	if max_r <= 0 {
		return
	}
	width := f32(max(1, min(rect.w, rect.h) / 8))
	canvas.fill_circle(c, cx, cy, max_r * 0.38, color)
	for k in 0..<2 {
		lp := prog_phase_wrap(ph + f32(k) * 0.5)
		rr := max_r * (0.42 + 0.55 * lp)
		col := fade_color(color, u32(85 * (1 - lp)))
		canvas.stroke_circle(c, cx, cy, rr, width, col)
	}
}

// spinner stages a loading animation; phase is driven by the
// caller (wrap with any frame clock, values wrap cleanly).
@(require_results)
spinner :: proc(ctx: ^Context, id: string, phase: f32, opts: Spinner_Opts = {}) -> Error {
	idx, err := resolve(ctx, id, .Spinner)
	if err != nil {
		return err
	}
	ctx.ui_dirty = true
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, opts.label, "", false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	eff_size: i32 = 16
	if opts.size > 0 {
		eff_size = opts.size
	}
	ph := prog_phase_wrap(phase)
	if eff_size != n.c_size || i32(opts.kind) != n.c_cols || ph != n.c_phase || opts.color != n.c_bg {
		n.prop_changed = true
	}
	n.s_size = eff_size
	n.s_cols = i32(opts.kind)
	n.s_phase = ph
	n.s_bg = opts.color
	return nil
}

measure_spinner_node :: proc(ctx: ^Context, n: ^Node) -> Error {
	size_dev := scale_px(ctx, n.s_size)
	if len(n.s_text) == 0 {
		n.pref_w, n.min_w = size_dev, size_dev
		n.pref_h, n.min_h = size_dev, size_dev
		return nil
	}
	style := text_style(ctx, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	tw, err := measure_w_cached(ctx, n.s_text, style)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	pad := pad_px(ctx, n)
	half_pad := max(1, pad / 2)
	gap_v := scale_px(ctx, ctx.theme.gap)
	n.pref_w = max(0, sat_add(sat_add(sat_add(pad, size_dev), sat_add(gap_v, tw)), pad))
	n.min_w = n.pref_w
	n.pref_h = max(size_dev, max(0, sat_add(line_h, sat_add(half_pad, half_pad))))
	n.min_h = n.pref_h
	return nil
}

spinner_anim_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	side := min(scale_px(ctx, n.c_size), min(rect.w, rect.h))
	if side <= 0 {
		return {}
	}
	x := rect.x + (rect.w - side) / 2
	if len(n.c_text) > 0 {
		x = rect.x + cpad_px(ctx, n)
	}
	y := rect.y + (rect.h - side) / 2
	return {x, y, side, side}
}

paint_spinner :: proc(ctx: ^Context, n: ^Node) {
	anim := spinner_anim_rect(ctx, n)
	if anim.w <= 0 || anim.h <= 0 {
		return
	}
	color := n.c_bg
	if u32(color) == 0 {
		color = ctx.theme.accent
	}
	record_loading_indicator(ctx.dl, anim, loading_kind_from_int(n.c_cols), n.c_phase, color)
	if len(n.c_text) == 0 {
		return
	}
	style := text_style(ctx, false)
	pad := cpad_px(ctx, n)
	tx := sat_add(anim.x + anim.w, scale_px(ctx, ctx.theme.gap))
	base := baseline_for(ctx, n.c_rect, style)
	_ = draw_text(ctx, tx, base, n.c_text, style, ctx.theme.text, max(0, n.c_rect.x + n.c_rect.w - pad - tx))
}

// paint_button_content is paint_button's text tail: the plain
// label normally, or the loading animation plus loading label
// while a button waits (enabled ink, never the disabled ink).
paint_button_content :: proc(ctx: ^Context, n: ^Node, bold: bool, color: canvas.Color) -> Error {
	if !n.c_value || n.c_disabled {
		if n.c_indet {
			// Leading icon (button_ex opts.has_icon): glyph at
			// the pad inset, label after the theme gap, exactly
			// the widths measure_button_node reserved.
			rect := n.c_rect
			pad := cpad_px(ctx, n)
			size := min(scale_px(ctx, ICON_SIZE), max(0, rect.h - 2 * scale_px(ctx, 2)))
			if size > 0 {
				record_icon_ref(ctx.dl, comm_icon_ref(n), rect.x + pad, rect.y + (rect.h - size) / 2, size, color)
			}
			style2 := committed_style(ctx, n, bold)
			tx := rect.x + pad + max(0, size) + scale_px(ctx, BUTTON_ICON_GAP)
			base := baseline_for(ctx, rect, style2)
			return draw_text(ctx, tx, base, n.c_text, style2, color, max(0, rect.x + rect.w - pad - tx))
		}
		return paint_text_node(ctx, n, n.c_text, bold, color)
	}
	rect := n.c_rect
	pad := cpad_px(ctx, n)
	inset := max(1, scale_px(ctx, 2))
	side := min(rect.h, scale_px(ctx, 20))
	side = min(side, max(0, rect.h - 2 * inset))
	if side > 0 {
		anim := canvas.Rect{rect.x + pad, rect.y + (rect.h - side) / 2, side, side}
		record_loading_indicator(ctx.dl, anim, loading_kind_from_int(n.c_cols), n.c_phase, color)
	}
	label := n.c_text
	if len(n.c_ph) > 0 {
		label = n.c_ph
	}
	style := committed_style(ctx, n, bold)
	tx := rect.x + pad
	if side > 0 {
		tx = sat_add(tx, sat_add(side, scale_px(ctx, BUTTON_ICON_GAP)))
	}
	base := baseline_for(ctx, rect, style)
	return draw_text(ctx, tx, base, label, style, color, max(0, rect.x + rect.w - pad - tx))
}

// ---- file picker ----

fp_browse_label_s :: proc(ctx: ^Context, n: ^Node) -> string {
	t := staged_text(ctx, n)
	if len(t) == 0 {
		return "Browse"
	}
	return t
}

fp_browse_label_c :: proc(ctx: ^Context, n: ^Node) -> string {
	t := committed_text(ctx, n)
	if len(t) == 0 {
		return "Browse"
	}
	return t
}

fp_text_w :: proc(ctx: ^Context, text: string) -> i32 {
	style := text_style(ctx, false)
	w, err := measure_w_cached(ctx, text, style)
	if err != nil {
		return i32(len(text)) * max(1, scale_px(ctx, ctx.theme.font_size)) / 2
	}
	return max(0, w)
}

fp_clear_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	if len(n.c_text) == 0 || rect.w <= 0 || rect.h <= 0 {
		return {}
	}
	w := min(scale_px(ctx, 28), rect.w)
	return {rect.x + rect.w - w, rect.y, w, rect.h}
}

fp_browse_rect :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return {}
	}
	pad := cpad_px(ctx, n)
	right := rect.x + rect.w - pad
	if cr := fp_clear_rect(ctx, n); cr.w > 0 {
		right = cr.x - scale_px(ctx, ctx.theme.gap)
	}
	w := sat_add(fp_text_w(ctx, fp_browse_label_c(ctx, n)), sat_add(pad, pad))
	w = min(w, max(0, right - rect.x))
	inset := max(1, scale_px(ctx, 2))
	h := max(0, rect.h - 2 * inset)
	return {right - w, rect.y + inset, w, h}
}

// pack_fp_display packs the placeholder display text (default
// prompt plus optional " (accept)" hint) into the staging half.
pack_fp_display :: proc(ctx: ^Context, placeholder: string, accept: string) -> (string, Error) {
	eff := placeholder
	if len(eff) == 0 {
		eff = "Drop file here or Browse..."
	}
	if len(accept) == 0 {
		packed, err := pack_string(ctx, eff)
		if err != nil {
			return "", latch(ctx, err)
		}
		return packed, nil
	}
	start := ctx.stage_high
	parts := [4]string{eff, " (", accept, ")"}
	for part in parts {
		if _, err := pack_bytes(ctx, transmute([]u8)part); err != nil {
			return "", latch(ctx, err)
		}
	}
	return slice_string(staging_half(ctx), start, ctx.stage_high - start), nil
}

// file_picker stages a Precision Compact drop zone. Interaction
// comes from dispatch: a click anywhere except the clear strip
// (or Enter/Space while focused) reports browse_clicked, a
// click on the clear strip reports cleared, and a File_Drop
// reports dropped with dropped_path (see File_Picker_Result).
@(require_results)
file_picker :: proc(ctx: ^Context, id: string, selected_path: string, opts: File_Picker_Opts = {}) -> (res: File_Picker_Result, err: Error) {
	idx, rerr := resolve(ctx, id, .File_Picker)
	if rerr != nil {
		return {}, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, selected_path, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	if opts.folder != n.c_vertical {
		n.prop_changed = true
	}
	n.s_vertical = opts.folder
	disp, derr := pack_fp_display(ctx, opts.placeholder, opts.accept)
	if derr != nil {
		return {}, derr
	}
	if disp != n.c_ph {
		n.prop_changed = true
	}
	n.s_ph = disp
	browse := opts.browse_label
	if len(browse) == 0 {
		browse = "Browse"
	}
	if berr := pack_buffer(ctx, n, browse); berr != nil {
		return {}, berr
	}
	if staged_text(ctx, n) != committed_text(ctx, n) {
		n.prop_changed = true
	}
	n.s_value = n.c_value
	n.s_gap_x = n.c_gap_x
	n.s_gap_y = n.c_gap_y
	enabled := !opts.disabled && !opts.hidden && !n.staged_new
	if enabled && n.pending_act {
		res.browse_clicked = true
		res.button, res.clicks = pending_click(n)
	}
	if enabled && n.pending_text && len(selected_path) > 0 {
		res.cleared = true
		res.button, res.clicks = pending_click(n)
	}
	if enabled && n.pending_tab_set {
		raw := slice_string(committed_half(ctx), int(n.c_gap_x), int(n.c_gap_y))
		if len(raw) > 0 {
			packed, perr := pack_string(ctx, raw)
			if perr != nil {
				return {}, latch(ctx, perr)
			}
			res.dropped = true
			res.dropped_path = packed
		}
	}
	return res, nil
}

measure_file_picker :: proc(ctx: ^Context, n: ^Node) -> Error {
	style := text_style(ctx, false)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	half_pad := max(1, pad / 2)
	gap_v := scale_px(ctx, ctx.theme.gap)
	display := n.s_ph
	if len(n.s_text) > 0 {
		display = n.s_text
	}
	dw, err := measure_w_cached(ctx, display, style)
	if err != nil {
		return Ui_Error.Text_Failed
	}
	bw, berr := measure_w_cached(ctx, fp_browse_label_s(ctx, n), style)
	if berr != nil {
		return Ui_Error.Text_Failed
	}
	total := sat_add(pad, max(0, dw))
	if len(n.s_text) > 0 {
		total = sat_add(total, sat_add(gap_v, scale_px(ctx, 28)))
	}
	total = sat_add(total, sat_add(gap_v, sat_add(max(0, bw), pad)))
	n.pref_w = max(0, total)
	n.min_w = n.pref_w
	n.pref_h = max(scale_px(ctx, 24), max(0, sat_add(line_h, sat_add(half_pad, half_pad))))
	n.min_h = n.pref_h
	return nil
}

paint_file_picker :: proc(ctx: ^Context, n: ^Node) -> Error {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 {
		return nil
	}
	radius := scale_px(ctx, ctx.theme.radius)
	pad := cpad_px(ctx, n)
	drag := n.c_value && !n.c_disabled
	if drag {
		inset := max(1, scale_px(ctx, 1))
		inner := canvas.Rect{rect.x + inset, rect.y + inset, max(0, rect.w - 2 * inset), max(0, rect.h - 2 * inset)}
		dl.fill_rounded_rect(ctx.dl, inner, radius, tint(ctx.theme.accent, 18))
		paint_border(ctx, rect, radius, ctx.theme.accent, shade(ctx.theme.accent, 7, 10))
	} else if n.c_disabled {
		paint_border(ctx, rect, radius, ctx.theme.border, ctx.theme.border)
	} else {
		paint_border(ctx, rect, radius, ctx.theme.border, border_bottom_of(ctx))
	}
	browse := fp_browse_rect(ctx, n)
	style := text_style(ctx, false)
	base := baseline_for(ctx, rect, style)
	display := n.c_text
	color := ctx.theme.text
	if n.c_disabled {
		color = ctx.theme.disabled
	} else if len(display) == 0 {
		display = n.c_ph
		color = ctx.theme.muted
	}
	text_right := rect.x + rect.w - pad
	if browse.w > 0 {
		text_right = browse.x - scale_px(ctx, ctx.theme.gap)
	}
	tx := rect.x + pad
	if err := draw_text(ctx, tx, base, display, style, color, max(0, text_right - tx)); err != nil {
		return err
	}
	if browse.w > 0 && browse.h > 0 {
		fill := ctx.theme.surface
		if !n.c_disabled && n.pressed {
			fill = ctx.theme.pressed
		} else if !n.c_disabled && n.hovered && ctx.ptr_valid && rect_contains(browse, ctx.ptr_x, ctx.ptr_y) {
			fill = ctx.theme.hover
		}
		dl.fill_rounded_rect(ctx.dl, browse, radius, fill)
		paint_border(ctx, browse, radius, ctx.theme.border, border_bottom_of(ctx))
		label := fp_browse_label_c(ctx, n)
		lw := fp_text_w(ctx, label)
		lx := browse.x + (browse.w - lw) / 2
		bcol := color
		if !n.c_disabled && len(n.c_text) == 0 {
			bcol = ctx.theme.text
		}
		_ = draw_text(ctx, lx, base, label, style, bcol, max(0, browse.w))
	}
	if cr := fp_clear_rect(ctx, n); cr.w > 0 {
		xcol := color
		if n.c_disabled {
			xcol = ctx.theme.disabled
		}
		ix := scale_px(ctx, 8)
		iy := scale_px(ctx, 7)
		x0 := sat_add(cr.x, ix)
		x1 := sat_add(cr.x + cr.w, -ix)
		y0 := sat_add(cr.y + (cr.h - scale_px(ctx, 14)) / 2, 0)
		y1 := sat_add(y0, scale_px(ctx, 14))
		_ = iy
		dl.stroke_line(ctx.dl, f32(x0), f32(y0), f32(x1), f32(y1), f32(max(1, scale_px(ctx, 1))), xcol)
		dl.stroke_line(ctx.dl, f32(x0), f32(y1), f32(x1), f32(y0), f32(max(1, scale_px(ctx, 1))), xcol)
	}
	return nil
}

// ---- portable drag-and-drop dispatch (called from dispatch) ----

// find_file_picker_at returns the File_Picker at or above the
// committed hit node, or -1.
find_file_picker_at :: proc(ctx: ^Context, x: i32, y: i32) -> i32 {
	for idx := hit_test(ctx, 0, x, y); idx > 0; idx = ctx.nodes[idx].c_parent {
		if ctx.nodes[idx].kind == .File_Picker {
			return idx
		}
	}
	return -1
}

on_drop_hover :: proc(ctx: ^Context, e: Drop_Hover) -> bool {
	track_ptr(ctx, e.x, e.y)
	target := find_file_picker_at(ctx, e.x, e.y)
	hit_any := false
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if !n.used || n.staged_new || n.kind != .File_Picker {
			continue
		}
		want := i32(i) == target && !n.c_disabled && n.c_visible
		if want {
			hit_any = true
		}
		if n.c_value != want {
			n.c_value = want
		}
	}
	return hit_any
}

on_drop_leave :: proc(ctx: ^Context) -> bool {
	any := false
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if !n.used || n.staged_new || n.kind != .File_Picker {
			continue
		}
		if n.c_value {
			n.c_value = false
			any = true
		}
	}
	return any
}

// on_file_drop latches the path into slack space of the
// committed string half (past commit_high) and points the
// picker's kind-scoped offset/length at it. The next build
// packs a staging copy for the result; a rollback keeps the
// latch (commit alone consumes it). No heap allocation.
on_file_drop :: proc(ctx: ^Context, e: File_Drop) -> bool {
	if len(e.path) == 0 {
		return false
	}
	track_ptr(ctx, e.x, e.y)
	target := find_file_picker_at(ctx, e.x, e.y)
	if target <= 0 {
		return false
	}
	n := &ctx.nodes[target]
	if n.c_disabled || !n.c_visible {
		return false
	}
	half := committed_half(ctx)
	if ctx.commit_high < 0 || ctx.commit_high >= len(half) {
		return false
	}
	room := len(half) - ctx.commit_high
	cnt := min(len(e.path), room)
	if cnt <= 0 {
		return false
	}
	copy(half[ctx.commit_high:ctx.commit_high + cnt], transmute([]u8)e.path[:cnt])
	n.c_gap_x = i32(ctx.commit_high)
	n.c_gap_y = i32(cnt)
	n.pending_tab_set = true
	n.c_value = false
	return true
}
