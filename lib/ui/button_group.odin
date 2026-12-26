// Button rounding and the button_group container: a button's
// effective per-corner radii (its own, or its group's outer
// corners distributed over the visible grouped buttons) and the
// collapsed-border grouping layout/paint support. Layout lives
// in layout.odin (measure_container / arrange_linear); this file
// owns the widget proc, corner resolution and the per-corner
// border painter used by paint_button.
package ui

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

// Button_Group_Opts: vertical stacks the buttons top-to-bottom,
// rounding/corners give the group's outer corners.
Button_Group_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	vertical: bool,
	rounding: Button_Rounding,
	corners:  canvas.Corner_Radii, // logical px; used when rounding == .Custom
	hidden:   bool,
	grow:     i32,
	align:    Align,
}

// button_group opens a grouped pair with end, like row/column.
// Visible button children overlap by one border width so the
// shared seam is a single 1px border; only the group's outer
// corners are rounded (see effective_button_corners).
@(require_results)
button_group :: proc(ctx: ^Context, id: string, opts: Button_Group_Opts = {}) -> Error {
	idx, err := resolve(ctx, id, .Button_Group)
	if err != nil {
		return err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	if opts.vertical != n.c_vertical || opts.rounding != n.c_rounding || opts.corners != n.c_corners {
		n.prop_changed = true
	}
	n.s_vertical = opts.vertical
	n.s_rounding = opts.rounding
	n.s_corners = opts.corners
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	n.s_gap = 0 // unused: the group gap is the fixed -1px overlap
	n.s_pad = 0
	n.s_min_width = 0
	return push_container(ctx, idx)
}

// scaled_corners converts logical-px corners to device px,
// clamping negatives to 0 (scale_px already maps <= 0 to 0).
scaled_corners :: proc(ctx: ^Context, c: canvas.Corner_Radii) -> canvas.Corner_Radii {
	return {scale_px(ctx, c.tl), scale_px(ctx, c.tr), scale_px(ctx, c.br), scale_px(ctx, c.bl)}
}

// own_button_corners resolves one button's radii in device px.
own_button_corners :: proc(ctx: ^Context, rounding: Button_Rounding, corners: canvas.Corner_Radii, rect: canvas.Rect) -> canvas.Corner_Radii {
	switch rounding {
	case .Default:
		return canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	case .Full:
		return canvas.corners_all(max(0, rect.h / 2))
	case .Custom:
		return scaled_corners(ctx, corners)
	}
	return {}
}

// group_outer_corners resolves a group's four outer corners in
// device px for a child rect: Full is a pill along the group's
// cross axis (height/2 across a horizontal group, width/2 along
// a vertical one).
group_outer_corners :: proc(ctx: ^Context, rounding: Button_Rounding, corners: canvas.Corner_Radii, rect: canvas.Rect, vertical: bool) -> canvas.Corner_Radii {
	switch rounding {
	case .Default:
		return canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	case .Full:
		r := max(0, rect.w/2) if vertical else max(0, rect.h/2)
		return canvas.corners_all(r)
	case .Custom:
		return scaled_corners(ctx, corners)
	}
	return {}
}

// distribute_group_corners gives one visible grouped button its
// share of the outer corners: ends keep their outer pair, the
// middle is sharp, a single child keeps all four.
distribute_group_corners :: proc(outer: canvas.Corner_Radii, vertical: bool, pos: i32, count: i32) -> canvas.Corner_Radii {
	if count <= 1 {
		return outer
	}
	if vertical {
		if pos == 0 {
			return {outer.tl, outer.tr, 0, 0}
		}
		if pos == count - 1 {
			return {0, 0, outer.br, outer.bl}
		}
		return {}
	}
	if pos == 0 {
		return {outer.tl, 0, 0, outer.bl}
	}
	if pos == count - 1 {
		return {0, outer.tr, outer.br, 0}
	}
	return {}
}

// group_pos_committed finds n's index among its parent group's
// visible committed Button children, with the visible count.
group_pos_committed :: proc(ctx: ^Context, n: ^Node) -> (pos: i32, count: i32, vertical: bool, ok: bool) {
	pidx := n.c_parent
	if pidx <= 0 || int(pidx) >= len(ctx.nodes) {
		return
	}
	p := &ctx.nodes[pidx]
	if p.kind != .Button_Group {
		return
	}
	vertical = p.c_vertical
	for c := p.c_first; c >= 0; c = ctx.nodes[c].c_next {
		ch := &ctx.nodes[c]
		if ch.c_visible && ch.kind == .Button {
			if ch == n {
				pos = count
			}
			count += 1
		}
	}
	return pos, count, vertical, count > 0
}

// group_pos_staged is group_pos_committed over the staged tree.
group_pos_staged :: proc(ctx: ^Context, n: ^Node) -> (pos: i32, count: i32, vertical: bool, ok: bool) {
	pidx := n.s_parent
	if pidx <= 0 || int(pidx) >= len(ctx.nodes) {
		return
	}
	p := &ctx.nodes[pidx]
	if p.kind != .Button_Group {
		return
	}
	vertical = p.s_vertical
	for c := p.s_first; c >= 0; c = ctx.nodes[c].s_next {
		ch := &ctx.nodes[c]
		if ch.s_visible && ch.kind == .Button {
			if ch == n {
				pos = count
			}
			count += 1
		}
	}
	return pos, count, vertical, count > 0
}

// effective_button_corners is a committed button's device-px
// radii for paint: its group's distributed outer corners when
// grouped, else its own rounding.
effective_button_corners :: proc(ctx: ^Context, n: ^Node) -> canvas.Corner_Radii {
	if n.c_style.has_radius {
		return canvas.corners_all(scale_px(ctx, max(0, n.c_style.radius)))
	}
	if n.kind != .Button {
		return canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	}
	if n.c_visible {
		if pos, count, vertical, ok := group_pos_committed(ctx, n); ok {
			p := &ctx.nodes[n.c_parent]
			outer := group_outer_corners(ctx, p.c_rounding, p.c_corners, n.c_rect, vertical)
			return distribute_group_corners(outer, vertical, pos, count)
		}
	}
	return own_button_corners(ctx, n.c_rounding, n.c_corners, n.c_rect)
}

// effective_button_corners_staged is the staged twin, used at
// layout time to flag buttons whose painted corners change even
// when their rect does not (a sibling hiding, a group move).
effective_button_corners_staged :: proc(ctx: ^Context, n: ^Node) -> canvas.Corner_Radii {
	if n.s_style.has_radius {
		return canvas.corners_all(scale_px(ctx, max(0, n.s_style.radius)))
	}
	if n.kind != .Button {
		return canvas.corners_all(scale_px(ctx, ctx.theme.radius))
	}
	if n.s_visible {
		if pos, count, vertical, ok := group_pos_staged(ctx, n); ok {
			p := &ctx.nodes[n.s_parent]
			outer := group_outer_corners(ctx, p.s_rounding, p.s_corners, n.s_rect, vertical)
			return distribute_group_corners(outer, vertical, pos, count)
		}
	}
	return own_button_corners(ctx, n.s_rounding, n.s_corners, n.s_rect)
}

// flag_staged_button_corners marks every staged button whose
// effective corners differ from committed, so commit damages
// its old and new rects and partial repaint matches a full one.
flag_staged_button_corners :: proc(ctx: ^Context) {
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if !n.used || n.seen != ctx.frame_stamp || n.kind != .Button {
			continue
		}
		if effective_button_corners_staged(ctx, n) != effective_button_corners(ctx, n) {
			n.prop_changed = true
		}
	}
}

// paint_border_corners is paint_border with independent corner
// radii: a crisp 1px per-corner stroke plus the darker bottom
// tone along the straight bottom segment between corner centres.
paint_border_corners :: proc(ctx: ^Context, rect: canvas.Rect, corners: canvas.Corner_Radii, main: canvas.Color, bottom: canvas.Color) {
	if rect.w <= 0 || rect.h <= 0 {
		return
	}
	bw := max(1, scale_px(ctx, 1))
	// Clip to the rect: the centred stroke and the bottom-line
	// caps AA-spill up to a pixel outside it, which partial
	// repaint (damage = the rect) could never reproduce — the
	// border is documented as inside the rect.
	if !dl.push_clip(ctx.dl, rect) {
		return
	}
	defer { _ = dl.pop_clip(ctx.dl) }
	dl.stroke_rounded_rect_corners(ctx.dl, rect, corners, bw, main)
	if bottom != main && i64(rect.w) > i64(corners.bl) + i64(corners.br) {
		y := f32(rect.y + rect.h) - 0.5
		dl.stroke_line(
			ctx.dl,
			f32(rect.x + corners.bl), y,
			f32(rect.x + rect.w - 1 - corners.br), y,
			f32(bw), bottom,
		)
	}
}
