#+build !js
// Number input tests (U11): parse/format, typed entry with
// clamping on Enter, arrow/wheel stepping, invalid state.
package ui

import "core:testing"



num_frame :: proc(t: ^testing.T, r: ^Rig, value: f32) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "number begin")
	_ = column(&r.ctx, "root", {pad = 8})
	res, _ := number_input(&r.ctx, "n", value, {min_val = 0, max_val = 10, step = 2, grow = 1})
	r.num_res = res
	_ = end(&r.ctx)
	c, ferr := frame_end(&r.ctx)
	testing.expect(t, c && ferr == nil, "number commits")
	_ = context_present_ack(&r.ctx, true)
}

num_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "n")]
}

num_focus :: proc(t: ^testing.T, r: ^Rig) {
	h, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && h, "tab focuses number")
}

num_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code) {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true}))
	testing.expect(t, err == nil && h, "number key handled")
}

@(test)
test_number_parse_and_format :: proc(t: ^testing.T) {
	cases := [][2]string{
		{"0", "0"}, {"42", "42"}, {"-3", "-3"}, {"1.5", "1.5"},
		{"1.", "1"}, {".5", "0.5"}, {"1e3", "1000"}, {"2.50", "2.5"},
		{"-0.25", "-0.25"}, {"1000000", "1000000"},
	}
	for c in cases {
		v, ok := number_parse(c[0])
		testing.expect(t, ok, "parse ok")
		buf: [32]u8
		testing.expect(t, number_format(buf[:], v) == c[1], "format round trip")
	}
	bads := [5]string{"", "-", "abc", "1a", "1.2.3"}
	for bad in bads {
		_, ok := number_parse(bad)
		testing.expect(t, !ok, "parse rejects junk")
	}
	_, ok := number_parse("1e999")
	testing.expect(t, !ok, "parse rejects overflow")
	testing.expect(t, number_text_allowed("12-.eE+"), "numeric chars allowed")
	testing.expect(t, !number_text_allowed("12a"), "letters rejected")
}

@(test)
test_number_typing_enter_clamps :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value: f32 = 5
	num_frame(t, r, value)
	testing.expect(t, r.num_res.value == 5 && r.num_res.valid && !r.num_res.changed, "initial value")
	testing.expect(t, committed_text(&r.ctx, num_node(r)) == "5", "initial text formatted")
	num_focus(t, r)
	// Select all, type 99: not yet committed, invalid (out of range).
	n := num_node(r)
	n.anchor = 0
	n.caret = i32(n.edit_len)
	testing.expect(t, te_type_num(t, r, "99"), "typing handled")
	num_frame(t, r, value)
	testing.expect(t, !r.num_res.valid && r.num_res.invalid, "out of range is invalid")
	testing.expect(t, r.num_res.value == 5 && !r.num_res.changed, "typing alone does not commit")
	testing.expect(t, committed_text(&r.ctx, num_node(r)) == "99", "typed text survives frames")
	// Enter clamps to max and reports the change.
	num_key(t, r, .Enter)
	num_frame(t, r, value)
	testing.expect(t, r.num_res.changed && r.num_res.value == 10, "enter clamps to max")
	testing.expect(t, r.num_res.valid && !r.num_res.invalid, "clamped text valid")
	value = r.num_res.value
	num_frame(t, r, value)
	testing.expect(t, committed_text(&r.ctx, num_node(r)) == "10", "adopted value reformats buffer")
	testing.expect(t, !r.num_res.changed, "no repeated change")
}

te_type_num :: proc(t: ^testing.T, r: ^Rig, s: string) -> bool {
	h, err := dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)s}))
	testing.expect(t, err == nil, "number text dispatch")
	return h
}

@(test)
test_number_arrows_and_wheel_step :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value: f32 = 4
	num_frame(t, r, value)
	num_focus(t, r)
	num_key(t, r, .Up)
	num_frame(t, r, value)
	testing.expect(t, r.num_res.changed && r.num_res.value == 6, "Up steps by step")
	value = r.num_res.value
	num_key(t, r, .Down)
	num_frame(t, r, value)
	testing.expect(t, r.num_res.changed && r.num_res.value == 4, "Down steps back")
	value = r.num_res.value
	// Wheel over the field steps too (negative dy = up).
	rect := num_node(r).c_rect
	cx, cy := center_of(rect)
	_, werr := dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = -120}))
	testing.expect(t, werr == nil, "wheel dispatch")
	num_frame(t, r, value)
	testing.expect(t, r.num_res.changed && r.num_res.value == 6, "wheel up steps up")
	// At max, Up reports no change.
	value = 10
	num_frame(t, r, value)
	num_key(t, r, .Up)
	num_frame(t, r, value)
	testing.expect(t, !r.num_res.changed && r.num_res.value == 10, "step clamps at max")
}

@(test)
test_number_invalid_text_state :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value: f32 = 3
	num_frame(t, r, value)
	num_focus(t, r)
	n := num_node(r)
	n.anchor = 0
	n.caret = i32(n.edit_len)
	// Letters are filtered at input; a lone minus parses invalid.
	testing.expect(t, te_type_num(t, r, "-"), "minus typed")
	num_frame(t, r, value)
	testing.expect(t, r.num_res.invalid && !r.num_res.valid, "lone minus invalid")
	testing.expect(t, n.c_invalid, "danger border state on node")
	testing.expect(t, !te_type_num(t, r, "x"), "letter input rejected for number")
	num_key(t, r, .Enter)
	num_frame(t, r, value)
	testing.expect(t, !r.num_res.changed && r.num_res.value == 3, "enter on invalid commits nothing")
	testing.expect(t, committed_text(&r.ctx, num_node(r)) == "-", "invalid text kept for correction")
}

@(test)
test_number_a11y_spin_button :: proc(t: ^testing.T) {
	r := rig_make_a11y(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_, _ = number_input(&r.ctx, "n", 4, {min_val = 0, max_val = 10, step = 2})
		_ = end(&r.ctx)
	}
	a11y_frame(t, r, draw)
	e := num_a11y_find(&r.ctx, "n")
	testing.expect(t, e.role == .Spin_Button, "spin button role")
	testing.expect(t, e.has_value_num && e.value_num == 4 && e.min_val == 0 && e.max_val == 10 && e.step_val == 2, "spin value range")
	testing.expect(t, .Set_Value in e.actions, "set value action")
	testing.expect(t, a11y_invoke_id(t, &r.ctx, e.id, .Set_Value, 7) , "set value invokes")
	a11y_frame(t, r, draw)
	testing.expect(t, committed_text(&r.ctx, &r.ctx.nodes[find_id(&r.ctx, "n")]) == "7", "invoked value staged")
}

num_a11y_find :: proc(ctx: ^Context, id: string) -> A11y_Node {
	for i in 0..<ctx.a11y_n {
		if ctx.a11y_nodes[i].widget_id == id && ctx.a11y_nodes[i].sub_index < 0 {
			return ctx.a11y_nodes[i]
		}
	}
	return {}
}

a11y_invoke_id :: proc(t: ^testing.T, ctx: ^Context, id: A11y_Id, action: A11y_Action, num: f32) -> bool {
	ok, err := a11y_invoke(ctx, id, action, "", num)
	testing.expect(t, err == nil, "a11y invoke")
	return ok
}
