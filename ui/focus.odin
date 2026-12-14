// Focus chain and interaction repair (ui-core.md section 6).
package ui

// focusable_kind reports whether a kind can hold keyboard focus.
// focusable_kind reports whether a kind can hold keyboard focus.
focusable_kind :: proc(kind: Kind) -> bool {
	switch kind {
	case .Button, .Checkbox, .Text_Field, .Text_Area, .Search_Field, .Stepper, .Scroll_Area, .Toggle, .Radio, .Slider, .Tabs, .Split_Pane, .Icon_Button, .List, .Table, .File_Picker, .Menu_Bar, .Canvas_View, .Chip, .Segmented, .Select_Button, .Nav_Row, .Toggle_Switch, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header:
		return true
	case .Root, .Column, .Row, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner, .Settings_Card, .Settings_Row:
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
	if n.kind == .Canvas_View && !n.c_value {
		return false // focusable only when the app opts in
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

// MODAL_MAX bounds the modal focus-trap stack (nested dialogs).
MODAL_MAX :: 8

// Modal_Frame is one trap level: the subtree root that owns
// Tab cycling and the focus to restore when it pops.
Modal_Frame :: struct {
	root_idx:  i32,
	root_gen:  u32,
	saved_idx: i32,
	saved_gen: u32,
}

// modal_root_idx returns the live trap root or -1.
modal_root_idx :: proc(ctx: ^Context) -> i32 {
	if ctx.modal_depth_n <= 0 {
		return -1
	}
	f := &ctx.modal_frames[ctx.modal_depth_n - 1]
	if !node_ok(ctx, f.root_idx, f.root_gen) {
		return -1
	}
	return f.root_idx
}

// in_modal_subtree reports whether idx is root or under it.
in_modal_subtree :: proc(ctx: ^Context, idx: i32, root: i32) -> bool {
	for p := idx; p >= 0; {
		if p == root {
			return true
		}
		if p == 0 {
			break
		}
		p = ctx.nodes[p].c_parent
	}
	return false
}

// first_focusable_in returns the first focusable node at or
// under root (preorder), or -1.
first_focusable_in :: proc(ctx: ^Context, root: i32) -> i32 {
	list: [dynamic]i32
	defer delete(list)
	collect_focusables(ctx, root, &list)
	if len(list) == 0 {
		return -1
	}
	return list[0]
}

// push_modal traps keyboard focus inside root's subtree: Tab
// and Shift+Tab cycle only there, pointer focus outside is
// redirected inside, and the current focus is saved. Focus
// moves to the subtree's first focusable widget (or -1 when it
// has none). Returns false on a stale root or a full stack.
push_modal :: proc(ctx: ^Context, root: Node_Handle) -> bool {
	if ctx == nil || !ctx.initialized || ctx.modal_depth_n >= MODAL_MAX {
		return false
	}
	root_idx := i32(root.index)
	if !node_ok(ctx, root_idx, root.generation) {
		return false
	}
	f := &ctx.modal_frames[ctx.modal_depth_n]
	f.root_idx, f.root_gen = root_idx, root.generation
	f.saved_idx, f.saved_gen = ctx.focus_idx, ctx.focus_gen
	ctx.modal_depth_n += 1
	set_focus(ctx, first_focusable_in(ctx, root_idx), ctx.focus_visible)
	return true
}

// pop_modal ends the newest trap and restores the focus saved
// by its push_modal (cleared when that widget is gone or no
// longer focusable). Returns false when no trap is active.
pop_modal :: proc(ctx: ^Context) -> bool {
	if ctx == nil || !ctx.initialized || ctx.modal_depth_n <= 0 {
		return false
	}
	ctx.modal_depth_n -= 1
	f := &ctx.modal_frames[ctx.modal_depth_n]
	if f.saved_idx >= 0 && node_ok(ctx, f.saved_idx, f.saved_gen) && node_focusable_now(ctx, f.saved_idx) {
		set_focus(ctx, f.saved_idx, ctx.focus_visible)
	} else {
		set_focus(ctx, -1)
	}
	return true
}

// focused_handle returns the focused node's handle, or the
// zero handle when nothing is focused. Hosts use it to watch
// modal push/pop focus moves (see push_modal).
focused_handle :: proc(ctx: ^Context) -> Node_Handle {
	if ctx == nil || !ctx.initialized || ctx.focus_idx < 0 ||
	   !node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		return {}
	}
	return handle_of(ctx, ctx.focus_idx)
}

// modal_depth reports the active trap nesting (0 = none).
modal_depth :: proc(ctx: ^Context) -> int {
	if ctx == nil || !ctx.initialized {
		return 0
	}
	return ctx.modal_depth_n
}

// focus_outline_visible reports whether the focused node paints
// its focus outline (:focus-visible): keyboard/a11y focus always
// shows the ring; pointer focus shows it only on text inputs.
focus_outline_visible :: proc(ctx: ^Context, n: ^Node) -> bool {
	if ctx == nil || n == nil {
		return false
	}
	return ctx.focus_visible || is_text_edit_kind(n.kind) || n.kind == .Text_Area
}

// set_focus moves focus, damaging old and new rects. While a
// modal trap is active, a target outside its subtree redirects
// to the subtree's first focusable (or -1), so focus can never
// escape through any dispatch path; -1 always lands. visible
// tracks :focus-visible (true for keyboard/a11y, false for pointer).
set_focus :: proc(ctx: ^Context, target: i32, visible := true) {
	idx := target
	if idx >= 0 && ctx.modal_depth_n > 0 {
		if root := modal_root_idx(ctx); root >= 0 && !in_modal_subtree(ctx, idx, root) {
			idx = first_focusable_in(ctx, root)
		}
	}
	want_vis := visible && idx >= 0
	old_idx, old_gen := ctx.focus_idx, ctx.focus_gen
	if old_idx == idx && (idx < 0 || old_gen == ctx.nodes[idx].generation) {
		if ctx.focus_visible != want_vis {
			ctx.focus_visible = want_vis
			if idx >= 0 {
				add_damage(ctx, ctx.nodes[idx].c_rect)
			}
		}
		return
	}
	if old_idx >= 0 && node_ok(ctx, old_idx, old_gen) {
		old := &ctx.nodes[old_idx]
		ime_cancel_for(ctx, old)
		if is_text_edit_kind(old.kind) || old.kind == .Text_Area {
			// Focus loss clears any text selection.
			old.anchor = old.caret
		}
		add_damage(ctx, old.c_rect)
	}
	ctx.focus_idx = idx
	ctx.focus_visible = want_vis
	if idx >= 0 {
		ctx.focus_gen = ctx.nodes[idx].generation
		add_damage(ctx, ctx.nodes[idx].c_rect)
		reveal_focus(ctx, idx)
	} else {
		ctx.focus_gen = 0
	}
	if old_idx >= 0 && old_idx != idx && node_ok(ctx, old_idx, old_gen) && ctx.nodes[old_idx].kind == .Canvas_View {
		o := &ctx.nodes[old_idx]
		canvas_deliver(ctx, old_idx, canvas_ptr_ev(.Focus_Lost, o.c_rect.x, o.c_rect.y, 0, 0))
	}
	if idx >= 0 && idx != old_idx {
		canvas_deliver(ctx, idx, canvas_ptr_ev(.Focus_Gained, ctx.nodes[idx].c_rect.x, ctx.nodes[idx].c_rect.y, 0, 0))
	}
}

// reveal_focus scrolls scroll ancestors so idx becomes visible.
reveal_focus :: proc(ctx: ^Context, idx: i32) {
	for p := ctx.nodes[idx].c_parent; p > 0; p = ctx.nodes[p].c_parent {
		anc := &ctx.nodes[p]
		if anc.kind != .Scroll_Area {
			continue
		}
		anim_scroll_cancel(ctx, anc)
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
// Under a modal trap the cycle is restricted to the trap
// subtree; focus sitting outside it enters at the near end.
move_focus :: proc(ctx: ^Context, dir: i32) -> bool {
	list: [dynamic]i32
	defer delete(list)
	root := modal_root_idx(ctx)
	collect_focusables(ctx, root if root >= 0 else 0, &list)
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
			if old >= 0 && int(old) < len(ctx.nodes) && ctx.nodes[old].used && is_text_edit_kind(ctx.nodes[old].kind) || ctx.nodes[old].kind == .Text_Area {
				ctx.nodes[old].anchor = ctx.nodes[old].caret
			}
			ctx.focus_idx = -1
			ctx.focus_gen = 0
			if old >= 0 && int(old) < len(ctx.nodes) && ctx.nodes[old].used {
				add_damage(ctx, ctx.nodes[old].c_rect)
			}
			if nxt := first_focusable(ctx); nxt >= 0 {
				set_focus(ctx, nxt, ctx.focus_visible)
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
	// Modal traps whose root was swept drop here, restoring
	// the saved focus exactly like pop_modal; a live trap then
	// clamps any focus the global repair above picked outside
	// its subtree back inside (set_focus also redirects).
	for ctx.modal_depth_n > 0 {
		f := &ctx.modal_frames[ctx.modal_depth_n - 1]
		if node_ok(ctx, f.root_idx, f.root_gen) {
			break
		}
		ctx.modal_depth_n -= 1
		if f.saved_idx >= 0 && node_ok(ctx, f.saved_idx, f.saved_gen) && node_focusable_now(ctx, f.saved_idx) {
			set_focus(ctx, f.saved_idx)
		} else {
			set_focus(ctx, -1)
		}
	}
	if ctx.modal_depth_n > 0 && ctx.focus_idx >= 0 && node_ok(ctx, ctx.focus_idx, ctx.focus_gen) {
		if root := modal_root_idx(ctx); root >= 0 && !in_modal_subtree(ctx, ctx.focus_idx, root) {
			set_focus(ctx, first_focusable_in(ctx, root))
		}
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

// on_cancel handles a lost grab / pointer leave: capture and
// hover end at once and no pointer position is trusted until the
// next Pointer_* event re-tracks it (re-entry). Without this, a
// leave during capture left hover (and the cursor) on the pressed
// node, and the next commit re-hit the stale position. It is not
// a synthesised release: it never activates.
on_cancel :: proc(ctx: ^Context) {
	clear_capture(ctx)
	set_hover(ctx, -1)
	ctx.ptr_valid = false
}
