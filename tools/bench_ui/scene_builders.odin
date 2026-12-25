// Scene setup, per-frame events and widget builds for the real-font scenes.
package main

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
	base := TA_BASE_TEXT
	if len(base) > len(s.ta_buf) {
		return ui.Ui_Error.Bad_Input
	}
	copy(s.ta_buf[:], transmute([]u8)base)
	s.ta_len = len(base)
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
	if len(s.ta_out) > len(s.ta_buf) {
		return ui.Ui_Error.Bad_Input
	}
	copy(s.ta_buf[:], transmute([]u8)s.ta_out)
	s.ta_len = len(s.ta_out)
	return nil
}

@(require_results)
scene_build_list :: proc(s: ^Ui_Scene) -> ui.Error {
	_, err := ui.list(
		&s.world.ctx, "list", LIST_ROWS, 0,
		&s.fx.list_rows.items, table_row_fn, {grow = 1},
	)
	return err
}

@(require_results)
scene_build_labels :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.scroll_area(ctx, "scroll", {grow = 1}); err != nil { return err }
	if err := ui.column(ctx, "col", {gap = 4, pad = 8}); err != nil { return err }
	for i in 0 ..< SCROLL_ROWS {
		if err := ui.label(ctx, s.fx.ids_200.items[i], s.fx.labels_200.items[i]); err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil { return err }
	return ui.end(ctx)
}

@(require_results)
scene_build_buttons :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.scroll_area(ctx, "scroll", {grow = 1}); err != nil { return err }
	if err := ui.column(ctx, "col", {gap = 4, pad = 8}); err != nil { return err }
	for i in 0 ..< SCROLL_ROWS {
		_, err := ui.button(ctx, s.fx.ids_200.items[i], s.fx.button_labels_200.items[i])
		if err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil { return err }
	return ui.end(ctx)
}

@(require_results)
scene_build_hover :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.column(ctx, "root", {pad = 16, gap = 12, grow = 1}); err != nil { return err }
	if err := ui.container(ctx, "panel", {pad = 16, gap = 12, bordered = true}); err != nil { return err }
	if err := ui.row(ctx, "button-row", {gap = 8}); err != nil { return err }
	ids := [4]string{"hover-a", "hover-b", "hover-c", "hover-d"}
	labels := [4]string{"Alpha", "Beta", "Gamma", "Delta"}
	for i in 0 ..< 4 {
		_, err := ui.button(ctx, ids[i], labels[i], {
			style = {width = 180, height = 36, has_width = true, has_height = true},
		})
		if err != nil {
			return err
		}
	}
	if err := ui.end(ctx); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }
	return ui.end(ctx)
}

@(require_results)
scene_build_typing :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.column(ctx, "root", {pad = 12, gap = 8, grow = 1}); err != nil { return err }
	if err := ui.label(ctx, "ta-heading", "Notes", {style = {font_size = 18, font_weight = 700}}); err != nil {
		return err
	}
	out, _, err := ui.text_area(ctx, "ta", string(s.ta_buf[:s.ta_len]), {rows = 8})
	if err != nil {
		return err
	}
	s.ta_out = out
	return ui.end(ctx)
}

@(require_results)
scene_build_form :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.column(ctx, "root", {pad = 12, gap = 8, grow = 1}); err != nil { return err }
	if err := ui.label(ctx, "form-title", "Project settings", {style = {font_size = 18, font_weight = 700}}); err != nil {
		return err
	}
	if err := ui.separator(ctx, "sep-top"); err != nil { return err }
	if err := ui.card(ctx, "card-main", {title = "General", pad = 12, gap = 8}); err != nil { return err }

	if err := ui.row(ctx, "row-name", {gap = 8}); err != nil { return err }
	if err := ui.label(ctx, "lbl-name", "Name"); err != nil { return err }
	if _, err := ui.text_field(ctx, "field-name", "Quarterly report", {
		style = {width = 260, has_width = true},
	}); err != nil { return err }
	if _, err := ui.button(ctx, "btn-apply", "Apply", {kind = .Primary}); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }

	if err := ui.row(ctx, "row-checks", {gap = 16}); err != nil { return err }
	if _, err := ui.checkbox(ctx, "chk-auto", "Auto save", true); err != nil { return err }
	if _, err := ui.toggle(ctx, "tog-dark", "Dark mode", true); err != nil { return err }
	if _, err := ui.radio(ctx, "rad-one", "One", true); err != nil { return err }
	if _, err := ui.radio(ctx, "rad-two", "Two", false); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }

	if err := ui.row(ctx, "row-search", {gap = 8}); err != nil { return err }
	if err := ui.label(ctx, "lbl-find", "Find"); err != nil { return err }
	if _, err := ui.search_field(ctx, "search-main", "report", {placeholder = "Search"}); err != nil { return err }
	if _, err := ui.select_button(ctx, "sel-kind", "Document"); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }

	if err := ui.row(ctx, "row-slider", {gap = 8}); err != nil { return err }
	if err := ui.label(ctx, "lbl-progress", "Progress"); err != nil { return err }
	if _, _, err := ui.slider(ctx, "slider-progress", 0.35, {min_val = 0, max_val = 1, step = 0.05}); err != nil {
		return err
	}
	if err := ui.progress(ctx, "progress-main", 0.35); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }

	if err := ui.row(ctx, "row-tools", {gap = 8}); err != nil { return err }
	if _, _, err := ui.stepper(ctx, "step-count", 3, {min_val = 0, max_val = 10, step = 1}); err != nil {
		return err
	}
	if _, err := ui.button(ctx, "btn-copy", "Copy"); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }

	if err := ui.end(ctx); err != nil { return err }
	if err := ui.separator(ctx, "sep-bottom"); err != nil { return err }
	if err := ui.row(ctx, "row-actions", {gap = 8}); err != nil { return err }
	if _, err := ui.button(ctx, "btn-cancel", "Cancel"); err != nil { return err }
	if _, err := ui.button(ctx, "btn-save", "Save", {kind = .Primary}); err != nil { return err }
	if err := ui.end(ctx); err != nil { return err }
	return ui.end(ctx)
}

@(require_results)
scene_build_popup :: proc(s: ^Ui_Scene) -> ui.Error {
	ctx := &s.world.ctx
	if err := ui.column(ctx, "root", {pad = 0, gap = 0, grow = 1}); err != nil { return err }
	if _, err := ui.combo_box(
		ctx, "combo", "Item", COMBO_ITEMS,
		&s.fx.combo_items.items, table_row_fn,
		{open = true, max_visible = 6, style = {width = 420, has_width = true}},
	); err != nil {
		return err
	}
	if _, err := ui.list(
		ctx, "list", LIST_ROWS, 0,
		&s.fx.list_rows.items, table_row_fn, {grow = 1},
	); err != nil {
		return err
	}
	return ui.end(ctx)
}
