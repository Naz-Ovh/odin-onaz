// Widget procs (M0 subset). All build returns are provisional until
// frame_end commits; the app stages side effects (ui-core.md section 4).
package ui

import "base:runtime"
import "onaz:gfx/canvas"

// Label_Opts: wrap enables multi-line word wrap at the
// arranged width (height grows to fit); max_lines <= 0 is
// unlimited, ellipsis cuts the last kept line with "…" when
// max_lines truncates, text_align places lines inside the width
// (.Stretch acts as .Start). Unwrapped labels keep the exact
// one-line behaviour.
Label_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	disabled:   bool,
	hidden:     bool,
	name:       string,
	grow:       i32,
	align:      Align,
	muted:      bool,
	wrap:       bool,
	max_lines:  i32,
	ellipsis:   bool,
	text_align: Align,
	style:      Style,
}

// Label wrap flags packed into the kind-scoped gap fields.
LABEL_WRAP_ON :: 1
LABEL_ELLIPSIS :: 2

Button_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	kind:          Button_Kind,
	rounding:      Button_Rounding,
	corners:       canvas.Corner_Radii, // logical px; used when rounding == .Custom
	disabled:      bool,
	hidden:        bool,
	name:          string,
	grow:          i32,
	align:         Align,
	loading:       bool,
	loading_kind:  Loading_Kind,
	loading_label: string,
	loading_phase: f32,
	// Leading icon drawn before the label (icon is the glyph,
	// has_icon distinguishes none from canvas.Icon zero).
	icon:          canvas.Icon,
	has_icon:      bool,
	icon_ref:      Icon_Ref, // app/built-in override; wins over icon
	style:         Style,
}

Checkbox_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	indeterminate: bool,
	disabled: bool,
	hidden:   bool,
	name:     string,
	grow:     i32,
	align:    Align,
	style:    Style,
}

Progress_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	indeterminate: bool,
	phase:       f32,
	thickness:   i32, // bar thickness in logical px; <= 0 = the 4px default
	disabled: bool,
	hidden:   bool,
	name:     string,
	grow:     i32,
	align:    Align,
	style:    Style,
}

Text_Field_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	required: bool,
	password:   bool,
	read_only:  bool,
	invalid:    bool,
	placeholder: string,
	disabled:    bool,
	hidden:      bool,
	name:        string,
	grow:        i32,
	align:       Align,
	style:       Style,
	// Optional leading icon adornment (16 logical px plus the
	// theme gap); the zero ref draws nothing and reserves
	// nothing, so existing fields keep their exact look.
	icon_ref:    Icon_Ref,
}

// Container_Opts: gap/pad of -1 (or any negative) mean theme defaults.
Container_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	gap:         i32,
	pad:         i32,
	min_width:   i32, // logical pixels including padding, zero for content width
	hidden:      bool,
	grow:        i32,
	align:       Align,
	style:       Style,
	transparent: bool,
}

Scroll_Opts :: struct {
	a11y_name: string,
	a11y_description: string,
	hidden:  bool,
	grow:    i32,
	align:   Align,
	style:   Style,
}

// set_props packs label/name into staging and records staged flags.
// Returns the latched error, if any.
set_props :: proc(ctx: ^Context, n: ^Node, text: string, name: string, disabled: bool, visible: bool, grow: i32, align: Align) -> Error {
	packed_text, terr := pack_string(ctx, text)
	if terr != nil {
		return latch(ctx, terr)
	}
	eff_name := name
	if len(eff_name) == 0 {
		eff_name = text
	}
	packed_name, nerr := pack_string(ctx, eff_name)
	if nerr != nil {
		return latch(ctx, nerr)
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

// label draws static text.
@(require_results)
label :: proc(ctx: ^Context, id: string, text: string, opts := Label_Opts{}) -> Error {
	idx, err := resolve(ctx, id, .Label)
	if err != nil {
		return err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, text, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	set_node_style(ctx, n, opts.style)
	stage_label(ctx, n, opts.muted, opts.wrap, opts.ellipsis, opts.max_lines, opts.text_align)
	return nil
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

// Button_Result is button_ex's return bundle: clicked is the
// provisional activation (pending flag clears only at a
// successful commit, like button); button is the pointer
// button that activated it (1 primary, 3 right; 0 for
// Enter/Space) and clicks the click count (1 single, 2
// double). Both are 0 when clicked is false.
Button_Result :: struct {
	clicked: bool,
	button:  i32,
	clicks:  i32,
}

// button returns a provisional clicked=true after an activating
// release; the pending flag clears only at a successful commit.
@(require_results)
button :: proc(ctx: ^Context, id: string, text: string, opts := Button_Opts{}) -> (bool, Error) {
	res, err := button_ex(ctx, id, text, opts)
	return res.clicked, err
}

// button_ex is button plus the activating button and click
// count, so apps can tell a primary click from a right-click
// or a double-click. button keeps its exact old behaviour.
@(require_results)
button_ex :: proc(ctx: ^Context, id: string, text: string, opts := Button_Opts{}) -> (Button_Result, Error) {
	idx, err := resolve(ctx, id, .Button)
	if err != nil {
		return {}, err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, text, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	set_node_style(ctx, n, opts.style)
	eff_ref := eff_icon_ref(opts.icon, opts.has_icon, opts.icon_ref)
	if serr := stage_button(ctx, n, opts.kind, opts.rounding, opts.corners, opts.icon, eff_ref,
	   opts.loading, opts.loading_kind, opts.loading_label, opts.loading_phase); serr != nil {
		return {}, serr
	}
	res := Button_Result{clicked = n.pending_act && !opts.disabled && !opts.hidden && !opts.loading}
	if res.clicked {
		res.button, res.clicks = pending_click(n)
	}
	return res, nil
}

// stage_button stages the props only a button has. icon is the glyph
// kept for the older opts; ref is what is drawn.
@(require_results)
stage_button :: #force_inline proc(ctx: ^Context, n: ^Node, kind: Button_Kind, rounding: Button_Rounding,
	corners: canvas.Corner_Radii, icon: canvas.Icon, ref: Icon_Ref,
	loading: bool, loading_kind: Loading_Kind, loading_label: string, loading_phase: f32) -> Error {
	if (kind == .Primary) != n.c_primary || (kind == .Danger) != n.c_danger ||
	   (kind == .Ghost) != n.c_ghost {
		n.prop_changed = true
	}
	if (!icon_ref_empty(ref)) != n.c_indet || ref != n.c_icon_ref || icon != n.c_icon {
		n.prop_changed = true
	}
	n.s_indet = !icon_ref_empty(ref)
	n.s_icon = icon
	n.s_icon_ref = ref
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

// activation_of reports the activating button and click count
// pending for the widget built under the given id in the
// current container this frame (button 1 primary, 3 right,
// 0 for Enter/Space; clicks 1 single, 2 double). It is the
// any-widget companion to button_ex/List_Result: call it right
// after the widget proc in the same build. ok is false when no
// activation is pending for that widget.
activation_of :: proc(ctx: ^Context, id: string) -> (button: i32, clicks: i32, ok: bool) {
	if ctx == nil || !ctx.initialized || !ctx.in_frame || ctx.stack_len < 1 || len(id) == 0 {
		return 0, 0, false
	}
	parent := &ctx.nodes[stack_parent(ctx)]
	idx: i32 = -1
	for c := parent.s_first; c >= 0; c = ctx.nodes[c].s_next {
		if ctx.nodes[c].s_id == id {
			idx = c // the latest one built, when the id repeats
		}
	}
	if idx < 0 {
		for c := parent.c_first; c >= 0; c = ctx.nodes[c].c_next {
			if ctx.nodes[c].c_id == id {
				idx = c
				break
			}
		}
	}
	if idx < 0 {
		return 0, 0, false
	}
	n := &ctx.nodes[idx]
	pending := false
	switch n.kind {
	case .Button, .Checkbox, .Toggle, .Radio, .Icon_Button, .Chip, .Select_Button, .Nav_Row, .Toggle_Switch, .Number_Input, .Tree_View, .Collapsing_Header:
		pending = n.pending_act
	case .File_Picker:
		pending = n.pending_act || n.pending_text
	case .Stepper:
		pending = n.pending_tab_set
	case .Search_Field:
		pending = n.pending_act || n.pending_text
	case .List, .Table, .Tabs, .Segmented:
		pending = n.pending_act || n.pending_tab_set
	case .Root, .Column, .Row, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner, .Text_Field, .Text_Area, .Slider, .Scroll_Area, .Split_Pane, .Canvas_View, .Menu_Bar, .Settings_Card, .Settings_Row, .Combo_Box:
	}
	if !pending {
		return 0, 0, false
	}
	button, clicks = pending_click(n)
	return button, clicks, true
}

// checkbox returns the provisional value (toggled when an activation
// is pending) and stages it for display at commit.
@(require_results)
checkbox :: proc(ctx: ^Context, id: string, text: string, value: bool, opts := Checkbox_Opts{}) -> (bool, Error) {
	idx, err := resolve(ctx, id, .Checkbox)
	if err != nil {
		return value, err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, text, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return value, verr
	}
	set_node_style(ctx, n, opts.style)
	if opts.indeterminate != n.c_indet {
		n.prop_changed = true
	}
	n.s_indet = opts.indeterminate
	out := value
	if n.pending_act && !opts.disabled && !opts.hidden {
		out = !value
	}
	n.s_value = out
	if out != n.c_value {
		n.prop_changed = true
	}
	if !n.staged_new && (out || opts.indeterminate) != (n.c_value || n.c_indet) {
		anim_hold(ctx, idx)
	}
	return out, nil
}

// progress paints a determinate bar; frac is clamped to 0..1.
@(require_results)
progress :: proc(ctx: ^Context, id: string, frac: f32, opts := Progress_Opts{}) -> Error {
	idx, err := resolve(ctx, id, .Progress)
	if err != nil {
		return err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	verr := set_props(ctx, n, "", opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return verr
	}
	set_node_style(ctx, n, opts.style)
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
	return nil
}

// Text_Result is the text_field return bundle.
Text_Result :: struct {
	value:   string,
	changed: bool,
}

// text_field is a single-line editor. A pending dispatch edit wins
// over the passed value until a commit acknowledges it (section 4).
@(require_results)
text_field :: proc(ctx: ^Context, id: string, value: string, opts := Text_Field_Opts{}) -> (Text_Result, Error) {
	idx, err := resolve(ctx, id, .Text_Field)
	if err != nil {
		return {}, err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, true)
	verr := set_props(ctx, n, value, opts.name, opts.disabled, !opts.hidden, opts.grow, opts.align)
	if verr != nil {
		return {}, verr
	}
	set_node_style(ctx, n, opts.style)
	if opts.icon_ref != n.c_icon_ref {
		n.prop_changed = true
	}
	n.s_icon_ref = opts.icon_ref
	if opts.password != n.c_password || opts.read_only != n.c_read_only || opts.invalid != n.c_invalid {
		n.prop_changed = true
	}
	n.s_password = opts.password
	n.s_read_only = opts.read_only
	n.s_invalid = opts.invalid
	ph, perr := pack_string(ctx, opts.placeholder)
	if perr != nil {
		return {}, latch(ctx, perr)
	}
	if ph != n.c_ph {
		n.prop_changed = true
	}
	n.s_ph = ph
	committed_buf := committed_text(ctx, n)
	if !n.staged_new && n.pending_text {
		n.ext_set = false
		verr2 := pack_buffer(ctx, n, committed_buf)
		if verr2 != nil {
			return {}, verr2
		}
	} else if n.staged_new || value != committed_buf {
		n.ext_set = !n.staged_new
		verr2 := pack_buffer(ctx, n, value)
		if verr2 != nil {
			return {}, verr2
		}
	} else {
		n.ext_set = false
		verr2 := pack_buffer(ctx, n, committed_buf)
		if verr2 != nil {
			return {}, verr2
		}
	}
	res := Text_Result{value = staged_text(ctx, n), changed = n.pending_text}
	return res, nil
}

// pack_buffer copies a buffer's bytes into the staging segment.
pack_buffer :: proc(ctx: ^Context, n: ^Node, bytes: string) -> Error {
	if len(bytes) == 0 {
		n.s_edit_start = ctx.stage_high
		n.s_edit_len = 0
		return nil
	}
	start, err := pack_bytes(ctx, transmute([]u8)bytes)
	if err != nil {
		return latch(ctx, err)
	}
	n.s_edit_start = start
	n.s_edit_len = len(bytes)
	return nil
}

push_container :: proc(ctx: ^Context, idx: i32, #by_ptr loc: runtime.Source_Code_Location = NO_LOCATION) -> Error {
	if ctx.stack_len >= MAX_DEPTH {
		latch_at(ctx, Ui_Error.Frame_Order, loc)
		return ctx.latched
	}
	ctx.stack[ctx.stack_len] = idx
	if ctx.stack_len < OPEN_SITES {
		ctx.stack_loc[ctx.stack_len] = loc
	}
	ctx.stack_len += 1
	return nil
}

NO_LOCATION :: runtime.Source_Code_Location{}

// set_container stages the props of a column or row.
set_container :: #force_inline proc(ctx: ^Context, n: ^Node, style: Style, transparent: bool, gap, pad, min_width: i32,
	align: Align, grow: i32, hidden: bool) {
	set_node_style(ctx, n, style)
	if transparent != n.c_ghost {
		n.prop_changed = true
	}
	n.s_ghost = transparent
	n.s_gap = gap
	n.s_pad = pad
	n.s_min_width = max(0, min_width)
	n.s_align = align
	n.s_grow = grow
	n.s_visible = !hidden
}

// column opens a vertical container; close with end.
@(require_results)
column :: proc(ctx: ^Context, id: string, opts := Container_Opts{}) -> Error {
	idx, err := resolve(ctx, id, .Column)
	if err != nil {
		return err
	}
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_container(ctx, &ctx.nodes[idx], opts.style, opts.transparent, opts.gap, opts.pad, opts.min_width,
		opts.align, opts.grow, opts.hidden)
	return push_container(ctx, idx)
}

// row opens a horizontal container; close with end.
@(require_results)
row :: proc(ctx: ^Context, id: string, opts := Container_Opts{}) -> Error {
	idx, err := resolve(ctx, id, .Row)
	if err != nil {
		return err
	}
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	set_container(ctx, &ctx.nodes[idx], opts.style, opts.transparent, opts.gap, opts.pad, opts.min_width,
		opts.align, opts.grow, opts.hidden)
	return push_container(ctx, idx)
}

// scroll_area opens a scroll viewport; close with end.
@(require_results)
scroll_area :: proc(ctx: ^Context, id: string, opts := Scroll_Opts{}) -> Error {
	idx, err := resolve(ctx, id, .Scroll_Area)
	if err != nil {
		return err
	}
	n := &ctx.nodes[idx]
	a11y_stage_override(ctx, idx, opts.a11y_name, opts.a11y_description, false)
	n.s_visible = !opts.hidden
	n.s_grow = opts.grow
	n.s_align = opts.align
	n.s_gap = -1
	n.s_pad = -1
	set_node_style(ctx, n, opts.style)
	return push_container(ctx, idx)
}

// end closes the innermost container.
@(require_results)
end :: proc(ctx: ^Context, loc := #caller_location) -> Error {
	if ctx == nil || !ctx.initialized {
		return Ui_Error.Bad_Config
	}
	if !ctx.in_frame || ctx.stack_len <= 1 {
		latch_at(ctx, Ui_Error.Frame_Order, loc)
		return ctx.latched
	}
	ctx.stack_len -= 1
	return nil
}
