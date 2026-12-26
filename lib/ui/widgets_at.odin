// The call-site forms of column, row, label and button: no id and no
// error return. A failure is kept for frame_end with its location.
package ui

import "base:runtime"
import "onaz:gfx/canvas"

// Container_At_Opts are the options of column_at and row_at.
Container_At_Opts :: struct {
	using common: Common_Opts,
	gap:          Maybe(i32), // nil is the theme's
	pad:          Maybe(i32), // nil is the theme's
	min_width:    i32, // logical pixels including padding, zero for content width
	transparent:  bool,
}

// Label_At_Opts are the options of label_at; see Label_Opts.
Label_At_Opts :: struct {
	using common: Common_Opts,
	muted:        bool,
	wrap:         bool,
	max_lines:    i32,
	ellipsis:     bool,
	text_align:   Align,
}

// Button_At_Opts are the options of button_at.
Button_At_Opts :: struct {
	using common:  Common_Opts,
	kind:          Button_Kind,
	rounding:      Button_Rounding,
	corners:       canvas.Corner_Radii, // logical px; used when rounding == .Custom
	loading:       bool,
	loading_kind:  Loading_Kind,
	loading_label: string,
	loading_phase: f32,
	icon:          Icon_Ref, // leading icon; zero draws none
}

// column_at opens a vertical container; close with end.
column_at :: proc(ctx: ^Context, opts := Container_At_Opts{}, loc := #caller_location) {
	container_at(ctx, .Column, opts, loc)
}

// row_at opens a horizontal container; close with end.
row_at :: proc(ctx: ^Context, opts := Container_At_Opts{}, loc := #caller_location) {
	container_at(ctx, .Row, opts, loc)
}

// container_at is the body shared by column_at and row_at.
container_at :: proc(ctx: ^Context, kind: Kind, #by_ptr opts: Container_At_Opts, #by_ptr loc: runtime.Source_Code_Location) {
	idx := resolve_at(ctx, opts.common, kind, loc)
	if idx < 0 {
		return
	}
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	set_container(ctx, &ctx.nodes[idx], opts.style, opts.transparent, opts.gap.? or_else -1,
		opts.pad.? or_else -1, opts.min_width, opts.align, opts.grow, opts.hidden)
	if push_container(ctx, idx, loc) != nil {
		note_error_location(ctx, loc)
	}
}

// label_at draws static text.
label_at :: proc(ctx: ^Context, text: string, opts := Label_At_Opts{}, loc := #caller_location) {
	idx := resolve_at(ctx, opts.common, .Label, loc)
	if idx < 0 {
		return
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	if set_props(ctx, n, text, "", opts.disabled, !opts.hidden, opts.grow, opts.align) != nil {
		note_error_location(ctx, loc)
		return
	}
	set_node_style(ctx, n, opts.style)
	stage_label(ctx, n, opts.muted, opts.wrap, opts.ellipsis, opts.max_lines, opts.text_align)
}

// button_at reports an activating release. The click stays pending
// until a frame commits.
button_at :: proc(ctx: ^Context, text: string, opts := Button_At_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx := resolve_at(ctx, opts.common, .Button, loc)
	if idx < 0 {
		return false
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.name, opts.description, false)
	if set_props(ctx, n, text, "", opts.disabled, !opts.hidden, opts.grow, opts.align) != nil {
		note_error_location(ctx, loc)
		return false
	}
	set_node_style(ctx, n, opts.style)
	if stage_button(ctx, n, opts.kind, opts.rounding, opts.corners, {}, opts.icon,
	   opts.loading, opts.loading_kind, opts.loading_label, opts.loading_phase) != nil {
		note_error_location(ctx, loc)
		return false
	}
	return n.pending_act && !opts.disabled && !opts.hidden && !opts.loading
}
