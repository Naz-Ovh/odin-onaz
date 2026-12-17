// Public configuration, state, and action types for onaz:pack/setup_ui.
package pack_setup_ui

import ui "onaz:ui"
import theme "onaz:ui/theme"

MAX_PARTS :: 8
MAX_DIR_BYTES :: 260

Page :: enum u8 {
	Welcome,
	Options,
	Progress,
	Done,
	Error,
}

Scope :: enum u8 {
	User,
	Machine,
}

Part_Option :: struct {
	id:          string,
	title:       string,
	description: string,
	size_bytes:  u64,
	required:    bool,
	selected:    bool,
}

Wizard_Config :: struct {
	app_name:               string,
	version:                string,
	subtitle:               string,
	logo:                   ui.Image_View,
	allow_scope:            bool,
	allow_folder:           bool,
	allow_desktop_shortcut: bool,
	allow_launch_after:     bool,
	note_text:              string,
	done_steps_heading:     string,
	done_steps:             []string,
	done_folder_button:     string,
}

Wizard_Action :: enum u8 {
	None = 0,
	Start_Install,
	Start_Repair,
	Start_Uninstall,
	Cancel,
	Browse_Folder,
	Open_Done_Folder,
	Finish,
	Launch_And_Finish,
}

@(private)
Wizard_Staged :: struct {
	dirty:            bool,
	next_page:        Page,
	has_page_change:  bool,
	scope:            Scope,
	parts_sel:        [MAX_PARTS]bool,
	desktop_shortcut: bool,
	launch_after:     bool,
	dir_changed:      bool,
	dir_buf:          [MAX_DIR_BYTES]u8,
	dir_len:          int,
	minimize_clicked: bool,
	close_clicked:    bool,
	action:           Wizard_Action,
}

@(private)
Step_Art_Bind :: struct {
	state:    ^Wizard_State,
	step_idx: i32,
	cbs:      ui.Canvas_Cbs,
}

@(private)
Wizard_Art_State :: struct {
	th:         ^theme.Theme,
	scale:      i32,
	logo:       ui.Image_View,
	tb_mark_cb: ui.Canvas_Cbs,
	hero_cb:    ui.Canvas_Cbs,
	prog_cb:    ui.Canvas_Cbs,
	badge_cb:   ui.Canvas_Cbs,
	steps:      [4]Step_Art_Bind,
}

Wizard_State :: struct {
	page:               Page,
	already_installed:  bool,
	mode_uninstall:     bool,
	scope:              Scope,
	parts:              [MAX_PARTS]Part_Option,
	part_count:         int,
	install_dir_buf:    [MAX_DIR_BYTES]u8,
	install_dir_len:    int,
	desktop_shortcut:   bool,
	launch_after:       bool,
	progress:           f32,
	status_text:        string,
	error_title:        string,
	error_detail:       string,
	staged:             Wizard_Staged,
	custom_titlebar:    bool,
	visited_options:    bool,
	anim_phase:         f32,
	minimize_requested: bool,
	art:                Wizard_Art_State,
}

// wizard_state_init initializes state with sensible installer defaults.
wizard_state_init :: proc(state: ^Wizard_State, install_dir := "", already_installed := false) {
	if state == nil {
		return
	}
	state^ = Wizard_State{
		page = .Welcome,
		already_installed = already_installed,
		scope = .User,
		desktop_shortcut = true,
		launch_after = true,
	}
	if len(install_dir) > 0 {
		wizard_set_dir(state, install_dir)
	}
}

// wizard_add_part appends an optional or required component to state.
@(require_results)
wizard_add_part :: proc(state: ^Wizard_State, opt: Part_Option) -> bool {
	if state == nil || state.part_count >= MAX_PARTS {
		return false
	}
	p := opt
	if p.required {
		p.selected = true
	}
	state.parts[state.part_count] = p
	state.part_count += 1
	return true
}

// wizard_set_dir copies dir into state's fixed path buffer.
wizard_set_dir :: proc(state: ^Wizard_State, dir: string) {
	if state == nil {
		return
	}
	n := min(len(dir), len(state.install_dir_buf))
	if n > 0 {
		copy(state.install_dir_buf[:n], dir[:n])
	}
	state.install_dir_len = n
}

// wizard_dir_string returns the active install directory slice inside state.
@(require_results)
wizard_dir_string :: proc(state: ^Wizard_State) -> string {
	if state == nil || state.install_dir_len <= 0 {
		return ""
	}
	n := min(state.install_dir_len, len(state.install_dir_buf))
	return string(state.install_dir_buf[:n])
}

// wizard_selected_bytes sums the byte size of all selected components.
@(require_results)
wizard_selected_bytes :: proc(state: ^Wizard_State) -> u64 {
	if state == nil {
		return 0
	}
	total: u64 = 0
	for i in 0 ..< state.part_count {
		if state.parts[i].selected {
			total += state.parts[i].size_bytes
		}
	}
	return total
}

// wizard_commit applies staged widget edits and page transitions after
// ui.frame_end commits and returns the committed Wizard_Action.
wizard_commit :: proc(state: ^Wizard_State) -> Wizard_Action {
	if state == nil || !state.staged.dirty {
		return .None
	}
	if state.staged.has_page_change {
		state.page = state.staged.next_page
		if state.staged.next_page == .Options {
			state.visited_options = true
		}
	}
	state.scope = state.staged.scope
	for i in 0 ..< state.part_count {
		if !state.parts[i].required {
			state.parts[i].selected = state.staged.parts_sel[i]
		}
	}
	state.desktop_shortcut = state.staged.desktop_shortcut
	state.launch_after = state.staged.launch_after
	if state.staged.dir_changed {
		n := min(state.staged.dir_len, len(state.install_dir_buf))
		if n > 0 {
			copy(state.install_dir_buf[:n], state.staged.dir_buf[:n])
		}
		state.install_dir_len = n
	}
	state.minimize_requested = state.staged.minimize_clicked
	act := state.staged.action
	if state.staged.close_clicked {
		act = .Cancel
	}
	state.staged = {}
	return act
}
