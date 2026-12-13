// Onaz playground launcher: a standalone executable that drives the
// inspector component browser through the playground host window,
// with real fonts bridged from onaz:gfx/text into onaz:ui.Text_Iface.
//
// Window contract (see host package): open once, request a frame
// after open and on every input, then for each Frame event call
// begin once, draw the inspector into the returned canvas at canvas
// pixels, present, and finally ack the inspector with the present
// result. Any failure aborts the loop (window closed by defer);
// there is no polling and no idle spin. The temp allocator is reset
// after every event batch. Before blocking, the loop arms a
// one-shot host wake from inspector.next_wake_ms; a Timer event
// ticks the inspector timers and redraws on a visibility change,
// so a stationary hover promotes its tooltip at the deadline with
// no further input (idle still blocks indefinitely).
package main

import "core:fmt"
import "core:os"
import "onaz:gfx/canvas"
import host "onaz:playground/host"
import inspector "onaz:playground/inspector"
import ui "onaz:ui"

// Window title and size for the interactive playground.
WINDOW_TITLE :: "Onaz Playground"
WINDOW_WIDTH :: 800
WINDOW_HEIGHT :: 600

main :: proc() {
	code := run(os.args[1:])
	if code != 0 {
		os.exit(code)
	}
}

// run executes one parsed invocation and returns the exit code:
// 0 ok/help/list, 1 runtime failure, 2 usage error.
run :: proc(args: []string) -> int {
	opts, perr, bad := parse_args(args)
	if perr != .None {
		print_parse_error(perr, bad)
		return 2
	}
	if opts.help {
		fmt.print(HELP_TEXT)
		return 0
	}
	if opts.list {
		for name in inspector.component_names {
			fmt.printfln("%s%s", name, " (default)" if name == DEFAULT_COMPONENT else "")
		}
		return 0
	}
	if opts.want_snapshot {
		return run_snapshot(opts)
	}
	return run_window(opts)
}

print_component_names :: proc() {
	fmt.eprint("components:")
	for name in inspector.component_names {
		fmt.eprint(" ", name)
	}
	fmt.eprint("\n")
}

// print_parse_error reports a parse failure with the valid names.
print_parse_error :: proc(err: Parse_Error, bad: string) {
	switch err {
	case .None:
	case .Missing_Snapshot_Path:
		fmt.eprintfln("onaz-playground: --snapshot needs a path")
	case .Empty_Snapshot_Path:
		fmt.eprintfln("onaz-playground: --snapshot path must not be empty")
	case .Duplicate_Snapshot:
		fmt.eprintfln("onaz-playground: --snapshot given twice (%s)", bad)
	case .Invalid_Titlebar:
		fmt.eprintfln("onaz-playground: --titlebar needs custom or native, got %q", bad)
	case .Duplicate_Titlebar:
		fmt.eprintfln("onaz-playground: specify --titlebar only once")
	case .Duplicate_Size_Mode:
		fmt.eprintfln("onaz-playground: choose one of --resizable and --fixed-size")
	case .Unknown_Flag:
		fmt.eprintfln("onaz-playground: unknown option %s", bad)
	case .Unknown_Component:
		fmt.eprintfln("onaz-playground: unknown component %q", bad)
		print_component_names()
	case .Duplicate_Component:
		fmt.eprintfln("onaz-playground: component given twice (%s)", bad)
		print_component_names()
	}
	fmt.eprint("try: onaz-playground --help\n")
}

// load_bridge_or_report loads the text engines, reporting failures
// (including the unsupported-platform stub) as one clear line.
load_bridge_or_report :: proc(bridge: ^Text_Bridge) -> bool {
	err := load_text_bridge(bridge)
	if err != nil {
		fmt.eprintfln("onaz-playground: text engine unavailable (%v); supported on Linux (Wayland/fontconfig) and Windows (DirectWrite)", err)
		return false
	}
	return true
}

// run_window opens the host window and pumps input/frame events
// until quit. Errors abort immediately; the window is closed by
// defer on every path out.
run_window :: proc(opts: Options) -> int {
	bridge: Text_Bridge
	if !load_bridge_or_report(&bridge) {
		return 1
	}
	defer unload_text_bridge(&bridge)

	h: host.Host
	if !host.open(&h, WINDOW_TITLE, WINDOW_WIDTH, WINDOW_HEIGHT, opts.window) {
		fmt.eprintfln("onaz-playground: could not open window (host unavailable on this platform?)")
		return 1
	}
	defer host.close(&h)
	if opts.window.titlebar == .Native && host.custom_titlebar(&h) {
		fmt.eprintfln("onaz-playground: desktop decorations unavailable; using the custom title bar")
	}

	// PF2 text measurement caches: heap storage bound into
	// the ui context for the window session (freed on return).
	measure_cache := make([]ui.Measure_Cache_Entry, ui.MEASURE_CACHE_MAX)
	defer delete(measure_cache)
	para_cache := make([]ui.Para_Cache_Entry, ui.PARA_CACHE_MAX)
	defer delete(para_cache)
	// U12: ui animation side pool (hover fades, knob slides,
	// smooth scroll). Heap storage bound for the window
	// session; snapshots pass nil and stay settled.
	anims := make([]ui.Anim_Entry, inspector.ANIM_POOL)
	defer delete(anims)
	// U10 accessibility pools: the dev panel (--a11y on the
	// snapshot path, a11y_dump in-process) reads these; the
	// snapshot itself never paints differently.
	a11y_nodes := make([]ui.A11y_Node, inspector.A11Y_POOL)
	defer delete(a11y_nodes)
	a11y_prev := make([]ui.A11y_Node, inspector.A11Y_POOL)
	defer delete(a11y_prev)
	a11y_changes := make([]ui.A11y_Change, inspector.A11Y_POOL)
	defer delete(a11y_changes)
	a11y_overrides := make([]ui.A11y_Override, inspector.A11Y_OVERRIDES)
	defer delete(a11y_overrides)
	state: inspector.State
	if !inspector.init_with_a11y(&state, text_iface(&bridge), opts.component, measure_cache, para_cache, anims, a11y_nodes, a11y_prev, a11y_changes, a11y_overrides) {
		fmt.eprintfln("onaz-playground: inspector init failed for %q", opts.component)
		return 1
	}
	// Real platform clipboard for copy/paste in the text
	// fields; the snapshot path below keeps the in-memory one.
	inspector.set_dark(&state, opts.dark)
	inspector.attach_clipboard(&state, host.clipboard_iface(&h))

	// First frame after open; later frames follow input or an
	// inspector draw that asks for another frame (again).
	host.request_frame(&h)
	for {
		wake_ms: i32 = -1
		if ms, armed := inspector.next_wake_ms(&state); armed {
			wake_ms = ms
		}
		// U12: ui animation deadline (hover fades, knob slides,
		// smooth scroll). Idle reports no deadline, so the host
		// still blocks indefinitely with zero polling; while
		// animating the wake fires at the next-frame time and
		// the platform frame callback paces the redraw.
		if at, anim_active := inspector.animation_next_frame_at(&state); anim_active {
			d := host.wake_delay_ms(at, inspector.now_ms(&state))
			if wake_ms < 0 || d < wake_ms {
				wake_ms = d
			}
		}
		ev, ok := host.next_timeout(&h, wake_ms)
		if !ok {
			fmt.eprintfln("onaz-playground: host event stream failed")
			return 1
		}
		switch ev.kind {
		case .Quit:
			free_all(context.temp_allocator)
			return 0
		case .Input:
			if !inspector.input(&state, ev.input) {
				fmt.eprintfln("onaz-playground: inspector input failed")
				free_all(context.temp_allocator)
				return 1
			}
			host.request_frame(&h)
		case .Timer:
			if inspector.tick_timers(&state) || inspector.tick_animation(&state) {
				host.request_frame(&h)
			}
		case .Frame:
			c, bok := host.begin(&h)
			if !bok {
				fmt.eprintfln("onaz-playground: host begin failed")
				free_all(context.temp_allocator)
				return 1
			}
			inspector.configure_window(&state, host.custom_titlebar(&h), opts.window.resizable, host.maximized(&h))
			again, dok := inspector.draw(&state, c)
			if !dok {
				fmt.eprintfln("onaz-playground: inspector draw failed")
				free_all(context.temp_allocator)
				return 1
			}
			presented := host.present_damage(&h, inspector.painted_damage(&state))
			// Ack after every successful draw, even when present
			// failed, so the inspector settles its painted frame.
			inspector.ack(&state, presented)
			if !presented {
				fmt.eprintfln("onaz-playground: host present failed")
				free_all(context.temp_allocator)
				return 1
			}
			// Committed close click: exit cleanly now that the
			// frame that carries it has been presented and acked.
			if inspector.should_close(&state) {
				free_all(context.temp_allocator)
				return 0
			}
			host.set_drag_region(&h, inspector.drag_region(&state))
			if !apply_window_action(&h, inspector.take_window_action(&state)) {
				fmt.eprintfln("onaz-playground: window request failed")
				free_all(context.temp_allocator)
				return 1
			}
			if again {
				host.request_frame(&h)
			} else if at, anim_active := inspector.animation_next_frame_at(&state); anim_active {
				_ = host.request_frame_at(&h, at, inspector.now_ms(&state))
			}
		}
		free_all(context.temp_allocator)
		// Input can arrive while the compositor is withholding a frame.
		// Also refresh after layout changes under a stationary pointer.
		if !host.set_cursor(&h, inspector.cursor_kind(&state)) {
			fmt.eprintfln("onaz-playground: cursor update failed")
			return 1
		}
	}
}

@(require_results)
apply_window_action :: proc(h: ^host.Host, action: inspector.Window_Action) -> bool {
	switch action {
	case .None:
		return true
	case .Minimize:
		return host.minimize(h)
	case .Toggle_Maximize:
		return host.toggle_maximize(h)
	}
	return false
}

// run_snapshot renders exactly one inspector frame into an offscreen
// canvas with the real text engines and writes it to the caller's
// path (PPM, or BMP for .bmp paths). No window is opened, so this
// path works headless and is byte-for-byte reproducible.
run_snapshot :: proc(opts: Options) -> int {
	bridge: Text_Bridge
	if !load_bridge_or_report(&bridge) {
		return 1
	}
	defer unload_text_bridge(&bridge)

	state: inspector.State
	// --a11y binds snapshot pools for this one frame and the
	// tree is dumped to stdout below; without it the plain
	// init path renders byte-identically (a11y never paints).
	a11y_nodes: []ui.A11y_Node
	a11y_prev_p: []ui.A11y_Node
	a11y_changes_p: []ui.A11y_Change
	a11y_overrides_p: []ui.A11y_Override
	if opts.a11y {
		a11y_nodes = make([]ui.A11y_Node, inspector.A11Y_POOL)
		defer delete(a11y_nodes)
		a11y_prev_p = make([]ui.A11y_Node, inspector.A11Y_POOL)
		defer delete(a11y_prev_p)
		a11y_changes_p = make([]ui.A11y_Change, inspector.A11Y_POOL)
		defer delete(a11y_changes_p)
		a11y_overrides_p = make([]ui.A11y_Override, inspector.A11Y_OVERRIDES)
		defer delete(a11y_overrides_p)
	}
	inited := false
	if opts.a11y {
		inited = inspector.init_with_a11y(&state, text_iface(&bridge), opts.component, nil, nil, nil, a11y_nodes, a11y_prev_p, a11y_changes_p, a11y_overrides_p)
	} else {
		inited = inspector.init(&state, text_iface(&bridge), opts.component)
	}
	if !inited {
		fmt.eprintfln("onaz-playground: inspector init failed for %q", opts.component)
		return 1
	}

	pixels := make([]u32, WINDOW_WIDTH * WINDOW_HEIGHT, context.allocator)
	defer delete(pixels)
	inspector.set_dark(&state, opts.dark)
	inspector.configure_window(&state, opts.window.titlebar == .Custom, opts.window.resizable, false)
	surface := canvas.canvas_make(pixels, WINDOW_WIDTH, WINDOW_HEIGHT, WINDOW_WIDTH)
	_, dok := inspector.draw(&state, surface)
	if !dok {
		fmt.eprintfln("onaz-playground: inspector draw failed")
		free_all(context.temp_allocator)
		return 1
	}
	// The snapshot buffer itself was presented by writing it out.
	inspector.ack(&state, true)
	free_all(context.temp_allocator)
	if opts.a11y {
		dump := make([]u8, 32768)
		defer delete(dump)
		n := inspector.a11y_dump(&state, dump)
		fmt.print(string(dump[:n]))
	}

	if werr := write_snapshot(opts.snapshot_path, pixels, WINDOW_WIDTH, WINDOW_HEIGHT, WINDOW_WIDTH); werr != nil {
		fmt.eprintfln("onaz-playground: write snapshot %s: %v", opts.snapshot_path, werr)
		return 1
	}
	fmt.printf("onaz-playground: wrote %s (%dx%d)\n", opts.snapshot_path, WINDOW_WIDTH, WINDOW_HEIGHT)
	return 0
}
