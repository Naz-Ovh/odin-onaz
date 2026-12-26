// Collapsing header (U11): a container whose header row
// (chevron + title) toggles its body section. Build children
// between collapsing_header and end like any container;
// while collapsed the body measures, arranges and paints as
// nothing (zero rects, unfocusable) without the caller
// branching on the state. An activation flips the app's open
// flag and reports changed.
// Storage: expanded=c_value, title=c_text.
package ui

import "onaz:gfx/canvas"

Collapsing_Header_Opts :: struct {
	using common: Common_Opts,
}

collapsing_header_h :: proc(ctx: ^Context, n: ^Node, expanded: bool) -> i32 {
	_ = expanded
	style := committed_style(ctx, n, true) if !ctx.in_frame else staged_style(ctx, n, true)
	_, _, line_h := ctx.text.metrics(ctx.text.ctx, style)
	pad := pad_px(ctx, n)
	half := max(1, pad / 2)
	h := max(scale_px(ctx, CONTROL_H), sat_add(line_h, sat_add(half, half)))
	return max(1, h)
}

collapsing_header_strip :: proc(ctx: ^Context, n: ^Node) -> canvas.Rect {
	h := collapsing_header_h(ctx, n, n.c_value)
	return {n.c_rect.x, n.c_rect.y, n.c_rect.w, min(h, n.c_rect.h)}
}

// collapsing_header builds the section over open and pushes its
// container; close with end.
collapsing_header :: proc(ctx: ^Context, title: string, open: ^bool, opts := Collapsing_Header_Opts{}, loc := #caller_location) -> (changed: bool) {
	if open == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	idx, n := stage_leaf(ctx, opts.common, .Collapsing_Header, title, loc)
	if n == nil {
		return false
	}
	n.s_gap = -1
	n.s_pad = 0
	n.s_min_width = 0
	changed = activated(n, opts.common) && !n.staged_new
	if changed {
		open^ = !n.c_value
		ctx.redraw_due = true
	}
	eff := open^
	if eff != n.c_value {
		n.prop_changed = true
		// Damage the whole section: children appear/vanish.
	}
	n.s_value = eff
	push_container(ctx, idx, loc)
	return changed
}

// measure_collapsing_header sizes header plus body (body
// only while expanded, mirroring arrange).
measure_collapsing_header :: proc(ctx: ^Context, n: ^Node, idx: i32) -> Error {
	_ = idx
	header_h := collapsing_header_h(ctx, n, n.s_value)
	style := staged_style(ctx, n, true)
	tw, terr := measure_w_cached(ctx, n.s_text, style)
	if terr != nil {
		return Ui_Error.Text_Failed
	}
	pad := pad_px(ctx, n)
	chev := scale_px(ctx, TREE_CHEV)
	min_w := sat_add(sat_add(chev, scale_px(ctx, TREE_GAP)), sat_add(max(0, tw), sat_add(pad, pad)))
	pref_w := min_w
	body_h: i32 = 0
	body_w: i32 = 0
	count: i32 = 0
	gap_v := gap_px(ctx, n)
	for c := n.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if err := measure_node(ctx, c); err != nil {
			return err
		}
		ch := &ctx.nodes[c]
		if !ch.s_visible {
			continue
		}
		count += 1
		if n.s_value {
			body_h = sat_add(body_h, ch.pref_h)
			body_w = max(body_w, ch.pref_w)
		}
	}
	if n.s_value && count > 1 {
		body_h = sat_add(body_h, sat_i32(i64(gap_v) * i64(count - 1)))
	}
	pref_w = max(pref_w, body_w)
	n.pref_w = max(0, pref_w)
	n.min_w = max(0, min_w)
	n.pref_h = max(header_h, sat_add(header_h, body_h))
	n.min_h = header_h
	return nil
}

// collapsing_zero_subtree clears staged rects for a collapsed
// body subtree (recursively, so no stale child rect survives).
collapsing_zero_subtree :: proc(ctx: ^Context, idx: i32) {
	for c := ctx.nodes[idx].s_first; c >= 0; c = ctx.nodes[c].s_next {
		ctx.nodes[c].s_rect = {}
		ctx.nodes[c].s_clip = {}
		collapsing_zero_subtree(ctx, c)
	}
}

// arrange_collapsing_header lays the body below the header,
// or zeroes it while collapsed.
arrange_collapsing_header :: proc(ctx: ^Context, idx: i32, rect: canvas.Rect, clip: canvas.Rect) {
	n := &ctx.nodes[idx]
	if !n.s_value {
		collapsing_zero_subtree(ctx, idx)
		return
	}
	header_h := collapsing_header_h(ctx, n, true)
	body := canvas.Rect{rect.x, sat_add(rect.y, header_h), rect.w, max(0, sat_i32(i64(rect.h) - i64(header_h)))}
	body_clip := rect_inter(clip, rect_inter(rect, canvas.Rect{rect.x, body.y, rect.w, body.h}))
	arrange_linear(ctx, idx, body, body_clip, false)
}

// collapsing_toggle flips the committed expanded flag and
// damages the section (dispatch/a11y path).
collapsing_toggle :: proc(ctx: ^Context, n: ^Node) {
	n.c_value = !n.c_value
}

// collapsing_press stages a toggle activation (pointer
// release inside the header / Enter / Space / a11y Press).
collapsing_press :: proc(ctx: ^Context, n: ^Node) {
	if n.c_disabled {
		return
	}
	set_pending_click(n, 1, 1)
	n.pending_act = true
}
