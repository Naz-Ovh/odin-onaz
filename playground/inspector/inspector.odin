// Inspector state, public API and frame lifecycle for the Onaz
// component playground. The caller owns one stable State value and a
// host text interface; the inspector owns all UI storage inside State
// so steady-state input/draw allocate nothing of their own. See
// README.md for the host loop contract.
package inspector

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import overlay "onaz:ui/overlay"
import tooltip "onaz:ui/tooltip"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// Component selects which specimen the preview exercises.
Component :: enum {
	Button,
	Checkbox,
	Text_Field,
	Progress,
	Label,
	Scroll,
	Row,
	Column,
	Dropdown,
	Select,
	Popover,
	Popup,
	Toggle,
	Radio,
	Slider,
	Separator,
	Context_Menu,
	Tooltip,
	Button_Group,
	Container,
	Card,
	Group_Box,
	Grid,
	Tabs,
	Split_Pane,
	Icon_Button,
	Image,
	Center,
	Stack,
	Toast,
	List,
	Table,
	Dialog,
	Spinner,
	File_Picker,
	Text_Area,
	Color_Picker,
	Wrap_Text,
	Menu_Bar,
	Canvas_View,
	Refresh,
	Number_Input,
	Combo_Box,
	Tree_View,
	Collapsing_Header,
	Ime_Preedit,
}

COMPONENT_COUNT :: 40
NODE_COUNT :: 204 // UIM: Node grew (icon refs, rich cells, search hints); slab shrinks to hold the 256 KiB State budget (wave3_specimens_test)
ANIM_POOL :: 40 // U12: ui side-pool storage inside State (slack-checked vs the budget test)
STRING_HALF :: 8192
DAMAGE_COUNT :: 32
TEXT_MAX :: 64
EVENT_MAX :: 160

component_names := [COMPONENT_COUNT]string{
	"button", "checkbox", "text-field", "progress",
	"label", "scroll", "row", "column", "dropdown", "select",
	"popover", "popup", "toggle", "radio", "slider", "separator",
	"context-menu", "tooltip", "button-group",
	"container", "card", "group-box", "grid", "tabs", "split-pane",
	"icon-button", "image", "center", "stack", "toast", "list",
	"table", "dialog", "spinner", "file-picker", "text-area", "color-picker",
	"wrap-text", "menu-bar", "canvas-view",
}

// Extra components beyond the shipped forty: reachable by
// name (just playground <name>) but deliberately absent from
// the sidebar list, whose rendering is part of the frozen
// snapshot pages for the first forty.
extra_component_names := [6]string{"refresh", "number-input", "combo-box", "tree-view", "collapsing-header", "ime-preedit"}
extra_component_titles := [6]string{"UI refresh", "Number input", "Combo box", "Tree view", "Collapsing header", "IME preedit"}

component_titles := [COMPONENT_COUNT]string{
	"Button", "Checkbox", "Text field", "Progress",
	"Label", "Scroll", "Row", "Column", "Dropdown", "Select",
	"Popover", "Popup", "Toggle", "Radio", "Slider", "Separator",
	"Context-menu", "Tooltip", "Button group",
	"Container", "Card", "Group box", "Grid", "Tabs", "Split pane",
	"Icon button", "Image", "Center", "Stack", "Toast", "List",
	"Table", "Dialog", "Spinner", "File picker", "Text area", "Color picker",
	"Wrap text", "Menu bar", "Canvas view",
}

nav_ids := [COMPONENT_COUNT]string{
	"nav-0", "nav-1", "nav-2", "nav-3",
	"nav-4", "nav-5", "nav-6", "nav-7", "nav-8", "nav-9",
	"nav-10", "nav-11", "nav-12", "nav-13", "nav-14", "nav-15",
	"nav-16", "nav-17", "nav-18", "nav-19", "nav-20", "nav-21",
	"nav-22", "nav-23", "nav-24", "nav-25", "nav-26",
	"nav-27", "nav-28", "nav-29", "nav-30", "nav-31", "nav-32",
	"nav-33", "nav-34", "nav-35", "nav-36", "nav-37", "nav-38", "nav-39",
}

// Text_Target names the editable buffer a provisional text edit
// belongs to; the edit is copied only after a committed frame.
Text_Target :: enum {
	None,
	Button_Label,
	Checkbox_Label,
	Text_Value,
	Text_Placeholder,
	Label_Text,
	Popover_Body,
	Popup_Confirm,
}

// Pending collects provisional build results until frame_end commits.
// Nothing here is applied to specimen state before commit (ui frame
// contract), so a rolled-back frame can never double-apply a click.
Pending :: struct {
	comp_set:    bool,
	comp:        Component,
	theme_toggle: bool,
	reset:       bool,
	close_set:    bool,
	win_action_set: bool,
	win_action:   Window_Action,
	ov_open_set:   bool,
	dd_sel_set:    bool,
	dd_sel:        int,
	dd_clear_set:  bool,
	sel_sel_set:   bool,
	sel_sel:       int,
	text_target: Text_Target,
	text_value:  string, // slice into the ui staging half, same frame only
	// UI3 specimen pending results (wrap-text / menu-bar).
	ta_wrap_set:  bool,
	ta_wrap_value: string,
	mb_open_set:  bool,
	mb_open:      int,
	ui3_disabled_set: bool,
	ui3_disabled: bool,

	btn_kind_set:     bool,
	btn_kind:         ui.Button_Kind,
	disabled_set:     bool,
	disabled:         bool,
	chk_checked_set:  bool,
	chk_checked:      bool,
	label_muted_set:  bool,
	label_muted:      bool,
	progress_set:     bool,
	progress_pct:     i32,
	scroll_rows_set:  bool,
	scroll_rows:      i32,
	row_gap_set:      bool,
	row_gap:          i32,
	row_grow_set:     bool,
	row_grow:         bool,
	col_gap_set:      bool,
	col_gap:          i32,
	col_stretch_set:  bool,
	col_stretch:      bool,
	col_checked_set:  bool,
	col_checked:      bool,
	tog_on_set:       bool,
	tog_on:           bool,
	radio_sel_set:    bool,
	radio_sel:        int,
	slider_val_set:   bool,
	slider_val:       f32,
	slider_step_set:  bool,
	slider_stepped:   bool,
	sep_size_set:     bool,
	sep_size:         i32,
	tt_side_set:      bool,
	tt_side:          int,
	tt_instant_set:   bool,
	tt_instant:       bool,
	ctx_anchor_clear_set: bool,
	ctx_clear_set:        bool,
	btn_rounding_set:     bool,
	btn_rounding:         ui.Button_Rounding,
	btn_corners_set:      bool,
	btn_corners:          canvas.Corner_Radii,
	grp_vertical_set:     bool,
	grp_vertical:         bool,
	grp_rounding_set:     bool,
	grp_rounding:         ui.Button_Rounding,
	grp_corners_set:      bool,
	grp_corners:          canvas.Corner_Radii,
	grp_sel_set:          bool,
	grp_sel:              int,
	w2_cont_h_set: bool,
	w2_cont_horizontal: bool,
	w2_cont_bordered_set: bool,
	w2_cont_bordered: bool,
	w2_cont_rounding_set: bool,
	w2_cont_rounding: ui.Button_Rounding,
	w2_card_title_set: bool,
	w2_card_title: bool,
	w2_card_rounding_set: bool,
	w2_card_rounding: ui.Button_Rounding,
	w2_gb_resume_set: bool,
	w2_gb_resume: bool,
	w2_gb_verify_set: bool,
	w2_gb_verify: bool,
	w2_grid_cols_set: bool,
	w2_grid_cols: int,
	w2_tabs_active_set: bool,
	w2_tabs_active: int,
	w2_split_ratio_set: bool,
	w2_split_ratio: f32,
	w2_split_vertical_set: bool,
	w2_split_vertical: bool,
	w2_icon_idx_set: bool,
	w2_icon_idx: int,
	w2_icon_kind_set: bool,
	w2_icon_kind: ui.Button_Kind,
	w2_icon_pressed_set: bool,
	w2_icon_pressed: bool,
	w2_icon_rounding_set: bool,
	w2_icon_rounding: ui.Button_Rounding,
	w2_img_fit_set: bool,
	w2_img_fit: ui.Image_Fit,
	w2_img_rounding_set: bool,
	w2_img_rounding: ui.Button_Rounding,
	w2_img_bordered_set: bool,
	w2_img_bordered: bool,
	w2_img_empty_set: bool,
	w2_img_empty: bool,
	w2: Wave2_Pending,
	polish: Polish_Pending,
	data: Data_Pending,
	w3: Wave3_Pending,
	refresh: Refresh_Pending,
	uwid: Uwid_Pending,
}

// State is the whole inspector. The zero value is valid but
// uninitialised: input and draw reject it until init succeeds. The
// caller must keep the State address stable after init (the ui
// context points at State storage and State theme).
State :: struct {
	initialized: bool,
	ctx:         ui.Context,
	th:          theme.Theme,
	nodes:       [NODE_COUNT]ui.Node,
	strings_a:   [STRING_HALF]u8,
	strings_b:   [STRING_HALF]u8,
	damage:      [DAMAGE_COUNT]canvas.Rect,
	dl:          dl.List,

	comp: Component,
	dark: bool,
	scale_permille: i32, // frame scale for draw (0 = 1000); snapshot --scale
	// Latched by a committed Close click; see should_close.
	close_requested: bool,
	// Window chrome configuration: desired (configure_window)
	// vs applied (last begun frame). Unset = custom resizable.
	win_cfg_set:     bool,
	win_desired:     Win_Cfg,
	applied_cfg_set: bool,
	applied_cfg:     Win_Cfg,
	win_action_pending: Window_Action,
	// Set when a committed frame toggled the theme. The full damage
	// is applied in ack, after the ack gate resets painted damage.
	pending_theme_damage: bool,

	have_canvas:  bool,
	last_pixels:  rawptr,
	last_w:       i32,
	last_h:       i32,
	last_stride:  i32,
	// Post-frame stamps active at the last draw (toast,
	// overlay, dialog, color popover, tooltip): those frames
	// already repaint in full, and painted_damage reports the
	// full surface for them so a partial pool copy can never
	// drop a stamp drawn after the ui paint. See
	// polish_specimens.odin painted_damage.
	stamp_full:   bool,
	full_dmg:     [1]canvas.Rect,

	btn_label:      [TEXT_MAX]u8,
	btn_label_len:  int,
	btn_kind:       ui.Button_Kind,
	btn_disabled:   bool,
	btn_rounding:   ui.Button_Rounding,
	btn_corners:    canvas.Corner_Radii,
	grp_vertical:   bool,
	grp_rounding:   ui.Button_Rounding,
	grp_corners:    canvas.Corner_Radii,
	grp_selected:   int,
	grp_disabled:   bool,
	chk_label:      [TEXT_MAX]u8,
	chk_label_len:  int,
	chk_checked:    bool,
	chk_disabled:   bool,
	text_value:     [TEXT_MAX]u8,
	text_value_len: int,
	text_ph:        [TEXT_MAX]u8,
	text_ph_len:    int,
	text_disabled:  bool,
	progress_pct:   i32,
	progress_disabled: bool,
	label_text:     [TEXT_MAX]u8,
	label_text_len: int,
	label_muted:    bool,
	label_disabled: bool,
	scroll_rows:    i32,
	row_gap:        i32,
	row_grow:       bool,
	col_gap:        i32,
	col_stretch:    bool,
	col_checked:    bool,

	ov: overlay.State,
	ov_open_pending: bool,
	dd_selected:    int,
	dd_last:        int,
	dd_disabled:    bool,
	sel_selected:   int,
	sel_disabled:   bool,
	pop_body:       [TEXT_MAX]u8,
	pop_body_len:   int,
	pop_disabled:   bool,
	popup_confirm:  [TEXT_MAX]u8,
	popup_confirm_len: int,
	popup_disabled: bool,

	tog_on:         bool,
	tog_disabled:   bool,
	radio_selected:  int,
	radio_disabled:  bool,
	slider_val:      f32,
	slider_stepped:  bool,
	slider_disabled: bool,
	sep_size:        i32,
	ctx_disabled:    bool,
	ctx_last:        int,
	ctx_anchor:      canvas.Rect,
	ctx_anchor_set:  bool,
	tt:              tooltip.State,
	tt_side:         int,
	tt_instant:      bool,
	tt_now_ms:       u64,
	tt_clock_set:    bool,

	w2_cont_horizontal: bool,
	w2_cont_bordered: bool,
	w2_cont_rounding: ui.Button_Rounding,
	w2_card_title: bool,
	w2_card_rounding: ui.Button_Rounding,
	w2_gb_resume: bool,
	w2_gb_verify: bool,
	w2_grid_cols: int,
	w2_tabs_active: int,
	w2_tabs_disabled: bool,
	w2_split_ratio: f32,
	w2_split_vertical: bool,
	w2_icon_idx: int,
	w2_icon_kind: ui.Button_Kind,
	w2_icon_pressed: bool,
	w2_icon_disabled: bool,
	w2_icon_rounding: ui.Button_Rounding,
	w2_img_fit: ui.Image_Fit,
	w2_img_rounding: ui.Button_Rounding,
	w2_img_bordered: bool,
	w2_img_empty: bool,
	w2: Wave2_State,
	polish: Polish_State,
	data: Data_State,
	w3: Wave3_State,
	refresh: Refresh_State,
	uwid: Uwid_State,
	// UI3 specimens: wrapped text area buffer, menu-bar open
	// mirror, canvas-view callback bundle and pointer state.
	ta_wrap_buf: [512]u8,
	ta_wrap_len: int,
	mb_open:     int,
	ui3_disabled: bool,
	ov_now_ms:   u64,
	cv_cbs:      ui.Canvas_Cbs,
	cv_x:        i32,
	cv_y:        i32,
	cv_events:   int,
	cv_last_key: int,
	w2_img_pixels: ^[WAVE2_IMAGE_W * WAVE2_IMAGE_H]u32, // -> insp_w2_pixels

	// UI2: shortcut registry + undo ring + selection bitsets.
	shortcuts: [16]ui.Shortcut,
	sc_buf: [32]u8,
	snaps: [8]ui.Undo_Snap,
	snap_bufs: ^[8][256]u8, // -> insp_snap_bufs
	list_bits: [1250]u8,
	list_sel: ui.Bitset_Sel,
	table_bits: [250]u8,
	table_sel: ui.Bitset_Sel,
	event_buf: [EVENT_MAX]u8,
	event_len: int,
	pend:      Pending,
	pend_fb:   [EVENT_MAX]u8,
	pend_fb_len: int,
	scratch:   [32]u8,
	scratch_len: int,
}

// valid_component accepts the names listed in component_names.
valid_component :: proc(name: string) -> bool {
	_, ok := component_from_name(name)
	return ok
}

component_from_name :: proc(name: string) -> (Component, bool) {
	for n, i in component_names {
		if n == name {
			return Component(i), true
		}
	}
	for n, i in extra_component_names {
		if n == name {
			return Component(40 + i), true
		}
	}
	return .Button, false
}

// reset_specimens restores every specimen default. Selection, theme
// and the event line are the caller's to keep or change separately.
reset_specimens :: proc(s: ^State) {
	s.btn_label_len = set_buf(s.btn_label[:], "Save changes")
	s.btn_kind = .Primary
	s.btn_disabled = false
	s.chk_label_len = set_buf(s.chk_label[:], "Auto-resume downloads")
	s.chk_checked = true
	s.chk_disabled = false
	s.text_value_len = set_buf(s.text_value[:], "quarterly-report.odin")
	s.text_ph_len = set_buf(s.text_ph[:], "File name")
	s.text_disabled = false
	s.progress_pct = 62
	s.progress_disabled = false
	s.label_text_len = set_buf(s.label_text[:], "Dense, quiet desktop controls.")
	s.label_muted = false
	s.label_disabled = false
	s.scroll_rows = 12
	s.row_gap = 8
	s.row_grow = false
	s.col_gap = 8
	s.col_stretch = true
	s.col_checked = true
	s.dd_selected = 0
	s.dd_last = -1
	s.dd_disabled = false
	s.sel_selected = 1
	s.sel_disabled = false
	s.pop_body_len = set_buf(s.pop_body[:], "Pressed states, focus and feedback, live.")
	s.pop_disabled = false
	s.popup_confirm_len = set_buf(s.popup_confirm[:], "Clear")
	s.popup_disabled = false
	reset_controls_specimens(s)
	reset_containers_specimens(s)
	reset_wave2_specimens(s)
	reset_polish_specimens(s)
	reset_data_specimens(s)
	reset_wave3_specimens(s)
	reset_ui3_specimens(s)
	reset_refresh_specimens(s)
	reset_uwid_specimens(s)
}

insp_snap_bufs: [8][256]u8
insp_w2_pixels: [WAVE2_IMAGE_W * WAVE2_IMAGE_H]u32

