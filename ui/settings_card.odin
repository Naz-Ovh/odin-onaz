// Settings card and card row (UIS): a bordered rounded card
// holding label + hint rows whose trailing children are the
// row controls. The card measures and arranges like a plain
// vertical container; the row measures its text block against
// its children and arranges children right-aligned (paint in
// paint_primitives.odin). Rows draw their own bottom hairline
// except the last visible row, like the design sheet.
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

Settings_Card_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	gap:       i32,
	pad:       i32,
	min_width: i32,
	hidden:    bool,
	grow:      i32,
	align:     Align,
	style:     Style,
}

Settings_Row_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	gap:    i32,
	pad:    i32,
	hidden: bool,
	grow:   i32,
	align:  Align,
	style:  Style,
}

// settings_card opens a settings card; close with end. pad
// below zero means the theme pad; padding 0 is the sheet look
// (rows carry their own padding).
@(require_results)
settings_card :: proc(ctx: ^Context, id: string, opts: Settings_Card_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Settings_Card)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_node_style(ctx, n, opts.style)
	if opts.gap != n.c_gap || opts.pad != n.c_pad || opts.min_width != n.s_min_width {
		n.prop_changed = true
	}
	n.s_text, n.s_name = "", ""
	n.s_gap = opts.gap
	n.s_pad = opts.pad
	n.s_min_width = max(0, opts.min_width)
	n.s_vertical = true
	n.s_rounding = .Custom
	n.s_corners = canvas.corners_all(theme.radius_l_of(ctx.theme))
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	return push_container(ctx, idx)
}

// settings_row opens one card row; close with end. title and
// hint stage into the text/name slots; children built inside
// are the trailing controls (switch, select, stepper...).
@(require_results)
settings_row :: proc(ctx: ^Context, id: string, title: string, hint: string, opts: Settings_Row_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Settings_Row)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, title, hint, false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	if hint_is_blank(hint) {
		// No hint line: set_props fell back to the title as its
		// name slot, which paint would draw as a second text
		// line. Clear it so the title centres alone against
		// the trailing control (paint_settings_row block_h).
		if len(n.c_name) > 0 {
			n.prop_changed = true
		}
		n.s_name = ""
	}
	set_node_style(ctx, n, opts.style)
	if opts.gap != n.c_gap || opts.pad != n.c_pad {
		n.prop_changed = true
	}
	n.s_gap = opts.gap
	n.s_pad = opts.pad
	n.s_min_width = 0
	n.s_vertical = false
	n.s_visible = !opts.hidden
	return push_container(ctx, idx)
}

// hint_is_blank reports an empty or whitespace-only hint (the
// " " sentinel callers used before empty meant no hint).
hint_is_blank :: proc(hint: string) -> bool {
	for i in 0..<len(hint) {
		if hint[i] != ' ' && hint[i] != '\t' {
			return false
		}
	}
	return true
}

// settings_title_logical is the row title size in logical px.
settings_title_logical :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.s_style.font_size > 0 {
		return n.s_style.font_size
	}
	return ctx.theme.font_size
}

// settings_hint_style is the title style two logical px down.
settings_hint_style :: proc(ctx: ^Context, n: ^Node) -> Text_Style {
	st := staged_style(ctx, n, false)
	st.size_px = scale_px(ctx, max(8, settings_title_logical(ctx, n) - 2))
	st.weight = 0
	st.bold = false
	return st
}

// settings_text_metrics returns the staged text block width and
// height (title line plus hint line when a hint is present).
settings_text_metrics :: proc(ctx: ^Context, n: ^Node) -> (w: i32, h: i32) {
	tstyle := staged_style(ctx, n, false)
	_, _, th := ctx.text.metrics(ctx.text.ctx, tstyle)
	tw, _ := measure_w_cached(ctx, n.s_text, tstyle)
	w = max(0, tw)
	h = max(0, th)
	if len(n.s_name) > 0 {
		hstyle := settings_hint_style(ctx, n)
		_, _, hh := ctx.text.metrics(ctx.text.ctx, hstyle)
		hw, _ := measure_w_cached(ctx, n.s_name, hstyle)
		w = max(w, max(0, hw))
		h = sat_add(h, sat_add(scale_px(ctx, 1), max(0, hh)))
	}
	return
}

measure_settings_row :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	pad := pad_px(ctx, n)
	vpad := style_vpad_px(ctx, n)
	gap_v := gap_px(ctx, n)
	text_w, text_h := settings_text_metrics(ctx, n)
	child_w: i32 = 0
	child_min_w: i32 = 0
	child_h: i32 = 0
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		if count > 0 {
			child_w = sat_add(child_w, gap_v)
			child_min_w = sat_add(child_min_w, gap_v)
		}
		count += 1
		child_w = sat_add(child_w, ch.pref_w)
		child_min_w = sat_add(child_min_w, ch.min_w)
		child_h = max(child_h, ch.pref_h)
	}
	mid_gap: i32 = gap_v if count > 0 else 0
	n.pref_w = max(0, sat_add(sat_add(text_w, mid_gap), sat_add(child_w, sat_add(pad, pad))))
	n.min_w = max(0, sat_add(sat_add(text_w, mid_gap), sat_add(child_min_w, sat_add(pad, pad))))
	body_h := max(text_h, child_h)
	n.pref_h = max(0, sat_add(body_h, sat_add(vpad, vpad)))
	n.min_h = n.pref_h
	_ = idx
	return nil
}

arrange_settings_row :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	pad := pad_px(ctx, n)
	vpad := style_vpad_px(ctx, n)
	gap_v := gap_px(ctx, n)
	content := canvas.Rect{sat_i32(i64(rect.x) + i64(pad)), sat_i32(i64(rect.y) + i64(vpad)), max(0, sat_i32(i64(rect.w) - 2 * i64(pad))), max(0, sat_i32(i64(rect.h) - 2 * i64(vpad)))}
	child_clip := rect_inter(clip, rect)
	total: i32 = 0
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect, ch.s_clip = {}, {}
			continue
		}
		if count > 0 {
			total = sat_add(total, gap_v)
		}
		count += 1
		total = sat_add(total, ch.pref_w)
	}
	cursor := sat_i32(i64(content.x) + i64(content.w) - i64(total))
	if cursor < content.x {
		cursor = content.x
	}
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		w := max(0, min(ch.pref_w, max(0, content.x + content.w - cursor)))
		h := max(0, min(ch.pref_h, content.h))
		y := sat_i32(i64(content.y) + (i64(content.h) - i64(h)) / 2)
		ch.s_rect = {cursor, y, w, h}
		ch.s_clip = child_clip
		arrange_children(ctx, c, ch.s_rect, child_clip)
		cursor = sat_add(cursor, sat_add(w, gap_v))
	}
}
