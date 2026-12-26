// Scene setup, per-frame events and widget builds for the real-font scenes.
package main

import "core:strings"
import text_bridge "onaz:ui/text_bridge"
import ui "onaz:ui"
import app "onaz:ui/app"

WHEEL_STEP :: i32(64)
SCROLL_HALF_CYCLE :: 10
TA_TYPE_FRAMES :: 8
TA_CYCLE :: 16
TA_BASE_TEXT :: "First line of the notes field.\nSecond line with more text.\nThird line.\nFourth line."

@(require_results)
scene_setup_world :: proc(s: ^Ui_Scene) -> ui.Error {
	iface := text_bridge.iface(s.bridge)
	if err := world_init(
		&s.world, s.w, s.h, iface, s.alloc,
		app.DEFAULT_NODES, app.DEFAULT_STRINGS, app.DEFAULT_DAMAGE, app.DEFAULT_ANIMS,
	); err != nil {
		return err
	}
	s.typing_char[0] = 'x'
	s.ta = strings.builder_from_bytes(s.ta_buf[:])
	s.name_text = strings.builder_from_bytes(s.name_buf[:])
	s.find_text = strings.builder_from_bytes(s.find_buf[:])
	s.combo_text = strings.builder_from_bytes(s.combo_buf[:])
	strings.write_string(&s.ta, TA_BASE_TEXT)
	strings.write_string(&s.name_text, "Quarterly report")
	strings.write_string(&s.find_text, "report")
	strings.write_string(&s.combo_text, "Item")
	return nil
}

scene_cleanup_world :: proc(s: ^Ui_Scene) {
	world_destroy(&s.world)
}

scene_after_none :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	_ = s
	_ = frame
	return nil
}

@(require_results)
scroll_delta :: proc(frame: int) -> i32 {
	phase := frame % (SCROLL_HALF_CYCLE * 2)
	if phase < SCROLL_HALF_CYCLE {
		return WHEEL_STEP
	}
	return -WHEEL_STEP
}

@(require_results)
scene_prepare_scroll :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame == 0 {
		return nil
	}
	return dispatch_event(&s.world.ctx, ui.Event(ui.Pointer_Wheel{x = s.w / 2, y = s.h / 2, dy = scroll_delta(frame)}))
}

@(require_results)
scene_prepare_form :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame == 0 {
		return nil
	}
	return ui.context_damage_all(&s.world.ctx)
}

@(require_results)
scene_prepare_hover :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame == 0 || !s.hover_ready {
		return nil
	}
	p := s.hover_center[(frame - 1) % 2]
	return dispatch_event(&s.world.ctx, ui.Event(ui.Pointer_Move{x = p.x, y = p.y}))
}

@(require_results)
scene_prepare_typing :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame == 0 {
		return nil
	}
	phase := (frame - 1) % TA_CYCLE
	if phase < TA_TYPE_FRAMES {
		return dispatch_event(&s.world.ctx, ui.Event(ui.Text_Input{bytes = s.typing_char[:]}))
	}
	return dispatch_event(&s.world.ctx, ui.Event(ui.Key{code = .Backspace, down = true}))
}

@(require_results)
scene_after_hover :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame != 0 {
		return nil
	}
	ids := [2]string{"hover-a", "hover-b"}
	for i in 0 ..< 2 {
		h := ui.handle_of_id(&s.world.ctx, ids[i])
		r, ok := ui.node_rect(&s.world.ctx, h)
		if !ok || r.w <= 0 || r.h <= 0 {
			return ui.Ui_Error.Bad_Handle
		}
		s.hover_center[i] = Point{x = r.x + r.w / 2, y = r.y + r.h / 2}
	}
	s.hover_ready = true
	return nil
}

@(require_results)
scene_after_typing :: proc(s: ^Ui_Scene, frame: int) -> ui.Error {
	if frame == 0 {
		h := ui.handle_of_id(&s.world.ctx, "ta")
		r, ok := ui.node_rect(&s.world.ctx, h)
		if !ok || r.w <= 0 || r.h <= 0 {
			return ui.Ui_Error.Bad_Handle
		}
		x := r.x + r.w / 2
		y := r.y + r.h / 2
		if err := dispatch_event(&s.world.ctx, ui.Event(ui.Pointer_Down{
			x = x, y = y, button = 1, serial = 1, time_ms = FIXED_TIME_MS,
		})); err != nil {
			return err
		}
		if err := dispatch_event(&s.world.ctx, ui.Event(ui.Pointer_Up{
			x = x, y = y, button = 1, serial = 1, time_ms = FIXED_TIME_MS + FRAME_STEP_MS,
		})); err != nil {
			return err
		}
	}
	return nil
}

@(require_results)
scene_build_list :: proc(s: ^Ui_Scene) -> ui.Error {
	selected := 0
	_ = ui.list(&s.world.ctx, LIST_ROWS, &selected, &s.fx.list_rows.items, table_row_fn, {grow = 1})
	return nil
}

@(require_results)
scene_build_labels :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	ui.scroll_area(ctx, {grow = 1})
	ui.column(ctx, {gap = 4, pad = 8})
	for i in 0 ..< SCROLL_ROWS {
		ui.label(ctx, s.fx.labels_200.items[i])
	}
	ui.end(ctx)
	ui.end(ctx)
	return nil
}

@(require_results)
scene_build_buttons :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	ui.scroll_area(ctx, {grow = 1})
	ui.column(ctx, {gap = 4, pad = 8})
	for i in 0 ..< SCROLL_ROWS {
		_ = ui.button(ctx, s.fx.button_labels_200.items[i])
	}
	ui.end(ctx)
	ui.end(ctx)
	return nil
}

@(require_results)
scene_build_hover :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	ui.column(ctx, {pad = 16, gap = 12, grow = 1})
	ui.container(ctx, {pad = 16, gap = 12, bordered = true})
	ui.row(ctx, {gap = 8, pad = 0})
	ids := [4]string{"hover-a", "hover-b", "hover-c", "hover-d"}
	labels := [4]string{"Alpha", "Beta", "Gamma", "Delta"}
	for i in 0 ..< 4 {
		_ = ui.button(ctx, labels[i], {id = ids[i], style = {width = 180, height = 36}})
	}
	ui.end(ctx)
	ui.end(ctx)
	ui.end(ctx)
	return nil
}

@(require_results)
scene_build_typing :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	ui.column(ctx, {pad = 12, gap = 8, grow = 1})
	ui.label(ctx, "Notes", {style = {font_size = 18, font_weight = 700}})
	_ = ui.text_area(ctx, &s.ta, {id = "ta", rows = 8})
	ui.end(ctx)
	return nil
}

@(require_results)
scene_build_form :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	auto_save, dark := true, true
	choice := 1
	progress: f32 = 0.35
	count := 3
	ui.column(ctx, {pad = 12, gap = 8, grow = 1})
	ui.label(ctx, "Project settings", {style = {font_size = 18, font_weight = 700}})
	ui.separator(ctx)
	ui.card(ctx, {title = "General", pad = 12, gap = 8})

	ui.row(ctx, {gap = 8, pad = 0})
	ui.label(ctx, "Name")
	_ = ui.text_field(ctx, &s.name_text, {style = {width = 260}})
	_ = ui.button(ctx, "Apply", {kind = .Primary})
	ui.end(ctx)

	ui.row(ctx, {gap = 16, pad = 0})
	_ = ui.checkbox(ctx, "Auto save", &auto_save)
	_ = ui.toggle(ctx, "Dark mode", &dark)
	_ = ui.radio(ctx, "One", &choice, 1)
	_ = ui.radio(ctx, "Two", &choice, 2)
	ui.end(ctx)

	ui.row(ctx, {gap = 8, pad = 0})
	ui.label(ctx, "Find")
	_ = ui.search_field(ctx, &s.find_text, {placeholder = "Search"})
	_ = ui.select_button(ctx, "Document")
	ui.end(ctx)

	ui.row(ctx, {gap = 8, pad = 0})
	ui.label(ctx, "Progress")
	_ = ui.slider(ctx, &progress, 0, 1, {step = 0.05})
	ui.progress(ctx, 0.35)
	ui.end(ctx)

	ui.row(ctx, {gap = 8, pad = 0})
	_ = ui.stepper(ctx, &count, {min = 0, max = 10, step = 1})
	_ = ui.button(ctx, "Copy")
	ui.end(ctx)

	ui.end(ctx)
	ui.separator(ctx)
	ui.row(ctx, {gap = 8, pad = 0})
	_ = ui.button(ctx, "Cancel")
	_ = ui.button(ctx, "Save", {kind = .Primary})
	ui.end(ctx)
	ui.end(ctx)
	return nil
}

@(require_results)
scene_build_popup :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	selected := 0
	ui.column(ctx, {pad = 0, gap = 0, grow = 1})
	_ = ui.combo_box(
		ctx, &s.combo_text, COMBO_ITEMS, &s.fx.combo_items.items, table_row_fn,
		{open = true, max_visible = 6, style = {width = 420}},
	)
	_ = ui.list(ctx, LIST_ROWS, &selected, &s.fx.list_rows.items, table_row_fn, {grow = 1})
	ui.end(ctx)
	return nil
}
