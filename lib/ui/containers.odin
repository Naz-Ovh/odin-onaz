// Column, row and scroll_area, and the open-container stack that
// end closes. Containers return nothing: a failure is kept for
// frame_end with its location.
package ui

import "base:runtime"

// Container_Opts are the options of column and row.
Container_Opts :: struct {
	using common: Common_Opts,
	gap:          Maybe(i32), // nil is the theme's
	pad:          Maybe(i32), // nil is the theme's
	min_width:    i32, // logical pixels including padding, zero for content width
	transparent:  bool,
}

Scroll_Opts :: struct {
	using common: Common_Opts,
}

NO_LOCATION :: runtime.Source_Code_Location{}

// push_container makes idx the parent of what is built until end.
push_container :: proc(ctx: ^Context, idx: i32, #by_ptr loc: runtime.Source_Code_Location = NO_LOCATION) {
	if ctx.stack_len >= MAX_DEPTH {
		latch_at(ctx, Ui_Error.Frame_Order, loc)
		return
	}
	ctx.stack[ctx.stack_len] = idx
	if ctx.stack_len < OPEN_SITES {
		ctx.stack_loc[ctx.stack_len] = loc
	}
	ctx.stack_len += 1
}

// set_container stages the props of a column or row.
set_container :: #force_inline proc(ctx: ^Context, n: ^Node, #by_ptr opts: Container_Opts) {
	set_node_style(ctx, n, opts.style)
	if opts.transparent != n.c_ghost {
		n.prop_changed = true
	}
	n.s_ghost = opts.transparent
	n.s_gap = opts.gap.? or_else -1
	n.s_pad = opts.pad.? or_else -1
	n.s_min_width = max(0, opts.min_width)
	n.s_align = opts.align
	n.s_grow = opts.grow
	n.s_visible = !opts.hidden
}

// container_of is the body shared by column and row.
container_of :: proc(ctx: ^Context, kind: Kind, #by_ptr opts: Container_Opts, #by_ptr loc: runtime.Source_Code_Location) {
	idx, n := resolve_at(ctx, opts.common, kind, loc)
	if n == nil {
		return
	}
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	set_container(ctx, n, opts)
	push_container(ctx, idx, loc)
}

// column opens a vertical container; close with end.
column :: proc(ctx: ^Context, opts := Container_Opts{}, loc := #caller_location) {
	container_of(ctx, .Column, opts, loc)
}

// row opens a horizontal container; close with end.
row :: proc(ctx: ^Context, opts := Container_Opts{}, loc := #caller_location) {
	container_of(ctx, .Row, opts, loc)
}

// scroll_area opens a scroll viewport; close with end.
scroll_area :: proc(ctx: ^Context, opts := Scroll_Opts{}, loc := #caller_location) {
	idx, n := resolve_at(ctx, opts.common, .Scroll_Area, loc)
	if n == nil {
		return
	}
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	n.s_gap = -1
	n.s_pad = -1
	set_node_style(ctx, n, opts.style)
	push_container(ctx, idx, loc)
}

// end closes the innermost container.
end :: proc(ctx: ^Context, loc := #caller_location) {
	if ctx == nil || !ctx.initialized {
		return
	}
	if !ctx.in_frame || ctx.stack_len <= 1 {
		latch_at(ctx, Ui_Error.Frame_Order, loc)
		return
	}
	ctx.stack_len -= 1
}
