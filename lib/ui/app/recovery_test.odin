// Offscreen tests for frame recovery, repaint after failure, input
// error handling, animation pacing, and optional window storage.
package app

import "core:log"
import "core:mem"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private)
Build_Mode :: enum {
	Good,
	Stray_End,
}

@(private)
Test_Build_State :: struct {
	mode:     Build_Mode,
	text:     string,
	primary:  bool,
	errors:   int,
	last_err: ui.Error,
}

@(private)
Test_Rig :: struct {
	th:      theme.Theme,
	nodes:   []ui.Node,
	sa:      []u8,
	sb:      []u8,
	dmg:     []canvas.Rect,
	anims:   []ui.Anim_Entry,
	pixels:  []u32,
	surface: canvas.Canvas,
	lease:   Frame_Lease,
	w:       Window,
	r:       Runner,
	state:   Test_Build_State,
}

@(private)
test_build_cb :: proc(r: ^Runner, win: ^Window) -> ui.Error {
	_ = r
	st := cast(^Test_Build_State)win.user
	ui.column(&win.ctx, {id = "root", grow = 1})
	kind := ui.Button_Kind.Primary if st.primary else ui.Button_Kind.Default
	_ = ui.button(&win.ctx, st.text, {id = "btn", kind = kind})
	if st.mode == .Stray_End {
		ui.label(&win.ctx, "a", {id = "dup"})
		ui.label(&win.ctx, "b", {id = "dup"}) // numbered, not an error
		ui.label(&win.ctx, "c")
		ui.end(&win.ctx) // one end too many fails the frame
	}
	ui.end(&win.ctx)
	return nil
}

@(private)
test_error_cb :: proc(r: ^Runner, win: ^Window, err: ui.Error) {
	_ = win
	st := cast(^Test_Build_State)r.cb.user
	st.errors += 1
	st.last_err = err
}

@(private)
rig_init :: proc(rig: ^Test_Rig, width, height: i32, anim_cap := 0) -> bool {
	theme.init(&rig.th)
	rig.nodes = make([]ui.Node, 64)
	rig.sa = make([]u8, 4096)
	rig.sb = make([]u8, 4096)
	rig.dmg = make([]canvas.Rect, 16)
	if anim_cap > 0 {
		rig.anims = make([]ui.Anim_Entry, anim_cap)
	}
	rig.pixels = make([]u32, int(width * height))
	rig.surface = canvas.canvas_make(rig.pixels, width, height, width)
	rig.w.logical_w, rig.w.logical_h = width, height
	rig.w.phys_w, rig.w.phys_h = width, height
	rig.w.scale_permille = 1000
	rig.w.configured = true
	rig.state.mode = .Good
	rig.state.text = "A"
	rig.w.user = &rig.state
	frame_target_init(&rig.w.target, context.allocator)
	dl.init(&rig.w.dl, context.allocator)
	cfg := ui.Config{
		nodes = rig.nodes,
		strings_a = rig.sa,
		strings_b = rig.sb,
		damage = rig.dmg,
		display_list = &rig.w.dl,
		anims = rig.anims,
		theme = &rig.th,
		text = stub_text(),
	}
	if ui.context_init(&rig.w.ctx, cfg) != nil {
		return false
	}
	rig.r.allocator = context.allocator
	rig.r.windows = make([dynamic]^Window, 0, 4, context.allocator)
	rig.r.cb.build = test_build_cb
	rig.r.cb.on_frame_error = test_error_cb
	rig.r.cb.user = &rig.state
	rig.lease = Frame_Lease{
		surface = rig.surface,
		scale = 1000,
		use_draw = false,
		full_redraw = true,
		stale_n = 0,
	}
	return true
}

@(private)
rig_destroy :: proc(rig: ^Test_Rig) {
	frame_target_destroy(&rig.w.target)
	dl.destroy(&rig.w.dl)
	delete(rig.r.windows)
	if rig.anims != nil { delete(rig.anims) }
	delete(rig.pixels)
	delete(rig.dmg)
	delete(rig.sb)
	delete(rig.sa)
	delete(rig.nodes)
}

@(private)
surface_hash :: proc(pixels: []u32) -> u64 {
	h: u64 = 1469598103934665603
	for p in pixels {
		h = h ~ u64(p)
		h *= 1099511628211
	}
	return h
}

@(test)
test_failed_frame_reports_and_recovers :: proc(t: ^testing.T) {
	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 100, 60), "rig init")
	defer rig_destroy(&rig)

	attempt := frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, attempt.committed && attempt.err == nil, "good frame commits")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "good frame ack")

	before := surface_hash(rig.pixels)
	rig.state.mode = .Stray_End
	rig.lease.full_redraw = false
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1001)
	testing.expect(t, !attempt.committed, "bad frame rolls back")
	testing.expect(t, attempt.err == ui.Ui_Error.Frame_Order, "first error reported")
	abort_failed_frame(&rig.r, &rig.w, rig.lease, attempt.err)
	testing.expect(t, !rig.r.fatal, "ui frame failure is not fatal")
	testing.expect(t, rig.state.errors == 1, "error callback told once")
	testing.expect(t, rig.state.last_err == ui.Ui_Error.Frame_Order, "callback gets the error")
	testing.expect(t, surface_hash(rig.pixels) == before, "last good picture stays on screen")

	rig.state.mode = .Good
	rig.state.text = "Recovered"
	rig.state.primary = true
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1002)
	testing.expect(t, attempt.committed && attempt.err == nil, "recovery frame commits")
	testing.expect(t, surface_hash(rig.pixels) != before, "recovery repaints")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "recovery ack")
	testing.expect(t, rig.state.errors == 1, "no extra error after recovery")
}

@(test)
test_failed_frame_full_repaint_after_recovery :: proc(t: ^testing.T) {
	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 100, 60), "rig init")
	defer rig_destroy(&rig)

	attempt := frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, attempt.committed && attempt.err == nil, "good frame commits")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "good frame ack")

	before := make([]u32, len(rig.pixels))
	defer delete(before)
	copy(before, rig.pixels)

	rig.state.mode = .Stray_End
	rig.state.text = "failed frame would have painted this"
	rig.state.primary = true
	rig.lease.full_redraw = false
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1001)
	testing.expect(t, !attempt.committed, "failed frame rolls back")
	abort_failed_frame(&rig.r, &rig.w, rig.lease, attempt.err)
	for p, i in rig.pixels {
		if p != before[i] {
			testing.expect(t, false, "failed frame must not paint")
			break
		}
	}
	rects := ui.context_damage_rects(&rig.w.ctx)
	area: i64 = 0
	for r in rects {
		area += i64(r.w) * i64(r.h)
	}
	testing.expect_value(t, area, i64(100 * 60))

	rig.state.mode = .Good
	rig.state.text = "very long recovered button text"
	rig.state.primary = true
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1002)
	testing.expect(t, attempt.committed && attempt.err == nil, "recovery commits")
	rig2: Test_Rig
	testing.expect(t, rig_init(&rig2, 100, 60), "compare rig init")
	defer rig_destroy(&rig2)
	rig2.state.mode = .Good
	rig2.state.text = rig.state.text
	rig2.state.primary = true
	fresh := frame_attempt(&rig2.r, &rig2.w, rig2.lease, 1002)
	testing.expect(t, fresh.committed && fresh.err == nil, "fresh frame commits")
	same := len(rig.pixels) == len(rig2.pixels)
	for p, i in rig.pixels {
		if p != rig2.pixels[i] {
			same = false
			break
		}
	}
	testing.expect(t, same, "recovered surface equals a fresh single paint")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "recovery ack")
}

@(test)
test_failed_frame_animation_retry_paced :: proc(t: ^testing.T) {
	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 100, 60, 16), "rig init")
	defer rig_destroy(&rig)
	append(&rig.r.windows, &rig.w)
	defer clear(&rig.r.windows)

	attempt := frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, attempt.committed && attempt.err == nil, "good frame commits")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "good frame ack")

	_, derr := ui.dispatch(&rig.w.ctx, ui.Pointer_Move{x = 20, y = 12})
	testing.expect(t, derr == nil, "hover dispatch")
	rig.lease.full_redraw = false
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, attempt.committed && attempt.err == nil, "hover frame commits")
	if ui.context_needs_ack(&rig.w.ctx) {
		testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "hover frame ack")
	}
	_, active := ui.context_next_frame_at(&rig.w.ctx)
	testing.expect(t, active, "animation in flight")

	rig.state.mode = .Stray_End
	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, !attempt.committed, "animated failed frame rolls back")
	abort_failed_frame(&rig.r, &rig.w, rig.lease, attempt.err)
	wait := runner_next_wait_ms_at(&rig.r, 1000)
	testing.expect(t, wait > 0 && wait <= ANIM_IMMEDIATE_MS, "retry paced, not immediate")
	testing.expect(t, ui.context_tick(&rig.w.ctx, 1000 + u64(wait)), "animation still active")
	wait2 := runner_next_wait_ms_at(&rig.r, 1000 + u64(wait))
	testing.expect(t, wait2 > 0 && wait2 <= ANIM_IMMEDIATE_MS, "repeated retry stays paced")
}

@(test)
test_prep_failure_keeps_existing_node :: proc(t: ^testing.T) {
	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 100, 60), "rig init")
	defer rig_destroy(&rig)

	attempt := frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, attempt.committed && attempt.err == nil, "good frame commits")
	testing.expect(t, ui.context_present_ack(&rig.w.ctx, true) == nil, "good frame ack")

	_, derr := ui.dispatch(&rig.w.ctx, ui.Key{code = .Tab, down = true})
	testing.expect(t, derr == nil, "tab focus dispatch")
	focused := ui.focused_handle(&rig.w.ctx)
	testing.expect(t, focused != ui.Node_Handle{}, "button is focused")

	testing.expect(t, ui.context_damage_all(&rig.w.ctx) == nil, "damage before prep failure")
	testing.expect(t, ui.frame_begin(&rig.w.ctx, rig.lease.surface, rig.w.logical_w, rig.w.logical_h, rig.lease.scale) == nil, "frame begin")
	attempt = finish_frame_attempt(&rig.r, &rig.w, true)
	testing.expect(t, !attempt.committed, "prep failure is not committed")
	testing.expect(t, attempt.err != nil, "prep failure reports an error")
	testing.expect(t, ui.focused_handle(&rig.w.ctx) == focused, "existing node survives")
	testing.expect(t, ui.focused_handle(&rig.w.ctx) != ui.Node_Handle{}, "focus handle still valid")
}

@(test)
test_window_storage_capacities_alloc_and_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	r := Runner{allocator = ta}

	alloc_before := track.total_allocation_count
	free_before := track.total_free_count
	w0 := new(Window, ta)
	testing.expect(t, w0 != nil, "zero-cap window alloc")
	testing.expect(t, window_storage_init(&r, w0, Window_Spec{
		node_cap = 8, string_cap = 64, damage_cap = 4, anim_cap = 2,
	}), "zero new caps init")
	// +4 allocations for Window.dl (current/previous commands and data buffers).
	testing.expect_value(t, track.total_allocation_count - alloc_before, 10)
	testing.expect(t, w0.shortcuts == nil && w0.undo_snaps == nil, "no shortcut/undo storage")
	testing.expect(t, w0.measure_cache == nil && w0.para_cache == nil, "no cache storage")
	testing.expect(t, w0.tree_cbs == nil, "no tree storage")
	testing.expect(t, w0.a11y_nodes == nil && w0.a11y_prev == nil, "no a11y node storage")
	testing.expect(t, w0.a11y_changes == nil && w0.a11y_overrides == nil, "no a11y side storage")
	cfg0 := window_ui_config(&r, w0)
	testing.expect(t, !cfg0.a11y_enabled, "a11y off at zero caps")
	testing.expect(t, len(cfg0.shortcuts) == 0 && len(cfg0.tree_cbs) == 0, "empty config slices")
	destroy_window_mem(&r, w0)
	testing.expect_value(t, track.total_free_count - free_before, 10)
	testing.expect_value(t, track.current_memory_allocated, i64(0))

	alloc_before = track.total_allocation_count
	free_before = track.total_free_count
	w1 := new(Window, ta)
	testing.expect(t, w1 != nil, "full-cap window alloc")
	spec := Window_Spec{
		node_cap = 8,
		string_cap = 64,
		damage_cap = 4,
		anim_cap = 2,
		shortcut_cap = 3,
		undo_cap = 2,
		measure_cache_cap = 4,
		para_cache_cap = 5,
		tree_cap = 6,
		a11y_cap = 7,
		a11y_change_cap = 8,
		a11y_override_cap = 9,
	}
	testing.expect(t, window_storage_init(&r, w1, spec), "full caps init")
	testing.expect_value(t, track.total_allocation_count - alloc_before, 19)
	testing.expect_value(t, len(w1.shortcuts), 3)
	testing.expect_value(t, len(w1.undo_snaps), 2)
	testing.expect_value(t, len(w1.measure_cache), 4)
	testing.expect_value(t, len(w1.para_cache), 5)
	testing.expect_value(t, len(w1.tree_cbs), 6)
	testing.expect_value(t, len(w1.a11y_nodes), 7)
	testing.expect_value(t, len(w1.a11y_prev), 7)
	testing.expect_value(t, len(w1.a11y_changes), 8)
	testing.expect_value(t, len(w1.a11y_overrides), 9)
	cfg1 := window_ui_config(&r, w1)
	testing.expect(t, cfg1.a11y_enabled, "a11y enabled with snapshot pools")
	testing.expect(t, len(cfg1.shortcuts) == 3 && len(cfg1.undo_snaps) == 2, "config feature storage")
	testing.expect(t, len(cfg1.measure_cache) == 4 && len(cfg1.para_cache) == 5, "config cache storage")
	testing.expect(t, len(cfg1.tree_cbs) == 6 && len(cfg1.a11y_nodes) == 7, "config tree/a11y storage")
	testing.expect(t, len(cfg1.a11y_prev) == 7 && len(cfg1.a11y_changes) == 8, "config a11y snapshot storage")
	testing.expect(t, len(cfg1.a11y_overrides) == 9, "config a11y override storage")
	destroy_window_mem(&r, w1)
	testing.expect_value(t, track.total_free_count - free_before, 19)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(private)
Test_Log_State :: struct {
	count: int,
}

@(private)
test_log_proc :: proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
	_ = level
	_ = text
	_ = options
	_ = location
	st := cast(^Test_Log_State)data
	st.count += 1
}

@(test)
test_logger_reports_error_changes_not_every_frame :: proc(t: ^testing.T) {
	st: Test_Log_State
	old := context.logger
	context.logger = log.Logger{
		procedure = test_log_proc,
		data = &st,
		lowest_level = .Debug,
	}
	defer context.logger = old

	r: Runner
	w: Window
	report_frame_error(&r, &w, ui.Ui_Error.Bad_Input)
	report_frame_error(&r, &w, ui.Ui_Error.Bad_Input)
	testing.expect_value(t, st.count, 1)
	report_frame_error(&r, &w, ui.Ui_Error.Bad_Id)
	testing.expect_value(t, st.count, 2)
	r.logged_error = nil
	report_frame_error(&r, &w, ui.Ui_Error.Bad_Input)
	testing.expect_value(t, st.count, 3)
}

@(test)
test_logger_failing_frame_dispatch_failing_frame_logs_once :: proc(t: ^testing.T) {
	st: Test_Log_State
	old := context.logger
	context.logger = log.Logger{
		procedure = test_log_proc,
		data = &st,
		lowest_level = .Debug,
	}
	defer context.logger = old

	rig: Test_Rig
	testing.expect(t, rig_init(&rig, 100, 60), "rig init")
	defer rig_destroy(&rig)
	rig.r.cb.on_frame_error = nil
	append(&rig.r.windows, &rig.w)
	defer clear(&rig.r.windows)

	rig.state.mode = .Stray_End
	attempt := frame_attempt(&rig.r, &rig.w, rig.lease, 1000)
	testing.expect(t, !attempt.committed, "first failing frame rolls back")
	abort_failed_frame(&rig.r, &rig.w, rig.lease, attempt.err)
	testing.expect_value(t, st.count, 1)

	testing.expect(t, dispatch_ui(&rig.r, &rig.w, ui.Pointer_Move{x = 20, y = 12}), "successful dispatch")
	testing.expect_value(t, st.count, 1)

	attempt = frame_attempt(&rig.r, &rig.w, rig.lease, 1001)
	testing.expect(t, !attempt.committed, "repeated failing frame rolls back")
	abort_failed_frame(&rig.r, &rig.w, rig.lease, attempt.err)
	testing.expect_value(t, st.count, 1)
}
