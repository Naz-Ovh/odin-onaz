// v1 containers: container, card, group_box and grid.
// Staging follows column/row (widgets.odin); card/group_box
// title headers and the grid cells are measured and arranged
// here (layout.odin dispatches to these helpers); paint lives
// in paint_containers.odin.
package ui

import "onaz:gfx/canvas"

Container_Box_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	horizontal: bool,
	gap:        i32,
	pad:        i32,
	min_width:  i32,
	bg:         canvas.Color,
	bordered:   bool,
	style:      Style,
	rounding:   Button_Rounding,
	corners:    canvas.Corner_Radii,
	hidden:     bool,
	grow:       i32,
	align:      Align,
}

Card_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	title:     string,
	gap:       i32,
	pad:       i32,
	min_width: i32,
	rounding:  Button_Rounding,
	corners:   canvas.Corner_Radii,
	hidden:    bool,
	grow:      i32,
	align:     Align,
	style:     Style,
}

Group_Box_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	gap:       i32,
	pad:       i32,
	min_width: i32,
	hidden:    bool,
	grow:      i32,
	align:     Align,
}

Grid_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	cols:   i32,
	gap_x:  i32,
	gap_y:  i32,
	pad:    i32,
	hidden: bool,
	grow:   i32,
	align:  Align,
}

// grid_cols_of resolves a staged/committed column count.
grid_cols_of :: proc(cols: i32) -> i32 {
	if cols <= 0 {
		return 2
	}
	return cols
}

grid_gap_x_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.s_gap_x
	if v < 0 {
		v = ctx.theme.gap
	}
	return scale_px(ctx, max(0, v))
}

grid_gap_y_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	v := n.s_gap_y
	if v < 0 {
		v = ctx.theme.gap
	}
	return scale_px(ctx, max(0, v))
}

// container opens a general styled box (horizontal rows or a
// vertical stack when horizontal is false); close with end.
// gap/pad below zero mean theme defaults; bg alpha zero is
// transparent unless bordered (surface fill) or explicit.
@(require_results)
container :: proc(ctx: ^Context, id: string, opts: Container_Box_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Container)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	vertical := !opts.horizontal
	if vertical != n.c_vertical || opts.bg != n.c_bg || opts.bordered != n.c_bordered ||
	   opts.rounding != n.c_rounding || opts.corners != n.c_corners ||
	   opts.gap != n.c_gap || opts.pad != n.c_pad || opts.min_width != n.s_min_width {
		n.prop_changed = true
	}
	set_node_style(ctx, n, opts.style)
	n.s_text, n.s_name = "", ""
	n.s_vertical = vertical
	n.s_bg = opts.bg
	n.s_bordered = opts.bordered
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_gap = opts.gap
	n.s_pad = opts.pad
	n.s_min_width = max(0, opts.min_width)
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	return push_container(ctx, idx)
}

// card opens a Precision Compact bordered card (surface fill,
// 1px border with a darker bottom edge, optional bold header
// title); close with end.
@(require_results)
card :: proc(ctx: ^Context, id: string, opts: Card_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Card)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, opts.title, "", false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	if opts.rounding != n.c_rounding || opts.corners != n.c_corners ||
	   opts.gap != n.c_gap || opts.pad != n.c_pad || opts.min_width != n.s_min_width {
		n.prop_changed = true
	}
	set_node_style(ctx, n, opts.style)
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_gap = opts.gap
	n.s_pad = opts.pad
	n.s_min_width = max(0, opts.min_width)
	n.s_vertical = true
	n.s_bg, n.s_bordered = {}, false
	return push_container(ctx, idx)
}

// group_box opens a labelled bordered fieldset; close with end.
@(require_results)
group_box :: proc(ctx: ^Context, id: string, title: string, opts: Group_Box_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Group_Box)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, title, "", false, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	if opts.gap != n.c_gap || opts.pad != n.c_pad || opts.min_width != n.s_min_width {
		n.prop_changed = true
	}
	n.s_gap = opts.gap
	n.s_pad = opts.pad
	n.s_min_width = max(0, opts.min_width)
	n.s_vertical = true
	n.s_bg, n.s_bordered = {}, false
	n.s_rounding, n.s_corners = .Default, {}
	return push_container(ctx, idx)
}

// grid opens a multi-column grid; close with end. cols <= 0
// defaults to 2; gap_x/gap_y/pad below zero mean theme defaults.
@(require_results)
grid :: proc(ctx: ^Context, id: string, opts: Grid_Opts = {}) -> Error {
	idx, rerr := resolve(ctx, id, .Grid)
	if rerr != nil {
		return rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	cols := grid_cols_of(opts.cols)
	if cols != n.c_cols || opts.gap_x != n.c_gap_x || opts.gap_y != n.c_gap_y ||
	   opts.pad != n.c_pad || !opts.hidden != n.c_visible {
		n.prop_changed = true
	}
	n.s_text, n.s_name = "", ""
	n.s_cols = cols
	n.s_gap_x = opts.gap_x
	n.s_gap_y = opts.gap_y
	n.s_gap = opts.gap_y
	n.s_pad = opts.pad
	n.s_min_width = 0
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	n.s_vertical = true
	return push_container(ctx, idx)
}

// titled_header_h is the title line height (device px) for a
// card/group_box, or 0 when there is no title text.
titled_header_h :: proc(ctx: ^Context, n: ^Node, bold: bool) -> i32 {
	if len(n.s_text) == 0 {
		return 0
	}
	style := text_style(ctx, bold)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	return max(0, line_h)
}

// measure_titled measures a card/group_box as a column with an
// optional title header above the children.
measure_titled :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	gap_v := gap_px(ctx, n)
	header := titled_header_h(ctx, n, n.kind == .Card)
	title_w: i32 = 0
	if header > 0 {
		tw, terr := measure_w_cached(ctx, n.s_text, text_style(ctx, n.kind == .Card))
		if terr != nil {
			return Ui_Error.Text_Failed
		}
		title_w = tw
	}
	min_w: i32 = 0
	min_h: i32 = 0
	pref_w: i32 = 0
	pref_h: i32 = 0
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		count += 1
		min_h = sat_add(min_h, ch.min_h)
		pref_h = sat_add(pref_h, ch.pref_h)
		min_w = max(min_w, ch.min_w)
		pref_w = max(pref_w, ch.pref_w)
	}
	if count > 1 {
		gaps := sat_i32(i64(gap_v) * i64(count - 1))
		min_h = sat_add(min_h, gaps)
		pref_h = sat_add(pref_h, gaps)
	}
	if header > 0 && count > 0 {
		min_h = sat_add(min_h, sat_add(header, gap_v))
		pref_h = sat_add(pref_h, sat_add(header, gap_v))
	} else {
		min_h = sat_add(min_h, header)
		pref_h = sat_add(pref_h, header)
	}
	pref_w = max(pref_w, title_w)
	min_w = max(min_w, title_w)
	two_pad_x := sat_add(pad_x, pad_x)
	two_pad_y := sat_add(pad_y, pad_y)
	width_floor := scale_px(ctx, n.s_min_width)
	n.min_w = max(width_floor, sat_add(min_w, two_pad_x))
	n.pref_w = max(width_floor, sat_add(pref_w, two_pad_x))
	n.min_h = max(0, sat_add(min_h, two_pad_y))
	n.pref_h = max(0, sat_add(pref_h, two_pad_y))
	_ = idx
	return nil
}

// arrange_titled arranges a card/group_box: title header on
// top (when present), children stacked below in the rest.
arrange_titled :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	gap_v := gap_px(ctx, n)
	content := inset_rect_xy(rect, pad_x, pad_y)
	child_clip := rect_inter(clip, rect)
	header := titled_header_h(ctx, n, n.kind == .Card)
	body := content
	if header > 0 {
		body.y = sat_i32(i64(content.y) + i64(header))
		body.h = max(0, sat_i32(i64(content.h) - i64(header)))
		// Gap between header and first visible child.
		for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
			if ctx.nodes[c].s_visible {
				body.y = sat_add(body.y, gap_v)
				body.h = max(0, sat_i32(i64(body.h) - i64(gap_v)))
				break
			}
		}
	}
	_ = axis_sizes_staged(ctx, idx, false, body.h, gap_v)
	cursor := body.y
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect, ch.s_clip = {}, {}
			continue
		}
		main_size := ch.main_sz
		cross_size := body.w
		cross_pos := body.x
		switch ch.s_align {
		case .Stretch:
			if style_fixed_cross(ch, true) {
				cross_size = max(0, min(ch.pref_w, cross_size))
			}
		case .Start:
			cross_size = max(0, min(ch.pref_w, cross_size))
		case .Center:
			cross_size = max(0, min(ch.pref_w, cross_size))
			cross_pos = sat_i32(i64(body.x) + (i64(body.w) - i64(cross_size)) / 2)
		case .End:
			cross_size = max(0, min(ch.pref_w, cross_size))
			cross_pos = sat_i32(i64(body.x) + i64(body.w) - i64(cross_size))
		}
		ch.s_rect = {cross_pos, cursor, cross_size, main_size}
		ch.s_clip = child_clip
		arrange_children(ctx, c, ch.s_rect, child_clip)
		cursor = sat_add(cursor, sat_add(main_size, gap_v))
	}
}

// measure_grid measures equal-width columns: column width is the
// widest child preference, row heights are per-row maxima.
measure_grid :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	gap_x := grid_gap_x_px(ctx, n)
	gap_y := grid_gap_y_px(ctx, n)
	cols := grid_cols_of(n.s_cols)
	col_pref: i32 = 0
	col_min: i32 = 0
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		count += 1
		col_pref = max(col_pref, ch.pref_w)
		col_min = max(col_min, ch.min_w)
	}
	rows: i32 = 0
	if count > 0 {
		rows = (count + cols - 1) / cols
	}
	pref_h_total: i32 = 0
	min_h_total: i32 = 0
	for r in 0..<rows {
		row_pref: i32 = 0
		row_min: i32 = 0
		vi: i32 = 0
		for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
			ch := &ctx.nodes[c]
			if !ch.s_visible {
				continue
			}
			if vi / cols == r {
				row_pref = max(row_pref, ch.pref_h)
				row_min = max(row_min, ch.min_h)
			}
			vi += 1
		}
		pref_h_total = sat_add(pref_h_total, row_pref)
		min_h_total = sat_add(min_h_total, row_min)
	}
	two_pad_x := sat_add(pad_x, pad_x)
	two_pad_y := sat_add(pad_y, pad_y)
	gaps_x := sat_i32(i64(gap_x) * i64(cols - 1))
	gaps_y: i32 = 0
	if rows > 1 {
		gaps_y = sat_i32(i64(gap_y) * i64(rows - 1))
	}
	n.pref_w = max(0, sat_add(sat_add(sat_i32(i64(col_pref) * i64(cols)), gaps_x), two_pad_x))
	n.min_w = max(0, sat_add(sat_add(sat_i32(i64(col_min) * i64(cols)), gaps_x), two_pad_x))
	n.pref_h = max(0, sat_add(sat_add(pref_h_total, gaps_y), two_pad_y))
	n.min_h = max(0, sat_add(sat_add(min_h_total, gaps_y), two_pad_y))
	_ = idx
	return nil
}

// arrange_grid places visible children row-major into equal
// columns; each cell uses the child's align within the cell.
arrange_grid :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	pad_x := style_pad_x_px(ctx, n)
	pad_y := style_pad_y_px(ctx, n)
	gap_x := grid_gap_x_px(ctx, n)
	gap_y := grid_gap_y_px(ctx, n)
	cols := grid_cols_of(n.s_cols)
	content := inset_rect_xy(rect, pad_x, pad_y)
	child_clip := rect_inter(clip, rect)
	avail_w := max(0, sat_i32(i64(content.w) - i64(gap_x) * i64(cols - 1)))
	base_w: i32 = 0
	left_w: i32 = 0
	if cols > 0 {
		base_w = avail_w / cols
		left_w = avail_w % cols
	}
	count: i32 = 0
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if ctx.nodes[c].s_visible {
			count += 1
		}
	}
	rows: i32 = 0
	if count > 0 {
		rows = (count + cols - 1) / cols
	}
	row_y := content.y
	for r in 0..<rows {
		row_h: i32 = 0
		seen: i32 = 0
		for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
			ch := &ctx.nodes[c]
			if !ch.s_visible {
				continue
			}
			if seen / cols == r {
				row_h = max(row_h, ch.pref_h)
			}
			seen += 1
		}
		cell_x := content.x
		seen_all: i32 = 0
		for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
			ch := &ctx.nodes[c]
			if !ch.s_visible {
				ch.s_rect, ch.s_clip = {}, {}
				continue
			}
			if seen_all / cols == r {
				col := seen_all % cols
				cw := base_w
				if col < left_w {
					cw += 1
				}
				arrange_grid_cell(ctx, c, canvas.Rect{cell_x, row_y, cw, row_h}, child_clip)
				cell_x = sat_add(cell_x, sat_add(cw, gap_x))
			}
			seen_all += 1
		}
		row_y = sat_add(row_y, sat_add(row_h, gap_y))
	}
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			ch.s_rect, ch.s_clip = {}, {}
		}
	}
}

// arrange_grid_cell sizes one child inside its grid cell.
arrange_grid_cell :: proc(ctx: ^Context, idx: i32, cell: canvas.Rect, clip: canvas.Rect) {
	ch := &ctx.nodes[idx]
	crect := cell
	switch ch.s_align {
	case .Stretch:
		if style_fixed_kind(ch) {
			if ch.s_style.has_width {
				crect.w = max(0, min(ch.pref_w, cell.w))
			}
			if ch.s_style.has_height {
				crect.h = max(0, min(ch.pref_h, cell.h))
			}
		}
	case .Start:
		crect.w = max(0, min(ch.pref_w, cell.w))
		crect.h = max(0, min(ch.pref_h, cell.h))
	case .Center:
		crect.w = max(0, min(ch.pref_w, cell.w))
		crect.h = max(0, min(ch.pref_h, cell.h))
		crect.x = sat_i32(i64(cell.x) + (i64(cell.w) - i64(crect.w)) / 2)
		crect.y = sat_i32(i64(cell.y) + (i64(cell.h) - i64(crect.h)) / 2)
	case .End:
		crect.w = max(0, min(ch.pref_w, cell.w))
		crect.h = max(0, min(ch.pref_h, cell.h))
		crect.x = sat_i32(i64(cell.x) + i64(cell.w) - i64(crect.w))
		crect.y = sat_i32(i64(cell.y) + i64(cell.h) - i64(crect.h))
	}
	ch.s_rect = crect
	ch.s_clip = clip
	arrange_children(ctx, idx, crect, clip)
}
