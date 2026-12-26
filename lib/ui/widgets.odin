// The basic widgets: label, button, checkbox and progress, and the
// staging every primitive shares. A failure is kept for frame_end
// with its location, and the primitive returns zero values.
package ui

import "base:runtime"
import "onaz:gfx/canvas"

// Label_Opts: wrap enables multi-line word wrap at the
// arranged width (height grows to fit); max_lines <= 0 is
// unlimited, ellipsis cuts the last kept line with "…" when
// max_lines truncates, text_align places lines inside the width
// (.Stretch acts as .Start).
Label_Opts :: struct {
	using common: Common_Opts,
	muted:        bool,
	wrap:         bool,
	max_lines:    i32,
	ellipsis:     bool,
	text_align:   Align,
}

// Label wrap flags packed into the kind-scoped gap fields.
LABEL_WRAP_ON :: 1
LABEL_ELLIPSIS :: 2

Button_Opts :: struct {
	using common:  Common_Opts,
	kind:          Button_Kind,
	rounding:      Button_Rounding,
	corners:       canvas.Corner_Radii, // logical px; used when rounding == .Custom
	loading:       bool,
	loading_kind:  Loading_Kind,
	loading_label: string,
	loading_phase: f32,
	icon:          Icon_Ref, // leading icon; nil draws none
}

Checkbox_Opts :: struct {
	using common:  Common_Opts,
	indeterminate: bool,
}

Progress_Opts :: struct {
	using common:  Common_Opts,
	indeterminate: bool,
	phase:         f32,
	thickness:     i32, // bar thickness in logical px; <= 0 = the 4px default
}

// failed keeps err with the call site of the running primitive and
// reports whether there was one.
@(require_results)
failed :: #force_inline proc(ctx: ^Context, err: Error, #by_ptr loc: runtime.Source_Code_Location) -> bool {
	if err == nil {
		return false
	}
	latch(ctx, err)
	note_error_location(ctx, loc)
	return true
}

// set_props packs text/name into staging and records staged flags.
// An empty name falls back to the text unless name_from_text is off.
// Returns the latched error, if any.
set_props :: proc(ctx: ^Context, n: ^Node, text: string, name: string, disabled: bool, visible: bool, grow: i32, align: Align, name_from_text := true) -> Error {
	packed_text, terr := pack_string(ctx, text)
	if terr != nil {
		return latch(ctx, terr)
	}
	// A name taken from the text shares the text's packed bytes.
	packed_name := packed_text
	if len(name) > 0 || !name_from_text {
		nerr: Error
		packed_name, nerr = pack_string(ctx, name)
		if nerr != nil {
			return latch(ctx, nerr)
		}
	}
	if packed_text != n.c_text || packed_name != n.c_name ||
	   disabled != n.c_disabled || visible != n.c_visible {
		n.prop_changed = true
	}
	n.s_text = packed_text
	n.s_name = packed_name
	n.s_disabled = disabled
	n.s_visible = visible
	n.s_grow = grow
	n.s_align = align
	return nil
}

// stage_leaf resolves a primitive's node and stages everything in
// Common_Opts. It returns nil after an error.
@(require_results)
stage_leaf :: #force_inline proc(ctx: ^Context, #by_ptr common: Common_Opts, kind: Kind, text: string, #by_ptr loc: runtime.Source_Code_Location, required := false) -> (i32, ^Node) {
	idx, n := resolve_at(ctx, common, kind, loc)
	if n == nil {
		return -1, nil
	}
	a11y_stage_override(ctx, idx, common.name, common.description, required)
	if failed(ctx, set_props(ctx, n, text, common.name, common.disabled, !common.hidden, common.grow, common.align), loc) {
		return -1, nil
	}
	set_node_style(ctx, n, common.style)
	return idx, n
}

// activated reports a pending activation on an enabled widget.
@(require_results)
activated :: #force_inline proc "contextless" (n: ^Node, #by_ptr common: Common_Opts) -> bool {
	return n.pending_act && !common.disabled && !common.hidden
}

// label draws static text.
label :: proc(ctx: ^Context, text: string, opts := Label_Opts{}, loc := #caller_location) {
	_, n := stage_leaf(ctx, opts.common, .Label, text, loc)
	if n == nil {
		return
	}
	stage_label(ctx, n, opts.muted, opts.wrap, opts.ellipsis, opts.max_lines, opts.text_align)
}

// stage_label stages the props only a label has.
stage_label :: #force_inline proc(ctx: ^Context, n: ^Node, muted, wrap, ellipsis: bool, max_lines: i32, text_align: Align) {
	if muted != n.c_muted {
		n.prop_changed = true
	}
	n.s_muted = muted
	flags: i32 = 0
	if wrap {
		flags |= LABEL_WRAP_ON
	}
	if ellipsis {
		flags |= LABEL_ELLIPSIS
	}
	ml := max(0, max_lines)
	if flags != n.c_gap_x || ml != n.c_cols || i32(text_align) != n.c_gap_y {
		n.prop_changed = true
	}
	n.s_gap_x = flags
	n.s_cols = ml
	n.s_gap_y = i32(text_align)
}

// button reports an activating release; last_click describes it. The
// click stays pending until a frame commits.
button :: proc(ctx: ^Context, text: string, opts := Button_Opts{}, loc := #caller_location) -> (clicked: bool) {
	idx, n := stage_leaf(ctx, opts.common, .Button, text, loc)
	if n == nil {
		return false
	}
	if failed(ctx, stage_button(ctx, n, opts.kind, opts.rounding, opts.corners, opts.icon,
	   opts.loading, opts.loading_kind, opts.loading_label, opts.loading_phase), loc) {
		return false
	}
	if !activated(n, opts.common) || opts.loading {
		return false
	}
	ctx.clicked_idx = idx
	return true
}

// stage_button stages the props only a button has.
@(require_results)
stage_button :: #force_inline proc(ctx: ^Context, n: ^Node, kind: Button_Kind, rounding: Button_Rounding,
	corners: canvas.Corner_Radii, icon: Icon_Ref,
	loading: bool, loading_kind: Loading_Kind, loading_label: string, loading_phase: f32) -> Error {
	if (kind == .Primary) != n.c_primary || (kind == .Danger) != n.c_danger ||
	   (kind == .Ghost) != n.c_ghost {
		n.prop_changed = true
	}
	has := !icon_ref_empty(icon)
	if has != n.c_indet || icon != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_indet = has
	n.s_icon_ref = icon
	n.s_primary = kind == .Primary
	n.s_danger = kind == .Danger
	n.s_ghost = kind == .Ghost
	if rounding != n.c_rounding || corners != n.c_corners {
		n.prop_changed = true
	}
	n.s_rounding = rounding
	n.s_corners = corners
	// Loading state rides kind-scoped fields (see
	// loading_picker.odin): c_value/c_cols/c_phase/c_ph.
	lph := prog_phase_wrap(loading_phase)
	if loading != n.c_value || i32(loading_kind) != n.c_cols || lph != n.c_phase {
		n.prop_changed = true
	}
	n.s_value = loading
	n.s_cols = i32(loading_kind)
	n.s_phase = lph
	n.s_ph = ""
	if len(loading_label) == 0 && len(n.c_ph) > 0 {
		n.prop_changed = true
	}
	if len(loading_label) > 0 {
		packed_ll, llerr := pack_string(ctx, loading_label)
		if llerr != nil {
			return latch(ctx, llerr)
		}
		if packed_ll != n.c_ph {
			n.prop_changed = true
		}
		n.s_ph = packed_ll
	}
	return nil
}

// checkbox flips on when an activation is pending. The new value
// comes from the one on screen, so a rolled-back frame's retry
// writes the same value again.
checkbox :: proc(ctx: ^Context, text: string, on: ^bool, opts := Checkbox_Opts{}, loc := #caller_location) -> (changed: bool) {
	if on == nil {
		latch_at(ctx, Ui_Error.Bad_Input, loc)
		return false
	}
	idx, n := stage_leaf(ctx, opts.common, .Checkbox, text, loc)
	if n == nil {
		return false
	}
	if opts.indeterminate != n.c_indet {
		n.prop_changed = true
	}
	n.s_indet = opts.indeterminate
	changed = activated(n, opts.common)
	if changed {
		on^ = !n.c_value
		ctx.redraw_due = true
	}
	out := on^
	n.s_value = out
	if out != n.c_value {
		n.prop_changed = true
	}
	if !n.staged_new && (out || opts.indeterminate) != (n.c_value || n.c_indet) {
		anim_hold(ctx, idx)
	}
	return changed
}

// progress paints a determinate bar; frac is clamped to 0..1.
progress :: proc(ctx: ^Context, frac: f32, opts := Progress_Opts{}, loc := #caller_location) {
	idx, n := stage_leaf(ctx, opts.common, .Progress, "", loc)
	if n == nil {
		return
	}
	ph := prog_phase_wrap(opts.phase)
	if opts.indeterminate != n.c_prog_indet || ph != n.c_phase {
		n.prop_changed = true
	}
	n.s_prog_indet = opts.indeterminate
	n.s_phase = ph
	// Thickness rides the kind-scoped cols slot (see node.odin),
	// keeping the Node size budget.
	thick := max(0, opts.thickness)
	if thick != n.c_cols {
		n.prop_changed = true
	}
	n.s_cols = thick
	f := clamp(frac, 0, 1)
	n.s_frac = f
	if f != n.c_frac {
		n.prop_changed = true
		if !n.staged_new && !n.c_prog_indet && !opts.indeterminate {
			anim_hold(ctx, idx)
		}
	}
}
