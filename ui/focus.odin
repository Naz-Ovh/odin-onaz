// Focus chain and interaction repair (ui-core.md section 6).
package ui

// focusable_kind reports whether a kind can hold keyboard focus.
focusable_kind :: proc(kind: Kind) -> bool {
	switch kind {
	case .Button, .Checkbox, .Text_Field, .Text_Area, .Scroll_Area, .Toggle, .Radio, .Slider, .Tabs, .Split_Pane, .Icon_Button, .List, .Table, .File_Picker:
		return true
	case .Root, .Column, .Row, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner:
		return false
	}
	return false
}

// node_focusableNow checks committed focusability (no layout state).
node_focusable_now :: proc(ctx: ^Context, idx: i32) -> bool {
	if idx <= 0 || int(idx) >= len(ctx.nodes) {
		return false
	}
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new || !n.c_visible || n.c_disabled {
		return false
	}
	if !focusable_kind(n.kind) {
		return false
	}
	return rect_area(rect_inter(n.c_rect, n.c_clip))
}

// collect_focusables appends focusable committed nodes in preorder.
collect_focusables :: proc(ctx: ^Context, idx: i32, list: ^[dynamic]i32) {
	n := &ctx.nodes[idx]
	if idx != 0 && !n.c_visible {
		return
	}
	if node_focusable_now(ctx, idx) {
		append(list, idx)
	}
	for c := n.c_first; c >= 0; c = ctx.nodes[c].c_next {
		collect_focusables(ctx, c, list)
	}
}

// first_focusable returns the first focusable node or -1.
first_focusable :: proc(ctx: ^Context) -> i32 {
	list: [dynamic]i32
	defer delete(list)
	collect_focusables(ctx, 0, &list)
	if len(list) == 0 {
		return -1
	}
	return list[0]
}

// set_focus moves focus, damaging old and new rects.
set_focus :: proc(ctx: ^Context, idx: i32) {
	old_idx, old_gen := ctx.focus_idx, ctx.focus_gen
	if old_idx == idx && (idx < 0 || old_gen == ctx.nodes[idx].generation) {
		return
	}
	if old_idx >= 0 && node_ok(ctx, old_idx, old_gen) {
		old := &ctx.nodes[old_idx]
		if old.kind == .Text_Field || old.kind == .Text_Area {
			// Focus loss clears any text selection.
			old.anchor = old.caret
		}
		add_damage(ctx, old.c_rect)
	}
	ctx.focus_idx = idx
	if idx >= 0 {
		ctx.focus_gen = ctx.nodes[idx].generation
		add_damage(ctx, ctx.nodes[idx].c_rect)
		reveal_focus(ctx, idx)
	} else {
		ctx.focus_gen = 0
	}
}

// reveal_focus scrolls scroll ancestors so idx becomes visible.
reveal_focus :: proc(ctx: ^Context, idx: i32) {
	for p := ctx.nodes[idx].c_parent; p > 0; p = ctx.nodes[p].c_parent {
		anc := &ctx.nodes[p]
		if anc.kind != .Scroll_Area {
			continue
		}
		vp := anc.c_rect
		ch := ctx.nodes[idx].c_rect
		if ch.y < vp.y {
			anc.scroll_y -= vp.y - ch.y
		} else if ch.y + ch.h > vp.y + vp.h {
			anc.scroll_y += (ch.y + ch.h) - (vp.y + vp.h)
		}
		anc.scroll_y = clamp(anc.scroll_y, 0, max(0, anc.content_h - vp.h))
		add_damage(ctx, vp)
	}
}

// move_focus advances Tab (dir=+1) or Shift+Tab (dir=-1), wrapping.
move_focus :: proc(ctx: ^Context, dir: i32) -> bool {
	list: [dynamic]i32
	defer delete(list)
	collect_focusables(ctx, 0, &list)
	if len(list) == 0 {
		return false
	}
	pos: i32 = -1
	if ctx.focus_idx >= 0 && node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		for v, i in list {
			if v == ctx.focus_idx {
				pos = i32(i)
				break
			}
		}
	}
	next: i32
	if pos < 0 {
		next = 0 if dir > 0 else i32(len(list) - 1)
	} else {
		next = (pos + dir) %% i32(len(list))
		if next < 0 {
			next += i32(len(list))
		}
	}
	set_focus(ctx, list[next])
	return true
}

// repair_interaction runs at commit: focus/capture that pointed at
// swept or newly-unfocusable nodes are repaired deterministically,
// then hover is recomputed under the stationary pointer.
repair_interaction :: proc(ctx: ^Context) {
	if ctx.focus_idx >= 0 {
		if !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) || !node_focusable_now(ctx, ctx.focus_idx) {
			old := ctx.focus_idx
			if old >= 0 && int(old) < len(ctx.nodes) && ctx.nodes[old].used && ctx.nodes[old].kind == .Text_Field || ctx.nodes[old].kind == .Text_Area {
				ctx.nodes[old].anchor = ctx.nodes[old].caret
			}
			ctx.focus_idx = -1
			ctx.focus_gen = 0
			if old >= 0 && int(old) < len(ctx.nodes) && ctx.nodes[old].used {
				add_damage(ctx, ctx.nodes[old].c_rect)
			}
			if nxt := first_focusable(ctx); nxt >= 0 {
				set_focus(ctx, nxt)
			}
		}
	}
	if ctx.capture_idx >= 0 && !node_ok(ctx, ctx.capture_idx, ctx.capture_gen) {
		ctx.capture_idx = -1
		ctx.capture_gen = 0
		ctx.cap_thumb = false
	}
	if ctx.hover_idx >= 0 && !node_ok(ctx, ctx.hover_idx, ctx.hover_gen) {
		ctx.hover_idx = -1
		ctx.hover_gen = 0
	}
	// While an eligible capture holds the pointer, hover stays
	// frozen on the capturer (captured moves never re-hover);
	// the release re-hovers. Cursor follows the capture too.
	if ctx.ptr_valid && capture_node(ctx) < 0 {
		refresh_hover(ctx)
	}
}

// refresh_hover recomputes the hovered committed node at the pointer.
refresh_hover :: proc(ctx: ^Context) {
	hit := hit_test(ctx, 0, ctx.ptr_x, ctx.ptr_y)
	set_hover(ctx, hit)
}

// set_hover updates hover flags and damages transitions. A move
// that stays on the same live node is not a transition: no damage
// is re-added for the node (or on every commit's hover refresh).
set_hover :: proc(ctx: ^Context, idx: i32) {
	if idx == ctx.hover_idx && idx >= 0 && node_ok(ctx, idx, ctx.hover_gen) {
		ctx.nodes[idx].hovered = true
		return
	}
	if ctx.hover_idx >= 0 && node_ok(ctx, ctx.hover_idx, ctx.hover_gen) && ctx.hover_idx != idx {
		ctx.nodes[ctx.hover_idx].hovered = false
		add_damage(ctx, ctx.nodes[ctx.hover_idx].c_rect)
	}
	ctx.hover_idx = idx
	ctx.hover_gen = 0
	if idx >= 0 {
		ctx.hover_gen = ctx.nodes[idx].generation
		ctx.nodes[idx].hovered = true
		add_damage(ctx, ctx.nodes[idx].c_rect)
	}
}
