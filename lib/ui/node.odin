// Retained node slab: staged/committed layers, generational handles,
// free list and ping-pong string packing for onaz:ui.
package ui

import "onaz:gfx/canvas"

// Node_Handle is a generational reference into the caller slab.
// The zero handle is invalid; a stale generation always fails lookup.
Node_Handle :: struct {
	index:      u32,
	generation: u32,
}

// Node is one retained widget. Committed fields (c_) are read by
// dispatch and paint; staged fields (s_) are written by the build
// and become committed only at a successful frame_end commit.
Node :: struct #align(64) {
	// Hit line: what the hit test and the slab scans read for every
	// node, in one 64-byte cache line. Keep it exactly that size.
	used:       bool,
	staged_new: bool,
	kind:       Kind,
	c_visible:  bool,
	c_disabled: bool,
	c_value:    bool,
	hovered:    bool,
	pressed:    bool,
	generation: u32,
	anim_slot:  u16, // animation pool slot + 1, 0 = none
	c_first:    i32, // committed links (slab indices, -1 = none)
	c_next:     i32,
	c_parent:   i32,
	c_last:     i32,
	c_rect:     canvas.Rect,
	c_clip:     canvas.Rect,

	// The other flags, packed together.
	prop_changed:      bool,
	ext_set:           bool,
	pending_act:       bool,
	pending_text:      bool,
	pending_slider:    bool,
	pending_tab_set:   bool,
	pending_ratio:     bool,
	pending_sort_set:  bool,
	pending_col_set:   bool,
	pending_moved:     bool, // the pending selection or ratio differs from the shown one
	c_indet:           bool,
	c_prog_indet:      bool,
	c_password:        bool,
	c_read_only:       bool,
	c_invalid:         bool,
	c_vertical:        bool,
	c_primary:         bool,
	c_danger:          bool,
	c_ghost:           bool,
	c_muted:           bool,
	c_bordered:        bool,
	s_value:           bool,
	s_indet:           bool,
	s_prog_indet:      bool,
	s_password:        bool,
	s_read_only:       bool,
	s_invalid:         bool,
	s_vertical:        bool,
	s_disabled:        bool,
	s_visible:         bool,
	s_primary:         bool,
	s_danger:          bool,
	s_ghost:           bool,
	s_muted:           bool,
	s_bordered:        bool,

	seen:       u32, // last build stamp that claimed this node

	// Identity and lookup (identity.odin, lookup.odin). key is set
	// when the slot is allocated; with the parent and kind it names
	// the node. The two probe slots are table cells kept in every
	// node, live while their stamp is the frame's. dup_next links
	// the indexed siblings that share a key and kind.
	dup_next:          i32,
	key:               u64,
	lookup_slot_owner: [2]i32,
	lookup_slot_stamp: [2]u32,

	// Staged links and list state.
	s_parent: i32,
	s_first:  i32,
	s_last:   i32,
	s_next:   i32,
	free_next: i32,
	lookup_scan: i32, // as a parent: the committed-child cursor (lookup.odin)

	// Props. Strings are slices into a ping-pong half.
	// c_id and s_id hold an explicit id only.
	c_id:      string,
	c_text:    string,
	c_name:    string,
	c_ph:      string, // text_field placeholder
	c_hint:    string, // search_field hint chip
	c_phase:   f32,    // progress indeterminate phase 0..1
	c_frac:    f32,    // progress 0..1
	c_size:    i32, // spacer logical size; table: resized width (logical px)
	c_rounding: Button_Rounding, // button/group corner mode
	c_corners:  canvas.Corner_Radii, // button/group custom corners (logical px)
	s_id:      string,
	s_text:    string,
	s_name:    string,
	s_ph:      string,
	s_hint:    string,
	s_phase:   f32,
	s_frac:    f32,
	s_size:    i32, // spacer logical size
	s_rounding: Button_Rounding,
	s_corners:  canvas.Corner_Radii,
	c_bg:       canvas.Color, // container fill (0 = transparent/unset)
	s_bg:       canvas.Color,
	// Per-widget style override (U13, style.odin): zero Style is
	// today's look everywhere; staged is written by the widget
	// proc, committed at frame_end like every other prop.
	c_style:    Style,
	s_style:    Style,
	c_cols:     i32, // grid/tabs count; list/table: row count; progress: bar thickness (logical px, 0 = 4)
	s_cols:     i32,
	c_gap_x:    i32, // grid h-gap; table: sort_col (-1 = unsorted)
	s_gap_x:    i32,
	c_gap_y:    i32, // grid v-gap; table: resized column (-1 = none)
	s_gap_y:    i32,
	c_active:   i32, // tabs active index; list/table: selection (-1 = none)
	s_active:   i32,
	c_ratio:    f32, // split_pane divider ratio 0..1
	s_ratio:    f32,
	c_min_first:  i32, // split_pane min first; list/table: row height (logical px)
	s_min_first:  i32,
	c_min_second: i32, // split_pane minimum second pane (logical px)
	s_min_second: i32,
	c_icon_ref: Icon_Ref, // built-in or app glyph
	s_icon_ref: Icon_Ref,

	// Props only some kinds have. A node's kind never changes while
	// it lives, so one group at most is in use per node; read a group
	// only for its kinds. commit_kind_props copies the live group.
	using by_kind: struct #raw_union {
		// Slider and Number_Input: range, step and value.
		using range: struct {
			c_min_val, c_max_val, c_step_val, c_slider_val: f32,
			s_min_val, s_max_val, s_step_val, s_slider_val: f32,
		},
		// Image (borrowed ARGB32 source, must outlive frame_end paint).
		// Canvas_View uses only the requested size.
		using image: struct {
			c_img_pixels, s_img_pixels: []u32,
			c_img_w, s_img_w:           i32, // source width
			c_img_h, s_img_h:           i32,
			c_img_stride, s_img_stride: i32, // source stride, 0 = width
			c_img_opt_w, s_img_opt_w:   i32, // requested logical size, <= 0 = natural size
			c_img_opt_h, s_img_opt_h:   i32,
			c_img_fit, s_img_fit:       Image_Fit,
			c_sample, s_sample:         canvas.Sample_Mode,
		},
		// List, Table, Tree_View and Combo_Box.
		using rows: struct {
			c_get_row, s_get_row:       List_Row_Fn,
			c_get_cell, s_get_cell:     Table_Cell_Fn,
			c_get_rich, s_get_rich:     Table_Rich_Cell_Fn, // rich cells; nil = text cells
			c_table_cols, s_table_cols: []Table_Column, // borrowed until frame_end paints
			c_sel, s_sel:               Selection_Iface, // caller's multi-select
			c_mark_w, s_mark_w:         i32, // selection marker width (logical px)
		},
	},
	c_user, s_user:     rawptr, // list/table callback data; canvas_view: ^Canvas_Cbs (borrowed)
	c_limit, s_limit:   i32,    // text inputs: byte limit + 1, 0 = none
	undo_kind:          u8,     // text inputs: Undo_Kind of the last edit
	c_motion, s_motion: u32,    // Common_Opts.motion: offset + 1 in its half, 0 = unset

	// Container options (staged copy read by layout/paint).
	s_gap:       i32, // -1 = theme default
	s_pad:       i32, // -1 = theme default
	s_align:     Align,
	s_grow:      i32,
	c_grow:      i32,
	c_gap:       i32,
	c_pad:       i32,
	c_align:     Align,

	// Layout results.
	s_rect:  canvas.Rect,
	s_clip:  canvas.Rect,
	min_w:   i32,
	min_h:   i32,
	pref_w:  i32,
	pref_h:  i32,
	main_sz: i32, // arrange_linear scratch: staged main-axis size
	content_w: i32, // scroll_area committed content size
	content_h: i32,

	// Interaction state (committed only, dispatch-owned).
	pending_slider_val: f32,
	pending_tab: i32,
	pending_button:  i8, // activating pointer button (set_pending_click)
	pending_clicks:  u8, // click count of that activation
	pending_ratio_val: f32,

	// Scroll offsets (committed; staged clamp lands here at commit).
	scroll_x: i32,
	scroll_y: i32,
	s_min_width: i32, // container measurement only

	// Text field editing segment in the committed half, and its
	// staged copy packed into the staging half during build.
	// List/Table kinds reuse edit_start/edit_len/edit_cap as
	// the pending cell-click pack (row+1/col/part|state<<2 -
	// see list_table_check.odin); text kinds never share a node
	// with a table, and consume_pending clears it for tables.
	edit_start:  i32,
	edit_len:    i32,
	edit_cap:    i32,
	s_edit_start: i32,
	s_edit_len:   i32,
	caret:      i32, // byte offsets into the buffer; anchor is the
	anchor:     i32, // selection anchor (== caret: no selection)
}

// init_slab zeroes the caller slab, bumps generations (invalidating
// pre-reset handles), builds the free list, and creates the root.
init_slab :: proc(ctx: ^Context) {
	for &n in ctx.nodes {
		g := n.generation + 1
		if g == 0 {
			g = 1
		}
		n = {}
		n.generation = g
		n.free_next = -1
	}
	ctx.free_head = -1
	for i := len(ctx.nodes) - 1; i >= 1; i -= 1 {
		ctx.nodes[i].free_next = ctx.free_head
		ctx.free_head = i32(i)
	}
	root := &ctx.nodes[0]
	root.used = true
	root.kind = .Root
	root.c_visible = true
	root.s_visible = true
	root.c_parent = -1
	root.s_parent = -1
	root.s_first = -1
	root.s_last = -1
	root.c_first = -1
	root.c_last = -1
	root.c_next = -1
	root.s_next = -1
}

// alloc_slot takes a free slab slot or returns -1 when exhausted.
// The slot keeps its generation (bumped when it was freed).
alloc_slot :: proc(ctx: ^Context) -> i32 {
	if ctx.free_head < 0 {
		return -1
	}
	idx := ctx.free_head
	ctx.free_head = ctx.nodes[idx].free_next
	ctx.nodes[idx].free_next = -1
	return idx
}

// free_slot returns a slot to the free list with a fresh generation.
free_slot :: proc(ctx: ^Context, idx: i32) {
	n := &ctx.nodes[idx]
	g := n.generation + 1
	if g == 0 {
		g = 1
	}
	n^ = {}
	n.generation = g
	n.free_next = ctx.free_head
	ctx.free_head = idx
}

// node_ok reports whether idx is a live committed node with gen.
node_ok :: proc(ctx: ^Context, idx: i32, gen: u32) -> bool {
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return false
	}
	n := &ctx.nodes[idx]
	return n.used && !n.staged_new && n.generation == gen
}

// handle_of returns the current handle for a committed node.
handle_of :: proc(ctx: ^Context, idx: i32) -> Node_Handle {
	if idx < 0 || int(idx) >= len(ctx.nodes) {
		return {}
	}
	return {u32(idx), ctx.nodes[idx].generation}
}

// handle_of_id returns the handle of the first committed node
// with c_id == id, or the zero handle when none is committed.
// Hosts use it to name a subtree root (e.g. a modal dialog's
// content container) for push_modal.
handle_of_id :: proc(ctx: ^Context, id: string) -> Node_Handle {
	if ctx == nil || !ctx.initialized || len(id) == 0 {
		return {}
	}
	for i in 1..<len(ctx.nodes) {
		n := &ctx.nodes[i]
		if n.used && !n.staged_new && n.c_id == id {
			return handle_of(ctx, i32(i))
		}
	}
	return {}
}

// node_rect returns the committed device-pixel rect of a live
// handle (false for a stale or zero handle). Hosts use it to
// anchor overlay popups (select lists, menus) on a widget.
node_rect :: proc(ctx: ^Context, h: Node_Handle) -> (canvas.Rect, bool) {
	if ctx == nil || !ctx.initialized {
		return {}, false
	}
	idx := i32(h.index)
	if !node_ok(ctx, idx, h.generation) {
		return {}, false
	}
	return ctx.nodes[idx].c_rect, rect_area(ctx.nodes[idx].c_rect)
}

// set_pending_click records the activating pointer button and
// click count (1 = single, 2 = double) on n, read back by the
// widget procs while the matching pending flag is live. The
// pair lives in the dedicated pending_button/pending_clicks
// fields (they sit in the struct padding after
// pending_tab_set, so size_of(Node) does not grow); values
// saturate to the field ranges. Only activatable kinds
// (button-like, list/table, tabs, file picker) carry it.
set_pending_click :: proc(n: ^Node, button: i32, clicks: i32) {
	n.pending_button = i8(clamp(button, i32(min(i8)), i32(max(i8))))
	n.pending_clicks = u8(clamp(clicks, 0, i32(max(u8))))
}

// pending_click reads back set_pending_click's pair.
pending_click :: proc(n: ^Node) -> (button: i32, clicks: i32) {
	return i32(n.pending_button), i32(n.pending_clicks)
}

// pack_bytes copies bytes into the staging half; returns its offset.
// Overflow returns Out_Of_Strings and packs nothing.
pack_bytes :: proc(ctx: ^Context, data: []u8) -> (int, Error) {
	half := staging_half(ctx)
	if ctx.stage_high + len(data) > len(half) {
		return -1, Ui_Error.Out_Of_Strings
	}
	start := ctx.stage_high
	copy(half[start:], data)
	ctx.stage_high += len(data)
	return start, nil
}

// pack_string copies a string into the staging half as a slice.
pack_string :: proc(ctx: ^Context, s: string) -> (string, Error) {
	if len(s) == 0 {
		return "", nil
	}
	half := staging_half(ctx)
	if ctx.stage_high + len(s) > len(half) {
		return "", Ui_Error.Out_Of_Strings
	}
	start := ctx.stage_high
	copy(half[start:], transmute([]u8)s)
	ctx.stage_high += len(s)
	return string(half[start:start + len(s)]), nil
}

// committed_text views a node's committed buffer segment.
committed_text :: proc(ctx: ^Context, n: ^Node) -> string {
	return slice_string(committed_half(ctx), int(n.edit_start), int(n.edit_len))
}

// staged_text views a node's staged buffer segment.
staged_text :: proc(ctx: ^Context, n: ^Node) -> string {
	return slice_string(staging_half(ctx), int(n.s_edit_start), int(n.s_edit_len))
}

// sat_add is saturating i32 addition for layout dimensions.
sat_add :: proc(a: i32, b: i32) -> i32 {
	s := i64(a) + i64(b)
	if s > i64(max(i32)) {
		return max(i32)
	}
	if s < i64(min(i32)) {
		return min(i32)
	}
	return i32(s)
}

// rect_area reports whether a rect covers any pixel.
rect_area :: proc(r: canvas.Rect) -> bool {
	return r.w > 0 && r.h > 0
}

// rect_contains tests a point in a half-open rect.
rect_contains :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	return x >= r.x && i64(x) < i64(r.x) + i64(r.w) &&
	       y >= r.y && i64(y) < i64(r.y) + i64(r.h)
}

// rect_union_clip intersects a rect with a clip rect.
rect_inter :: proc(a: canvas.Rect, b: canvas.Rect) -> canvas.Rect {
	return canvas.intersect(a, b)
}

#assert(offset_of(Node, c_clip) + size_of(canvas.Rect) == 64, "the hit line is one cache line")
// An even line count makes the slab's hit lines share a few cache
// sets: at 1024 bytes the 10000-node hit test was twice as slow.
#assert(size_of(Node) % 128 == 64, "keep Node an odd number of cache lines")
