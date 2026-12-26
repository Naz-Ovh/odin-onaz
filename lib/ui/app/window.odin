// Window ownership: specs, slab storage, opening, closing, and
// platform window helpers for Runner.
package app

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import plat "onaz:platform"
import "onaz:platform/preferences"
import ui "onaz:ui"

// Default per-window ui storage slab sizes (override in Window_Spec).
DEFAULT_NODES :: 512
DEFAULT_STRINGS :: 32768
DEFAULT_DAMAGE :: 64
DEFAULT_ANIMS :: 128

// Window_Spec configures one opened window.
Window_Spec :: struct {
	title:             string,
	app_id:            string,
	width:             i32,
	height:            i32,
	min_w:             i32,
	min_h:             i32,
	max_w:             i32,
	max_h:             i32,
	titlebar:          plat.Titlebar,
	resizable:         bool,
	node_cap:          int,
	string_cap:        int,
	damage_cap:        int,
	anim_cap:          int,
	shortcut_cap:      int,
	undo_cap:          int,
	measure_cache_cap: int,
	para_cache_cap:    int,
	tree_cap:          int,
	a11y_cap:          int, // current and previous snapshot nodes, each this many
	a11y_change_cap:   int,
	a11y_override_cap: int,
	user:              rawptr,
}

// Window is one managed toplevel with caller-independent slabs.
Window :: struct {
	runner:          ^Runner,
	handle:          plat.Window_Handle,
	user:            rawptr,
	ctx:             ui.Context,
	dl:              dl.List,
	nodes:           []ui.Node,
	strings_a:       []u8,
	strings_b:       []u8,
	damage_store:    []canvas.Rect,
	anims:           []ui.Anim_Entry,
	shortcuts:       []ui.Shortcut,
	undo_snaps:      []ui.Undo_Snap,
	measure_cache:   []ui.Measure_Cache_Entry,
	para_cache:      []ui.Para_Cache_Entry,
	tree_cbs:        []ui.Tree_Entry,
	a11y_nodes:      []ui.A11y_Node,
	a11y_prev:       []ui.A11y_Node,
	a11y_changes:    []ui.A11y_Change,
	a11y_overrides:  []ui.A11y_Override,
	target:          Frame_Target,
	phys_w:          i32,
	phys_h:          i32,
	logical_w:       i32,
	logical_h:       i32,
	scale_permille:  i32,
	configured:      bool,
	custom_titlebar: bool,
	maximized:       bool,
	close_pending:   bool,
}

// window_storage_init allocates every configured slab for w.
@(private)
window_storage_init :: proc(r: ^Runner, w: ^Window, spec: Window_Spec) -> bool {
	if r == nil || w == nil {
		return false
	}
	ncap := spec.node_cap if spec.node_cap > 0 else DEFAULT_NODES
	scap := spec.string_cap if spec.string_cap > 0 else DEFAULT_STRINGS
	dcap := spec.damage_cap if spec.damage_cap > 0 else DEFAULT_DAMAGE
	acap := spec.anim_cap if spec.anim_cap > 0 else DEFAULT_ANIMS
	w.nodes = make([]ui.Node, ncap, r.allocator)
	if w.nodes == nil {
		return false
	}
	w.strings_a = make([]u8, scap, r.allocator)
	if w.strings_a == nil {
		return false
	}
	w.strings_b = make([]u8, scap, r.allocator)
	if w.strings_b == nil {
		return false
	}
	w.damage_store = make([]canvas.Rect, dcap, r.allocator)
	if w.damage_store == nil {
		return false
	}
	w.anims = make([]ui.Anim_Entry, acap, r.allocator)
	if w.anims == nil {
		return false
	}
	if spec.shortcut_cap > 0 {
		w.shortcuts = make([]ui.Shortcut, spec.shortcut_cap, r.allocator)
		if w.shortcuts == nil {
			return false
		}
	}
	if spec.undo_cap > 0 {
		w.undo_snaps = make([]ui.Undo_Snap, spec.undo_cap, r.allocator)
		if w.undo_snaps == nil {
			return false
		}
	}
	if spec.measure_cache_cap > 0 {
		w.measure_cache = make([]ui.Measure_Cache_Entry, spec.measure_cache_cap, r.allocator)
		if w.measure_cache == nil {
			return false
		}
	}
	if spec.para_cache_cap > 0 {
		w.para_cache = make([]ui.Para_Cache_Entry, spec.para_cache_cap, r.allocator)
		if w.para_cache == nil {
			return false
		}
	}
	if spec.tree_cap > 0 {
		w.tree_cbs = make([]ui.Tree_Entry, spec.tree_cap, r.allocator)
		if w.tree_cbs == nil {
			return false
		}
	}
	if spec.a11y_cap > 0 {
		w.a11y_nodes = make([]ui.A11y_Node, spec.a11y_cap, r.allocator)
		if w.a11y_nodes == nil {
			return false
		}
		w.a11y_prev = make([]ui.A11y_Node, spec.a11y_cap, r.allocator)
		if w.a11y_prev == nil {
			return false
		}
	}
	if spec.a11y_change_cap > 0 {
		w.a11y_changes = make([]ui.A11y_Change, spec.a11y_change_cap, r.allocator)
		if w.a11y_changes == nil {
			return false
		}
	}
	if spec.a11y_override_cap > 0 {
		w.a11y_overrides = make([]ui.A11y_Override, spec.a11y_override_cap, r.allocator)
		if w.a11y_overrides == nil {
			return false
		}
	}
	frame_target_init(&w.target, r.allocator)
	dl.init(&w.dl, r.allocator)
	return true
}

// window_ui_config builds the ui.Config bound to w's storage.
@(private)
window_ui_config :: proc(r: ^Runner, w: ^Window) -> ui.Config {
	return ui.Config{
		nodes = w.nodes,
		strings_a = w.strings_a,
		strings_b = w.strings_b,
		damage = w.damage_store,
		display_list = &w.dl,
		theme = r.theme,
		text = r.text,
		anims = w.anims,
		reduced_motion = preferences.current(&r.preferences).reduced_motion,
		clipboard = clipboard_iface(w),
		shortcuts = w.shortcuts,
		undo_snaps = w.undo_snaps,
		measure_cache = w.measure_cache,
		para_cache = w.para_cache,
		tree_cbs = w.tree_cbs,
		a11y_enabled = len(w.a11y_nodes) > 0 && len(w.a11y_prev) > 0,
		a11y_nodes = w.a11y_nodes,
		a11y_prev = w.a11y_prev,
		a11y_changes = w.a11y_changes,
		a11y_overrides = w.a11y_overrides,
	}
}

// open_window opens a toplevel, allocates its ui slabs, waits for
// its initial Configure, and requests its first frame.
@(require_results)
open_window :: proc(r: ^Runner, spec: Window_Spec) -> ^Window {
	if r == nil || r.platform == nil || spec.width <= 0 || spec.height <= 0 {
		return nil
	}
	w := new(Window, r.allocator)
	if w == nil {
		return nil
	}
	w.runner = r
	w.user = spec.user
	w.scale_permille = plat.PERMILLE_1X
	if !window_storage_init(r, w, spec) {
		destroy_window_mem(r, w)
		return nil
	}
	if ui.context_init(&w.ctx, window_ui_config(r, w)) != nil {
		destroy_window_mem(r, w)
		return nil
	}
	opts := plat.Window_Options{
		titlebar = spec.titlebar, resizable = spec.resizable, app_id = spec.app_id,
		min_w = spec.min_w, min_h = spec.min_h, max_w = spec.max_w, max_h = spec.max_h,
	}
	handle, werr := plat.window_open(r.platform, spec.title, spec.width, spec.height, opts, r.allocator)
	if werr != nil || handle == 0 {
		destroy_window_mem(r, w)
		return nil
	}
	w.handle = handle
	append(&r.windows, w)
	if !wait_first_configure(r, w) {
		if window_live(r, w) {
			close_window(r, w)
		}
		return nil
	}
	sync_window_chrome(r, w)
	request_frame(r, w)
	return w
}

// close_window closes win's OS handle, removes it from Runner,
// and releases all slabs and fallback buffers.
close_window :: proc(r: ^Runner, w: ^Window) {
	if r == nil || w == nil {
		return
	}
	if r.logged_error_window == w.handle {
		r.logged_error = nil
	}
	if r.platform != nil && w.handle != 0 {
		plat.window_close(r.platform, w.handle)
		w.handle = 0
	}
	for i in 0 ..< len(r.windows) {
		if r.windows[i] == w {
			r.windows[i] = r.windows[len(r.windows) - 1]
			pop(&r.windows)
			break
		}
	}
	destroy_window_mem(r, w)
}

@(private)
destroy_window_mem :: proc(r: ^Runner, w: ^Window) {
	if r == nil || w == nil {
		return
	}
	frame_target_destroy(&w.target)
	dl.destroy(&w.dl)
	if w.a11y_overrides != nil { delete(w.a11y_overrides, r.allocator) }
	if w.a11y_changes != nil { delete(w.a11y_changes, r.allocator) }
	if w.a11y_prev != nil { delete(w.a11y_prev, r.allocator) }
	if w.a11y_nodes != nil { delete(w.a11y_nodes, r.allocator) }
	if w.tree_cbs != nil { delete(w.tree_cbs, r.allocator) }
	if w.para_cache != nil { delete(w.para_cache, r.allocator) }
	if w.measure_cache != nil { delete(w.measure_cache, r.allocator) }
	if w.undo_snaps != nil { delete(w.undo_snaps, r.allocator) }
	if w.shortcuts != nil { delete(w.shortcuts, r.allocator) }
	if w.anims != nil { delete(w.anims, r.allocator) }
	if w.damage_store != nil { delete(w.damage_store, r.allocator) }
	if w.strings_b != nil { delete(w.strings_b, r.allocator) }
	if w.strings_a != nil { delete(w.strings_a, r.allocator) }
	if w.nodes != nil { delete(w.nodes, r.allocator) }
	free(w, r.allocator)
}

// clipboard_iface returns a ui.Clipboard_Iface backed by win.
@(require_results)
clipboard_iface :: proc(win: ^Window) -> ui.Clipboard_Iface {
	return ui.Clipboard_Iface{ctx = win, get = runner_clip_get, set = runner_clip_set}
}

@(private = "file")
runner_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	w := cast(^Window)ctx
	if w == nil || w.runner == nil || w.runner.platform == nil || w.handle == 0 || len(buf) == 0 {
		return 0, false
	}
	n, err := plat.clipboard_get(w.runner.platform, w.handle, buf)
	return n, err == nil
}

@(private = "file")
runner_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	w := cast(^Window)ctx
	if w == nil || w.runner == nil || w.runner.platform == nil || w.handle == 0 {
		return false
	}
	return plat.clipboard_set(w.runner.platform, w.handle, text) == nil
}

// find_window locates the open Window for a platform handle.
@(require_results)
find_window :: proc(r: ^Runner, handle: plat.Window_Handle) -> ^Window {
	if r == nil {
		return nil
	}
	for w in r.windows {
		if w.handle == handle {
			return w
		}
	}
	return nil
}

// window_live reports whether w is still registered with r.
@(private)
window_live :: proc(r: ^Runner, w: ^Window) -> bool {
	if r == nil || w == nil {
		return false
	}
	for live in r.windows {
		if live == w {
			return true
		}
	}
	return false
}

// request_frame asks the platform to schedule one Frame for w.
request_frame :: proc(r: ^Runner, w: ^Window) {
	if r != nil && r.platform != nil && w != nil && w.handle != 0 {
		_ = plat.window_request_frame(r.platform, w.handle)
	}
}

@(private)
sync_window_chrome :: proc(r: ^Runner, w: ^Window) {
	if info, err := plat.window_info(r.platform, w.handle); err == nil {
		w.custom_titlebar = info.custom_titlebar
		w.maximized = .Maximized in info.state
	}
}

@(private)
apply_window_size :: proc(w: ^Window, lw, lh, pw, ph, scale: i32) -> bool {
	if w == nil || pw <= 0 || ph <= 0 {
		return false
	}
	w.configured = true
	w.phys_w, w.phys_h = pw, ph
	w.logical_w = lw if lw > 0 else pw
	w.logical_h = lh if lh > 0 else ph
	if scale > 0 {
		w.scale_permille = scale
	}
	return true
}

@(private = "file")
wait_first_configure :: proc(r: ^Runner, w: ^Window) -> bool {
	for _ in 0 ..< 100 {
		batch, err := plat.wait_events(r.platform, 50)
		if err != nil {
			return false
		}
		for ev in batch {
			#partial switch e in ev {
			case plat.Configure:
				if e.window == w.handle {
					if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
						return false
					}
					w.maximized = .Maximized in e.state
				}
			case plat.Scale_Changed:
				if e.window == w.handle {
					if !apply_window_size(w, e.logical_w, e.logical_h, e.physical_w, e.physical_h, e.scale_permille) {
						return false
					}
				}
			case plat.External_Ready:
				handle_external(r, e)
				if !window_live(r, w) {
					return false
				}
			}
		}
		if !window_live(r, w) {
			return false
		}
		if w.configured {
			return true
		}
	}
	return false
}
