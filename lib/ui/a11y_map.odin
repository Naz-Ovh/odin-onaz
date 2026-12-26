// Accessibility role/state/action/name/value mapping (U10):
// pure functions of a committed node. Everything here reads
// only committed node fields (plus the override side table),
// so the snapshot built in a11y.odin never needs new Node
// storage and size_of(Node) stays 960. No allocation.
package ui

// a11y_role maps a widget kind to its accessibility role.
// Composite single-node widgets (tabs, segmented, menu bar,
// table) map to their container role here; their items are
// synthetic entries built in a11y.odin. Link and Dialog have
// no core widget kind today (links are app canvas content;
// dialogs live in onaz:ui/dialog over a bound subtree) and
// are reserved so bridges can switch exhaustively.
a11y_role :: proc(kind: Kind) -> A11y_Role {
	switch kind {
	case .Root:
		return .Window
	case .Column, .Row, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Center, .Stack, .Split_Pane, .Canvas_View, .Settings_Card, .Settings_Row:
		return .Group
	case .Scroll_Area:
		return .Scroll_Area
	case .Label:
		return .Label
	case .Button, .Icon_Button, .Chip, .Nav_Row, .File_Picker:
		return .Button
	case .Select_Button, .Combo_Box:
		return .Combo_Box
	case .Number_Input:
		return .Spin_Button
	case .Tree_View:
		return .Tree
	case .Collapsing_Header:
		return .Button
	case .Checkbox:
		return .Checkbox
	case .Toggle, .Toggle_Switch:
		return .Switch
	case .Radio:
		return .Radio
	case .Slider:
		return .Slider
	case .Stepper:
		return .Spin_Button
	case .Separator:
		return .Separator
	case .Spacer:
		return .None
	case .Progress, .Spinner:
		return .Progress_Bar
	case .Text_Field, .Search_Field:
		return .Text_Field
	case .Text_Area:
		return .Text_Area
	case .Image:
		return .Image
	case .Tabs, .Segmented:
		return .Tab_List
	case .Menu_Bar:
		return .Menu
	case .List:
		return .List
	case .Table:
		return .Table
	}
	return .None
}

// a11y_role_name is the stable lowercase bridge spelling.
a11y_role_name :: proc(role: A11y_Role) -> string {
	switch role {
	case .None:
		return "none"
	case .Window:
		return "window"
	case .Group:
		return "group"
	case .Button:
		return "button"
	case .Checkbox:
		return "checkbox"
	case .Switch:
		return "switch"
	case .Radio:
		return "radio"
	case .Text_Field:
		return "text field"
	case .Text_Area:
		return "text area"
	case .Label:
		return "label"
	case .Link:
		return "link"
	case .List:
		return "list"
	case .List_Item:
		return "list item"
	case .Table:
		return "table"
	case .Row:
		return "row"
	case .Cell:
		return "cell"
	case .Column_Header:
		return "column header"
	case .Tab_List:
		return "tab list"
	case .Tab:
		return "tab"
	case .Menu:
		return "menu"
	case .Menu_Item:
		return "menu item"
	case .Slider:
		return "slider"
	case .Spin_Button:
		return "spin button"
	case .Progress_Bar:
		return "progress bar"
	case .Combo_Box:
		return "combo box"
	case .Dialog:
		return "dialog"
	case .Tooltip:
		return "tooltip"
	case .Scroll_Area:
		return "scroll area"
	case .Image:
		return "image"
	case .Separator:
		return "separator"
	case .Tree:
		return "tree"
	case .Tree_Item:
		return "tree item"
	}
	return "none"
}

// a11y_is_text_kind reports the editable text roles.
a11y_is_text_kind :: proc(kind: Kind) -> bool {
	return kind == .Text_Field || kind == .Text_Area || kind == .Search_Field || kind == .Number_Input || kind == .Combo_Box
}

// a11y_name_desc resolves the accessible name and description
// for one committed node. Precedence: explicit side-table
// override (ov_name/ov_desc from Common_Opts), then the
// widget's own label/name slots (c_name already encodes
// "opts.name or label" via set_props on most kinds; the
// exceptions below read c_text/title slots directly), then a
// per-kind fallback (placeholder for fields), then the widget
// id for focusable kinds so bridges always have a name.
a11y_name_desc :: proc(ctx: ^Context, n: ^Node, ov_name: string, ov_desc: string) -> (name: string, desc: string) {
	desc = ov_desc
	switch n.kind {
	case .Label, .Checkbox, .Toggle, .Radio, .Toggle_Switch, .Nav_Row, .Chip, .Spinner, .Card, .Group_Box, .Settings_Row, .Collapsing_Header:
		// The name slot holds opts.name, else the text. settings_row
		// keeps its hint there and opts.name in the placeholder slot.
		name = n.c_name
		if n.kind == .Settings_Row {
			name = n.c_ph if len(n.c_ph) > 0 else n.c_text
			if len(desc) == 0 && n.c_name != n.c_text {
				desc = n.c_name
			}
		}
	case .Button:
		name = n.c_name
		if n.c_value && len(n.c_ph) > 0 && n.c_name == n.c_text {
			name = n.c_ph // loading label while loading (see loading_picker)
		}
	case .Icon_Button, .Image:
		name = n.c_name // tooltip text / alt text
	case .Text_Field, .Text_Area, .Search_Field, .Number_Input, .Combo_Box:
		// set_props falls back name -> value, so an explicit
		// opts.name is exactly c_name when it differs from the
		// passed value (c_text). Otherwise the placeholder is
		// the best available name and says so in the description
		// by staying empty.
		if len(n.c_name) > 0 && n.c_name != n.c_text {
			name = n.c_name
			if len(desc) == 0 {
				desc = n.c_ph
			}
		} else {
			name = n.c_ph
		}
	case .File_Picker:
		name = n.c_name
		if len(name) == 0 || name == n.c_text {
			name = n.c_ph // drop prompt (+ accept hint) while no path
		}
	case .Select_Button:
		if len(n.c_name) > 0 && n.c_name != n.c_text {
			name = n.c_name
		}
	case .Slider, .Stepper, .Progress, .Tabs, .Segmented, .Menu_Bar, .List, .Table, .Canvas_View, .Tree_View:
		name = n.c_name
	case .Root, .Column, .Row, .Scroll_Area, .Separator, .Spacer, .Button_Group, .Container, .Grid, .Split_Pane, .Center, .Stack, .Settings_Card:
		name = n.c_name
	}
	if len(ov_name) > 0 {
		name = ov_name
	}
	if len(name) == 0 && focusable_kind(n.kind) {
		name = n.c_id
	}
	_ = ctx
	return
}

// a11y_fill_value writes the value fields of e from committed
// node state. Text values borrow the committed edit buffer;
// a password field reports no text value at all (bridges must
// never read back a password). Visible list/table rows and
// cells are materialized separately (a11y_lt.odin, built at
// commit while the row callbacks still borrow validly); this
// proc only carries the selection index on the parent entry.
a11y_fill_value :: proc(ctx: ^Context, n: ^Node, e: ^A11y_Node) {
	switch n.kind {
	case .Text_Field, .Search_Field:
		if !n.c_password {
			e.value_text = committed_text(ctx, n)
			e.has_value_text = true
		}
	case .Text_Area, .Combo_Box:
		e.value_text = committed_text(ctx, n)
		e.has_value_text = true
	case .Number_Input:
		e.value_num = n.c_slider_val
		e.min_val = n.c_min_val
		e.max_val = n.c_max_val
		e.step_val = n.c_step_val
		e.has_value_num = true
		e.value_text = committed_text(ctx, n)
		e.has_value_text = len(n.c_text) > 0
	case .File_Picker:
		e.value_text = n.c_text
		e.has_value_text = len(n.c_text) > 0
	case .Label:
		e.value_text = n.c_text
		e.has_value_text = len(n.c_text) > 0
	case .Select_Button:
		e.value_text = n.c_text
		e.has_value_text = len(n.c_text) > 0
	case .Slider:
		e.value_num = n.c_slider_val
		e.min_val = n.c_min_val
		e.max_val = n.c_max_val
		e.step_val = n.c_step_val
		e.has_value_num = true
	case .Stepper:
		e.value_num = f32(n.c_active)
		e.min_val = f32(n.c_cols)
		e.max_val = f32(n.c_gap_x)
		e.step_val = f32(n.c_gap_y)
		e.has_value_num = true
	case .Progress:
		e.value_num = n.c_frac
		e.min_val = 0
		e.max_val = 1
		e.indeterminate = n.c_prog_indet
		e.has_value_num = true
	case .List, .Table, .Tree_View:
		// c_active -1 (no selection) reports no numeric value;
		// the visible row entries carry the selection instead.
		if n.c_cols > 0 && n.c_active >= 0 {
			e.value_num = f32(n.c_active)
			e.min_val = 0
			e.max_val = f32(n.c_cols - 1)
			e.has_value_num = true
		}
	case .Tabs, .Segmented:
		// Segmented -1 (none active) reports no numeric value,
		// like a list with no selection.
		if n.c_cols > 0 && n.c_active >= 0 {
			e.value_num = f32(n.c_active)
			e.min_val = 0
			e.max_val = f32(n.c_cols - 1)
			e.has_value_num = true
		}
	case .Split_Pane:
		e.value_num = n.c_ratio
		e.min_val = 0
		e.max_val = 1
		e.step_val = 0.05
		e.has_value_num = true
	case .Chip, .Nav_Row:
		if n.c_cols >= 0 {
			e.value_num = f32(n.c_cols)
			e.has_value_num = true
		}
	case .Root, .Column, .Row, .Scroll_Area, .Button, .Checkbox, .Toggle, .Radio, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Icon_Button, .Image, .Center, .Stack, .Spinner, .Canvas_View, .Menu_Bar, .Toggle_Switch, .Settings_Card, .Settings_Row, .Collapsing_Header:
	}
}

// a11y_states computes the state bits for one committed node.
// hidden_eff includes ancestors: a node under a hidden parent
// is hidden even when its own visible flag is set. Absence of
// .Expanded on an expandable role means collapsed.
a11y_states :: proc(ctx: ^Context, idx: i32, n: ^Node, hidden_eff: bool, ov_required: bool) -> A11y_States {
	st: A11y_States = {}
	if hidden_eff || !n.c_visible {
		st += {.Hidden}
	}
	if n.c_disabled {
		st += {.Disabled}
	}
	if idx == ctx.focus_idx && n.generation == ctx.focus_gen {
		st += {.Focused}
	}
	if !hidden_eff && node_focusable_now(ctx, idx) {
		st += {.Focusable}
	}
	if n.pressed || (n.kind == .Icon_Button && n.c_value) {
		st += {.Pressed}
	}
	#partial switch n.kind {
	case .Checkbox:
		if n.c_indet {
			st += {.Mixed}
		} else if n.c_value {
			st += {.Checked}
		}
	case .Toggle, .Toggle_Switch:
		if n.c_value {
			st += {.Checked}
		}
	case .Radio:
		if n.c_value {
			st += {.Checked, .Selected}
		}
	case .Nav_Row, .Chip:
		if n.c_value {
			st += {.Selected}
		}
	case .List, .Table, .Tree_View:
		if n.c_active >= 0 {
			st += {.Selected}
		}
	case .Combo_Box:
		if n.c_value {
			st += {.Expanded}
		}
	case .Collapsing_Header:
		if n.c_value {
			st += {.Expanded}
		}
	case .Menu_Bar:
		if menubar_open_committed(n) >= 0 {
			st += {.Expanded}
		}
	case .Progress:
		if n.c_prog_indet {
			st += {.Indeterminate}
		}
	case .Spinner:
		st += {.Indeterminate}
	}
	if a11y_is_text_kind(n.kind) {
		if n.c_read_only {
			st += {.Read_Only}
		}
		if n.c_invalid {
			st += {.Invalid}
		}
		if ov_required {
			st += {.Required}
		}
	}
	if root := modal_root_idx(ctx); root >= 0 && in_modal_subtree(ctx, idx, root) {
		st += {.Modal}
	}
	return st
}

// a11y_actions computes the invocable actions for one node.
// Hidden nodes expose none. Scroll_Into_View is offered on
// every visible non-root node (reveal_focus scrolls any
// scroll ancestors; on an already-visible node it is a no-op
// the bridge can still call harmlessly).
a11y_actions :: proc(ctx: ^Context, idx: i32, n: ^Node, hidden_eff: bool) -> A11y_Actions {
	act: A11y_Actions = {}
	if hidden_eff || !n.c_visible || n.kind == .Root {
		return act
	}
	act += {.Scroll_Into_View}
	if !hidden_eff && node_focusable_now(ctx, idx) {
		act += {.Focus}
	}
	if n.c_disabled {
		return act
	}
	switch n.kind {
	case .Button:
		if !n.c_value {
			act += {.Press} // c_value is the loading flag here
		}
	case .Icon_Button, .Chip, .Select_Button, .Nav_Row, .File_Picker, .Canvas_View:
		act += {.Press}
	case .Checkbox, .Toggle, .Toggle_Switch, .Radio:
		act += {.Press, .Toggle}
	case .Text_Field, .Text_Area, .Search_Field, .Combo_Box:
		if !n.c_read_only {
			act += {.Set_Value}
		}
		if n.kind == .Combo_Box {
			act += {.Expand}
		}
	case .Number_Input:
		act += {.Set_Value}
	case .Tree_View:
		if n.c_cols > 0 {
			act += {.Press, .Set_Value}
		}
	case .Collapsing_Header:
		act += {.Press, .Expand}
	case .Slider, .Stepper, .Split_Pane:
		act += {.Set_Value}
	case .List, .Table:
		if n.c_cols > 0 {
			act += {.Press, .Set_Value}
		}
	case .Tabs, .Segmented:
		if n.c_cols > 0 {
			act += {.Set_Value}
		}
	case .Menu_Bar:
		act += {.Press, .Expand}
	case .Root, .Column, .Row, .Scroll_Area, .Label, .Progress, .Separator, .Spacer, .Button_Group, .Container, .Card, .Group_Box, .Grid, .Image, .Center, .Stack, .Spinner, .Settings_Card, .Settings_Row:
	}
	return act
}
