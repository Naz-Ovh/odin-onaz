#+build !js
// Deterministic headless tests for onaz:ui: fake text, scripted
// events, exact rects/damage/pixels. No fonts, no OS window.
package ui

import "core:fmt"
import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import theme "onaz:ui/theme"

// Fake_Text is a deterministic Text_Iface: width = byte count x char_w
// for the ASCII test strings, draw fills a solid block in the color.
Fake_Text :: struct {
	fail_measure: bool,
	fail_draw:    bool,
	char_w:       i32,
}

fake_measure :: proc(ctx: rawptr, text: string, style: Text_Style) -> (i32, i32, Error) {
	ft := cast(^Fake_Text)ctx
	if ft.fail_measure {
		return 0, 0, Ui_Error.Text_Failed
	}
	_ = style
	return i32(len(text)) * ft.char_w, style.size_px, nil
}

fake_draw :: proc(ctx: rawptr, c: ^canvas.Canvas, x: i32, baseline: i32, text: string, style: Text_Style, color: canvas.Color, max_w: i32) -> (i32, Error) {
	ft := cast(^Fake_Text)ctx
	if ft.fail_draw {
		return 0, Ui_Error.Text_Failed
	}
	w := min(i32(len(text)) * ft.char_w, max_w)
	h := max(1, style.size_px * 2 / 3)
	canvas.fill_rect(c, {x, baseline - h, w, h}, color)
	return w, nil
}

fake_metrics :: proc(ctx: rawptr, style: Text_Style) -> (i32, i32, i32) {
	_ = ctx
	return style.size_px * 4 / 5, style.size_px / 5, style.size_px * 6 / 5
}

// Rig owns all caller storage for one test context.
Rig :: struct {
	step:  int,
	// App-owned text for the field tests (see rig_text).
	field:     strings.Builder,
	field_buf: [128]u8,
	ctx:   Context,
	fake:  Fake_Text,
	theme: theme.Theme,
	nodes: []Node,
	sa:    []u8,
	sb:    []u8,
	dmg:   []canvas.Rect,
	dl:    dl.List,
	pixels: []u32,
	anims:  []Anim_Entry,
	tree_cbs: []Tree_Entry,
	num_res: Number_Result,
	combo_res: Combo_Result,
	tree_res: Tree_Result,
	tree_m: Tree_Model,
	a11y_nodes_o: []A11y_Node,
	a11y_prev_o: []A11y_Node,
	a11y_changes_o: []A11y_Change,
	a11y_overrides_o: []A11y_Override,
	// Per-test a11y specimen state (tests run in parallel;
	// never file-scope globals). See a11y_test.odin.
	a11y_chk:          bool,
	a11y_btn_clicked:  bool,
	a11y_slider:       f32,
	a11y_tab:          int,
	a11y_sort:         int,
	a11y_lab:          string,
	a11y_variant:      bool,
	a11y_menu:         Maybe(int),
}

rig_make :: proc(t: ^testing.T, node_cap := 256, half := 16384, px := 200 * 200) -> ^Rig {
	r := new(Rig)
	r.nodes = make([]Node, node_cap)
	r.sa = make([]u8, half)
	r.sb = make([]u8, half)
	r.dmg = make([]canvas.Rect, 16)
	r.pixels = make([]u32, px)
	r.fake.char_w = 6
	theme.init(&r.theme)
	// Fixture pin: layout tests assert exact rects derived from
	// the original metrics, so pin them explicitly here instead
	// of weakening assertions when shipped defaults change.
	// Tests for the shipped defaults re-init (theme.init) afresh.
	r.theme.font_size = 13
	r.theme.pad = 8
	r.theme.gap = 8
	r.theme.radius = 6
	r.theme.focus_ring_w = 2
	r.theme.scrollbar_w = 12
	r.tree_cbs = make([]Tree_Entry, 8)
	dl.init(&r.dl)
	cfg := Config{
		nodes = r.nodes, strings_a = r.sa, strings_b = r.sb,
		damage = r.dmg, display_list = &r.dl, theme = &r.theme,
		text = Text_Iface{ctx = &r.fake, measure = fake_measure, draw = fake_draw, metrics = fake_metrics},
		tree_cbs = r.tree_cbs,
	}
	err := context_init(&r.ctx, cfg)
	testing.expect(t, err == nil, "rig context_init")
	return r
}

rig_free :: proc(r: ^Rig) {
	dl.destroy(&r.dl)
	if r.anims != nil {
		delete(r.anims)
	}
	if r.tree_cbs != nil {
		delete(r.tree_cbs)
	}
	if r.a11y_nodes_o != nil {
		delete(r.a11y_nodes_o)
	}
	if r.a11y_prev_o != nil {
		delete(r.a11y_prev_o)
	}
	if r.a11y_changes_o != nil {
		delete(r.a11y_changes_o)
	}
	if r.a11y_overrides_o != nil {
		delete(r.a11y_overrides_o)
	}
	delete(r.nodes)
	delete(r.sa)
	delete(r.sb)
	delete(r.dmg)
	delete(r.pixels)
	free(r)
}

rig_canvas :: proc(r: ^Rig) -> canvas.Canvas {
	return canvas.canvas_make(r.pixels, 200, 200, 200)
}

// rig_text resets the rig's builder over its fixed buffer to value.
rig_text :: proc(r: ^Rig, value: string) -> ^strings.Builder {
	r.field = strings.builder_from_bytes(r.field_buf[:])
	strings.write_string(&r.field, value)
	return &r.field
}

// rig_frame runs one full committed frame with ack(true).
rig_frame :: proc(t: ^testing.T, r: ^Rig, draw: proc(r: ^Rig)) {
	err := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	testing.expect(t, err == nil, "frame_begin")
	draw(r)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "frame_end committed")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "present_ack")
	}
}

find_id :: proc(ctx: ^Context, id: string) -> i32 {
	for i in 0..<len(ctx.nodes) {
		if ctx.nodes[i].used && !ctx.nodes[i].staged_new && ctx.nodes[i].c_id == id {
			return i32(i)
		}
	}
	return -1
}

center_of :: proc(r: canvas.Rect) -> (i32, i32) {
	return r.x + r.w / 2, r.y + r.h / 2
}

click :: proc(t: ^testing.T, r: ^Rig, x: i32, y: i32) {
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = x, y = y, button = 1, serial = 7}))
	testing.expect(t, derr == nil, "dispatch down")
	_, uerr := dispatch(&r.ctx, Event(Pointer_Up{x = x, y = y, button = 1, serial = 7}))
	testing.expect(t, uerr == nil, "dispatch up")
}

@(test)
test_bad_config :: proc(t: ^testing.T) {
	ctx: Context
	committed, err := frame_end(&ctx)
	testing.expect(t, !committed && err == Ui_Error.Bad_Config)
	r := rig_make(t)
	defer rig_free(r)
	r.theme = {}
	cfg := Config{nodes = r.nodes, strings_a = r.sa, strings_b = r.sb, damage = r.dmg, display_list = &r.dl, theme = &r.theme, text = r.ctx.text}
	c2: Context
	testing.expect(t, context_init(&c2, cfg) == Ui_Error.Bad_Config, "zero theme rejected")
}

// A text.draw error on frame N prevents display_list commit during
// ack(true) and forces frame N+1 to repaint the whole surface cleanly.
@(test)
test_text_failure_rolls_back_display_list :: proc(t: ^testing.T) {
	part := rig_make(t)
	full := rig_make(t)
	defer rig_free(part)
	defer rig_free(full)

	build := proc(t: ^testing.T, r: ^Rig, txt: string) -> (bool, Error) {
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", pad = 8, gap = 4, grow = 1})
		label(&r.ctx, txt, {id = "lbl"})
		_ = button(&r.ctx, "Go", {id = "btn"})
		end(&r.ctx)
		return frame_end(&r.ctx)
	}

	// Frame 1 succeeds cleanly.
	cm1, err1 := build(t, part, "Hello")
	testing.expect(t, cm1 && err1 == nil, "frame 1 clean")
	testing.expect(t, context_present_ack(&part.ctx, true) == nil, "frame 1 ack")

	// Frame 2 changes text while text.draw fails.
	part.fake.fail_draw = true
	cm2, err2 := build(t, part, "World")
	testing.expect(t, cm2 && err2 == Ui_Error.Text_Failed, "frame 2 reports Text_Failed")
	testing.expect(t, !part.ctx.dl_paint_ok, "dl_paint_ok false on text failure")
	testing.expect(t, context_present_ack(&part.ctx, true) == nil, "frame 2 ack")
	testing.expect(t, part.ctx.dl_force_full, "ack after failed text forces full repaint")

	// Frame 3 recovers and repaints full surface to match a clean render.
	part.fake.fail_draw = false
	for &p in part.pixels { p = 0xDEADBEEF }
	cm3, err3 := build(t, part, "World")
	testing.expect(t, cm3 && err3 == nil, "frame 3 recovers")
	testing.expect(t, context_present_ack(&part.ctx, true) == nil, "frame 3 ack")

	cmf, errf := build(t, full, "World")
	testing.expect(t, cmf && errf == nil, "full reference clean")
	testing.expect(t, context_present_ack(&full.ctx, true) == nil, "full reference ack")

	mismatch := 0
	for i in 0..<len(part.pixels) {
		if part.pixels[i] != full.pixels[i] {
			mismatch += 1
		}
	}
	testing.expect_value(t, mismatch, 0)
}

@(test)
test_button_activation_once :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clicked_frames := 0
	// Manual frames (counting provisional clicks in t-local state).
	begin := frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000)
	testing.expect(t, begin == nil)
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	_ = button(&r.ctx, "OK", {id = "ok"})
	end(&r.ctx)
	c1, e1 := frame_end(&r.ctx)
	testing.expect(t, c1 && e1 == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	idx := find_id(&r.ctx, "ok")
	testing.expect(t, idx >= 0, "button exists")
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	click(t, r, cx, cy)
	for frame_i in 0..<2 {
		_ = frame_i
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		c := button(&r.ctx, "OK", {id = "ok"})
		if c {
			clicked_frames += 1
		}
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil)
		// Second loop frame is idle (focus/outline unchanged):
		// no damage, nothing to ack.
		if context_needs_ack(&r.ctx) {
			testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		}
	}
	testing.expect(t, clicked_frames == 1, "activation fires exactly once")
}

@(test)
test_repeated_id_numbered_and_failed_frame_rolls_back :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_one :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = button(&r.ctx, "OK", {id = "ok"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_one)
	idx := find_id(&r.ctx, "ok")
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	// A repeated id is a second button and no id is fine; a stray end fails.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	_ = button(&r.ctx, "OK", {id = "ok"})
	_ = button(&r.ctx, "again", {id = "ok"})
	label(&r.ctx, "")
	testing.expect(t, r.ctx.latched == nil, "a repeated id is numbered, no id is fine")
	end(&r.ctx)
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr == Ui_Error.Frame_Order)
	// Old tree still dispatchable.
	handled, _ := dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 1}))
	testing.expect(t, handled, "old tree still hits after rollback")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1, serial = 1}))
}

@(test)
test_rollback_pending_text :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Frame 1: field with initial value.
	rig_frame(t, r, proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_text(r, "ab"), {id = "name"})
		end(&r.ctx)
	})
	idx := find_id(&r.ctx, "name")
	cx, cy := center_of(r.ctx.nodes[idx].c_rect)
	handled, _ := dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1, serial = 1}))
	testing.expect(t, handled, "field press handled")
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1, serial = 1}))
	th, _ := dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)string("XY")}))
	testing.expect(t, th, "typing handled")
	// Frame 2: the edit is written to the builder, then measure fails.
	r.fake.fail_measure = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed := text_field(&r.ctx, &r.field, {id = "name"})
	testing.expect(t, changed && strings.to_string(r.field) == "abXY", "edit written during build")
	end(&r.ctx)
	c2, _ := frame_end(&r.ctx)
	testing.expect(t, !c2, "measure failure rolls back")
	// Frame 3: the retry reports it again and does not apply it twice.
	r.fake.fail_measure = false
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed = text_field(&r.ctx, &r.field, {id = "name"})
	end(&r.ctx)
	c3, e3 := frame_end(&r.ctx)
	testing.expect(t, c3 && e3 == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, changed && strings.to_string(r.field) == "abXY", "edit applied exactly once")
}

@(test)
test_thousands_of_changed_labels :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	for i in 0..<2000 {
		label_text := fmt.tprintf("v%d", i)
		testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
		column(&r.ctx, {id = "root", pad = 8})
		label(&r.ctx, label_text, {id = "progress_text"})
		end(&r.ctx)
		cm, fe := frame_end(&r.ctx)
		testing.expect(t, cm && fe == nil, "label churn frame commits")
		testing.expect(t, context_present_ack(&r.ctx, true) == nil)
		if i == 1999 {
			li := find_id(&r.ctx, "progress_text")
			testing.expect(t, r.ctx.nodes[li].c_text == label_text, "final label committed")
		}
	}
	testing.expect(t, r.ctx.commit_high < 4096, "string storage stays bounded")
}


@(test)
test_malformed_surface_rejected :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	// Undersized pixel storage for the claimed stride.
	bad := canvas.Canvas{pixels = r.pixels[:10], width = 200, height = 200, stride = 200, clip = {0, 0, 200, 200}}
	testing.expect(t, frame_begin(&r.ctx, bad, 200, 200, 1000) == Ui_Error.Bad_Input, "short buffer rejected")
	// Surface smaller than the scaled viewport.
	small := canvas.Canvas{pixels = r.pixels, width = 100, height = 100, stride = 200, clip = {0, 0, 100, 100}}
	testing.expect(t, frame_begin(&r.ctx, small, 200, 200, 1000) == Ui_Error.Bad_Input, "undersized surface rejected")
	// Oversized valid buffer is accepted.
	big := canvas.canvas_make(r.pixels, 200, 200, 200)
	testing.expect(t, frame_begin(&r.ctx, big, 100, 100, 1000) == nil, "oversized buffer accepted")
	label(&r.ctx, "ok", {id = "x"})
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil)
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
}
