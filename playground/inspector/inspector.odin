// Inspector state, public API and frame lifecycle for the Onaz
// component playground. The caller owns one stable State value and a
// host text interface; the inspector owns all UI storage inside State
// so steady-state input/draw allocate nothing of their own. See
// README.md for the host loop contract.
package inspector

import "onaz:gfx/canvas"
import dialog "onaz:ui/dialog"
import overlay "onaz:ui/overlay"
import tooltip "onaz:ui/tooltip"
import toast "onaz:ui/toast"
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
}

COMPONENT_COUNT :: 40
NODE_COUNT :: 224 // UIS: Node grew by two Style slots; slab shrinks to hold the 256 KiB State budget (wave3_specimens_test)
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
extra_component_names := [1]string{"refresh"}
extra_component_titles := [1]string{"UI refresh"}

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

	comp: Component,
	dark: bool,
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
	if name == extra_component_names[0] {
		return .Refresh, true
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
}

insp_snap_bufs: [8][256]u8
insp_w2_pixels: [WAVE2_IMAGE_W * WAVE2_IMAGE_H]u32

// init binds host text and the first specimen. A failed init leaves
// the State zeroed and uninitialised. Theme uses the built-in light
// defaults; the Dark control switches to the built-in dark defaults.
// The host text context must outlive the State.
init :: proc(s: ^State, text: ui.Text_Iface, component: string) -> bool {
	return init_with_caches(s, text, component, nil, nil)
}

// init_with_caches is init plus caller-owned text measurement
// cache storage for the ui context (PF2; nil slices disable
// the caches). The slices must outlive the State.
init_with_caches :: proc(s: ^State, text: ui.Text_Iface, component: string, measure_cache: []ui.Measure_Cache_Entry, para_cache: []ui.Para_Cache_Entry) -> bool {
	if s == nil {
		return false
	}
	s^ = {}
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	comp, ok := component_from_name(component)
	if !ok {
		return false
	}
	theme.init(&s.th)
	cfg := ui.Config{
		nodes = s.nodes[:], strings_a = s.strings_a[:], strings_b = s.strings_b[:],
		damage = s.damage[:], theme = &s.th, text = text,
		clipboard = ui.Clipboard_Iface{ctx = &s.polish, get = polish_clip_get, set = polish_clip_set},
	}
	cfg.measure_cache = measure_cache
	cfg.para_cache = para_cache
	cfg.shortcuts = s.shortcuts[:]
	cfg.undo_snaps = s.snaps[:]
	s.snap_bufs = &insp_snap_bufs
	s.w2_img_pixels = &insp_w2_pixels
	ui.bitset_sel_init(&s.list_sel, s.list_bits[:], 10000)
	ui.bitset_sel_init(&s.table_sel, s.table_bits[:], 2000)
	for i in 0..<len(s.snap_bufs^) {
		s.snaps[i].bytes = s.snap_bufs^[i][:]
	}
	if err := ui.context_init(&s.ctx, cfg); err != nil {
		s^ = {}
		return false
	}
	s.comp = comp
	reset_specimens(s)
	s.event_len = set_buf(s.event_buf[:], "Ready")
	s.initialized = true
	register_shortcuts(s)
	return true
}

// set_dark switches the inspector theme (the snapshot --dark
// route and the top-bar Dark toggle share this path). Safe on
// an uninitialised State (a no-op) and idempotent.
set_dark :: proc(s: ^State, dark: bool) {
	if s == nil || !s.initialized || s.dark == dark {
		return
	}
	s.dark = dark
	if dark {
		theme.init_dark(&s.th)
	} else {
		theme.init(&s.th)
	}
	s.pending_theme_damage = true
}

// input forwards one host event to the ui core. It returns true on
// success, including events the core did not consume (hover moves,
// keys with no focus target). It returns false for an uninitialised
// State, or when a painted frame still awaits ack: the host must
// present and ack before more input, per the ui frame contract.
input :: proc(s: ^State, ev: ui.Event) -> bool {
	if s == nil || !s.initialized {
		return false
	}
	if ui.context_needs_ack(&s.ctx) {
		return false
	}
	if overlay.is_open(&s.ov) {
		// Modal capture: the overlay owns this event. Base widgets
		// under it can never be pressed through.
		if pd, ok := ev.(ui.Pointer_Down); ok {
			overlay.input_tick(&s.ov, pd.time_ms)
		}
		res := overlay.input(&s.ov, ev)
		if res.closed {
			on_overlay_closed(s, res)
			// The trigger keeps keyboard focus unless the window itself lost it.
			clear: ui.Event = ui.Cancel{}
			if focus, ok := ev.(ui.Window_Focus); ok && !focus.gained {
				clear = focus
			}
			_, err := ui.dispatch(&s.ctx, clear)
			return err == nil
		}
		return true
	}
	if data_input_dialog(s, ev) {
		return true
	}
	res := toast.input(&s.polish.toast, ev)
	if res.handled {
		on_toast_result(s, res)
		return true
	}
	if wave3_color_input(s, ev) {
		return true
	}
	if pd, ok := ev.(ui.Pointer_Down); ok && try_context_menu_right_click(s, pd) {
		return true
	}
	_, err := ui.dispatch(&s.ctx, ev)
	if act, ok := ui.shortcut_pending(&s.ctx); ok {
		fb_clear(s)
		fb_add(s, "Shortcut: ")
		fb_add(s, act)
		commit_event(s)
	}
	return err == nil
}

// ack settles the painted frame with the ui core, then applies any
// deferred full damage from a theme toggle. Calling ack when no
// frame awaits acknowledgement is a no-op.
ack :: proc(s: ^State, presented: bool) {
	if s == nil || !s.initialized {
		return
	}
	if ui.context_needs_ack(&s.ctx) {
		_ = ui.context_present_ack(&s.ctx, presented)
	}
	if s.pending_theme_damage {
		s.pending_theme_damage = false
		_ = ui.context_theme_changed(&s.ctx)
	}
}

// should_close reports a committed Close click (header button
// "window-close"). The flag latches until re-init; the host polls
// it after ack and owns the window itself.
should_close :: proc(s: ^State) -> bool {
	return s != nil && s.initialized && s.close_requested
}

// draw builds and paints one inspector frame into c (scale 1x, so
// c width/height are the viewport). again is true only when applying
// this committed frame changed inspector state and one more frame is
// needed to paint the result (new specimen, new label, theme, event
// line); an idle redraw returns again=false. ok is false when no
// frame could be built: uninitialised State, bad canvas, an ack
// still outstanding, or a rolled-back frame. A committed frame
// returns ok=true even if a paint run failed; the failed rects are
// retained by the ack gate for the next draw.
draw :: proc(s: ^State, c: canvas.Canvas) -> (again: bool, ok: bool) {
	if s == nil || !s.initialized {
		return false, false
	}
	if c.width <= 0 || c.height <= 0 || c.stride < c.width {
		return false, false
	}
	if i64(c.stride) * i64(c.height) > i64(len(c.pixels)) {
		return false, false
	}
	if ui.context_needs_ack(&s.ctx) {
		return false, false
	}
	pix: rawptr = nil
	if len(c.pixels) > 0 {
		pix = rawptr(&c.pixels[0])
	}
	switched := s.have_canvas && (pix != s.last_pixels || c.width != s.last_w ||
		c.height != s.last_h || c.stride != s.last_stride)
	if switched {
		// Host double-buffer switch (or a fresh buffer): incremental
		// paint would leave stale pixels, so force a full repaint.
		_ = ui.context_damage_all(&s.ctx)
	}
	if overlay.is_open(&s.ov) || dialog.is_open(&s.data.dialog) || wave3_color_popover_open(s) {
		// Every overlay frame repaints the base in full, then the
		// overlay stamps over it (see the end of draw).
		_ = ui.context_damage_all(&s.ctx)
	}
	desired_cfg := window_config(s)
	if desired_cfg != applied_window_config(s) {
		// Window mode changed since the last begun frame: force a
		// full repaint so no stale chrome survives anywhere.
		_ = ui.context_damage_all(&s.ctx)
	}
	if overlay.is_open(&s.ov) {
		s.ov_now_ms += 16 // nominal frame step for hover delays
		overlay.input_tick(&s.ov, s.ov_now_ms)
	}
	tt_changed := update_tooltip_before_frame(s)
	toast_changed := update_toast_before_frame(s)
	w3_changed := wave3_before_frame(s)
	if err := ui.frame_begin(&s.ctx, c, c.width, c.height, 1000); err != nil {
		return false, false
	}
	s.applied_cfg = desired_cfg
	s.applied_cfg_set = true
	s.have_canvas = true
	s.last_pixels = pix
	s.last_w, s.last_h, s.last_stride = c.width, c.height, c.stride
	s.pend = {}
	s.pend_fb_len = 0
	s.stamp_full = false
	build_tree(s)
	committed, _ := ui.frame_end(&s.ctx)
	if !committed {
		s.pend = {}
		s.pend_fb_len = 0
		return false, false
	}
	again = apply_pending(s)
	if tt_changed || toast_changed || w3_changed {
		again = true
	}
	surface := c
	paint_separators(s, &surface)
	paint_window_chrome(s, &surface)
	if s.ov_open_pending {
		// Opened only from a committed trigger activation, and
		// before the trigger chevron flips to its open direction.
		s.ov_open_pending = false
		overlay.open(&s.ov, overlay_config(s))
	}
	paint_trigger_chevrons(s, &surface)
	paint_toast_stamp(s, &surface)
	paint_dialog_stamp(s, &surface)
	paint_color_stamp(s, &surface)
	ov_ok := true
	if overlay.is_open(&s.ov) {
		ov_ok = overlay.draw(&s.ov, surface, overlay_config(s), s.ctx.text, s.th)
	}
	paint_tooltip_stamp(s, &surface)
	s.stamp_full = toast.count(&s.polish.toast) > 0 || overlay.is_open(&s.ov) ||
		dialog.is_open(&s.data.dialog) || wave3_color_popover_open(s) ||
		tooltip.is_visible(&s.tt)
	return again, ov_ok
}

apply_scalars :: proc(s: ^State, p: Pending) -> bool {
	again := false
	if p.btn_kind_set {
		s.btn_kind = p.btn_kind
		again = true
	}
	if p.disabled_set {
		switch s.comp {
		case .Button:
			s.btn_disabled = p.disabled
		case .Checkbox:
			s.chk_disabled = p.disabled
		case .Text_Field:
			s.text_disabled = p.disabled
		case .Progress:
			s.progress_disabled = p.disabled
		case .Label:
			s.label_disabled = p.disabled
		case .Dropdown:
			s.dd_disabled = p.disabled
		case .Select:
			s.sel_disabled = p.disabled
		case .Popover:
			s.pop_disabled = p.disabled
		case .Popup:
			s.popup_disabled = p.disabled
		case .Toggle:
			s.tog_disabled = p.disabled
		case .Radio:
			s.radio_disabled = p.disabled
		case .Slider:
			s.slider_disabled = p.disabled
		case .Context_Menu:
			s.ctx_disabled = p.disabled
		case .Button_Group:
			s.grp_disabled = p.disabled
		case .List:
			s.data.list_disabled = p.disabled
		case .Table:
			s.data.table_disabled = p.disabled
		case .Tabs:
			s.w2_tabs_disabled = p.disabled
		case .Icon_Button:
			s.w2_icon_disabled = p.disabled
		case .Scroll, .Row, .Column, .Separator, .Toast, .Dialog, .Spinner, .File_Picker, .Text_Area, .Color_Picker, .Wrap_Text, .Menu_Bar, .Canvas_View, .Refresh, .Tooltip, .Container, .Card, .Group_Box, .Grid, .Split_Pane, .Image, .Center, .Stack:
		}
		again = true
	}
	if p.chk_checked_set {
		s.chk_checked = p.chk_checked
		again = true
	}
	if p.label_muted_set {
		s.label_muted = p.label_muted
		again = true
	}
	if p.progress_set {
		s.progress_pct = clamp(p.progress_pct, 0, 100)
		again = true
	}
	if p.scroll_rows_set {
		s.scroll_rows = clamp(p.scroll_rows, 4, 24)
		again = true
	}
	if p.row_gap_set {
		s.row_gap = clamp(p.row_gap, 0, 32)
		again = true
	}
	if p.row_grow_set {
		s.row_grow = p.row_grow
		again = true
	}
	if p.col_gap_set {
		s.col_gap = clamp(p.col_gap, 0, 32)
		again = true
	}
	if p.col_stretch_set {
		s.col_stretch = p.col_stretch
		again = true
	}
	if p.col_checked_set {
		s.col_checked = p.col_checked
		again = true
	}
	return again
}

// apply_pending moves provisional build results into specimen state
// after a committed frame. Any applied change needs one more frame
// to paint its result, except damage the ui core already painted
// this frame (hover, press, caret) which needs none.
apply_pending :: proc(s: ^State) -> bool {
	p := s.pend
	again := false
	if p.reset {
		reset_specimens(s)
		again = true
	}
	if apply_text_target(s, p) {
		again = true
	}
	if apply_scalars(s, p) {
		again = true
	}
	if apply_ui3_pending(s, p) {
		again = true
	}
	if p.comp_set {
		s.comp = p.comp
		again = true
	}
	if p.theme_toggle {
		s.dark = !s.dark
		if s.dark {
			theme.init_dark(&s.th)
		} else {
			theme.init(&s.th)
		}
		s.pending_theme_damage = true
		again = true
	}
	if p.win_action_set {
		s.win_action_pending = p.win_action
		again = true
	}
	if p.ov_open_set {
		s.ov_open_pending = true
		again = true
	}
	if p.dd_clear_set {
		s.dd_last = -1
		s.dd_selected = 0
		again = true
	}
	if p.dd_sel_set {
		s.dd_selected = clamp(p.dd_sel, 0, len(dropdown_items) - 1)
		again = true
	}
	if p.sel_sel_set {
		s.sel_selected = clamp(p.sel_sel, 0, len(select_items) - 1)
		again = true
	}
	if apply_controls_pending(s, p) {
		again = true
	}
	if apply_button_pending(s, p) {
		again = true
	}
	if apply_containers_pending(s, p) {
		again = true
	}
	if apply_wave2_pending(s, p) {
		again = true
	}
	if apply_polish_pending(s, p) {
		again = true
	}
	if apply_data_pending(s, p) {
		again = true
	}
	if apply_wave3_pending(s, p) {
		again = true
	}
	if apply_refresh_pending(s, p) {
		again = true
	}
	if p.close_set {
		s.close_requested = true
		again = true
	}
	if s.pend_fb_len > 0 {
		s.event_len = set_buf(s.event_buf[:], buf_string(s.pend_fb[:], s.pend_fb_len))
		again = true
	}
	s.pend = {}
	s.pend_fb_len = 0
	return again
}


register_shortcuts :: proc(s: ^State) {
	_ = ui.shortcut_register(&s.ctx, .K, {.Ctrl}, "open")
	_ = ui.shortcut_register(&s.ctx, .S, {.Ctrl}, "save")
	_ = ui.shortcut_register(&s.ctx, .F1, {}, "help")
}
