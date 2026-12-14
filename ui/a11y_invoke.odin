// Accessibility actions (U10): the override side table and
// the bridge entry point. A11y actions never poke widget
// internals directly: they land on the same pending slots
// real pointer/keyboard dispatch uses (pending_act with
// button/clicks 1/1, slider/tab/ratio/text pendings, the
// list/table selection and sort pendings), so the next
// committed build reports them provisionally exactly once,
// like a real press. Focus and scroll-into-view act at once
// through set_focus / reveal_focus, again like dispatch.
package ui

// a11y_stage_override records one widget build's explicit
// a11y_name / a11y_description / required (text kinds) into
// the side table. Called once per widget proc per frame;
// a no-op returning immediately while the snapshot is
// disabled (the only cost then). Staged values promote at
// the next successful commit (a11y_commit_overrides); a
// rolled-back frame leaves them stale by stamp. The strings
// are borrowed from the caller's opts and must stay valid
// until the snapshot built from them is consumed.
a11y_stage_override :: proc(ctx: ^Context, idx: i32, name: string, desc: string, required: bool) {
	if ctx == nil || !ctx.a11y_enabled || idx < 0 || int(idx) >= len(ctx.nodes) {
		return
	}
	gen := ctx.nodes[idx].generation
	for i in 0..<len(ctx.a11y_overrides) {
		e := &ctx.a11y_overrides[i]
		if e.used && e.index == idx {
			e.generation = gen
			e.stamp = ctx.frame_stamp
			e.s_name = name
			e.s_description = desc
			e.s_required = required
			return
		}
	}
	if len(name) == 0 && len(desc) == 0 && !required {
		return
	}
	for i in 0..<len(ctx.a11y_overrides) {
		e := &ctx.a11y_overrides[i]
		if !e.used {
			e.used = true
			e.index = idx
			e.generation = gen
			e.stamp = ctx.frame_stamp
			e.s_name = name
			e.s_description = desc
			e.s_required = required
			return
		}
	}
	ctx.a11y_overflow = true // override pool exhausted: host sized it too small
}

// a11y_find_entry returns the snapshot entry index for id.
a11y_find_entry :: proc(ctx: ^Context, id: A11y_Id) -> int {
	for i in 0..<ctx.a11y_n {
		if ctx.a11y_nodes[i].id == id {
			return i
		}
	}
	return -1
}

// a11y_round_i32 rounds a bridge numeric value to an index.
a11y_round_i32 :: proc(v: f32) -> i32 {
	if v >= 0 {
		return i32(v + 0.5)
	}
	return -i32(-v + 0.5)
}

// a11y_invoke dispatches one accessibility action on a
// snapshot id, like the corresponding real input: Press and
// Toggle stage the same pending activation a release-inside
// click or Enter/Space produces (next build reports it
// provisionally; adopt after commit); Set_Value stages the
// matching pending value (numeric for slider/stepper/
// split/list/table/tabs, replaced text for text kinds;
// text_value must be valid UTF-8); Expand toggles the menu
// bar item open/closed; Focus moves keyboard focus at once;
// Scroll_Into_View reveals the node in its scroll ancestors.
// Returns (true, nil) when the action was taken, (false,
// nil) when the action is not available on that node, and
// (false, Bad_Handle) for a stale/unknown id. Must be called
// between frames (not inside frame_begin..frame_end) while
// the snapshot is enabled; the pending lands on the next
// committed build exactly once, rolled-back frames keeping
// it pending like any dispatch.
@(require_results)
a11y_invoke :: proc(ctx: ^Context, id: A11y_Id, action: A11y_Action, text_value: string = "", num_value: f32 = 0) -> (bool, Error) {
	if ctx == nil || !ctx.initialized || !ctx.a11y_enabled {
		return false, Ui_Error.Bad_Config
	}
	if ctx.in_frame {
		return false, Ui_Error.Frame_Order
	}
	if id == 0 {
		return false, Ui_Error.Bad_Handle
	}
	ei := a11y_find_entry(ctx, id)
	if ei < 0 {
		return false, Ui_Error.Bad_Handle
	}
	entry := ctx.a11y_nodes[ei]
	if action not_in entry.actions {
		return false, nil
	}
	idx := a11y_id_index(id)
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return false, Ui_Error.Bad_Handle
	}
	n := &ctx.nodes[idx]
	if a11y_id_is_synthetic(id) {
		pe := a11y_find_entry(ctx, entry.parent)
		if pe < 0 || ctx.a11y_nodes[pe].handle.generation != n.generation {
			return false, Ui_Error.Bad_Handle
		}
		return a11y_invoke_synthetic(ctx, n, entry, action), nil
	}
	if !node_ok(ctx, idx, entry.handle.generation) {
		return false, Ui_Error.Bad_Handle
	}
	switch action {
	case .Focus:
		if !node_focusable_now(ctx, idx) {
			return false, nil
		}
		set_focus(ctx, idx)
		return true, nil
	case .Scroll_Into_View:
		reveal_focus(ctx, idx)
		return true, nil
	case .Expand:
		if n.kind == .Collapsing_Header {
			collapsing_press(ctx, n)
			return true, nil
		}
		if n.kind == .Combo_Box {
			combo_open_set(ctx, n, !n.c_value)
			return true, nil
		}
		if n.kind == .Tree_View {
			if n.c_active >= 0 {
				tree_toggle_request(ctx, n, n.c_active)
				return true, nil
			}
			return false, nil
		}
		return a11y_expand_menu_bar(ctx, n, n.c_active), nil
	case .Press, .Toggle:
		return a11y_press_node(ctx, n, action), nil
	case .Set_Value:
		return a11y_set_value(ctx, n, text_value, num_value), nil
	}
	return false, nil
}

// a11y_press_node stages an activation on a real node the
// way pointer release / Enter / Space do in dispatch.
a11y_press_node :: proc(ctx: ^Context, n: ^Node, action: A11y_Action) -> bool {
	_ = action
	if n.c_disabled || !n.c_visible {
		return false
	}
	switch n.kind {
	case .Collapsing_Header:
		collapsing_press(ctx, n)
		return true
	case .Combo_Box:
		combo_open_set(ctx, n, !n.c_value)
		return true
	case .Button, .Icon_Button, .Chip, .Checkbox, .Toggle, .Radio, .Select_Button, .Nav_Row, .Toggle_Switch, .File_Picker:
		if n.kind == .Button && n.c_value {
			return false // loading buttons swallow activation
		}
		set_pending_click(n, 1, 1)
		n.pending_act = true
		add_damage(ctx, n.c_rect)
		return true
	case .List, .Tree_View:
		set_pending_click(n, 1, 1)
		n.pending_act = true // activation of the selected row
		add_damage(ctx, n.c_rect)
		return true
	case .Canvas_View:
		cbs := canvas_cbs_of(n)
		if cbs == nil || cbs.event == nil {
			return false
		}
		cx := sat_add(n.c_rect.x, max(0, n.c_rect.w / 2))
		cy := sat_add(n.c_rect.y, max(0, n.c_rect.h / 2))
		canvas_deliver(ctx, a11y_node_index(ctx, n), canvas_ptr_ev(.Pointer_Down, cx, cy, 1, 1))
		canvas_deliver(ctx, a11y_node_index(ctx, n), canvas_ptr_ev(.Pointer_Up, cx, cy, 1, 1))
		return true
	case .Menu_Bar:
		return a11y_expand_menu_bar(ctx, n, n.c_active)
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Progress, .Text_Field, .Slider, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Tabs, .Segmented, .Split_Pane, .Image, .Center, .Stack, .Table, .Spinner, .Text_Area, .Settings_Card, .Settings_Row, .Stepper, .Search_Field, .Number_Input:
	}
	return false
}

// a11y_node_index finds a node pointer's slab index the same
// way text_undo.odin does (pointer arithmetic over the slab;
// the caller guarantees n points into ctx.nodes).
a11y_node_index :: proc(ctx: ^Context, n: ^Node) -> i32 {
	base := uintptr(rawptr(&ctx.nodes[0]))
	off := uintptr(rawptr(n)) - base
	if off % size_of(Node) != 0 {
		return -1
	}
	return i32(off / size_of(Node))
}

// a11y_expand_menu_bar toggles item idx open (or closed when
// already open), mirroring a title click in dispatch.
a11y_expand_menu_bar :: proc(ctx: ^Context, n: ^Node, idx: i32) -> bool {
	if n.kind != .Menu_Bar || n.c_disabled || tabs_count_committed(n) <= 0 {
		return false
	}
	target := clamp(idx, 0, tabs_count_committed(n) - 1)
	if menubar_open_committed(n) == target {
		menubar_set_open(ctx, n, -1)
	} else {
		n.c_active = target
		menubar_set_open(ctx, n, target)
	}
	add_damage(ctx, n.c_rect)
	return true
}

// a11y_set_value stages a bridge value on a real node.
a11y_set_value :: proc(ctx: ^Context, n: ^Node, text_value: string, num_value: f32) -> bool {
	if n.c_disabled || !n.c_visible {
		return false
	}
	switch n.kind {
	case .Slider:
		if !finite_f32(num_value) {
			return false
		}
		_ = slider_set_committed(ctx, n, num_value)
		return true
	case .Stepper:
		if !finite_f32(num_value) {
			return false
		}
		n.pending_tab = clamp(a11y_round_i32(num_value), n.c_cols, n.c_gap_x)
		n.pending_tab_set = true
		set_pending_click(n, 1, 1)
		add_damage(ctx, n.c_rect)
		return true
	case .Split_Pane:
		if !finite_f32(num_value) {
			return false
		}
		split_set_committed(ctx, n, num_value)
		return true
	case .List, .Table, .Tree_View:
		if n.c_cols <= 0 || !finite_f32(num_value) {
			return false
		}
		_ = lt_set_sel_committed(ctx, n, a11y_round_i32(num_value))
		return true
	case .Number_Input:
		if n.c_disabled || !finite_f32(num_value) {
			return false
		}
		return number_commit_value(ctx, n, clamp(num_value, n.c_min_val, n.c_max_val))
	case .Combo_Box:
		if n.c_read_only || !valid_utf8(text_value) {
			return false
		}
		n.anchor = 0
		n.caret = i32(n.edit_len)
		return edit_insert(ctx, n, text_value)
	case .Tabs, .Segmented:
		if n.c_cols <= 0 || !finite_f32(num_value) {
			return false
		}
		tabs_set_committed(ctx, n, a11y_round_i32(num_value))
		return true
	case .Text_Field, .Text_Area, .Search_Field:
		if n.c_read_only || !valid_utf8(text_value) {
			return false
		}
		// Replace-all through the real edit path: select the
		// whole buffer, then insert (pending_text lands on the
		// next build like typed input). Search_Field's clear
		// pending is left untouched; insert wins on value.
		n.anchor = 0
		n.caret = i32(n.edit_len)
		return edit_insert(ctx, n, text_value)
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Button, .Checkbox, .Progress, .Toggle, .Radio, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Icon_Button, .Image, .Center, .Stack, .Spinner, .File_Picker, .Canvas_View, .Menu_Bar, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch, .Settings_Card, .Settings_Row, .Collapsing_Header:
	}
	return false
}

// a11y_invoke_synthetic handles actions on composite items:
// tabs/segmented select (and take focus like a click),
// menu bar items open/close their menu, table headers
// toggle sort through the same pending sort dispatch uses.
a11y_invoke_synthetic :: proc(ctx: ^Context, n: ^Node, entry: A11y_Node, action: A11y_Action) -> bool {
	sub := entry.sub_index
	idx := a11y_id_index(entry.id)
	switch action {
	case .Focus:
		if !node_focusable_now(ctx, idx) {
			return false
		}
		set_focus(ctx, idx)
		return true
	case .Scroll_Into_View:
		reveal_focus(ctx, idx)
		return true
	case .Press:
		switch n.kind {
		case .Tabs, .Segmented:
			set_focus(ctx, idx)
			tabs_set_committed(ctx, n, sub)
			return true
		case .Menu_Bar:
			set_focus(ctx, idx)
			return a11y_expand_menu_bar(ctx, n, sub)
		case .Table:
			if entry.role == .Column_Header {
				lt_toggle_sort(ctx, n, sub)
				return true
			}
			if entry.role == .Row {
				set_focus(ctx, idx)
				_ = lt_set_sel_committed(ctx, n, sub)
				return true
			}
		case .List:
			if entry.role == .Row {
				set_focus(ctx, idx)
				_ = lt_set_sel_committed(ctx, n, sub)
				return true
			}
		case .Root, .Column, .Row, .Scroll_Area, .Label, .Button, .Checkbox, .Progress, .Text_Field, .Toggle, .Radio, .Slider, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Spinner, .File_Picker, .Text_Area, .Canvas_View, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch, .Settings_Card, .Settings_Row, .Stepper, .Search_Field, .Number_Input, .Combo_Box, .Tree_View, .Collapsing_Header:
		}
		return false
	case .Expand:
		if n.kind == .Menu_Bar {
			return a11y_expand_menu_bar(ctx, n, sub)
		}
		return false
	case .Toggle, .Set_Value:
		return false
	}
	return false
}
