#+build !js
// Text editing: Ctrl+A selection, word deletion / motion,
// Shift extension, selection replacement, paint and rollback.
package ui

import "core:strings"
import "core:testing"

// rig_echo is app text that follows value: it is written again only
// when the test passes another string, so edits stay in between.
rig_echo :: proc(r: ^Rig, value: string) -> ^strings.Builder {
	@(thread_local) owner: ^Rig
	@(thread_local) seen: [128]u8
	@(thread_local) n: int
	if r.field.buf == nil || owner != r || string(seen[:n]) != value {
		owner, n = r, copy(seen[:], value)
		rig_text(r, string(seen[:n]))
	}
	return &r.field
}

te_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "f")]
}

te_text :: proc(r: ^Rig) -> string {
	return committed_text(&r.ctx, te_node(r))
}

te_focus :: proc(t: ^testing.T, r: ^Rig) {
	h, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && h, "tab focuses the field")
}

te_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code, ctrl := false, shift := false) -> bool {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true, ctrl = ctrl, shift = shift}))
	testing.expect(t, err == nil, "key dispatch")
	return h
}

te_type :: proc(t: ^testing.T, r: ^Rig, s: string) -> bool {
	h, err := dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)s}))
	testing.expect(t, err == nil, "text dispatch")
	return h
}

te_set_caret :: proc(r: ^Rig, off: i32) {
	n := te_node(r)
	n.caret = off
	n.anchor = off
}

te_div255 :: proc(x: u32) -> u32 {
	x2 := x + 128
	return (x2 + (x2 >> 8)) >> 8
}

te_over :: proc(dst, src: u32) -> u32 {
	inv := 255 - (src >> 24)
	a := (src >> 24) + te_div255((dst >> 24) * inv)
	cr := ((src >> 16) & 255) + te_div255(((dst >> 16) & 255) * inv)
	cg := ((src >> 8) & 255) + te_div255(((dst >> 8) & 255) * inv)
	cb := (src & 255) + te_div255((dst & 255) * inv)
	return a << 24 | cr << 16 | cg << 8 | cb
}

@(test)
test_ctrl_a_select_all_and_typing_replaces :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a handled")
	n := te_node(r)
	testing.expect(t, n.anchor == 0 && n.caret == 5, "ctrl+a selects 0..len")
	th, _ := dispatch(&r.ctx, Event(Key{code = .A, down = false, ctrl = true}))
	testing.expect(t, th, "ctrl+a release consumed")
	testing.expect(t, te_type(t, r, "bye"), "typing handled")
	testing.expect(t, te_text(r) == "bye", "typing replaces selection")
	n2 := te_node(r)
	testing.expect(t, n2.caret == 3 && n2.anchor == 3, "caret collapses after replace")
}

@(test)
test_plain_a_key_does_not_select :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hi"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 1)
	testing.expect(t, !te_key(t, r, .A), "plain A key event ignored by core")
	n := te_node(r)
	testing.expect(t, n.caret == 1 && n.anchor == 1 && te_text(r) == "hi", "plain A selection untouched")
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a selects")
	testing.expect(t, te_key(t, r, .Backspace), "backspace deletes selection")
	testing.expect(t, te_text(r) == "", "ctrl+a + backspace clears all")
	testing.expect(t, te_node(r).caret == 0, "caret at start after clear")
}

@(test)
test_ctrl_backspace_words_and_spaces :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello world"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 11)
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace handled")
	testing.expect(t, te_text(r) == "hello " && te_node(r).caret == 6, "deletes previous word only")
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace again")
	testing.expect(t, te_text(r) == "" && te_node(r).caret == 0, "skips space then deletes word")
	testing.expect(t, !te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace at start is a no-op")
	testing.expect(t, te_text(r) == "", "no-op leaves text alone")
}

@(test)
test_ctrl_backspace_trailing_spaces :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello   "), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 8)
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace handled")
	testing.expect(t, te_text(r) == "", "trailing spaces plus word deleted in one stroke")
}

@(test)
test_ctrl_backspace_punctuation_runs :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "foo/bar/baz"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 11)
	steps := [4]string{"foo/bar/", "foo/bar", "foo/", "foo"}
	for want in steps {
		testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace stroke")
		testing.expect(t, te_text(r) == want, "word/punct run deleted per stroke")
	}
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "last word")
	testing.expect(t, te_text(r) == "", "all deleted")
}

@(test)
test_ctrl_backspace_utf8_words :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "héllo wörld"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, i32(len(te_text(r))))
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace handled")
	testing.expect(t, te_text(r) == "héllo ", "multi-byte word deleted whole")
	testing.expect(t, valid_utf8(te_text(r)), "remainder is valid UTF-8")
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "second stroke")
	testing.expect(t, te_text(r) == "" && valid_utf8(te_text(r)), "first word deleted whole, still valid")
}

@(test)
test_ctrl_delete_words :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello world"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete handled")
	testing.expect(t, te_text(r) == " world" && te_node(r).caret == 0, "deletes next word")
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete again")
	testing.expect(t, te_text(r) == "", "leading space plus word deleted")
	testing.expect(t, !te_key(t, r, .Delete, ctrl = true), "ctrl+delete at end is a no-op")
}

@(test)
test_ctrl_delete_selection_and_punct :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "foo/bar"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete word")
	testing.expect(t, te_text(r) == "/bar", "word before punct deleted")
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete punct")
	testing.expect(t, te_text(r) == "bar", "punct run deleted")
	testing.expect(t, te_key(t, r, .A, ctrl = true), "select all")
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete deletes selection")
	testing.expect(t, te_text(r) == "", "selection cleared by ctrl+delete")
}

@(test)
test_ctrl_left_right_word_motion :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello world"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Right, ctrl = true), "ctrl+right")
	testing.expect(t, te_node(r).caret == 6, "jumps to next word start")
	testing.expect(t, te_key(t, r, .Right, ctrl = true), "ctrl+right again")
	testing.expect(t, te_node(r).caret == 11, "jumps to end")
	testing.expect(t, te_key(t, r, .Right, ctrl = true), "ctrl+right at end consumed")
	testing.expect(t, te_node(r).caret == 11, "stays at end")
	testing.expect(t, te_key(t, r, .Left, ctrl = true), "ctrl+left")
	testing.expect(t, te_node(r).caret == 6, "back to word start")
	testing.expect(t, te_key(t, r, .Left, ctrl = true), "ctrl+left again")
	testing.expect(t, te_node(r).caret == 0 && te_node(r).anchor == 0, "back to start, selection collapsed")
}

@(test)
test_ctrl_word_motion_punct_and_shift :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "foo/bar"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Right, ctrl = true), "ctrl+right to punct")
	testing.expect(t, te_node(r).caret == 3, "stops at punct run start")
	testing.expect(t, te_key(t, r, .Right, ctrl = true), "ctrl+right past punct")
	testing.expect(t, te_node(r).caret == 4, "stops at next word start")
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Right, ctrl = true, shift = true), "shift+ctrl+right extends")
	n := te_node(r)
	testing.expect(t, n.anchor == 0 && n.caret == 3, "word selection extended")
	testing.expect(t, te_key(t, r, .Left, ctrl = true, shift = true), "shift+ctrl+left shrinks")
	testing.expect(t, te_node(r).caret == 0 && te_node(r).anchor == 0, "selection collapsed back to anchor")
}

@(test)
test_shift_selection_extend_and_replace :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 5)
	testing.expect(t, te_key(t, r, .Left, shift = true), "shift+left")
	testing.expect(t, te_key(t, r, .Left, shift = true), "shift+left again")
	n := te_node(r)
	testing.expect(t, n.anchor == 5 && n.caret == 3, "selects trailing chars")
	testing.expect(t, te_key(t, r, .Home, shift = true), "shift+home extends to start")
	testing.expect(t, te_node(r).caret == 0 && te_node(r).anchor == 5, "whole field selected backwards")
	testing.expect(t, te_key(t, r, .End, shift = true), "shift+end collapses at end")
	testing.expect(t, te_node(r).caret == 5 && te_node(r).anchor == 5, "selection shrinks to nothing at end")
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Right, shift = true), "shift+right")
	testing.expect(t, te_key(t, r, .End, shift = true), "shift+end selects all")
	testing.expect(t, te_type(t, r, "x"), "typing replaces shift selection")
	testing.expect(t, te_text(r) == "x", "selection replaced by typing")
}

@(test)
test_plain_backspace_delete_single_cluster :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "ab"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	te_set_caret(r, 2)
	testing.expect(t, te_key(t, r, .Backspace), "plain backspace")
	testing.expect(t, te_text(r) == "a", "one char deleted, not a word")
	te_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Delete), "plain delete")
	testing.expect(t, te_text(r) == "", "delete removes char at caret")
}

@(test)
test_selection_paint_pixels_and_focus_loss :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	te_focus(t, r)
	rig_frame(t, r, draw)
	n := te_node(r)
	rect := n.c_rect
	style := text_style(&r.ctx, false)
	_, _, line_h := r.ctx.text.metrics(r.ctx.text.ctx, style)
	pad := cpad_px(&r.ctx, n)
	sel_top := rect.y + max(0, (rect.h - line_h) / 2)
	probe_x := rect.x + pad + 1
	surface := u32(r.theme.surface)
	testing.expect(t, px_at(r, probe_x, sel_top) == surface, "no selection highlight before ctrl+a")
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	rig_frame(t, r, draw)
	want := te_over(surface, u32(r.theme.selection))
	testing.expect(t, px_at(r, probe_x, sel_top) == want, "selection highlight blended over surface")
	testing.expect(t, px_at(r, probe_x, rect.y) == u32(r.theme.accent), "highlight clipped inside the border")
	testing.expect(t, px_at(r, probe_x, rect.y + rect.h - 1) == u32(r.theme.accent), "bottom border untouched by highlight")
	eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
	testing.expect(t, eh, "escape clears focus")
	n2 := te_node(r)
	testing.expect(t, n2.anchor == n2.caret, "focus loss clears selection")
	rig_frame(t, r, draw)
	testing.expect(t, px_at(r, probe_x, sel_top) == surface, "highlight gone after focus loss")
}

@(test)
test_text_edit_rollback_pending_selection_edit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_ab :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "ab"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_ab)
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	testing.expect(t, te_type(t, r, "XY"), "typing replaces selection")
	testing.expect(t, te_text(r) == "XY", "pending edit in committed buffer")
	r.fake.fail_measure = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed := text_field(&r.ctx, rig_echo(r, "ab"), {id = "f"})
	testing.expect(t, changed && strings.to_string(r.field) == "XY", "edit written during build")
	end(&r.ctx)
	c2, _ := frame_end(&r.ctx)
	testing.expect(t, !c2, "measure failure rolls back")
	testing.expect(t, te_text(r) == "XY", "rollback keeps committed edit")
	r.fake.fail_measure = false
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed = text_field(&r.ctx, rig_echo(r, "ab"), {id = "f"})
	end(&r.ctx)
	c3, e3 := frame_end(&r.ctx)
	testing.expect(t, c3 && e3 == nil, "retry commits")
	testing.expect(t, changed && strings.to_string(r.field) == "XY", "edit applied exactly once")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, te_text(r) == "XY", "committed text is the replacement")
}

@(test)
test_external_shorter_text_clamps_selection :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_long :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hello world"), {id = "f"})
		end(&r.ctx)
	}
	draw_short :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, rig_echo(r, "hi"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_long)
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a selects all")
	rig_frame(t, r, draw_short)
	n := te_node(r)
	testing.expect(t, te_text(r) == "hi", "external shorter value committed")
	testing.expect(t, n.caret >= 0 && n.caret <= 2 && n.anchor >= 0 && n.anchor <= 2, "caret/anchor clamped to new length")
}
