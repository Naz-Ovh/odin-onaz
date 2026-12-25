// Focus chain and interaction repair (ui-core.md section 6).
package ui

import "onaz:gfx/canvas"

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
		hover_part_reset(ctx)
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

// Hover_Part_Kind names the pointer-facing piece of a node whose
// paint reads hover; Whole is the node rectangle itself.
Hover_Part_Kind :: enum u8 {
	None,
	Whole,
	Row,
	Tab,
	Segment,
	Split_Divider,
	Stepper_Dec,
	Stepper_Inc,
	Search_Clear,
	Header_Strip,
	File_Browse,
}

// Hover_Part is the answer of hover_part_at: the part identity and
// the exact rectangle that paints differently for it.
Hover_Part :: struct {
	kind:  Hover_Part_Kind,
	index: i32,
	rect:  canvas.Rect,
}

// hover_visible_rect clips a part rect to the node's own visible
// rect/clip so damage stays inside the node like the painter clip.
@(require_results)
hover_visible_rect :: proc(n: ^Node, r: canvas.Rect) -> canvas.Rect {
	return rect_inter(r, rect_inter(n.c_rect, n.c_clip))
}

// hover_part_at is the single answer to which part of node idx the
// pointer at (x, y) is on, and that part's paint rectangle. Paint
// and damage both go through this classification (painters through
// hover_part_is on the stored answer).
@(require_results)
hover_part_at :: proc(ctx: ^Context, idx: i32, x: i32, y: i32) -> Hover_Part {
	if ctx == nil || idx < 0 || int(idx) >= len(ctx.nodes) {
		return {}
	}
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new || !n.c_visible || n.c_disabled {
		return {}
	}
	switch n.kind {
	case .Button, .Toggle, .Toggle_Switch, .Radio, .Slider, .Icon_Button,
	     .Chip, .Select_Button, .Nav_Row:
		if rect_area(n.c_rect) {
			return {kind = .Whole, rect = n.c_rect}
		}
		return {}
	case .List, .Table, .Tree_View:
		row := lt_row_at(ctx, n, x, y)
		if row >= 0 && row != n.c_active { // selected row paints selection, not hover
			r := hover_visible_rect(n, lt_row_rect(ctx, n, row))
			if rect_area(r) {
				return {kind = .Row, index = row, rect = r}
			}
		}
		return {}
	case .Tabs:
		count := tabs_count_committed(n)
		active := clamp(n.c_active, 0, max(0, count - 1))
		for i: i32 = 0; i < count; i += 1 {
			seg, ok := tabs_seg_rect(ctx, n, i)
			if !ok || !rect_contains(seg, x, y) {
				continue
			}
			if i == active { // active tab paints its own fill, not hover
				return {}
			}
			r := hover_visible_rect(n, seg)
			if rect_area(r) {
				return {kind = .Tab, index = i, rect = r}
			}
		}
		return {}
	case .Segmented:
		count := tabs_count_committed(n)
		for i: i32 = 0; i < count; i += 1 {
			seg, ok := segm_seg_rect(ctx, n, i)
			if !ok || !rect_contains(seg, x, y) {
				continue
			}
			if i == n.c_active { // active segment paints raised, not hover
				return {}
			}
			r := hover_visible_rect(n, seg)
			if rect_area(r) {
				return {kind = .Segment, index = i, rect = r}
			}
		}
		return {}
	case .Split_Pane:
		div := split_divider_rect(ctx, n)
		if rect_area(div) && rect_contains(div, x, y) {
			r := hover_visible_rect(n, div)
			if rect_area(r) {
				return {kind = .Split_Divider, rect = r}
			}
		}
		return {}
	case .Stepper:
		dec, inc := stepper_zones(ctx, n)
		if rect_area(dec) && rect_contains(dec, x, y) {
			return {kind = .Stepper_Dec, rect = hover_visible_rect(n, dec)}
		}
		if rect_area(inc) && rect_contains(inc, x, y) {
			return {kind = .Stepper_Inc, rect = hover_visible_rect(n, inc)}
		}
		return {}
	case .Search_Field:
		if crect, ok := search_clear_rect(ctx, n); ok && rect_area(crect) && rect_contains(crect, x, y) {
			r := hover_visible_rect(n, crect)
			if rect_area(r) {
				return {kind = .Search_Clear, rect = r}
			}
		}
		return {}
	case .Collapsing_Header:
		strip := collapsing_header_strip(ctx, n)
		if rect_area(strip) && rect_contains(strip, x, y) {
			r := hover_visible_rect(n, strip)
			if rect_area(r) {
				return {kind = .Header_Strip, rect = r}
			}
		}
		return {}
	case .File_Picker:
		browse := fp_browse_rect(ctx, n)
		if rect_area(browse) && rect_contains(browse, x, y) {
			r := hover_visible_rect(n, browse)
			if rect_area(r) {
				return {kind = .File_Browse, rect = r}
			}
		}
		return {}
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Checkbox, .Progress,
	     .Text_Field, .Separator, .Spacer, .Button_Group, .Container, .Card,
	     .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner, .Text_Area,
	     .Canvas_View, .Menu_Bar, .Settings_Card, .Settings_Row,
	     .Number_Input, .Combo_Box:
		return {}
	}
	return {}
}

// hover_part_is is what painters ask: the stored part for n matches
// the piece being painted, so paint and damage can never disagree.
@(require_results)
hover_part_is :: proc(ctx: ^Context, n: ^Node, kind: Hover_Part_Kind, index: i32 = 0) -> bool {
	return n.hovered && ctx.hover_part_kind == kind && ctx.hover_part_index == index
}

// hover_part_store records the stored part in the Context.
hover_part_store :: proc(ctx: ^Context, part: Hover_Part) {
	ctx.hover_part_kind = part.kind
	ctx.hover_part_index = part.index
	ctx.hover_part_rect = part.rect
}

// hover_part_reset clears hover part state (frame wrap/removed node).
hover_part_reset :: proc(ctx: ^Context) {
	ctx.hover_part_kind = .None
	ctx.hover_part_index = 0
	ctx.hover_part_rect = {}
}

// hover_focus_band_kind reports kinds whose focus outline band is
// coloured from widget_bg, which itself reads hover.
@(require_results)
hover_focus_band_kind :: proc(kind: Kind) -> bool {
	switch kind {
	case .Button, .Icon_Button, .Chip, .Select_Button, .Nav_Row:
		return true
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Checkbox, .Progress,
	     .Text_Field, .Toggle, .Radio, .Slider, .Separator, .Spacer,
	     .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs,
	     .Split_Pane, .Image, .Center, .Stack, .List, .Table, .Spinner,
	     .File_Picker, .Text_Area, .Canvas_View, .Menu_Bar, .Segmented,
	     .Toggle_Switch, .Settings_Card, .Settings_Row, .Stepper,
	     .Search_Field, .Number_Input, .Combo_Box, .Tree_View,
	     .Collapsing_Header:
		return false
	}
	return false
}

// hover_part_damage adds just one part's damage, plus the focus
// outset when that part's hover also feeds the focus band colour.
hover_part_damage :: proc(ctx: ^Context, idx: i32, part: Hover_Part) {
	if part.kind == .None || !rect_area(part.rect) {
		return
	}
	add_damage(ctx, part.rect)
	if part.kind != .Whole || idx < 0 || int(idx) >= len(ctx.nodes) {
		return
	}
	n := &ctx.nodes[idx]
	if idx == ctx.focus_idx && n.generation == ctx.focus_gen && focusable_kind(n.kind) &&
	   n.c_visible && focus_outline_visible(ctx, n) && hover_focus_band_kind(n.kind) {
		add_damage(ctx, focus_outset_rect(ctx, part.rect))
	}
}

// set_hover updates hover flags and damages only the old and new
// hovered parts. A move inside the same part is not a transition; a
// commit refresh with a stationary pointer still notices a part or
// rect changed by scroll/layout/data (stored old rect -> new rect).
set_hover :: proc(ctx: ^Context, idx: i32) {
	old_idx := ctx.hover_idx
	old_gen := ctx.hover_gen
	old_part := Hover_Part{
		kind  = ctx.hover_part_kind,
		index = ctx.hover_part_index,
		rect  = ctx.hover_part_rect,
	}
	same_node := idx == old_idx && idx >= 0 && node_ok(ctx, idx, old_gen)
	new_part: Hover_Part
	if idx >= 0 && int(idx) < len(ctx.nodes) && ctx.nodes[idx].used && !ctx.nodes[idx].staged_new {
		new_part = hover_part_at(ctx, idx, ctx.ptr_x, ctx.ptr_y)
	}
	if same_node {
		n := &ctx.nodes[idx]
		n.hovered = true
		if new_part.kind == old_part.kind && new_part.index == old_part.index &&
		   new_part.rect == old_part.rect {
			return
		}
		if old_part.kind != .None {
			hover_part_damage(ctx, idx, old_part)
		}
		if new_part.kind != .None {
			hover_part_damage(ctx, idx, new_part)
		}
		hover_part_store(ctx, new_part)
		return
	}
	if old_idx >= 0 && node_ok(ctx, old_idx, old_gen) {
		n := &ctx.nodes[old_idx]
		n.hovered = false
		if old_part.kind != .None {
			hover_part_damage(ctx, old_idx, old_part)
		}
	}
	ctx.hover_idx = idx
	ctx.hover_gen = 0
	if idx >= 0 {
		if int(idx) < len(ctx.nodes) && ctx.nodes[idx].used && !ctx.nodes[idx].staged_new {
			ctx.hover_gen = ctx.nodes[idx].generation
			n := &ctx.nodes[idx]
			n.hovered = true
			if new_part.kind != .None {
				hover_part_damage(ctx, idx, new_part)
			}
		}
	}
	hover_part_store(ctx, new_part)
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
