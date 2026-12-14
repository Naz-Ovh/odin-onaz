// Cursor intent from the single committed hit-test (ui-core.md
// section 5): one rect list serves hover, press, cursor and wheel.
// The host asks after a dispatch/draw batch (event-driven, never
// polled) and maps the result to its OS cursor shapes.
package ui

// Cursor_Kind is the portable cursor the host should show. It is
// intent only: the core never touches an OS cursor itself.
Cursor_Kind :: enum {
	Default,
	Pointer,
	Text,
	Col_Resize,
	Row_Resize,
}

// cursor_for_kind maps a committed node kind to cursor intent:
// buttons and checkboxes take the hand, text fields the I-beam,
// a split pane is handled by cursor_for_node (resize on its
// divider only), everything else (labels, containers, progress,
// scroll areas and their thumbs) the default arrow.
cursor_for_kind :: proc(kind: Kind) -> Cursor_Kind {
	switch kind {
	case .Button, .Checkbox, .Toggle, .Radio, .Slider, .Tabs, .Icon_Button, .List, .Table, .File_Picker, .Menu_Bar, .Chip, .Segmented, .Select_Button, .Nav_Row, .Toggle_Switch, .Stepper, .Tree_View, .Collapsing_Header:
		return .Pointer
	case .Text_Field, .Text_Area, .Search_Field, .Number_Input, .Combo_Box:
		return .Text
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Image, .Center, .Stack, .Spinner, .Canvas_View, .Settings_Card, .Settings_Row:
		return .Default
	}
	return .Default
}

// cursor_for_node maps one committed node at (x, y) to cursor
// intent. A split pane reports resize only on its divider strip
// (or anywhere while captured, for the whole drag): Col_Resize
// for a horizontal split, Row_Resize for a vertical one. A hit
// inside a pane is the pane child itself, so the child cursor
// shows there; a split hit off its divider (e.g. over a pane
// child that cannot hit) is Default, never resize.
cursor_for_node :: proc(ctx: ^Context, idx: i32, x: i32, y: i32, captured: bool) -> Cursor_Kind {
	n := &ctx.nodes[idx]
	if n.kind == .Button && n.c_value {
		return .Default // loading buttons are not clickable
	}
	if n.kind == .Split_Pane {
		if captured || rect_contains(split_divider_rect(ctx, n), x, y) {
			return .Row_Resize if n.c_vertical else .Col_Resize
		}
		return .Default
	}
	if n.kind == .Table {
		if captured && ctx.drag_col >= 0 {
			return .Col_Resize
		}
		if lt_divider_at(ctx, n, x, y) >= 0 {
			return .Col_Resize
		}
		if g, ok := lt_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return .Default
		}
		return .Pointer
	}
	if n.kind == .List {
		if captured {
			return .Default
		}
		if g, ok := lt_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return .Default
		}
		return .Pointer
	}
	if n.kind == .Text_Area {
		if g, ok := ta_scrollbar_geom(ctx, idx); ok && rect_contains(g.hit_lane, x, y) {
			return .Default
		}
	}
	return cursor_for_kind(n.kind)
}

// capture_node returns the captured node index when a live,
// visible, enabled node holds capture, else -1. A capture whose
// node died, was hidden or was disabled under the pointer at
// commit confers no cursor (and no hover freeze): callers fall
// through to the hit-test under the pointer instead.
capture_node :: proc(ctx: ^Context) -> i32 {
	idx := ctx.capture_idx
	if idx < 0 || !node_ok(ctx, idx, ctx.capture_gen) {
		return -1
	}
	n := &ctx.nodes[idx]
	if !n.c_visible || n.c_disabled {
		return -1
	}
	return idx
}

// cursor_kind reports the cursor for the last tracked pointer
// position against the committed tree. Safe for nil/uninitialised
// contexts. Priority: an eligible capture wins outright (a drag
// keeps its cursor off-rect, over other widgets or blank space);
// otherwise one hit_test at the tracked position decides, so
// disabled/hidden nodes, nodes swept or moved under a stationary
// pointer (property edits, scrolling) and pointer-off-surface
// positions all read from the same committed rects as hover. With
// no valid tracked position (never moved, pointer leave/Cancel,
// window focus lost) the answer is Default. The query is pure: it
// allocates nothing, damages nothing and mutates no hover state.
cursor_kind :: proc(ctx: ^Context) -> Cursor_Kind {
	if ctx == nil || !ctx.initialized {
		return .Default
	}
	if cap := capture_node(ctx); cap >= 0 {
		return cursor_for_node(ctx, cap, ctx.ptr_x, ctx.ptr_y, true)
	}
	if !ctx.ptr_valid {
		return .Default
	}
	hit := hit_test(ctx, 0, ctx.ptr_x, ctx.ptr_y)
	if hit < 0 {
		return .Default
	}
	return cursor_for_node(ctx, hit, ctx.ptr_x, ctx.ptr_y, false)
}
