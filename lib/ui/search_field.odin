// Search field (UIM M10): a single-line text field with a
// trailing hint chip (shown while empty, e.g. "Ctrl K") and a
// clear button (shown while non-empty). Editing, focus and
// caret behaviour are text_field's; the hint rides the
// kind-scoped c_hint/s_hint pair (node.odin). A release inside
// the clear rect stages an empty value (cleared = true).
package ui

import "onaz:gfx/canvas"

Search_Field_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	required: bool,
	placeholder: string,
	hint:        string, // trailing chip while empty; "" = none
	password:    bool,
	read_only:   bool,
	invalid:     bool,
	disabled:    bool,
	hidden:      bool,
	name:        string,
	grow:        i32,
	align:       Align,
	style:       Style,
	icon_ref:    Icon_Ref, // optional leading icon adornment (16 logical px + gap)
}

// Search_Result is search_field's return bundle.
Search_Result :: struct {
	value:   string,
	changed: bool,
	cleared: bool,
}

// is_text_edit_kind reports the single-line edit kinds.
is_text_edit_kind :: proc(kind: Kind) -> bool {
	return kind == .Text_Field || kind == .Search_Field || kind == .Number_Input || kind == .Combo_Box
}

// search_field is a text_field with hint/clear adornments. A
// pending clear (release in the clear rect) wins over a pending
// edit; both stage provisionally until the frame commits.
@(require_results)
search_field :: proc(ctx: ^Context, id: string, value: string, opts: Search_Field_Opts = {}) -> (res: Search_Result, err: Error) {
	idx, rerr := resolve(ctx, id, .Search_Field)
	if rerr != nil {
		return {}, rerr
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, true)
	verr := set_props(ctx, n, value, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	set_node_style(ctx, n, opts.style)
	if opts.password != n.c_password || opts.read_only != n.c_read_only || opts.invalid != n.c_invalid || opts.icon_ref != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_password = opts.password
	n.s_read_only = opts.read_only
	n.s_invalid = opts.invalid
	n.s_icon_ref = opts.icon_ref
	ph, perr := pack_string(ctx, opts.placeholder)
	if perr != nil {
		return {}, latch(ctx, perr)
	}
	if ph != n.c_ph {
		n.prop_changed = true
	}
	n.s_ph = ph
	hint, herr := pack_string(ctx, opts.hint)
	if herr != nil {
		return {}, latch(ctx, herr)
	}
	if hint != n.c_hint {
		n.prop_changed = true
	}
	n.s_hint = hint
	committed_buf := committed_text(ctx, n)
	clear_wins := n.pending_act && !n.staged_new && !opts.disabled && !opts.hidden && len(committed_buf) > 0
	if clear_wins {
		n.ext_set = false
		if verr2 := pack_buffer(ctx, n, ""); verr2 != nil {
			return {}, verr2
		}
		res.cleared = true
		res.changed = true
	} else if !n.staged_new && n.pending_text {
		n.ext_set = false
		if verr2 := pack_buffer(ctx, n, committed_buf); verr2 != nil {
			return {}, verr2
		}
	} else if n.staged_new || value != committed_buf {
		n.ext_set = !n.staged_new
		if verr2 := pack_buffer(ctx, n, value); verr2 != nil {
			return {}, verr2
		}
	} else {
		n.ext_set = false
		if verr2 := pack_buffer(ctx, n, committed_buf); verr2 != nil {
			return {}, verr2
		}
	}
	res.value = staged_text(ctx, n)
	if n.pending_text && !clear_wins {
		res.changed = true
	}
	return res, nil
}

// search_hint_w_staged measures the trailing chip for measure.
search_hint_w_staged :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if len(staged_text(ctx, n)) > 0 {
		return scale_px(ctx, 24)
	}
	if len(n.s_hint) == 0 {
		return 0
	}
	style := staged_style(ctx, n, false)
	style.size_px = scale_px(ctx, 10)
	w, err := measure_w_cached(ctx, n.s_hint, style)
	if err != nil {
		return scale_px(ctx, 24)
	}
	return sat_add(max(0, w), scale_px(ctx, 14))
}

// measure_search_field sizes like a text field plus the adornment.
measure_search_field :: proc(ctx: ^Context, n: ^Node) -> Error {
	if err := measure_text_field_node(ctx, n); err != nil {
		return err
	}
	reserve := search_hint_w_staged(ctx, n)
	if reserve > 0 {
		n.pref_w = sat_add(n.pref_w, sat_add(scale_px(ctx, 6), reserve))
		n.min_w = sat_add(n.min_w, sat_add(scale_px(ctx, 6), reserve))
	}
	return nil
}

// search_right_w is the committed trailing reserve width.
search_right_w :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if len(committed_text(ctx, n)) > 0 {
		return scale_px(ctx, 24)
	}
	if len(n.c_hint) == 0 {
		return 0
	}
	style := committed_style(ctx, n, false)
	style.size_px = scale_px(ctx, 10)
	w, err := measure_w_cached(ctx, n.c_hint, style)
	if err != nil {
		return scale_px(ctx, 24)
	}
	return sat_add(max(0, w), scale_px(ctx, 14))
}

// search_clear_rect is the clear button rect (committed), or
// the zero rect while the field is empty.
search_clear_rect :: proc(ctx: ^Context, n: ^Node) -> (canvas.Rect, bool) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 || len(committed_text(ctx, n)) == 0 {
		return {}, false
	}
	side := min(scale_px(ctx, 20), rect.h)
	x := sat_add(sat_add(rect.x, rect.w), -sat_add(scale_px(ctx, 6), side))
	y := sat_add(rect.y, max(0, (rect.h - side) / 2))
	return {x, y, side, side}, true
}

// search_hint_rect is the hint chip rect (committed, empty only).
search_hint_rect :: proc(ctx: ^Context, n: ^Node) -> (canvas.Rect, bool) {
	rect := n.c_rect
	if rect.w <= 0 || rect.h <= 0 || len(n.c_hint) == 0 || len(committed_text(ctx, n)) > 0 {
		return {}, false
	}
	w := search_right_w(ctx, n)
	h := min(scale_px(ctx, 18), rect.h)
	x := sat_add(sat_add(rect.x, rect.w), -sat_add(scale_px(ctx, 6), w))
	y := sat_add(rect.y, max(0, (rect.h - h) / 2))
	return {x, y, w, h}, true
}