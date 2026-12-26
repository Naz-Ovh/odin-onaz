#+build !js
// Layout, scroll/clip, focus, paint/ack and capacity tests.
package ui

import "core:fmt"
import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"

@(test)
test_row_layout_exact :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_row :: proc(r: ^Rig) {
		row(&r.ctx, {id = "bar", gap = 8, pad = 8})
		label(&r.ctx, "aaaa", {id = "name"})
		_ = button(&r.ctx, "B", {id = "go", grow = 1})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_row)
	name := &r.ctx.nodes[find_id(&r.ctx, "name")]
	go_btn := &r.ctx.nodes[find_id(&r.ctx, "go")]
	testing.expect(t, name.c_rect.x == 8 && name.c_rect.w == 40, "label at pad, pref width")
	testing.expect(t, go_btn.c_rect.x == 56, "button after label+gap")
	// Scale 2000: logical 100x100 -> device 200x200, sizes double.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 100, 100, 2000) == nil)
	draw_row(r)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	name2 := &r.ctx.nodes[find_id(&r.ctx, "name")]
	go2 := &r.ctx.nodes[find_id(&r.ctx, "go")]
	testing.expect(t, name2.c_rect.x == 16 && name2.c_rect.w == 56, "scaled label")
	testing.expect(t, go2.c_rect.x == 88, "scaled button x")
}

@(test)
test_scroll_wheel_and_clipped_hit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_scroll :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		label(&r.ctx, "top", {id = "top"})
		scroll_area(&r.ctx, {id = "view", grow = 1})
		column(&r.ctx, {id = "content", gap = 4, pad = 0})
		for i in 0..<10 {
			_ = button(&r.ctx, "row", {id = fmt_id(i)})
		}
		end(&r.ctx)
		end(&r.ctx)
		label(&r.ctx, "bottom", {id = "bottom"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_scroll)
	view := &r.ctx.nodes[find_id(&r.ctx, "view")]
	vx, vy := center_of(view.c_rect)
	handled, _ := dispatch(&r.ctx, Event(Pointer_Wheel{x = vx, y = vy, dy = 120}))
	testing.expect(t, handled, "wheel over scroll handled")
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "view")].scroll_y > 0, "scrolled down")
	rig_frame(t, r, draw_scroll)
	// A row clipped below the viewport must not be hit: press just
	// below the viewport bottom (over the bottom label area).
	view2 := &r.ctx.nodes[find_id(&r.ctx, "view")]
	below_y := view2.c_rect.y + view2.c_rect.h + 2
	b9 := find_id(&r.ctx, fmt_id(9))
	testing.expect(t, rect_contains(r.ctx.nodes[b9].c_rect, vx, below_y + 4), "point inside row rect but below clip")
	handled2, _ := dispatch(&r.ctx, Event(Pointer_Down{x = vx, y = below_y + 4, button = 1, serial = 3}))
	testing.expect(t, !handled2, "clipped row does not capture press")
	testing.expect(t, r.ctx.focus_idx != b9, "clipped row not focused")
}

fmt_id :: proc(i: int) -> string {
	return fmt.tprintf("b%d", i)
}

@(test)
test_focus_tab_and_text_edit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_form :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = button(&r.ctx, "A", {id = "a"})
		_ = button(&r.ctx, "B", {id = "b"})
		_ = text_field(&r.ctx, &r.field, {id = "f"})
		end(&r.ctx)
	}
	_ = rig_text(r, "hi")
	rig_frame(t, r, draw_form)
	for _ in 0..<3 {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		testing.expect(t, h, "tab handled")
	}
	fidx := find_id(&r.ctx, "f")
	testing.expect(t, r.ctx.focus_idx == fidx, "third tab focuses field")
	eh, _ := dispatch(&r.ctx, Event(Key{code = .End, down = true}))
	testing.expect(t, eh, "end key handled")
	th, _ := dispatch(&r.ctx, Event(Key{code = .Backspace, down = true}))
	testing.expect(t, th, "backspace handled")
	// Rebuild: the pending edit is written to the app's builder.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	_ = button(&r.ctx, "A", {id = "a"})
	_ = button(&r.ctx, "B", {id = "b"})
	changed := text_field(&r.ctx, &r.field, {id = "f"})
	testing.expect(t, changed && strings.to_string(r.field) == "h", "edit committed")
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
}

@(test)
test_paint_ack_matrix :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	for i in 0..<len(r.pixels) {
		r.pixels[i] = 0xDEADBEEF
	}
	draw_label :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		label(&r.ctx, "X", {id = "x"})
		end(&r.ctx)
	}
	// Painted, then cancelled: all damage retained.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw_label(r)
	c1, e1 := frame_end(&r.ctx)
	testing.expect(t, c1 && e1 == nil)
	_, gerr := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, gerr == Ui_Error.Frame_Order, "dispatch before ack gated")
	testing.expect(t, context_present_ack(&r.ctx, false) == nil)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "cancel retains damage")
	// Repaint same frame, present clean: damage clears, bg painted.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw_label(r)
	c2, e2 := frame_end(&r.ctx)
	testing.expect(t, c2 && e2 == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "present clears damage")
	testing.expect(t, r.pixels[1 * 200 + 1] == u32(r.theme.surface), "column surface painted")
	// Paint error: commit stands, presented, failed rect retained.
	r.fake.fail_draw = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	label(&r.ctx, "Y", {id = "x"})
	end(&r.ctx)
	c3, e3 := frame_end(&r.ctx)
	testing.expect(t, c3 && e3 == Ui_Error.Text_Failed, "paint error after commit")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "failed rect retained")
	r.fake.fail_draw = false
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	label(&r.ctx, "Y", {id = "x"})
	end(&r.ctx)
	c4, e4 := frame_end(&r.ctx)
	testing.expect(t, c4 && e4 == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "retry clears damage")
}

@(test)
test_damage_all_buffer_switch :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_label :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		label(&r.ctx, "hello", {id = "x"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_label)
	for i in 0..<len(r.pixels) {
		r.pixels[i] = 0xDEADBEEF
	}
	testing.expect(t, context_damage_all(&r.ctx) == nil)
	rig_frame(t, r, draw_label)
	testing.expect(t, r.pixels[0] == u32(r.theme.surface), "fresh buffer fully painted after damage_all")
}

@(test)
test_out_of_nodes_rollback :: proc(t: ^testing.T) {
	r := rig_make(t, 3)
	defer rig_free(r)
	draw_one :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = button(&r.ctx, "OK", {id = "ok"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_one)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	_ = button(&r.ctx, "OK", {id = "ok"})
	label(&r.ctx, "one", {id = "l1"})
	label(&r.ctx, "two", {id = "l2"})
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, !cm && fe == Ui_Error.Out_Of_Nodes, "slab exhaustion rolls back")
	testing.expect(t, find_id(&r.ctx, "ok") >= 0, "previous tree intact")
}

@(test)
test_checkbox_toggle_staged :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	app_on := false
	applied := 0
	frame_check :: proc(t: ^testing.T, r: ^Rig, app_on: ^bool) -> bool {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", pad = 8})
		v := checkbox(&r.ctx, "agree", app_on, {id = "c"})
		end(&r.ctx)
		cm, _ := frame_end(&r.ctx)
		testing.expect(t, cm)
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
		return v
	}
	_ = frame_check(t, r, &app_on)
	idx := find_id(&r.ctx, "c")
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	click(t, r, cx, cy)
	v := frame_check(t, r, &app_on)
	testing.expect(t, v && app_on, "toggle written")
	applied += int(v)
	v2 := frame_check(t, r, &app_on)
	testing.expect(t, !v2 && app_on && applied == 1, "toggle applied once, stable")
}
// oracle_draw builds the same screen on both rigs, selected by step.
oracle_draw :: proc(r: ^Rig) {
	switch r.step {
	case 0:
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		label(&r.ctx, "alpha", {id = "a"})
		_ = button(&r.ctx, "Primary", {id = "p", kind = .Primary})
		on := false
		_ = checkbox(&r.ctx, "check", &on, {id = "c"})
		_ = text_field(&r.ctx, rig_text(r, ""), {id = "f", placeholder = "ph1"})
		oracle_scroll(r)
		end(&r.ctx)
	case 1:
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		label(&r.ctx, "alpha", {id = "a", muted = true})
		_ = button(&r.ctx, "Primary", {id = "p", kind = .Ghost})
		on := true
		_ = checkbox(&r.ctx, "check", &on, {id = "c"})
		_ = text_field(&r.ctx, rig_text(r, ""), {id = "f", placeholder = "ph2"})
		oracle_scroll(r)
		end(&r.ctx)
	case 2:
		// Label and button removed (sweep); field keeps typed text.
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		on := true
		_ = checkbox(&r.ctx, "check", &on, {id = "c"})
		_ = text_field(&r.ctx, rig_text(r, "zz"), {id = "f", placeholder = "ph2"})
		oracle_scroll(r)
		end(&r.ctx)
	case 3:
		label(&r.ctx, "alpha2", {id = "a"})
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		on := true
		_ = checkbox(&r.ctx, "check", &on, {id = "c"})
		_ = text_field(&r.ctx, rig_text(r, ""), {id = "f", placeholder = "ph3"})
		oracle_scroll(r)
		end(&r.ctx)
	}
}

oracle_scroll :: proc(r: ^Rig) {
	scroll_area(&r.ctx, {id = "view", grow = 1})
	column(&r.ctx, {id = "content", gap = 4, pad = 0})
	for i in 0..<10 {
		_ = button(&r.ctx, "row", {id = fmt_id(i)})
	}
	end(&r.ctx)
	end(&r.ctx)
}

// oracle_dispatch applies the same input script to both rigs.
oracle_dispatch :: proc(t: ^testing.T, r: ^Rig) {
	tab :: proc(r: ^Rig) {
		h, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
		_ = h
	}
	switch r.step {
	case 1:
		tab(r)
		tab(r)
		tab(r)
		th, _ := dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)string("zz")}))
		testing.expect(t, th, "oracle typing handled")
		vi := find_id(&r.ctx, "view")
		vx, vy := center_of(r.ctx.nodes[vi].c_rect)
		wh, _ := dispatch(&r.ctx, Event(Pointer_Wheel{x = vx, y = vy, dy = 90}))
		testing.expect(t, wh, "oracle wheel handled")
	case 2:
		eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
		testing.expect(t, eh, "oracle escape clears focus")
	case 3:
		tab(r)
		tab(r)
		for _ in 0..<2 {
			bh, _ := dispatch(&r.ctx, Event(Key{code = .Backspace, down = true}))
			testing.expect(t, bh, "oracle backspace handled")
		}
	}
}

@(test)
test_pixel_oracle_incremental_vs_full :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	for step in 0..<4 {
		a.step = step
		b.step = step
		oracle_dispatch(t, a)
		oracle_dispatch(t, b)
		testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
		oracle_draw(a)
		ca, ea := frame_end(&a.ctx)
		testing.expect(t, ca && ea == nil, "oracle incremental frame")
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
		testing.expect(t, context_damage_all(&b.ctx) == nil)
		oracle_draw(b)
		cb, eb := frame_end(&b.ctx)
		testing.expect(t, cb && eb == nil, "oracle forced frame")
		testing.expect(t, context_present_ack(&b.ctx, true) == nil)
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "incremental pixels equal forced-full pixels")
	}
}
