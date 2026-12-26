// Frame lifecycle: begin/build/end, node resolution, commit/rollback.
package ui

import "onaz:gfx/canvas"
import theme "onaz:ui/theme"

// frame_begin starts a build. surface wraps the host pixel buffer;
// viewport is in logical pixels, scale is permille (1000 = 1x).
// The surface is not touched until a successful commit paints it.
@(require_results)
frame_begin :: proc(ctx: ^Context, surface: canvas.Canvas, viewport_w: i32, viewport_h: i32, scale_permille: i32) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if ctx.in_frame || ctx.needs_ack {
		return Ui_Error.Frame_Order
	}
	if scale_permille <= 0 {
		return Ui_Error.Bad_Scale
	}
	if viewport_w <= 0 || viewport_h <= 0 {
		return Ui_Error.Bad_Input
	}
	if !theme_valid(ctx) {
		return Ui_Error.Bad_Theme
	}
	previous_scale := ctx.scale
	ctx.scale = scale_permille
	dw := scale_px(ctx, viewport_w)
	dh := scale_px(ctx, viewport_h)
	// The canvas rasterizer indexes rows with i32 offsets.
	span := i64(surface.stride) * i64(surface.height)
	if dw <= 0 || dh <= 0 || surface.width < dw || surface.height < dh ||
	   surface.stride < surface.width || span > i64(max(i32)) || span > i64(len(surface.pixels)) {
		ctx.scale = previous_scale
		return Ui_Error.Bad_Input
	}
	resized := !dmg_ready(ctx) || ctx.dmg_w != dw || ctx.dmg_h != dh
	if resized {
		ctx.damage = {}
		if derr := canvas.damage_init(&ctx.damage, ctx.dmg_store, dw, dh); derr != .None {
			return Ui_Error.Bad_Input
		}
		ctx.dmg_w, ctx.dmg_h = dw, dh
	}
	ctx.surface = surface
	ctx.frame_stamp += 1
	if ctx.frame_stamp == 0 {
		init_slab(ctx)
		ctx.focus_idx, ctx.capture_idx, ctx.hover_idx = -1, -1, -1
		hover_part_reset(ctx)
		ctx.frame_stamp = 1
	}
	ctx.stage_high = 0
	ctx.latched = nil
	ctx.in_frame = true
	if ctx.combo_panel_valid && rect_area(ctx.combo_panel_rect) {
		add_damage(ctx, ctx.combo_panel_rect)
	}
	root := &ctx.nodes[0]
	root.seen = ctx.frame_stamp
	root.s_first = -1
	root.s_last = -1
	root.s_next = -1
	root.s_parent = -1
	ctx.stack[0] = 0
	ctx.stack_len = 1
	for i in 0..<ctx.canvas_dmg_n {
		add_damage(ctx, ctx.canvas_dmg[i])
	}
	ctx.canvas_dmg_n = 0
	anim_sync(ctx)
	anim_damage_active(ctx)
	if resized || previous_scale != scale_permille {
		// Full repaint covers any old outline; prev device-px
		// bounds are meaningless at the new size/scale.
		ctx.prev_focus_valid = false
		add_damage(ctx, {0, 0, dw, dh})
	}
	if ctx.latched != nil {
		e := ctx.latched
		ctx.latched = nil
		return e
	}
	return nil
}

theme_valid :: proc(ctx: ^Context) -> bool {
	return ctx.theme != nil && theme.valid(ctx.theme)
}

// stack_parent returns the innermost open container index.
stack_parent :: proc(ctx: ^Context) -> i32 {
	return ctx.stack[ctx.stack_len - 1]
}

// claim_node links idx under parent in the staged tree (append order
// = call order = committed sibling order after commit).
claim_node :: proc(ctx: ^Context, idx: i32, parent: i32, kind: Kind) {
	n := &ctx.nodes[idx]
	n.seen = ctx.frame_stamp
	n.kind = kind
	n.s_parent = parent
	n.s_pad = -1
	n.s_gap = -1
	n.s_first = -1
	n.s_last = -1
	n.s_next = -1
	p := &ctx.nodes[parent]
	if p.s_first < 0 {
		p.s_first = idx
	} else {
		ctx.nodes[p.s_last].s_next = idx
	}
	p.s_last = idx
}

// resolve finds or creates the staged node for id under the current
// parent. Matching is by id path, not call order. First error wins.
resolve :: proc(ctx: ^Context, id: string, kind: Kind) -> (i32, Error) {
	if !ctx.in_frame {
		latch(ctx, Ui_Error.Frame_Order)
		return -1, ctx.latched
	}
	if len(id) == 0 {
		latch(ctx, Ui_Error.Bad_Id)
		return -1, ctx.latched
	}
	parent := stack_parent(ctx)
	lookup_prepare_parent(ctx, parent)
	// Unchanged-frame ordered fast path: while every claim this
	// parent made came from its cursor, no hash/probe/insert runs.
	// A duplicate cannot hide: all such claims are distinct
	// committed siblings (committed siblings have unique ids), and
	// the cursor only matches the next one in order. The first
	// miss (including "button a" then "label a" when only label a
	// is committed: button a misses by kind) builds the parent's
	// index from committed children plus already-claimed ones, and
	// from then on runs the duplicate check and hash lookup.
	if ctx.nodes[parent].lookup_flags & LOOKUP_CHILDREN == 0 {
		if c := lookup_try_scan(ctx, parent, id, kind); c >= 0 {
			ctx.nodes[parent].lookup_scan = ctx.nodes[c].c_next
			claim_node(ctx, c, parent, kind)
			packed, perr := pack_string(ctx, id)
			if perr != nil {
				latch(ctx, perr)
				return c, ctx.latched
			}
			ctx.nodes[c].s_id = packed
			return c, nil
		}
		lookup_index_children(ctx, parent)
	}
	id_hash := lookup_id_hash(id)
	// Already claimed this frame under this parent: duplicate.
	if lookup_find_staged(ctx, parent, id, id_hash) >= 0 {
		latch(ctx, Ui_Error.Duplicate_Id)
		return -1, ctx.latched
	}
	// Claim a committed child with this id and kind from the index.
	if c := lookup_find_committed(ctx, parent, id, kind, id_hash); c >= 0 {
		claim_node(ctx, c, parent, kind)
		packed, perr := pack_string(ctx, id)
		if perr != nil {
			latch(ctx, perr)
			return c, ctx.latched
		}
		ctx.nodes[c].s_id = packed
		return c, nil
	}
	idx := alloc_slot(ctx)
	if idx < 0 {
		latch(ctx, Ui_Error.Out_Of_Nodes)
		return -1, ctx.latched
	}
	n := &ctx.nodes[idx]
	n.used = true
	n.staged_new = true
	n.prop_changed = true
	claim_node(ctx, idx, parent, kind)
	packed, perr := pack_string(ctx, id)
	if perr != nil {
		latch(ctx, perr)
		return idx, ctx.latched
	}
	n.s_id = packed
	n.id_hash = id_hash
	lookup_insert(ctx, idx, parent)
	return idx, nil
}

// rollback_frame discards the staged build. Committed tree, rects,
// damage and the committed string half are unchanged; the surface
// was never painted. Pending actions stay pending.
rollback_frame :: proc(ctx: ^Context) {
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && n.staged_new && n.seen == ctx.frame_stamp {
			free_slot(ctx, i32(i))
		}
	}
	ctx.stage_high = 0
}

// commit_frame promotes staged state to committed, swaps string
// halves, sweeps unvisited nodes, unions damage, consumes pending
// actions, and repairs focus/capture into the survivors.
commit_frame :: proc(ctx: ^Context) {
	stamp := ctx.frame_stamp
	// Most frames have no open combo and no removed node, so the
	// passes for them run only when this pass has seen one.
	has_open_combo, has_removed := false, false
	for i in 0..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if !n.used {
			continue
		}
		if n.seen != stamp {
			has_removed = true
			continue
		}
		new_content_w := s_content_w(n, ctx)
		new_content_h := s_content_h(n, ctx)
		// A scrollbar depends on the content size alone. Other containers
		// look the same, and repainting them would cost the whole window.
		scrollbar_changed := n.kind == .Scroll_Area &&
			(n.content_w != new_content_w || n.content_h != new_content_h)
		if n.staged_new || n.prop_changed || n.c_rect != n.s_rect ||
		   n.c_clip != n.s_clip || scrollbar_changed {
			// Clip separately: the span between distant positions may exceed i32.
			add_damage(ctx, n.c_rect)
			add_damage(ctx, n.s_rect)
		}
		consume_pending(ctx, n)
		n.c_parent = n.s_parent
		n.c_first = n.s_first
		n.c_last = n.s_last
		n.c_next = n.s_next
		n.c_id = n.s_id
		n.c_text = n.s_text
		n.c_name = n.s_name
		n.c_ph = n.s_ph
		n.c_hint = n.s_hint
		n.c_value = n.s_value
		n.c_indet = n.s_indet
		n.c_prog_indet = n.s_prog_indet
		n.c_phase = n.s_phase
		n.c_password = n.s_password
		n.c_read_only = n.s_read_only
		n.c_invalid = n.s_invalid
		n.c_frac = n.s_frac
		n.c_min_val = n.s_min_val
		n.c_max_val = n.s_max_val
		n.c_step_val = n.s_step_val
		n.c_slider_val = n.s_slider_val
		n.c_vertical = n.s_vertical
		n.c_size = n.s_size
		n.c_disabled = n.s_disabled
		n.c_visible = n.s_visible
		n.c_primary = n.s_primary
		n.c_danger = n.s_danger
		n.c_ghost = n.s_ghost
		n.c_muted = n.s_muted
		n.c_rounding = n.s_rounding
		n.c_corners = n.s_corners
		n.c_bg = n.s_bg
		n.c_style = n.s_style
		n.c_bordered = n.s_bordered
		n.c_cols = n.s_cols
		n.c_gap_x = n.s_gap_x
		n.c_gap_y = n.s_gap_y
		n.c_active = n.s_active
		n.c_ratio = n.s_ratio
		n.c_min_first = n.s_min_first
		n.c_min_second = n.s_min_second
		n.c_icon = n.s_icon
		n.c_icon_ref = n.s_icon_ref
		n.c_img_pixels = n.s_img_pixels
		n.c_img_w = n.s_img_w
		n.c_img_h = n.s_img_h
		n.c_img_stride = n.s_img_stride
		n.c_img_fit = n.s_img_fit
		n.c_sample = n.s_sample
		n.c_img_opt_w = n.s_img_opt_w
		n.c_img_opt_h = n.s_img_opt_h
		n.c_user = n.s_user
		n.c_get_row = n.s_get_row
		n.c_get_cell = n.s_get_cell
		n.c_get_rich = n.s_get_rich
		n.c_table_cols = n.s_table_cols
		n.c_sel = n.s_sel
		n.c_min_second = n.s_min_second
		n.c_indet = n.s_indet
		n.c_grow = n.s_grow
		n.c_gap = n.s_gap
		n.c_pad = n.s_pad
		n.c_align = n.s_align
		n.c_rect = n.s_rect
		n.c_clip = n.s_clip
		n.content_w = new_content_w
		n.content_h = new_content_h
		n.edit_start = n.s_edit_start
		n.edit_len = n.s_edit_len
		if n.kind == .Text_Field || n.kind == .Text_Area || n.kind == .Search_Field || n.kind == .Number_Input || n.kind == .Combo_Box {
			n.edit_cap = n.s_edit_len
		}
		n.staged_new = false
		n.prop_changed = false
		n.ext_set = false
		if n.kind == .Combo_Box && n.c_value && !n.c_disabled {
			has_open_combo = true
		}
	}
	// Open combo panels live outside the field rect: damage
	// their (possibly flipped/moved) areas at the new rect.
	if has_open_combo {
		for i in 0..<len(ctx.nodes) {
			n := &ctx.nodes[i]
			if n.used && n.seen == stamp && n.kind == .Combo_Box && n.c_value && !n.c_disabled {
				add_damage(ctx, combo_dropdown_rect(ctx, n, combo_max_visible(n)))
			}
		}
	}
	if has_removed {
		for i in 1..<len(ctx.nodes) {
			n := &ctx.nodes[i]
			if n.used && n.seen != stamp {
				add_damage(ctx, n.c_rect) // repaint the swept node's area
				free_slot(ctx, i32(i))
			}
		}
	}
	ctx.pending_shortcut_set = false
	ctx.pending_shortcut = ""
	ctx.half_a = !ctx.half_a
	ctx.commit_high = ctx.stage_high
	ctx.stage_high = 0
	repair_interaction(ctx)
	damage_focus_bounds(ctx)
}

// damage_focus_bounds compares the current focus outline
// snapshot (validity, expanded outset rect, ancestor outline
// clip) with the previous commit's. Unchanged — the common
// stable-idle case — adds no damage at all. On any change
// (focus gained/lost/moved, node swept or disabled, layout or
// scroll moved the rect, clip-only change) it damages the
// actual old outset (ghost pixels repaint) and the actual new
// outset, then snapshots the new state. Theme colour swaps go
// through context_theme_changed's full damage and need no
// outline damage here. Runs inside commit_frame, after
// repair_interaction has settled focus, before paint_frame.
// Plain rects only — no node references are retained.
damage_focus_bounds :: proc(ctx: ^Context) {
	cur_valid := false
	cur_outset: canvas.Rect
	cur_clip: canvas.Rect
	if ctx.focus_idx >= 0 && node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		n := &ctx.nodes[ctx.focus_idx]
		if focusable_kind(n.kind) && n.c_visible && rect_area(n.c_rect) && focus_outline_visible(ctx, n) {
			cur_outset = focus_outset_rect(ctx, n.c_rect)
			cur_clip = ancestor_clip_of(ctx, ctx.focus_idx)
			cur_valid = true
		}
	}
	if cur_valid == ctx.prev_focus_valid &&
	   (!cur_valid || (cur_outset == ctx.prev_focus_outset && cur_clip == ctx.prev_focus_clip)) {
		return // unchanged outline: no damage, idle stays idle
	}
	if ctx.prev_focus_valid {
		add_damage(ctx, ctx.prev_focus_outset)
	}
	if cur_valid {
		add_damage(ctx, cur_outset)
	}
	ctx.prev_focus_outset = cur_outset
	ctx.prev_focus_clip = cur_clip
	ctx.prev_focus_valid = cur_valid
}

// s_content_w/h read staged content sizes computed by layout. They
// ride on min/pref fields of scroll nodes; see layout.odin.
s_content_w :: proc(n: ^Node, ctx: ^Context) -> i32 {
	return n.pref_w
}

s_content_h :: proc(n: ^Node, ctx: ^Context) -> i32 {
	if n.kind == .Text_Area {
		return ta_total_h_for(ctx, n, staged_text(ctx, n), n.s_value)
	}
	if n.kind == .List || n.kind == .Table || n.kind == .Tree_View {
		total := lt_rows_px(ctx, n.s_cols, n.s_min_first)
		if n.kind == .Table {
			total = sat_add(total, scale_px(ctx, LT_HEADER_H))
		}
		return total
	}
	return n.pref_h
}

// consume_pending clears dispatch-owned pendings at commit and
// clamps a text caret after an external set.
consume_pending :: proc(ctx: ^Context, n: ^Node) {
	n.pending_act = false
	n.pending_text = false
	n.pending_button = 0
	n.pending_clicks = 0
	n.pending_slider = false
	n.pending_tab_set = false
	n.pending_ratio = false
	n.pending_sort_set = false
	if n.kind == .List || n.kind == .Table {
		n.c_ratio = 0
		n.edit_start = 0 // pending cell click consumed (list_table_check.odin)
	}
	if n.kind == .Tree_View {
		n.edit_start = 0 // pending tree part consumed (tree_view.odin)
	}
	n.pending_col_set = false
	if n.ext_set && (is_text_edit_kind(n.kind) || n.kind == .Text_Area) {
		// Clamp against the staged (new) text: at commit the
		// halves have not swapped yet, so the committed view
		// would still read the old buffer.
		clamp_caret(ctx, n, staged_text(ctx, n))
	}
}

// frame_end lays out, commits, then paints. Returns committed=false
// (with the latched error) after a rollback, in which case the host
// must not present and no ack is due. committed=true consumes
// pending actions even when painting reported an error; the host
// must then present or cancel and call context_present_ack.
@(require_results)
frame_end :: proc(ctx: ^Context) -> (bool, Error) {
	if ctx == nil || !ctx.initialized {
		return false, Ui_Error.Bad_Config
	}
	if !ctx.in_frame {
		return false, Ui_Error.Frame_Order
	}
	if ctx.stack_len != 1 {
		latch(ctx, Ui_Error.Frame_Order)
	}
	if ctx.latched != nil {
		rollback_frame(ctx)
		ctx.in_frame = false
		e := ctx.latched
		ctx.latched = nil
		return false, e
	}
	if lerr := layout(ctx); lerr != nil {
		rollback_frame(ctx)
		ctx.in_frame = false
		return false, lerr
	}
	commit_frame(ctx)
	ctx.in_frame = false
	a11y_build(ctx)
	anim_sync(ctx)
	anim_damage_active(ctx)
	perr := paint_frame(ctx)
	return true, perr
}
