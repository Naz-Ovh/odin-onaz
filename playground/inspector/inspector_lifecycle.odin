// Inspector lifecycle (review split of inspector.odin): init,
// input routing, ack and the frame draw. Pure move.
package inspector

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"
import overlay "onaz:ui/overlay"
import dialog "onaz:ui/dialog"
import toast "onaz:ui/toast"
import tooltip "onaz:ui/tooltip"

// init binds host text and the first specimen. A failed init leaves
// the State zeroed and uninitialised. Theme uses the built-in light
// defaults; the Dark control switches to the built-in dark defaults.
// The host text context must outlive the State.
init :: proc(s: ^State, text: ui.Text_Iface, component: string) -> bool {
	return init_with_caches(s, text, component, nil, nil, nil)
}

// init_with_caches is init plus caller-owned text measurement
// cache storage and the ui animation side pool (PF2/U12; nil
// slices disable the caches and animation, keeping the
// settled look init and the snapshot path render). The
// slices must outlive the State.
init_with_caches :: proc(s: ^State, text: ui.Text_Iface, component: string, measure_cache: []ui.Measure_Cache_Entry, para_cache: []ui.Para_Cache_Entry, anims: []ui.Anim_Entry) -> bool {
	return init_full(s, text, component, measure_cache, para_cache, anims, false, nil, nil, nil, nil)
}

// init_with_a11y is init_with_caches plus the accessibility
// snapshot pools (U10, a11y_panel.odin): caller storage for
// the current/previous snapshots, the change list and the
// override side table. The pools must outlive the State.
// Enabling never changes painting: the window and snapshot
// paths render byte-identically (see playground README).
init_with_a11y :: proc(s: ^State, text: ui.Text_Iface, component: string, measure_cache: []ui.Measure_Cache_Entry, para_cache: []ui.Para_Cache_Entry, anims: []ui.Anim_Entry, a11y_nodes: []ui.A11y_Node, a11y_prev: []ui.A11y_Node, a11y_changes: []ui.A11y_Change, a11y_overrides: []ui.A11y_Override) -> bool {
	return init_full(s, text, component, measure_cache, para_cache, anims, true, a11y_nodes, a11y_prev, a11y_changes, a11y_overrides)
}

// destroy releases dynamic storage owned by s (safe on zero State).
destroy :: proc(s: ^State) {
	if s == nil {
		return
	}
	dl.destroy(&s.dl)
	s^ = {}
}

init_full :: proc(s: ^State, text: ui.Text_Iface, component: string, measure_cache: []ui.Measure_Cache_Entry, para_cache: []ui.Para_Cache_Entry, anims: []ui.Anim_Entry, a11y_enabled: bool, a11y_nodes: []ui.A11y_Node, a11y_prev: []ui.A11y_Node, a11y_changes: []ui.A11y_Change, a11y_overrides: []ui.A11y_Override) -> bool {
	if s == nil {
		return false
	}
	destroy(s)
	if text.measure == nil || text.draw == nil || text.metrics == nil {
		return false
	}
	comp, ok := component_from_name(component)
	if !ok {
		return false
	}
	theme.init(&s.th)
	dl.init(&s.dl)
	cfg := ui.Config{
		nodes = s.nodes[:], strings_a = s.strings_a[:], strings_b = s.strings_b[:],
		damage = s.damage[:], display_list = &s.dl, theme = &s.th, text = text,
		clipboard = ui.Clipboard_Iface{ctx = &s.polish, get = polish_clip_get, set = polish_clip_set},
	}
	cfg.measure_cache = measure_cache
	cfg.para_cache = para_cache
	cfg.shortcuts = s.shortcuts[:]
	cfg.undo_snaps = s.snaps[:]
	cfg.anims = anims
	cfg.a11y_enabled = a11y_enabled
	cfg.a11y_nodes = a11y_nodes
	cfg.a11y_prev = a11y_prev
	cfg.a11y_changes = a11y_changes
	cfg.a11y_overrides = a11y_overrides
	cfg.tree_cbs = s.uwid.tree_pool[:]
	s.snap_bufs = &insp_snap_bufs
	s.w2_img_pixels = &insp_w2_pixels
	ui.bitset_sel_init(&s.list_sel, s.list_bits[:], 10000)
	ui.bitset_sel_init(&s.table_sel, s.table_bits[:], 2000)
	for i in 0..<len(s.snap_bufs^) {
		s.snaps[i].bytes = s.snap_bufs^[i][:]
	}
	if err := ui.context_init(&s.ctx, cfg); err != nil {
		destroy(s)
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

// set_scale sets the frame scale in permille (1000 = 100%)
// for subsequent draws; the snapshot --scale route uses it.
// 0 leaves the default scale in draw. Safe uninitialised.
set_scale :: proc(s: ^State, permille: i32) {
	if s == nil || !s.initialized {
		return
	}
	s.scale_permille = permille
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
	_ = ui.context_tick(&s.ctx, tooltip_now_ms(s))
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
	if overlay.select_dropdown_is_open(&s.refresh.sel_dd) {
		if pd, ok := ev.(ui.Pointer_Down); ok {
			overlay.select_dropdown_tick(&s.refresh.sel_dd, pd.time_ms)
		}
		choice := overlay.select_dropdown_input(&s.refresh.sel_dd, ev)
		if choice.closed {
			fb_clear(s)
			if choice.accepted && choice.chosen >= 0 {
				s.refresh.sel_idx = choice.chosen
				fb_add(s, "Refresh: folder ")
				fb_add(s, refresh_sel_items[clamp(choice.chosen, 0, 3)].label)
			} else {
				fb_add(s, "Refresh: folder list dismissed")
			}
			commit_event(s)
			_ = ui.context_damage_all(&s.ctx)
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
	if overlay.is_open(&s.ov) || overlay.select_dropdown_is_open(&s.refresh.sel_dd) || dialog.is_open(&s.data.dialog) || wave3_color_popover_open(s) {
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
	_ = ui.context_tick(&s.ctx, tooltip_now_ms(s))
	permille := s.scale_permille
	if permille <= 0 {
		permille = 1000
	}
	// The canvas is device pixels; frame_begin takes the
	// logical viewport (device size unscaled back). Identity
	// at the default 1000 permille.
	vw := c.width * 1000 / permille
	vh := c.height * 1000 / permille
	if err := ui.frame_begin(&s.ctx, c, vw, vh, permille); err != nil {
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
	if s.comp == .Color_Picker && s.w3.color_bounds.w > 0 && s.w3.color_bounds.h > 0 {
		// paint_color_stamp re-stamps the picker/chip over the base
		// every frame; damage its area so the core clears it first
		// and translucent antialiased edges never accumulate.
		_ = ui.context_damage_rect(&s.ctx, s.w3.color_bounds)
	}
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
	if s.refresh.sel_open_pending {
		// Select list opens from the committed button rect.
		s.refresh.sel_open_pending = false
		if anchor, aok := rect_of(s, "r-sel2"); aok {
			overlay.select_dropdown_open(&s.refresh.sel_dd, anchor, nil, s.refresh.sel_idx, refresh_sel_items[:])
			again = true
		}
	}
	paint_trigger_chevrons(s, &surface)
	paint_toast_stamp(s, &surface)
	paint_dialog_stamp(s, &surface)
	paint_color_stamp(s, &surface)
	ov_ok := true
	if overlay.is_open(&s.ov) {
		ov_ok = overlay.draw(&s.ov, surface, overlay_config(s), s.ctx.text, s.th)
	}
	if overlay.select_dropdown_is_open(&s.refresh.sel_dd) {
		if !overlay.select_dropdown_draw(&s.refresh.sel_dd, surface, s.ctx.text, s.th) {
			ov_ok = false
		}
	}
	paint_tooltip_stamp(s, &surface)
	s.stamp_full = toast.count(&s.polish.toast) > 0 || overlay.is_open(&s.ov) || overlay.select_dropdown_is_open(&s.refresh.sel_dd) ||
		dialog.is_open(&s.data.dialog) || wave3_color_popover_open(s) ||
		tooltip.is_visible(&s.tt)
	return again, ov_ok
}

register_shortcuts :: proc(s: ^State) {
	_ = ui.shortcut_register(&s.ctx, .K, {.Ctrl}, "open")
	_ = ui.shortcut_register(&s.ctx, .S, {.Ctrl}, "save")
	_ = ui.shortcut_register(&s.ctx, .F1, {}, "help")
}

