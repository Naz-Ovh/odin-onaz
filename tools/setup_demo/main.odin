// Interactive live demo for the reusable onaz:pack/setup_ui wizard.
// Run from packages/onaz via: just setup-demo [--dark] [--installed] [--fail]
package main

import "core:fmt"
import "core:os"
import "core:time"
import filedialog "onaz:platform/filedialog"
import setup_ui "onaz:pack/setup_ui"
import theme "onaz:ui/theme"
import text_bridge "onaz:ui/text_bridge"

Demo_Opts :: struct {
	dark:      bool,
	installed: bool,
	fail:      bool,
	no_scope:  bool,
	no_folder: bool,
}

Demo_Context :: struct {
	opts:     Demo_Opts,
	start_at: time.Tick,
	dialogs:  filedialog.Dialogs,
	has_dlg:  bool,
}

DONE_STEPS := [3]string{
	"1. Open your application menu or run onaz-demo from the terminal.",
	"2. Configure preferences in Settings.",
	"3. Review the installed files in the chosen folder.",
}

main :: proc() {
	code := run()
	if code != 0 {
		os.exit(code)
	}
}

@(require_results)
run :: proc() -> int {
	opts, ok := parse_args(os.args[1:])
	if !ok {
		return 2
	}

	th: theme.Theme
	if opts.dark {
		theme.init_dark(&th)
	} else {
		theme.init(&th)
	}

	tb: text_bridge.Bridge
	if terr := text_bridge.load(&tb); terr != nil {
		fmt.eprintfln("setup_demo: text init failed: %v", terr)
		return 1
	}
	defer text_bridge.unload(&tb)

	demo := Demo_Context{opts = opts}
	if derr := filedialog.dialogs_init(&demo.dialogs, nil, context.allocator); derr == nil {
		demo.has_dlg = true
	}
	defer if demo.has_dlg {
		filedialog.dialogs_destroy(&demo.dialogs)
	}

	cfg := setup_ui.Wizard_Config{
		app_name = "Onaz Demo App",
		version = "1.0.0",
		subtitle = "Reusable Pack Setup UI",
		allow_scope = !opts.no_scope,
		allow_folder = !opts.no_folder,
		allow_desktop_shortcut = true,
		allow_launch_after = true,
		note_text = "Your settings and data stay safe across updates.",
		done_steps_heading = "Next steps",
		done_steps = DONE_STEPS[:],
		done_folder_button = "Open install folder",
	}

	default_dir := default_install_dir()
	state: setup_ui.Wizard_State
	setup_ui.wizard_state_init(&state, default_dir, opts.installed)
	_ = setup_ui.wizard_add_part(&state, setup_ui.Part_Option{
		id = "app",
		title = "Desktop App",
		description = "Main application and desktop integration",
		size_bytes = 14_889_779,
		required = true,
		selected = true,
	})
	_ = setup_ui.wizard_add_part(&state, setup_ui.Part_Option{
		id = "cli",
		title = "Command Line",
		description = "Terminal tool added to PATH",
		size_bytes = 3_565_158,
		required = false,
		selected = true,
	})

	cb := setup_ui.Setup_Callbacks{
		user = &demo,
		on_action = on_demo_action,
		on_tick = on_demo_tick,
	}
	if !setup_ui.run_window(cfg, &state, cb, &th, text_bridge.iface(&tb), context.allocator) {
		fmt.eprintln("setup_demo: window exited with error (check WAYLAND_DISPLAY / desktop session)")
		return 1
	}
	return 0
}

@(require_results)
parse_args :: proc(args: []string) -> (Demo_Opts, bool) {
	opts: Demo_Opts
	for a in args {
		switch a {
		case "-h", "--help":
			fmt.println("usage: setup_demo [--dark] [--installed] [--fail] [--no-scope] [--no-folder]")
			return {}, false
		case "--dark":
			opts.dark = true
		case "--installed":
			opts.installed = true
		case "--fail":
			opts.fail = true
		case "--no-scope":
			opts.no_scope = true
		case "--no-folder":
			opts.no_folder = true
		case:
			fmt.eprintfln("setup_demo: unknown flag %s", a)
			return {}, false
		}
	}
	return opts, true
}

@(require_results)
default_install_dir :: proc() -> string {
	when ODIN_OS == .Windows {
		return "C:\\Users\\Demo\\AppData\\Local\\Programs\\Onaz Demo App"
	} else {
		return "/home/demo/.local/opt/onaz-demo-app"
	}
}

on_demo_action :: proc(user: rawptr, act: setup_ui.Wizard_Action, state: ^setup_ui.Wizard_State) -> bool {
	d := cast(^Demo_Context)user
	switch act {
	case .None:
		return true
	case .Start_Install, .Start_Repair, .Start_Uninstall:
		state.mode_uninstall = (act == .Start_Uninstall)
		state.progress = 0.01
		state.status_text = "Removing files..." if state.mode_uninstall else "Preparing files..."
		state.page = .Progress
		d.start_at = time.tick_now()
		return true
	case .Cancel:
		if state.page == .Progress {
			state.error_title = "Setup cancelled"
			state.error_detail = "Installation was cancelled by user."
			state.page = .Error
			return true
		}
		return false
	case .Browse_Folder:
		if d.has_dlg {
			req := filedialog.Request{
				kind = .Open_Folder,
				title = "Choose install folder",
				start_folder = setup_ui.wizard_dir_string(state),
			}
			if h, err := filedialog.dialogs_start(&d.dialogs, req); err == nil {
				if res, ok := filedialog.dialogs_wait(&d.dialogs, h, -1); ok {
					defer filedialog.result_destroy(&res)
					if res.status == .Picked && len(res.paths) > 0 {
						setup_ui.wizard_set_dir(state, res.paths[0])
					}
				}
			}
		}
		return true
	case .Open_Done_Folder:
		fmt.printfln("setup_demo: open folder -> %s", setup_ui.wizard_dir_string(state))
		return true
	case .Finish, .Launch_And_Finish:
		print_summary(act, state)
		return false
	}
	return true
}

on_demo_tick :: proc(user: rawptr, state: ^setup_ui.Wizard_State) -> bool {
	d := cast(^Demo_Context)user
	elapsed := time.duration_seconds(time.tick_since(d.start_at))
	t := f32(elapsed / 3.0)
	if d.opts.fail && t >= 0.55 {
		state.error_title = "Simulated setup failure"
		state.error_detail = "Simulated failure triggered by --fail at 55% progress."
		state.page = .Error
		return true
	}
	if t >= 1.0 {
		state.progress = 1.0
		state.status_text = "Done"
		state.page = .Done
		return true
	}
	state.progress = max(f32(0.01), t)
	if state.mode_uninstall {
		if t < 0.25 {
			state.status_text = "Checking installation..."
		} else if t < 0.7 {
			state.status_text = "Removing program files..."
		} else {
			state.status_text = "Removing shortcuts..."
		}
	} else if t < 0.22 {
		state.status_text = "Preparing installation..."
	} else if t < 0.55 {
		state.status_text = "Extracting application files..."
	} else if t < 0.78 {
		state.status_text = "Installing command-line tool..."
	} else if t < 0.92 {
		state.status_text = "Creating desktop shortcuts..."
	} else {
		state.status_text = "Finalizing setup..."
	}
	return true
}

print_summary :: proc(act: setup_ui.Wizard_Action, state: ^setup_ui.Wizard_State) {
	scope_name := "machine" if state.scope == .Machine else "user"
	fmt.printfln(
		"setup_demo: action=%v scope=%s dir=%s desktop=%v launch=%v",
		act,
		scope_name,
		setup_ui.wizard_dir_string(state),
		state.desktop_shortcut,
		act == .Launch_And_Finish,
	)
}
