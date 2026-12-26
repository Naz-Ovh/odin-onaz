// Per-widget style overrides (U13): a widget opts struct carries
// one Style and the widget keeps its exact shipped look when the
// Style is zero. Every field is opt-in: sizes need their has_*
// flag (so an explicit zero is expressible), colours use alpha 0
// as unset, font_size/font_weight use 0 as unset.
package ui

import "onaz:gfx/canvas"

// Style overrides one widget without forking it. Zero is today's
// look. pad_x replaces the single theme pad on the horizontal
// inset (measure width and paint x); pad_y replaces the leaf
// vertical half-pad in measure. width/height fix the measured
// size on that axis (min becomes the fixed size too). radius
// replaces the corner radius on bordered/filled kinds.
// bg replaces the widget fill, border the 1px border tone (both
// tones), ink the text colour (disabled still wins). font_size
// is logical px; font_weight is 100-900 (values outside clamp
// through the host request unchanged when positive).
Style :: struct {
	pad_x:      i32,
	pad_y:      i32,
	width:      i32,
	height:     i32,
	radius:     i32,
	font_size:  i32,
	font_weight: i16,
	bg:         canvas.Color,
	border:     canvas.Color,
	ink:        canvas.Color,
	has_pad_x:  bool,
	has_pad_y:  bool,
	has_width:  bool,
	has_height: bool,
	has_radius: bool,
	has_italic: bool,
	italic:     bool,
	plain:      bool, // paint without the default style (see PLAIN)
}

// PLAIN removes the default style from one primitive: no accent, shadow
// or rounded corners. Sizes, keyboard, focus and accessibility stay.
PLAIN :: Style{plain = true, has_radius = true}

// is_box_container_kind reports whether kind is a layout container
// whose horizontal/vertical padding are resolved independently.
is_box_container_kind :: proc(kind: Kind) -> bool {
	#partial switch kind {
	case .Column, .Row, .Container, .Card, .Group_Box, .Settings_Card, .Grid, .Center, .Stack, .Button_Group:
		return true
	}
	return false
}

// set_node_style stages one widget's override. For leaf widgets,
// pad_x also lands in s_pad so horizontal measure and paint agree;
// box containers keep s_pad untouched so pad_x/pad_y stay independent.
set_node_style :: proc(ctx: ^Context, n: ^Node, style: Style) {
	if style != n.c_style {
		n.prop_changed = true
	}
	n.s_style = style
	if style.has_pad_x && !is_box_container_kind(n.kind) {
		n.s_pad = max(0, style.pad_x)
	}
}

// resolve_style builds the host text request for one node from
// its staged/committed Style over the theme default. bold is the
// widget's own bold rule (e.g. enabled primary); a font_weight
// override replaces it and sets bold from the weight.
resolve_style :: #force_inline proc(ctx: ^Context, style: Style, bold: bool, unset_weight: i16 = 0) -> Text_Style {
	size := ctx.theme.font_size
	if style.font_size > 0 {
		size = style.font_size
	}
	weight, heavy := unset_weight, bold && unset_weight == 0
	if style.font_weight > 0 {
		weight, heavy = style.font_weight, style.font_weight >= 600
	}
	// One literal: patching fields afterwards stalls the load of the
	// whole value on every measure.
	return {size_px = scale_px(ctx, size), bold = heavy, italic = style.has_italic && style.italic, weight = weight}
}

MEDIUM_KINDS :: bit_set[Kind;u64]{.Button, .Select_Button, .Nav_Row, .Segmented, .Tabs}

// control_style gives button-like kinds the medium weight of the default
// style; an explicit font_weight wins.
control_style :: #force_inline proc(ctx: ^Context, kind: Kind, style: Style, bold: bool) -> Text_Style {
	return resolve_style(ctx, style, bold, BUTTON_WEIGHT if kind in MEDIUM_KINDS else 0)
}

staged_style :: proc(ctx: ^Context, n: ^Node, bold: bool) -> Text_Style {
	return control_style(ctx, n.kind, n.s_style, bold)
}

committed_style :: proc(ctx: ^Context, n: ^Node, bold: bool) -> Text_Style {
	return control_style(ctx, n.kind, n.c_style, bold)
}

// style_radius reports the override corner radius in device px.
style_radius :: proc(ctx: ^Context, style: Style, rect: canvas.Rect) -> (canvas.Corner_Radii, bool) {
	_ = rect
	if !style.has_radius {
		return {}, false
	}
	r := scale_px(ctx, max(0, style.radius))
	return canvas.corners_all(r), true
}

// apply_style_sizes fixes the measured size after a node's own
// measure ran: a fixed axis sets both preferred and minimum, so
// containers reserve exactly that much (clipping handles a
// too-narrow parent, as with any fixed-size widget).
apply_style_sizes :: proc(ctx: ^Context, n: ^Node) {
	if n.s_style.has_width {
		w := scale_px(ctx, max(0, n.s_style.width))
		n.pref_w, n.min_w = w, w
	}
	if n.s_style.has_height {
		h := scale_px(ctx, max(0, n.s_style.height))
		n.pref_h, n.min_h = h, h
	}
}

// style_fixed_kind reports whether this node's kind treats
// a fixed Style size as binding even under .Stretch
// cross-axis alignment (icon_button/select_button: a Style
// width must not be stretched away by the container; the
// single-line controls too, so a Style height of 32 in a
// toolbar row stays 32 instead of stretching to the row).
style_fixed_kind :: proc(n: ^Node) -> bool {
	#partial switch n.kind {
	case .Icon_Button, .Select_Button, .Search_Field, .Text_Field, .Number_Input, .Combo_Box, .Stepper:
		return true
	}
	return false
}

// style_fixed_center reports whether a stretched fixed-size
// single-line control centres on the cross axis (toolbar
// convention: it lines up with centred sibling buttons
// instead of hugging the row's start edge).
style_fixed_center :: proc(n: ^Node) -> bool {
	#partial switch n.kind {
	case .Search_Field, .Text_Field, .Number_Input, .Combo_Box, .Stepper:
		return true
	}
	return false
}

// style_fixed_cross reports whether a Style-fixed size on
// the cross axis (width in a column, height in a row)
// constrains this node to its preferred cross size.
style_fixed_cross :: proc(n: ^Node, cross_is_width: bool) -> bool {
	if !style_fixed_kind(n) {
		return false
	}
	return n.s_style.has_width if cross_is_width else n.s_style.has_height
}

// style_vpad_px is the leaf vertical pad in device px: pad_y
// when set, else the node's own pad or the theme pad.
style_vpad_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.s_style.has_pad_y {
		return scale_px(ctx, max(0, n.s_style.pad_y))
	}
	return scale_px(ctx, n.s_pad if n.s_pad >= 0 else ctx.theme.pad)
}

style_pad_x_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.s_style.has_pad_x {
		return scale_px(ctx, max(0, n.s_style.pad_x))
	}
	return pad_px(ctx, n)
}

style_pad_y_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.s_style.has_pad_y {
		return scale_px(ctx, max(0, n.s_style.pad_y))
	}
	return pad_px(ctx, n)
}

c_pad_x_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.c_style.has_pad_x {
		return scale_px(ctx, max(0, n.c_style.pad_x))
	}
	return cpad_px(ctx, n)
}

c_pad_y_px :: proc(ctx: ^Context, n: ^Node) -> i32 {
	if n.c_style.has_pad_y {
		return scale_px(ctx, max(0, n.c_style.pad_y))
	}
	return cpad_px(ctx, n)
}
