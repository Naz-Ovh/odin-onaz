// Accessibility snapshot (U10): after every committed frame,
// the retained tree is flattened into a caller-owned pool of
// A11y_Node entries that OS bridges (M3: UI Automation /
// AT-SPI / NSAccessibility) can read without knowing widget
// internals. Per node: a stable id, parent/children linkage
// (preorder entries; parent id plus child_count), role,
// accessible name and description, value, state and action
// bits, and device-pixel bounds. A per-frame change list
// (added/removed/changed ids plus focus movement) lets
// bridges raise events without diffing the whole tree.
//
// Opt-in and zero-cost when off: Config.a11y_enabled defaults
// false and every existing host is untouched (a11y_build and
// a11y_stage_override return on that one flag). When enabled
// all storage is caller-provided via Config (a11y_nodes /
// a11y_prev / a11y_changes / a11y_overrides, sized like the
// PF2/U12 side pools); the core never allocates. Node is
// unchanged (1088 bytes): everything is computed from
// committed fields at commit time (a11y_map.odin) or held in
// the override side table (a11y_invoke.odin).
//
// Strings in entries borrow the committed string half (or the
// caller's override strings / table column titles): they are
// valid until the next frame_begin overwrites that half, the
// same lifetime as every other committed ui string. Bridges
// must finish reading (or copy) before the next frame.
//
// Composite widgets with item structure (tabs, segmented,
// menu bar titles, table column headers) additionally emit
// synthetic child entries whose ids encode parent index plus
// item index (see a11y_synthetic_id). Visible list/table
// rows and cells are materialized too (a11y_lt.odin): the
// row callbacks run at commit over the visible range only,
// so a screen reader can read the current page of rows. The
// list/table node itself carries the selection index as its
// numeric value when a row is selected.
package ui

import "onaz:gfx/canvas"

// A11y_Id is a stable snapshot id. Real nodes encode slab
// index in the low 32 bits and generation in the high 32, so
// an id survives frames exactly while its widget lives and
// never collides with a reused slot. Synthetic item entries
// set the top bit and pack parent index, the low 16 bits of
// the parent generation, and the item index. Zero is invalid.
A11y_Id :: u64

// A11y_Role is the bridge-facing role vocabulary.
A11y_Role :: enum {
	None,
	Window,
	Group,
	Button,
	Checkbox,
	Switch,
	Radio,
	Text_Field,
	Text_Area,
	Label,
	Link,
	List,
	List_Item,
	Table,
	Row,
	Cell,
	Column_Header,
	Tab_List,
	Tab,
	Menu,
	Menu_Item,
	Slider,
	Spin_Button,
	Progress_Bar,
	Combo_Box,
	Dialog,
	Tooltip,
	Scroll_Area,
	Image,
	Separator,
	Tree,
	Tree_Item,
}

// A11y_State is one state-estimate bit. .Expanded absent on an
// expandable role (menu, menu item) means collapsed.
A11y_State :: enum {
	Focused,
	Focusable,
	Disabled,
	Checked,
	Mixed,
	Selected,
	Expanded,
	Pressed,
	Read_Only,
	Required,
	Invalid,
	Modal,
	Hidden,
	Indeterminate,
}

A11y_States :: bit_set[A11y_State; u16]

// A11y_Action is one invocable action (see a11y_invoke).
A11y_Action :: enum {
	Press,
	Toggle,
	Focus,
	Set_Value,
	Expand,
	Scroll_Into_View,
}

A11y_Actions :: bit_set[A11y_Action; u16]

// A11y_Node is one snapshot entry. Entries are in preorder;
// a bridge builds the tree from parent ids (children appear
// in order after their parent, subtrees contiguous).
A11y_Node :: struct {
	id:             A11y_Id,
	parent:         A11y_Id,
	child_count:    i32, // direct children (real + synthetic)
	kind:           Kind, // originating widget kind
	sub_index:      i32, // -1 real node; >= 0 synthetic item index
	role:           A11y_Role,
	widget_id:      string, // widget id (c_id); parent id for synthetic items
	name:           string,
	description:    string,
	value_text:     string,
	value_num:      f32,
	min_val:        f32,
	max_val:        f32,
	step_val:       f32,
	has_value_text: bool,
	has_value_num:  bool,
	indeterminate:  bool,
	states:         A11y_States,
	actions:        A11y_Actions,
	bounds:         canvas.Rect, // device px
	handle:         Node_Handle, // zero for synthetic items
}

// A11y_Change_Kind classifies one per-frame change entry.
A11y_Change_Kind :: enum {
	Added,
	Removed,
	Changed,
}

// A11y_Change is one entry of the per-frame change list.
A11y_Change :: struct {
	kind:   A11y_Change_Kind,
	id:     A11y_Id,
	parent: A11y_Id,
}

// A11y_Changes is the change list of the latest committed
// frame: added and changed ids in new preorder, then removed
// ids in previous preorder, plus the focus movement. entries
// is valid until the next committed frame rebuilds it.
A11y_Changes :: struct {
	entries:       []A11y_Change,
	focus_changed: bool,
	prev_focus:    A11y_Id,
	focus:         A11y_Id,
	overflow:      bool, // snapshot or change pool was too small
}

// A11y_Override is one side-table entry: the explicit
// a11y_name / a11y_description / required staged by a widget
// build (opts.a11y_*), committed at a successful frame_end
// like every other staged prop. Keyed by slab index plus
// generation, so a reused slot never inherits a stale
// override. Zeroed by context_init/context_reset.
A11y_Override :: struct {
	used:        bool,
	index:       i32,
	generation:  u32,
	stamp:       u32, // frame stamp of the latest staging
	name:        string,
	description: string,
	required:    bool,
	s_name:        string,
	s_description: string,
	s_required:    bool,
}

// a11y_encode packs a live node identity into an A11y_Id.
a11y_encode :: proc(idx: i32, gen: u32) -> A11y_Id {
	if idx < 0 || gen == 0 {
		return 0
	}
	return A11y_Id(u64(u32(idx)) | u64(gen) << 32)
}

// a11y_synthetic_id packs a composite item id under parent.
a11y_synthetic_id :: proc(parent: A11y_Id, sub: i32) -> A11y_Id {
	pidx := u32(parent & 0xffffffff)
	pgen := u32(parent >> 32)
	return A11y_Id(u64(1) << 63 | u64(pidx) << 32 | u64(pgen & 0xffff) << 16 | u64(u32(sub) & 0xffff))
}

a11y_id_index :: proc(id: A11y_Id) -> i32 {
	if a11y_id_is_synthetic(id) {
		return i32(u32(id >> 32) & 0x7fffffff)
	}
	return i32(u32(id & 0xffffffff))
}

a11y_id_generation :: proc(id: A11y_Id) -> u32 {
	return u32(id >> 32)
}

a11y_id_is_synthetic :: proc(id: A11y_Id) -> bool {
	return (id >> 63) == 1
}

a11y_id_sub :: proc(id: A11y_Id) -> i32 {
	return i32(u32(id & 0xffff))
}

// a11y_reserved_id mints synthetic ids in the reserved
// sibling-package namespace (tag 1 = onaz:ui/overlay,
// tag 2 = onaz:ui/dialog): bit 63 set like other synthetic
// ids (so they can never collide with real node ids), tag
// in bits 32..47, sub in the low 20 bits. Sibling packages
// build their entries with this and bridges merge the lists.
a11y_reserved_id :: proc(tag: u32, sub: i32) -> A11y_Id {
	return A11y_Id(u64(1) << 63 | u64(tag & 0xffff) << 32 | u64(u32(sub) & 0xfffff))
}

// a11y_enabled reports whether the snapshot is opted in.
a11y_enabled :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.initialized && ctx.a11y_enabled
}


// a11y_id_of_handle returns the snapshot id of a live
// committed node, or 0 for a stale/zero handle or when the
// snapshot is disabled (ids are only minted while enabled
// snapshots run; the encoding itself is deterministic).
a11y_id_of_handle :: proc(ctx: ^Context, h: Node_Handle) -> A11y_Id {
	if ctx == nil || !ctx.initialized {
		return 0
	}
	idx := i32(h.index)
	if !node_ok(ctx, idx, h.generation) {
		return 0
	}
	return a11y_encode(idx, h.generation)
}

// a11y_snapshot returns the latest committed snapshot in
// preorder, or nil while disabled/uninitialised/before the
// first committed frame. Valid until the next committed
// frame (strings until the next frame_begin; see file doc).
a11y_snapshot :: proc(ctx: ^Context) -> []A11y_Node {
	if !a11y_enabled(ctx) {
		return nil
	}
	return ctx.a11y_nodes[:ctx.a11y_n]
}

// a11y_find returns the snapshot entry for id.
a11y_find :: proc(ctx: ^Context, id: A11y_Id) -> (A11y_Node, bool) {
	if !a11y_enabled(ctx) || id == 0 {
		return {}, false
	}
	for i in 0..<ctx.a11y_n {
		if ctx.a11y_nodes[i].id == id {
			return ctx.a11y_nodes[i], true
		}
	}
	return {}, false
}

// a11y_change_list returns the latest frame's change list.
a11y_change_list :: proc(ctx: ^Context) -> A11y_Changes {
	if !a11y_enabled(ctx) {
		return {}
	}
	return A11y_Changes{
		entries = ctx.a11y_changes[:ctx.a11y_change_n],
		focus_changed = ctx.a11y_prev_focus != ctx.a11y_focused,
		prev_focus = ctx.a11y_prev_focus,
		focus = ctx.a11y_focused,
		overflow = ctx.a11y_overflow,
	}
}

// a11y_override_for reads the committed override for a node
// (generation-checked), returning empties when none applies.
a11y_override_for :: proc(ctx: ^Context, idx: i32, gen: u32) -> (name: string, desc: string, required: bool) {
	for i in 0..<len(ctx.a11y_overrides) {
		e := &ctx.a11y_overrides[i]
		if e.used && e.index == idx && e.generation == gen {
			return e.name, e.description, e.required
		}
	}
	return "", "", false
}

// a11y_commit_overrides promotes this frame's staged
// overrides. Runs at the start of a11y_build, i.e. only
// after a successful commit; a rolled-back frame never
// reaches it and its staged values go stale by stamp.
a11y_commit_overrides :: proc(ctx: ^Context) {
	for i in 0..<len(ctx.a11y_overrides) {
		e := &ctx.a11y_overrides[i]
		if !e.used || e.stamp != ctx.frame_stamp {
			continue
		}
		if e.index < 0 || int(e.index) >= len(ctx.nodes) {
			continue
		}
		if ctx.nodes[e.index].generation != e.generation {
			continue
		}
		e.name = e.s_name
		e.description = e.s_description
		e.required = e.s_required
	}
}

// a11y_build rebuilds the snapshot and change list after a
// successful commit. No-op (and no work) while disabled.
// Called from frame_end between commit and paint, while the
// committed half and borrowed table columns are still valid.
a11y_build :: proc(ctx: ^Context) {
	if !ctx.a11y_enabled {
		return
	}
	a11y_commit_overrides(ctx)
	ctx.a11y_overflow = false
	ctx.a11y_n = 0
	a11y_walk(ctx, 0, 0, -1, false)
	a11y_diff(ctx)
	for i in 0..<ctx.a11y_n {
		ctx.a11y_prev[i] = ctx.a11y_nodes[i]
	}
	ctx.a11y_prev_n = ctx.a11y_n
}

// a11y_emit appends one entry, returning its index or -1 on
// pool overflow (flagged; the snapshot is then a prefix).
a11y_emit :: proc(ctx: ^Context, e: A11y_Node, parent_entry: int) -> int {
	if ctx.a11y_n >= len(ctx.a11y_nodes) {
		ctx.a11y_overflow = true
		return -1
	}
	if parent_entry >= 0 {
		ctx.a11y_nodes[parent_entry].child_count += 1
	}
	idx := ctx.a11y_n
	ctx.a11y_nodes[idx] = e
	ctx.a11y_n += 1
	return idx
}

// a11y_walk emits idx and its subtree in preorder.
a11y_walk :: proc(ctx: ^Context, idx: i32, parent: A11y_Id, parent_entry: int, ancestor_hidden: bool) {
	n := &ctx.nodes[idx]
	if !n.used || n.staged_new {
		return
	}
	hidden_eff := ancestor_hidden || !n.c_visible
	ov_name, ov_desc, ov_req := a11y_override_for(ctx, idx, n.generation)
	name, desc := a11y_name_desc(ctx, n, ov_name, ov_desc)
	e := A11y_Node{
		id = a11y_encode(idx, n.generation),
		parent = parent,
		kind = n.kind,
		sub_index = -1,
		role = a11y_role(n.kind),
		widget_id = n.c_id,
		name = name,
		description = desc,
		states = a11y_states(ctx, idx, n, hidden_eff, ov_req),
		actions = a11y_actions(ctx, idx, n, hidden_eff),
		bounds = n.c_rect,
		handle = handle_of(ctx, idx),
	}
	a11y_fill_value(ctx, n, &e)
	entry_idx := a11y_emit(ctx, e, parent_entry)
	a11y_walk_synthetic(ctx, idx, e.id, entry_idx, hidden_eff)
	for c := n.c_first; c >= 0; c = ctx.nodes[c].c_next {
		a11y_walk(ctx, c, e.id, entry_idx, hidden_eff)
	}
}

// a11y_walk_synthetic emits composite item entries (tabs and
// segmented segments, menu bar titles, table column headers)
// under their composite node. Geometry reuses the committed
// segment/column rect helpers paint and dispatch share.
a11y_walk_synthetic :: proc(ctx: ^Context, idx: i32, parent: A11y_Id, parent_entry: int, hidden_eff: bool) {
	n := &ctx.nodes[idx]
	switch n.kind {
	case .Tabs, .Segmented, .Menu_Bar:
		count := tabs_count_committed(n)
		for i: i32 = 0; i < count; i += 1 {
			label := tabs_label_at(n.c_text, i)
			bounds := n.c_rect
			ok := false
			if n.kind == .Tabs {
				bounds, ok = tabs_seg_rect(ctx, n, i)
			} else if n.kind == .Segmented {
				bounds, ok = segm_seg_rect(ctx, n, i)
			} else {
				bounds, ok = tabs_seg_rect(ctx, n, i)
			}
			_ = ok
			se := A11y_Node{
				id = a11y_synthetic_id(parent, i),
				parent = parent,
				kind = n.kind,
				sub_index = i,
				widget_id = n.c_id,
				bounds = bounds,
			}
			if n.kind == .Menu_Bar {
				se.role = .Menu_Item
				se.name = label
				if menubar_open_committed(n) == i {
					se.states += {.Expanded}
				}
				if n.c_active == i {
					se.states += {.Selected}
				}
				if !hidden_eff && !n.c_disabled {
					se.actions += {.Press, .Expand}
				}
			} else {
				se.role = .Tab
				se.name = label
				if n.c_active == i {
					se.states += {.Selected}
				}
				if !hidden_eff && !n.c_disabled {
					se.actions += {.Press}
				}
			}
			if hidden_eff {
				se.states += {.Hidden}
		}
			_ = a11y_emit(ctx, se, parent_entry)
		}
	case .Table:
		count := lt_col_count_c(n)
		for i: i32 = 0; i < count; i += 1 {
			col := n.c_table_cols[i]
			x, w, ok := lt_col_rect(ctx, n, i)
			se := A11y_Node{
				id = a11y_synthetic_id(parent, i),
				parent = parent,
				kind = n.kind,
				sub_index = i,
				role = .Column_Header,
				widget_id = n.c_id,
				name = col.title,
				bounds = {x, n.c_rect.y, w, lt_header_h(ctx)},
			}
			_ = ok
			if n.c_gap_x == i {
				se.states += {.Selected} // the sorted column
			}
			if col.sortable && !hidden_eff && !n.c_disabled {
				se.actions += {.Press}
			}
			if hidden_eff {
				se.states += {.Hidden}
			}
			_ = a11y_emit(ctx, se, parent_entry)
		}
		a11y_walk_lt_rows(ctx, idx, parent, parent_entry, hidden_eff)
	case .List:
		a11y_walk_lt_rows(ctx, idx, parent, parent_entry, hidden_eff)
	case .Tree_View:
		a11y_walk_tree_rows(ctx, idx, parent, parent_entry, hidden_eff)
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Button, .Checkbox, .Progress, .Text_Field, .Toggle, .Radio, .Slider, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Icon_Button, .Image, .Center, .Stack, .Spinner, .File_Picker, .Text_Area, .Canvas_View, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch, .Settings_Card, .Settings_Row, .Stepper, .Search_Field, .Number_Input, .Combo_Box, .Collapsing_Header:
	}
}

// a11y_entry_changed reports whether two entries for the
// same id differ in any bridge-visible field.
a11y_entry_changed :: proc(a: A11y_Node, b: A11y_Node) -> bool {
	return a.parent != b.parent || a.child_count != b.child_count ||
	       a.kind != b.kind || a.role != b.role ||
	       a.name != b.name || a.description != b.description ||
	       a.value_text != b.value_text || a.value_num != b.value_num ||
	       a.min_val != b.min_val || a.max_val != b.max_val || a.step_val != b.step_val ||
	       a.has_value_text != b.has_value_text || a.has_value_num != b.has_value_num ||
	       a.indeterminate != b.indeterminate || a.states != b.states ||
	       a.actions != b.actions || a.bounds != b.bounds
}

a11y_find_in :: proc(list: []A11y_Node, id: A11y_Id) -> int {
	for i in 0..<len(list) {
		if list[i].id == id {
			return i
		}
	}
	return -1
}

a11y_focused_in :: proc(list: []A11y_Node) -> A11y_Id {
	for i in 0..<len(list) {
		if .Focused in list[i].states {
			return list[i].id
		}
	}
	return 0
}

// a11y_diff rebuilds the change list from prev vs current
// snapshot and advances the focus bookkeeping.
a11y_diff :: proc(ctx: ^Context) {
	prev := ctx.a11y_prev[:ctx.a11y_prev_n]
	cur := ctx.a11y_nodes[:ctx.a11y_n]
	ctx.a11y_prev_focus = a11y_focused_in(prev)
	ctx.a11y_focused = a11y_focused_in(cur)
	ctx.a11y_change_n = 0
	for i in 0..<len(cur) {
		j := a11y_find_in(prev, cur[i].id)
		kind: A11y_Change_Kind
		if j < 0 {
			kind = .Added
		} else if a11y_entry_changed(prev[j], cur[i]) {
			kind = .Changed
		} else {
			continue
		}
		a11y_push_change(ctx, A11y_Change{kind = kind, id = cur[i].id, parent = cur[i].parent})
	}
	for i in 0..<len(prev) {
		if a11y_find_in(cur, prev[i].id) < 0 {
			a11y_push_change(ctx, A11y_Change{kind = .Removed, id = prev[i].id, parent = prev[i].parent})
		}
	}
}

a11y_push_change :: proc(ctx: ^Context, ch: A11y_Change) {
	if ctx.a11y_change_n >= len(ctx.a11y_changes) {
		ctx.a11y_overflow = true
		return
	}
	ctx.a11y_changes[ctx.a11y_change_n] = ch
	ctx.a11y_change_n += 1
}
