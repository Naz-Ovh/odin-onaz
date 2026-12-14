// Widget tree build for the inspector. This file only builds the
// current frame and records provisional results into s.pend; it
// never mutates specimen state directly. Colours come solely from
// the theme (built-in button kinds paint theme.accent etc.), so the
// shared palette applies here without inspector changes.
package inspector

import ui "onaz:ui"

// --- widget helpers (latched errors surface at frame_end) ---

w_label :: proc(s: ^State, id: string, text: string, opts := ui.Label_Opts{}) {
	_ = ui.label(&s.ctx, id, text, opts)
}

w_button :: proc(s: ^State, id: string, text: string, opts := ui.Button_Opts{}) -> bool {
	clicked, _ := ui.button(&s.ctx, id, text, opts)
	return clicked
}

w_checkbox :: proc(s: ^State, id: string, text: string, value: bool, opts := ui.Checkbox_Opts{}) -> bool {
	v, _ := ui.checkbox(&s.ctx, id, text, value, opts)
	return v
}

w_text :: proc(s: ^State, id: string, value: string, opts := ui.Text_Field_Opts{}) -> ui.Text_Result {
	r, _ := ui.text_field(&s.ctx, id, value, opts)
	return r
}

w_open_col :: proc(s: ^State, id: string, opts := ui.Container_Opts{}) {
	_ = ui.column(&s.ctx, id, opts)
}

w_open_row :: proc(s: ^State, id: string, opts := ui.Container_Opts{}) {
	_ = ui.row(&s.ctx, id, opts)
}

w_close :: proc(s: ^State) {
	_ = ui.end(&s.ctx)
}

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

fb_add_int :: proc(s: ^State, v: i32) {
	if v == 0 {
		fb_add(s, "0")
		return
	}
	neg := v < 0
	u: u64 = u64(-i64(v)) if neg else u64(v)
	rev: [16]u8
	n := 0
	for u > 0 {
		rev[n] = u8('0' + u % 10)
		n += 1
		u /= 10
	}
	if neg {
		fb_add(s, "-")
	}
	for i := n - 1; i >= 0; i -= 1 {
		fb_add(s, string(rev[i:i + 1]))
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
	w_open_col(s, "root", {gap = 0, pad = 0, grow = 1})
	build_top(s)
	w_open_row(s, "body", {gap = 0, pad = 0, grow = 1})
	build_nav(s)
	build_main(s)
	w_close(s) // body
	build_status(s)
	w_close(s) // root
}

build_status :: proc(s: ^State) {
	w_open_row(s, "status", {gap = 8, pad = 6})
	w_label(s, "event-title", "Event", {muted = true})
	w_label(s, "event-value", event_text(s), {grow = 1})
	w_close(s)
}

build_top :: proc(s: ^State) {
	// Header (~42px). Custom mode: title plus ample blank drag
	// area on the left (see drag_region), inspector tools, then
	// ghost caption buttons whose glyphs are canvas strokes
	// (empty button text; accessible names carry the words).
	// Native mode: only the tool row — no title, no captions.
	cfg := window_config(s)
	w_open_row(s, "top", {gap = 8, pad = 8})
	if cfg.custom {
		w_label(s, "title", "Onaz Playground")
	}
	w_label(s, "top-spacer", "", {grow = 1})
	if w_button(s, "dark-toggle", "Light" if s.dark else "Dark", {align = .Start}) {
		s.pend.theme_toggle = true
		fb_clear(s)
		fb_add(s, "Theme: Dark" if !s.dark else "Theme: Light")
	}
	if w_button(s, "reset", "Reset", {align = .Start}) {
		s.pend.reset = true
		fb_clear(s)
		fb_add(s, "Reset to defaults")
	}
	if cfg.custom {
		build_caption_buttons(s, cfg)
	}
	w_close(s)
}

// build_caption_buttons builds the native-style window controls
// (custom mode only, after the inspector tools). The buttons are
// real ghost buttons — pointer, keyboard, focus and activation
// all come from onaz:ui — with blank text and an accessible name;
// paint_window_chrome strokes the glyphs over them. Fixed-size
// windows omit the maximize/restore button.
build_caption_buttons :: proc(s: ^State, cfg: Win_Cfg) {
	if w_button(s, "window-minimize", "   ", {kind = .Ghost, align = .Start, name = "Minimize"}) {
		s.pend.win_action_set = true
		s.pend.win_action = .Minimize
		fb_clear(s)
		fb_add(s, "Window: minimize requested")
	}
	if cfg.resizable {
		max_name := "Restore" if cfg.maximized else "Maximize"
		if w_button(s, "window-maximize", "   ", {kind = .Ghost, align = .Start, name = max_name}) {
			s.pend.win_action_set = true
			s.pend.win_action = .Toggle_Maximize
			fb_clear(s)
			fb_add(s, "Window: restore requested" if cfg.maximized else "Window: maximize requested")
		}
	}
	if w_button(s, "window-close", "   ", {kind = .Ghost, align = .Start, name = "Close"}) {
		s.pend.close_set = true
		fb_clear(s)
		fb_add(s, "Close requested")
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
	w_open_row(s, "nav", {gap = 0, pad = 0, min_width = 148})
	_ = ui.scroll_area(&s.ctx, "nav-scroll", {grow = 1, align = .Stretch})
	w_open_row(s, "nav-content-row", {gap = 0, pad = 6})
	w_open_col(s, "nav-content", {gap = 0, pad = 0, grow = 1})
	for i in 0..<COMPONENT_COUNT {
		build_nav_button(s, i)
	}
	w_close(s) // nav-content
	_ = ui.spacer(&s.ctx, "nav-scroll-clear", {size = 12})
	w_close(s) // nav-content-row
	w_close(s) // nav-scroll
	w_close(s) // nav
}

build_nav_button :: proc(s: ^State, i: int) {
	kind: ui.Button_Kind = .Primary if Component(i) == s.comp else .Ghost
	if w_button(s, nav_ids[i], component_titles[i], {kind = kind}) {
		s.pend.comp_set = true
		s.pend.comp = Component(i)
		fb_clear(s)
		fb_add(s, "Component: ")
		fb_add(s, component_titles[i])
	}
}

build_main :: proc(s: ^State) {
	w_open_col(s, "main", {gap = 8, pad = 8, grow = 1})
	w_open_row(s, "main-head", {gap = 8, pad = 0})
	w_label(s, "comp-title", comp_title(s.comp))
	w_label(s, "comp-hint", comp_hint(s.comp), {muted = true, grow = 1})
	w_close(s)
	// Preview grows only for the scroll specimen (bounded viewport);
	// compact specimens size to content so Properties sit directly
	// under the preview, with the surplus below Properties.
	preview_grow: i32 = 1 if s.comp == .Scroll || s.comp == .List || s.comp == .Table || s.comp == .Text_Area || s.comp == .Color_Picker || s.comp == .Canvas_View || s.comp == .Wrap_Text || s.comp == .Tree_View || s.comp == .Ime_Preedit else 0
	w_open_col(s, "preview", {gap = 8, pad = 12, grow = preview_grow})
	build_specimen(s)
	w_close(s)
	build_props(s)
	spacer_grow: i32 = 0 if s.comp == .Scroll || s.comp == .List || s.comp == .Table || s.comp == .Text_Area || s.comp == .Color_Picker || s.comp == .Canvas_View || s.comp == .Wrap_Text || s.comp == .Tree_View || s.comp == .Ime_Preedit else 1
	w_label(s, "main-spacer", "", {grow = spacer_grow})
	w_close(s)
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
	text := buf_string(s.chk_label[:], s.chk_label_len)
	v := w_checkbox(s, "spec-checkbox", text, s.chk_checked, {indeterminate = s.polish.chk_indet, disabled = s.chk_disabled, align = .Start})
	if v != s.chk_checked {
		s.pend.chk_checked_set = true
		s.pend.chk_checked = v
		fb_clear(s)
		fb_add(s, "Checkbox changed: ")
		fb_add(s, fb_bool(v))
	}
}

specimen_text_field :: proc(s: ^State) {
	// Width comes from the preview column's stretch; the field
	// keeps its preferred height (never stretched vertically).
	res := w_text(s, "spec-text", buf_string(s.text_value[:], s.text_value_len), {
		placeholder = buf_string(s.text_ph[:], s.text_ph_len),
		password = s.polish.text_password, read_only = s.polish.text_read_only, invalid = s.polish.text_invalid,
		disabled = s.text_disabled,
	})
	if res.changed {
		s.pend.text_target = .Text_Value
		s.pend.text_value = res.value
		fb_clear(s)
		fb_add(s, "Text changed: '")
		fb_add(s, res.value)
		fb_add(s, "'")
	}
}

specimen_progress :: proc(s: ^State) {
	w_open_row(s, "spec-progress-row", {gap = 8, pad = 0})
	_ = ui.progress(&s.ctx, "spec-progress", f32(s.progress_pct) / 100, {indeterminate = s.polish.progress_indet, phase = s.polish.progress_phase, disabled = s.progress_disabled, grow = 1})
	w_label(s, "spec-progress-value", "Indeterminate" if s.polish.progress_indet else pct_text(s, s.progress_pct))
	w_close(s)
}

specimen_label :: proc(s: ^State) {
	w_label(s, "spec-label", buf_string(s.label_text[:], s.label_text_len), {
		muted = s.label_muted, disabled = s.label_disabled, align = .Start,
	})
}

scroll_ids := [24]string{
	"scroll-item-00", "scroll-item-01", "scroll-item-02", "scroll-item-03",
	"scroll-item-04", "scroll-item-05", "scroll-item-06", "scroll-item-07",
	"scroll-item-08", "scroll-item-09", "scroll-item-10", "scroll-item-11",
	"scroll-item-12", "scroll-item-13", "scroll-item-14", "scroll-item-15",
	"scroll-item-16", "scroll-item-17", "scroll-item-18", "scroll-item-19",
	"scroll-item-20", "scroll-item-21", "scroll-item-22", "scroll-item-23",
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
	_ = ui.scroll_area(&s.ctx, "spec-scroll", {grow = 1, align = .Stretch})
	w_open_col(s, "spec-scroll-content", {gap = 6, pad = 8})
	rows := clamp(int(s.scroll_rows), 0, 24)
	for i in 0..<rows {
		w_label(s, scroll_ids[i], scroll_texts[i], {align = .Start})
	}
	if w_button(s, "spec-scroll-end", "End", {align = .Start}) {
		fb_clear(s)
		fb_add(s, "Button activated: End")
	}
	w_close(s)
	w_close(s)
}

specimen_row :: proc(s: ^State) {
	w_open_row(s, "spec-row", {gap = s.row_gap, pad = 8})
	grow_v: i32 = 1 if s.row_grow else 0
	if w_button(s, "spec-row-open", "Open", {grow = grow_v, align = .Start}) {
		fb_clear(s)
		fb_add(s, "Row button: Open")
	}
	if w_button(s, "spec-row-new", "New", {grow = grow_v, align = .Start}) {
		fb_clear(s)
		fb_add(s, "Row button: New")
	}
	if w_button(s, "spec-row-delete", "Delete", {grow = grow_v, align = .Start}) {
		fb_clear(s)
		fb_add(s, "Row button: Delete")
	}
	w_close(s)
}

specimen_column :: proc(s: ^State) {
	align_v: ui.Align = .Stretch if s.col_stretch else .Start
	w_open_col(s, "spec-column", {gap = s.col_gap, pad = 8, align = align_v})
	if w_button(s, "spec-col-top", "Top action", {align = align_v}) {
		fb_clear(s)
		fb_add(s, "Column button: Top action")
	}
	if w_button(s, "spec-col-mid", "Middle action", {align = align_v}) {
		fb_clear(s)
		fb_add(s, "Column button: Middle action")
	}
	v := w_checkbox(s, "spec-col-check", "Check the column", s.col_checked, {align = align_v})
	if v != s.col_checked {
		s.pend.col_checked_set = true
		s.pend.col_checked = v
		fb_clear(s)
		fb_add(s, "Checkbox changed: ")
		fb_add(s, fb_bool(v))
	}
	w_close(s)
}

// --- properties ---

build_props :: proc(s: ^State) {
	w_open_col(s, "props", {gap = 6, pad = 8})
	w_label(s, "props-title", "Properties", {muted = true})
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
	w_close(s)
}

// prop_disabled is the shared Disabled checkbox for specimens that
// support it. The pending value is routed by component at apply.
prop_disabled :: proc(s: ^State, current: bool) {
	v := w_checkbox(s, "prop-disabled", "Disabled", current, {align = .Start})
	if v != current {
		s.pend.disabled_set = true
		s.pend.disabled = v
		fb_clear(s)
		fb_add(s, comp_title(s.comp))
		fb_add(s, " disabled: ")
		fb_add(s, fb_bool(v))
	}
}

// prop_text_row is a caption plus a growing text field. Changed
// results stage into pend and land after commit.
prop_text_row :: proc(s: ^State, row_id: string, cap_id: string, field_id: string,
	caption: string, value: string, target: Text_Target, fb_prefix: string) {
	w_open_row(s, row_id, {gap = 8, pad = 0})
	w_label(s, cap_id, caption)
	res := w_text(s, field_id, value, {grow = 1})
	if res.changed {
		s.pend.text_target = target
		s.pend.text_value = res.value
		fb_clear(s)
		fb_add(s, fb_prefix)
		fb_add(s, ": '")
		fb_add(s, res.value)
		fb_add(s, "'")
	}
	w_close(s)
}

props_checkbox :: proc(s: ^State) {
	prop_text_row(s, "prop-chk-label-row", "prop-chk-label-cap", "prop-chk-label",
		"Label", buf_string(s.chk_label[:], s.chk_label_len), .Checkbox_Label, "Checkbox label changed")
	prop_toggle(s, "prop-chk-indet", "Indeterminate", &s.polish.chk_indet, &s.pend.polish.chk_indet_set, &s.pend.polish.chk_indet, "Checkbox indeterminate: ")
	prop_disabled(s, s.chk_disabled)
}

props_text_field :: proc(s: ^State) {
	prop_text_row(s, "prop-text-ph-row", "prop-text-ph-cap", "prop-text-ph",
		"Placeholder", buf_string(s.text_ph[:], s.text_ph_len), .Text_Placeholder, "Placeholder changed")
	prop_toggle(s, "prop-text-password", "Password", &s.polish.text_password, &s.pend.polish.text_password_set, &s.pend.polish.text_password, "Text password: ")
	prop_toggle(s, "prop-text-readonly", "Read-only", &s.polish.text_read_only, &s.pend.polish.text_read_only_set, &s.pend.polish.text_read_only, "Text read-only: ")
	prop_toggle(s, "prop-text-invalid", "Invalid", &s.polish.text_invalid, &s.pend.polish.text_invalid_set, &s.pend.polish.text_invalid, "Text invalid: ")
	prop_disabled(s, s.text_disabled)
}

props_progress :: proc(s: ^State) {
	w_open_row(s, "prop-prog-row", {gap = 8, pad = 0})
	w_label(s, "prop-prog-cap", "Value")
	if w_button(s, "prop-prog-dec", "-10", {align = .Start}) {
		set_progress(s, s.progress_pct - 10)
	}
	if w_button(s, "prop-prog-inc", "+10", {align = .Start}) {
		set_progress(s, s.progress_pct + 10)
	}
	if w_button(s, "prop-prog-zero", "0%", {align = .Start}) {
		set_progress(s, 0)
	}
	if w_button(s, "prop-prog-half", "50%", {align = .Start}) {
		set_progress(s, 50)
	}
	if w_button(s, "prop-prog-full", "100%", {align = .Start}) {
		set_progress(s, 100)
	}
	w_close(s)
	prop_toggle(s, "prop-prog-indet", "Indeterminate", &s.polish.progress_indet, &s.pend.polish.progress_indet_set, &s.pend.polish.progress_indet, "Progress indeterminate: ")
	prop_phase_step(s)
	prop_disabled(s, s.progress_disabled)
}

set_progress :: proc(s: ^State, pct: i32) {
	v := clamp(pct, 0, 100)
	s.pend.progress_set = true
	s.pend.progress_pct = v
	fb_clear(s)
	fb_add(s, "Progress: ")
	fb_add_int(s, v)
	fb_add(s, "%")
}

props_label :: proc(s: ^State) {
	prop_text_row(s, "prop-label-text-row", "prop-label-text-cap", "prop-label-text",
		"Text", buf_string(s.label_text[:], s.label_text_len), .Label_Text, "Label text changed")
	v := w_checkbox(s, "prop-label-muted", "Muted", s.label_muted, {align = .Start})
	if v != s.label_muted {
		s.pend.label_muted_set = true
		s.pend.label_muted = v
		fb_clear(s)
		fb_add(s, "Label muted: ")
		fb_add(s, fb_bool(v))
	}
	prop_disabled(s, s.label_disabled)
}

props_scroll :: proc(s: ^State) {
	w_open_row(s, "prop-scroll-row", {gap = 8, pad = 0})
	w_label(s, "prop-scroll-cap", "Rows")
	if w_button(s, "prop-scroll-dec", "Remove row", {align = .Start}) {
		set_scroll_rows(s, s.scroll_rows - 1)
	}
	if w_button(s, "prop-scroll-inc", "Add row", {align = .Start}) {
		set_scroll_rows(s, s.scroll_rows + 1)
	}
	w_close(s)
}

set_scroll_rows :: proc(s: ^State, rows: i32) {
	v := clamp(rows, 4, 24)
	s.pend.scroll_rows_set = true
	s.pend.scroll_rows = v
	fb_clear(s)
	fb_add(s, "Scroll rows: ")
	fb_add_int(s, v)
}

prop_gap_row :: proc(s: ^State, row_id: string, cap_id: string, dec_id: string, inc_id: string,
	current: i32, fb_prefix: string, is_row: bool) {
	w_open_row(s, row_id, {gap = 8, pad = 0})
	w_label(s, cap_id, "Gap")
	if w_button(s, dec_id, "-", {align = .Start}) {
		set_gap(s, current - 4, fb_prefix, is_row)
	}
	if w_button(s, inc_id, "+", {align = .Start}) {
		set_gap(s, current + 4, fb_prefix, is_row)
	}
	w_close(s)
}

set_gap :: proc(s: ^State, gap: i32, fb_prefix: string, is_row: bool) {
	v := clamp(gap, 0, 32)
	if is_row {
		s.pend.row_gap_set = true
		s.pend.row_gap = v
	} else {
		s.pend.col_gap_set = true
		s.pend.col_gap = v
	}
	fb_clear(s)
	fb_add(s, fb_prefix)
	fb_add_int(s, v)
	fb_add(s, " px")
}

props_row :: proc(s: ^State) {
	prop_gap_row(s, "prop-row-gap-row", "prop-row-gap-cap", "prop-row-gap-dec", "prop-row-gap-inc",
		s.row_gap, "Row gap: ", true)
	v := w_checkbox(s, "prop-row-grow", "Grow buttons", s.row_grow, {align = .Start})
	if v != s.row_grow {
		s.pend.row_grow_set = true
		s.pend.row_grow = v
		fb_clear(s)
		fb_add(s, "Row buttons grow: ")
		fb_add(s, fb_bool(v))
	}
}

props_column :: proc(s: ^State) {
	prop_gap_row(s, "prop-col-gap-row", "prop-col-gap-cap", "prop-col-gap-dec", "prop-col-gap-inc",
		s.col_gap, "Column gap: ", false)
	v := w_checkbox(s, "prop-col-stretch", "Stretch", s.col_stretch, {align = .Start})
	if v != s.col_stretch {
		s.pend.col_stretch_set = true
		s.pend.col_stretch = v
		fb_clear(s)
		fb_add(s, "Column stretch: ")
		fb_add(s, fb_bool(v))
	}
}
