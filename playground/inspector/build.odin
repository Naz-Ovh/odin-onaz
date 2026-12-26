// Widget tree build for the inspector. Widgets write specimen state
// through pointers as the frame is built. Colours come solely from
// the theme (built-in button kinds paint theme.accent etc.), so the
// shared palette applies here without inspector changes.
package inspector

import "core:strings"
import ui "onaz:ui"

// --- event feedback buffer (pending until commit) ---

fb_clear :: proc(s: ^State) {
	s.pend_fb_len = 0
}

fb_add :: proc(s: ^State, text: string) {
	room := len(s.pend_fb) - s.pend_fb_len
	if room <= 0 {
		return
	}
	n := utf8_prefix_len(text, room)
	copy(s.pend_fb[s.pend_fb_len:s.pend_fb_len + n], transmute([]u8)text)
	s.pend_fb_len += n
}

fb_bool :: proc(v: bool) -> string {
	return "On" if v else "Off"
}

// note replaces the pending event line with parts.
note :: proc(s: ^State, parts: ..string) {
	fb_clear(s)
	for part in parts {
		fb_add(s, part)
	}
}

// int_text formats v into the State scratch buffer. Valid only
// until the next int_text call, which is all a label build needs.
int_text :: proc(s: ^State, v: i32) -> string {
	neg := v < 0
	u: u64 = u64(-i64(v)) if neg else u64(v)
	rev: [16]u8
	n := 0
	if u == 0 {
		rev[0] = '0'
		n = 1
	}
	for u > 0 {
		rev[n] = u8('0' + u % 10)
		n += 1
		u /= 10
	}
	out := 0
	if neg {
		s.scratch[out] = '-'
		out += 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		s.scratch[out] = rev[i]
		out += 1
	}
	s.scratch_len = out
	return string(s.scratch[:out])
}

pct_text :: proc(s: ^State, pct: i32) -> string {
	_ = int_text(s, pct)
	// int_text already filled scratch; append '%' in place.
	if s.scratch_len < len(s.scratch) {
		s.scratch[s.scratch_len] = '%'
		s.scratch_len += 1
	}
	return string(s.scratch[:s.scratch_len])
}

comp_title :: proc(c: Component) -> string {
	if int(c) >= COMPONENT_COUNT {
		return extra_component_titles[int(c) - COMPONENT_COUNT]
	}
	return component_titles[int(c)]
}

comp_hint :: proc(c: Component) -> string {
	switch c {
	case .Button:
		return "Activate it. Edit label, kind, disabled below."
	case .Checkbox:
		return "Toggle it. Edit label and disabled below."
	case .Text_Field:
		return "Click and type. Edits report in Event."
	case .Progress:
		return "Use the step buttons below."
	case .Label:
		return "Edit text, muted and disabled below."
	case .Scroll:
		return "Wheel, drag the scrollbar, or press Tab."
	case .Row:
		return "Press a button. Adjust gap and grow below."
	case .Column:
		return "Press a button. Adjust gap and stretch below."
	case .Dropdown:
		return "Open it and choose an action."
	case .Select:
		return "Open the list and pick a value."
	case .Popover:
		return "Open it for details. Esc dismisses."
	case .Popup:
		return "Open it, then confirm or dismiss."
	case .Toggle:
		return "Toggle it. Disabled below."
	case .Radio:
		return "Pick one. Disabled below."
	case .Slider:
		return "Drag it, or focus and use arrow keys."
	case .Separator:
		return "Adjust the spacer size below."
	case .Context_Menu:
		return "Open it and choose an action."
	case .Tooltip:
		return "Hover or focus it. Adjust side below."
	case .Button_Group:
		return "Pick one. Toggle orientation, rounding, disabled below."
	case .Container:
		return "Toggle orientation, border and rounding below."
	case .Card:
		return "Toggle the title and rounding below."
	case .Group_Box:
		return "Tick the options inside the box."
	case .Grid:
		return "Press a tile. Switch between 2 and 3 columns below."
	case .Tabs:
		return "Switch tabs. Disabled below."
	case .Split_Pane:
		return "Drag the divider. Toggle orientation below."
	case .Icon_Button:
		return "Press it. Pick icon, kind, pressed and rounding below."
	case .Image:
		return "Change fit, rounding and border below."
	case .Center:
		return "Toggle the centered card below."
	case .Stack:
		return "Press the badge. Toggle it below."
	case .Toast:
		return "Push a toast. Pick a corner, or clear, below."
	case .List:
		return "Pick a row. Wheel, keys and Disabled below."
	case .Table:
		return "Pick a row, sort a header, drag a divider. Disabled below."
	case .Dialog:
		return "Open it. Toggle modal, backdrop, danger and close below."
	case .Spinner:
		return "Pick an animation. Toggle size and label below."
	case .File_Picker:
		return "Browse, clear, or simulate a drop below."
	case .Text_Area:
		return "Click and type multiple lines. Toggles below."
	case .Color_Picker:
		return "Drag the picker. Toggle alpha, swatches, disabled below."
	case .Wrap_Text:
		return "Type in the wrapped area. Up/Down cross wrapped lines."
	case .Menu_Bar:
		return "Alt/F10 focuses. Arrows move, Down opens, hover a submenu."
	case .Canvas_View:
		return "Move/click inside. Keys and wheel redraw a sub-rect."
	case .Refresh:
		return "Chips, segmented, select, nav rows, switches, settings card, type scale."
	case .Number_Input:
		return "Type a number, Enter commits clamped. Arrows and wheel step."
	case .Combo_Box:
		return "Type to filter, arrows move, Enter picks, Esc closes."
	case .Tree_View:
		return "Arrows move. Left/Right collapse/expand. Click a box to check."
	case .Collapsing_Header:
		return "Click a header (or Enter/Space) to toggle its section."
	case .Ime_Preedit:
		return "Compose with an IME: preedit underlines at the caret, commit lands it."
	}
	return ""
}

// --- frame tree ---

build_tree :: proc(s: ^State) {
	// Root grows to fill the whole surface: header, body, then the
	// fixed bottom status strip. Nothing below the sheet.
	ui.column(&s.ctx, {id = "root", gap = 0, pad = 0, grow = 1})
	build_top(s)
	ui.row(&s.ctx, {gap = 0, pad = 0, grow = 1})
	build_nav(s)
	build_main(s)
	ui.end(&s.ctx) // body
	build_status(s)
	ui.end(&s.ctx) // root
}

build_status :: proc(s: ^State) {
	ui.row(&s.ctx, {id = "status", gap = 8, pad = 6})
	ui.label(&s.ctx, "Event", {muted = true})
	ui.label(&s.ctx, event_text(s), {grow = 1})
	ui.end(&s.ctx)
}

build_top :: proc(s: ^State) {
	// Header (~42px). Custom mode: title plus ample blank drag
	// area on the left (see drag_region), inspector tools, then
	// ghost caption buttons whose glyphs are canvas strokes
	// (empty button text; accessible names carry the words).
	// Native mode: only the tool row — no title, no captions.
	cfg := window_config(s)
	ui.row(&s.ctx, {id = "top", gap = 8, pad = 8})
	if cfg.custom {
		ui.label(&s.ctx, "Onaz Playground", {id = "title"})
	}
	ui.label(&s.ctx, "", {grow = 1})
	if ui.button(&s.ctx, "Light" if s.dark else "Dark", {id = "dark-toggle", align = .Start}) {
		// The theme changes after commit: this frame still paints the old one.
		s.theme_toggle = true
		note(s, "Theme: Dark" if !s.dark else "Theme: Light")
	}
	if ui.button(&s.ctx, "Reset", {id = "reset", align = .Start}) {
		reset_specimens(s)
		note(s, "Reset to defaults")
	}
	if cfg.custom {
		build_caption_buttons(s, cfg)
	}
	ui.end(&s.ctx)
}

// build_caption_buttons builds the native-style window controls
// (custom mode only, after the inspector tools). The buttons are
// real ghost buttons — pointer, keyboard, focus and activation
// all come from onaz:ui — with blank text and an accessible name;
// paint_window_chrome strokes the glyphs over them. Fixed-size
// windows omit the maximize/restore button.
build_caption_buttons :: proc(s: ^State, cfg: Win_Cfg) {
	if ui.button(&s.ctx, "   ", {id = "window-minimize", kind = .Ghost, align = .Start, name = "Minimize"}) {
		s.win_action_pending = .Minimize
		note(s, "Window: minimize requested")
	}
	if cfg.resizable {
		max_name := "Restore" if cfg.maximized else "Maximize"
		if ui.button(&s.ctx, "   ", {id = "window-maximize", kind = .Ghost, align = .Start, name = max_name}) {
			s.win_action_pending = .Toggle_Maximize
			note(s, "Window: restore requested" if cfg.maximized else "Window: maximize requested")
		}
	}
	if ui.button(&s.ctx, "   ", {id = "window-close", kind = .Ghost, align = .Start, name = "Close"}) {
		s.close_requested = true
		note(s, "Close requested")
	}
}

build_nav :: proc(s: ^State) {
	// Single-column sidebar: one scroll viewport holds all
	// twenty-seven entries (~24px each) and scrolls cleanly
	// when the list exceeds the window height. The trailing
	// 12px spacer reserves the scrollbar lane
	// (theme.scrollbar_w) so button labels never run under
	// the slim scrollbar. Reserve fixed sidebar width that
	// bolding the selection never shifts the preview.
	ui.row(&s.ctx, {id = "nav", gap = 0, pad = 0, min_width = 148})
	ui.scroll_area(&s.ctx, {id = "nav-scroll", grow = 1, align = .Stretch})
	ui.row(&s.ctx, {gap = 0, pad = 6})
	ui.column(&s.ctx, {gap = 0, pad = 0, grow = 1})
	for title, i in component_titles {
		kind: ui.Button_Kind = .Primary if Component(i) == s.comp else .Ghost
		if ui.button(&s.ctx, title, {id = nav_ids[i], kind = kind}) {
			s.comp = Component(i)
			note(s, "Component: ", title)
		}
	}
	ui.end(&s.ctx)
	ui.spacer(&s.ctx, {size = 12})
	ui.end(&s.ctx)
	ui.end(&s.ctx) // scroll
	ui.end(&s.ctx) // nav
}

build_main :: proc(s: ^State) {
	ui.column(&s.ctx, {gap = 8, pad = 8, grow = 1})
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, comp_title(s.comp))
	ui.label(&s.ctx, comp_hint(s.comp), {muted = true, grow = 1})
	ui.end(&s.ctx)
	// Preview grows only for the scroll specimen (bounded viewport);
	// compact specimens size to content so Properties sit directly
	// under the preview, with the surplus below Properties.
	preview_grow: i32 = 1 if s.comp == .Scroll || s.comp == .List || s.comp == .Table || s.comp == .Text_Area || s.comp == .Color_Picker || s.comp == .Canvas_View || s.comp == .Wrap_Text || s.comp == .Tree_View || s.comp == .Ime_Preedit else 0
	ui.column(&s.ctx, {id = "preview", gap = 8, pad = 12, grow = preview_grow})
	build_specimen(s)
	ui.end(&s.ctx)
	build_props(s)
	spacer_grow: i32 = 0 if s.comp == .Scroll || s.comp == .List || s.comp == .Table || s.comp == .Text_Area || s.comp == .Color_Picker || s.comp == .Canvas_View || s.comp == .Wrap_Text || s.comp == .Tree_View || s.comp == .Ime_Preedit else 1
	ui.label(&s.ctx, "", {grow = spacer_grow})
	ui.end(&s.ctx)
}

// --- specimens (the live preview) ---

build_specimen :: proc(s: ^State) {
	switch s.comp {
	case .Button:
		specimen_button(s)
	case .Checkbox:
		specimen_checkbox(s)
	case .Text_Field:
		specimen_text_field(s)
	case .Progress:
		specimen_progress(s)
	case .Label:
		specimen_label(s)
	case .Scroll:
		specimen_scroll(s)
	case .Row:
		specimen_row(s)
	case .Column:
		specimen_column(s)
	case .Dropdown:
		specimen_dropdown(s)
	case .Select:
		specimen_select(s)
	case .Popover:
		specimen_popover(s)
	case .Popup:
		specimen_popup(s)
	case .Toggle:
		specimen_toggle(s)
	case .Radio:
		specimen_radio(s)
	case .Slider:
		specimen_slider(s)
	case .Separator:
		specimen_separator(s)
	case .Context_Menu:
		specimen_context_menu(s)
	case .Tooltip:
		specimen_tooltip(s)
	case .Button_Group:
		specimen_button_group(s)
	case .Container:
		specimen_container(s)
	case .Card:
		specimen_card(s)
	case .Group_Box:
		specimen_group_box(s)
	case .Grid:
		specimen_grid(s)
	case .Tabs:
		specimen_tabs(s)
	case .Split_Pane:
		specimen_split_pane(s)
	case .Icon_Button:
		specimen_icon_button(s)
	case .Image:
		specimen_image(s)
	case .Center, .Stack, .Toast:
		specimen_polish(s)
	case .List, .Table, .Dialog:
		specimen_data(s)
	case .Spinner, .File_Picker, .Text_Area, .Color_Picker:
		specimen_wave3(s)
	case .Wrap_Text:
		specimen_wrap_text(s)
	case .Menu_Bar:
		specimen_menu_bar(s)
	case .Canvas_View:
		specimen_canvas(s)
	case .Refresh:
		specimen_refresh(s)
	case .Number_Input:
		specimen_number_input(s)
	case .Combo_Box:
		specimen_combo_box(s)
	case .Tree_View:
		specimen_tree_view(s)
	case .Collapsing_Header:
		specimen_collapsing_header(s)
	case .Ime_Preedit:
		specimen_ime_preedit(s)
	}
}

specimen_checkbox :: proc(s: ^State) {
	if ui.checkbox(&s.ctx, strings.to_string(s.chk_label), &s.chk_checked, {id = "spec-checkbox", indeterminate = s.polish.chk_indet, disabled = s.chk_disabled, align = .Start}) {
		note(s, "Checkbox changed: ", fb_bool(s.chk_checked))
	}
}

specimen_text_field :: proc(s: ^State) {
	// Width comes from the preview column's stretch; the field
	// keeps its preferred height (never stretched vertically).
	if ui.text_field(&s.ctx, &s.text_value, {
		id = "spec-text", placeholder = strings.to_string(s.text_ph),
		password = s.polish.text_password, read_only = s.polish.text_read_only, invalid = s.polish.text_invalid,
		disabled = s.text_disabled,
	}) {
		note(s, "Text changed: '", strings.to_string(s.text_value), "'")
	}
}

specimen_progress :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.progress(&s.ctx, f32(s.progress_pct) / 100, {id = "spec-progress", indeterminate = s.polish.progress_indet, phase = s.polish.progress_phase, disabled = s.progress_disabled, grow = 1})
	ui.label(&s.ctx, "Indeterminate" if s.polish.progress_indet else pct_text(s, s.progress_pct))
	ui.end(&s.ctx)
}

specimen_label :: proc(s: ^State) {
	ui.label(&s.ctx, strings.to_string(s.label_text), {
		id = "spec-label", muted = s.label_muted, disabled = s.label_disabled, align = .Start,
	})
}

scroll_texts := [24]string{
	"Item 01 - first row", "Item 02", "Item 03", "Item 04",
	"Item 05", "Item 06", "Item 07", "Item 08",
	"Item 09", "Item 10", "Item 11", "Item 12",
	"Item 13", "Item 14", "Item 15", "Item 16",
	"Item 17", "Item 18", "Item 19", "Item 20",
	"Item 21", "Item 22", "Item 23", "Item 24 - last row",
}

specimen_scroll :: proc(s: ^State) {
	ui.scroll_area(&s.ctx, {id = "spec-scroll", grow = 1, align = .Stretch})
	ui.column(&s.ctx, {gap = 6, pad = 8})
	for text in scroll_texts[:clamp(int(s.scroll_rows), 0, len(scroll_texts))] {
		ui.label(&s.ctx, text, {align = .Start})
	}
	if ui.button(&s.ctx, "End", {align = .Start}) {
		note(s, "Button activated: End")
	}
	ui.end(&s.ctx)
	ui.end(&s.ctx)
}

specimen_row :: proc(s: ^State) {
	ui.row(&s.ctx, {id = "spec-row", gap = s.row_gap, pad = 8})
	grow_v: i32 = 1 if s.row_grow else 0
	if ui.button(&s.ctx, "Open", {id = "spec-row-open", grow = grow_v, align = .Start}) {
		note(s, "Row button: Open")
	}
	if ui.button(&s.ctx, "New", {grow = grow_v, align = .Start}) {
		note(s, "Row button: New")
	}
	if ui.button(&s.ctx, "Delete", {grow = grow_v, align = .Start}) {
		note(s, "Row button: Delete")
	}
	ui.end(&s.ctx)
}

specimen_column :: proc(s: ^State) {
	align_v: ui.Align = .Stretch if s.col_stretch else .Start
	ui.column(&s.ctx, {id = "spec-column", gap = s.col_gap, pad = 8, align = align_v})
	if ui.button(&s.ctx, "Top action", {align = align_v}) {
		note(s, "Column button: Top action")
	}
	if ui.button(&s.ctx, "Middle action", {align = align_v}) {
		note(s, "Column button: Middle action")
	}
	if ui.checkbox(&s.ctx, "Check the column", &s.col_checked, {id = "spec-col-check", align = align_v}) {
		note(s, "Checkbox changed: ", fb_bool(s.col_checked))
	}
	ui.end(&s.ctx)
}

// --- properties ---

build_props :: proc(s: ^State) {
	ui.column(&s.ctx, {id = "props", gap = 6, pad = 8})
	ui.label(&s.ctx, "Properties", {muted = true})
	switch s.comp {
	case .Button:
		props_button(s)
	case .Checkbox:
		props_checkbox(s)
	case .Text_Field:
		props_text_field(s)
	case .Progress:
		props_progress(s)
	case .Label:
		props_label(s)
	case .Scroll:
		props_scroll(s)
	case .Row:
		props_row(s)
	case .Column:
		props_column(s)
	case .Dropdown:
		props_dropdown(s)
	case .Select:
		props_select(s)
	case .Popover:
		props_popover(s)
	case .Popup:
		props_popup(s)
	case .Toggle:
		props_toggle(s)
	case .Radio:
		props_radio(s)
	case .Slider:
		props_slider(s)
	case .Separator:
		props_separator(s)
	case .Context_Menu:
		props_context_menu(s)
	case .Tooltip:
		props_tooltip(s)
	case .Button_Group:
		props_button_group(s)
	case .Container:
		props_container(s)
	case .Card:
		props_card(s)
	case .Group_Box:
		props_group_box(s)
	case .Grid:
		props_grid(s)
	case .Tabs:
		props_tabs(s)
	case .Split_Pane:
		props_split_pane(s)
	case .Icon_Button:
		props_icon_button(s)
	case .Image:
		props_image(s)
	case .Center, .Stack, .Toast:
		props_polish(s)
	case .List, .Table, .Dialog:
		props_data(s)
	case .Spinner, .File_Picker, .Text_Area, .Color_Picker:
		props_wave3(s)
	case .Wrap_Text, .Menu_Bar, .Canvas_View:
		props_ui3(s)
	case .Refresh:
		props_refresh(s)
	case .Number_Input:
		props_number_input(s)
	case .Combo_Box:
		props_combo_box(s)
	case .Tree_View:
		props_tree_view(s)
	case .Collapsing_Header:
		props_collapsing_header(s)
	case .Ime_Preedit:
		props_ime_preedit(s)
	}
	ui.end(&s.ctx)
}

// prop_toggle is one checkbox property row: it writes value and
// reports prefix plus On or Off.
prop_toggle :: proc(s: ^State, id, caption: string, value: ^bool, prefix: string) -> (changed: bool) {
	changed = ui.checkbox(&s.ctx, caption, value, {id = id, align = .Start})
	if changed {
		note(s, prefix, fb_bool(value^))
	}
	return changed
}

// prop_disabled is the Disabled checkbox of the specimens that have one.
prop_disabled :: proc(s: ^State, value: ^bool) {
	if ui.checkbox(&s.ctx, "Disabled", value, {id = "prop-disabled", align = .Start}) {
		note(s, comp_title(s.comp), " disabled: ", fb_bool(value^))
	}
}

// prop_text_row is a caption plus a growing text field over text.
prop_text_row :: proc(s: ^State, field_id, caption: string, text: ^strings.Builder, prefix: string, loc := #caller_location) {
	ui.row(&s.ctx, {gap = 8, pad = 0}, loc)
	ui.label(&s.ctx, caption)
	if ui.text_field(&s.ctx, text, {id = field_id, grow = 1}) {
		note(s, prefix, ": '", strings.to_string(text^), "'")
	}
	ui.end(&s.ctx)
}

// prop_choice is one button per name, the chosen value Primary.
// True when a button was pressed, also on the chosen one.
prop_choice :: proc(s: ^State, ids, names: []string, values: []$T, value: ^T) -> (pressed: bool) {
	for name, i in names {
		kind: ui.Button_Kind = .Primary if values[i] == value^ else .Default
		if ui.button(&s.ctx, name, {id = ids[i], kind = kind, align = .Start}) {
			value^ = values[i]
			pressed = true
		}
	}
	return pressed
}

props_checkbox :: proc(s: ^State) {
	prop_text_row(s, "prop-chk-label", "Label", &s.chk_label, "Checkbox label changed")
	prop_toggle(s, "prop-chk-indet", "Indeterminate", &s.polish.chk_indet, "Checkbox indeterminate: ")
	prop_disabled(s, &s.chk_disabled)
}

props_text_field :: proc(s: ^State) {
	prop_text_row(s, "prop-text-ph", "Placeholder", &s.text_ph, "Placeholder changed")
	prop_toggle(s, "prop-text-password", "Password", &s.polish.text_password, "Text password: ")
	prop_toggle(s, "prop-text-readonly", "Read-only", &s.polish.text_read_only, "Text read-only: ")
	prop_toggle(s, "prop-text-invalid", "Invalid", &s.polish.text_invalid, "Text invalid: ")
	prop_disabled(s, &s.text_disabled)
}

progress_step_ids := [5]string{"prop-prog-dec", "prop-prog-inc", "prop-prog-zero", "prop-prog-half", "prop-prog-full"}
progress_step_names := [5]string{"-10", "+10", "0%", "50%", "100%"}

props_progress :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Value")
	targets := [5]i32{s.progress_pct - 10, s.progress_pct + 10, 0, 50, 100}
	for name, i in progress_step_names {
		if ui.button(&s.ctx, name, {id = progress_step_ids[i], align = .Start}) {
			s.progress_pct = clamp(targets[i], 0, 100)
			note(s, "Progress: ", pct_text(s, s.progress_pct))
		}
	}
	ui.end(&s.ctx)
	prop_toggle(s, "prop-prog-indet", "Indeterminate", &s.polish.progress_indet, "Progress indeterminate: ")
	prop_phase_step(s)
	prop_disabled(s, &s.progress_disabled)
}

props_label :: proc(s: ^State) {
	prop_text_row(s, "prop-label-text", "Text", &s.label_text, "Label text changed")
	prop_toggle(s, "prop-label-muted", "Muted", &s.label_muted, "Label muted: ")
	prop_disabled(s, &s.label_disabled)
}

props_scroll :: proc(s: ^State) {
	ui.row(&s.ctx, {gap = 8, pad = 0})
	ui.label(&s.ctx, "Rows")
	if ui.button(&s.ctx, "Remove row", {align = .Start}) {
		set_scroll_rows(s, s.scroll_rows - 1)
	}
	if ui.button(&s.ctx, "Add row", {id = "prop-scroll-inc", align = .Start}) {
		set_scroll_rows(s, s.scroll_rows + 1)
	}
	ui.end(&s.ctx)
}

set_scroll_rows :: proc(s: ^State, rows: i32) {
	s.scroll_rows = clamp(rows, 4, 24)
	note(s, "Scroll rows: ", int_text(s, s.scroll_rows))
}

prop_gap_row :: proc(s: ^State, dec_id, inc_id: string, gap: ^i32, prefix: string, loc := #caller_location) {
	ui.row(&s.ctx, {gap = 8, pad = 0}, loc)
	ui.label(&s.ctx, "Gap")
	step: i32
	if ui.button(&s.ctx, "-", {id = dec_id, align = .Start}) {
		step = -4
	}
	if ui.button(&s.ctx, "+", {id = inc_id, align = .Start}) {
		step = 4
	}
	if step != 0 {
		gap^ = clamp(gap^ + step, 0, 32)
		note(s, prefix, int_text(s, gap^), " px")
	}
	ui.end(&s.ctx)
}

props_row :: proc(s: ^State) {
	prop_gap_row(s, "prop-row-gap-dec", "prop-row-gap-inc", &s.row_gap, "Row gap: ")
	prop_toggle(s, "prop-row-grow", "Grow buttons", &s.row_grow, "Row buttons grow: ")
}

props_column :: proc(s: ^State) {
	prop_gap_row(s, "prop-col-gap-dec", "prop-col-gap-inc", &s.col_gap, "Column gap: ")
	prop_toggle(s, "prop-col-stretch", "Stretch", &s.col_stretch, "Column stretch: ")
}
