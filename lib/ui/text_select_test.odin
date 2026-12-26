#+build !js
// Native-feeling selection: sideways scroll, multi click, Shift+click,
// drag past an edge, the shared word rule and cluster stepping.
package ui

import "core:strings"
import "core:testing"

LONG :: "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu"

tsel_field :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8})
	_ = text_field(&r.ctx, &r.field, {id = "f"})
	_ = button(&r.ctx, "ok", {id = "b"})
	end(&r.ctx)
}

tsel_area :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8})
	_ = text_area(&r.ctx, &r.field, {id = "f", rows = 3})
	end(&r.ctx)
}

tsel_make :: proc(t: ^testing.T, value: string, draw := tsel_field) -> ^Rig {
	r := rig_make(t)
	rig_text(r, value)
	rig_frame(t, r, draw)
	return r
}

// tsel_view is the text's left edge, width and middle row.
tsel_view :: proc(r: ^Rig) -> (x0, w, y: i32) {
	n := te_node(r)
	x0, w = field_view(&r.ctx, n)
	return x0, w, n.c_rect.y + n.c_rect.h / 2
}

tsel_down :: proc(t: ^testing.T, r: ^Rig, x, y: i32, ms: u64, mods := Modifiers{}) {
	_, err := dispatch(&r.ctx, Event(Pointer_Down{x = x, y = y, button = 1, time_ms = ms, mods = mods}))
	testing.expect(t, err == nil, "down")
}

tsel_move :: proc(t: ^testing.T, r: ^Rig, x, y: i32) {
	_, err := dispatch(&r.ctx, Event(Pointer_Move{x = x, y = y, buttons = 1}))
	testing.expect(t, err == nil, "move")
}

tsel_up :: proc(t: ^testing.T, r: ^Rig, x, y: i32, ms: u64) {
	_, err := dispatch(&r.ctx, Event(Pointer_Up{x = x, y = y, button = 1, time_ms = ms}))
	testing.expect(t, err == nil, "up")
}

tsel_selected :: proc(r: ^Rig) -> string {
	n := te_node(r)
	return te_text(r)[min(n.caret, n.anchor):max(n.caret, n.anchor)]
}

@(test)
test_field_scrolls_with_caret_and_leaves_no_gap :: proc(t: ^testing.T) {
	r := tsel_make(t, LONG)
	defer rig_free(r)
	te_focus(t, r)
	te_key(t, r, .End)
	rig_frame(t, r, tsel_field)
	_, w, _ := tsel_view(r)
	total := i32(len(LONG)) * 6
	testing.expect_value(t, r.ctx.edit.scroll, total - w)
	area, ok := ime_caret_rect(&r.ctx)
	x0, _, _ := tsel_view(r)
	testing.expect(t, ok && area.x == x0 + w, "caret and IME window sit at the right edge")
	// Moving left keeps room ahead of the caret.
	for _ in 0 ..< 40 {
		te_key(t, r, .Left)
		rig_frame(t, r, tsel_field)
	}
	caret_x := te_node(r).caret * 6 - r.ctx.edit.scroll
	testing.expect(t, caret_x >= FIELD_SCROLL_ROOM && caret_x <= w, "room on the side of travel")
	te_key(t, r, .End)
	rig_frame(t, r, tsel_field)
	for _ in 0 ..< 10 {
		te_key(t, r, .Backspace)
		rig_frame(t, r, tsel_field)
	}
	testing.expect_value(t, r.ctx.edit.scroll, total - 60 - w)
	te_key(t, r, .Home)
	rig_frame(t, r, tsel_field)
	testing.expect_value(t, r.ctx.edit.scroll, 0)
}

@(test)
test_field_scroll_moves_hits_and_resets_on_focus_loss :: proc(t: ^testing.T) {
	r := tsel_make(t, LONG)
	defer rig_free(r)
	te_focus(t, r)
	te_key(t, r, .End)
	rig_frame(t, r, tsel_field)
	x0, _, y := tsel_view(r)
	scroll := r.ctx.edit.scroll
	testing.expect(t, scroll > 0, "scrolled")
	tsel_down(t, r, x0 + 60, y, 10)
	tsel_up(t, r, x0 + 60, y, 20)
	rig_frame(t, r, tsel_field)
	testing.expect_value(t, te_node(r).caret, (scroll + 60 + 2) / 6)
	testing.expect_value(t, r.ctx.edit.scroll, scroll)
	te_key(t, r, .Tab)
	rig_frame(t, r, tsel_field)
	testing.expect_value(t, field_scroll_of(&r.ctx, find_id(&r.ctx, "f"), te_node(r)), 0)
	// The first click in the unfocused field reads from the start.
	tsel_down(t, r, x0 + 60, y, 5000)
	testing.expect_value(t, te_node(r).caret, 10)
}

@(test)
test_double_click_word_triple_click_line :: proc(t: ^testing.T) {
	r := tsel_make(t, "alpha beta, gamma")
	defer rig_free(r)
	x0, _, y := tsel_view(r)
	x := x0 + 8 * 6 + 4 // right half of the 't' in "beta"
	for ms, i in ([3]u64{10, 100, 200}) {
		tsel_down(t, r, x, y, ms)
		tsel_up(t, r, x, y, ms + 10)
		rig_frame(t, r, tsel_field)
		want := [3]string{"", "beta", "alpha beta, gamma"}
		testing.expect_value(t, tsel_selected(r), want[i])
	}
	// Last letter's right half still takes its word, not the comma.
	tsel_down(t, r, x0 + 9 * 6 + 5, y, 5000)
	tsel_down(t, r, x0 + 9 * 6 + 5, y, 5100)
	testing.expect_value(t, tsel_selected(r), "beta")
}

@(test)
test_double_click_drag_extends_by_words :: proc(t: ^testing.T) {
	r := tsel_make(t, "alpha beta gamma")
	defer rig_free(r)
	x0, _, y := tsel_view(r)
	tsel_down(t, r, x0 + 7 * 6, y, 10)
	tsel_up(t, r, x0 + 7 * 6, y, 20)
	tsel_down(t, r, x0 + 7 * 6, y, 100)
	tsel_move(t, r, x0 + 12 * 6, y)
	testing.expect_value(t, tsel_selected(r), "beta gamma")
	tsel_move(t, r, x0 + 2 * 6, y)
	testing.expect_value(t, tsel_selected(r), "alpha beta")
	testing.expect_value(t, te_node(r).caret, 0)
}

@(test)
test_triple_click_drag_extends_by_lines :: proc(t: ^testing.T) {
	r := tsel_make(t, "one two\nthree\nfour", tsel_area)
	defer rig_free(r)
	n := te_node(r)
	line := ta_line_h(&r.ctx)
	x := n.c_rect.x + cpad_px(&r.ctx, n) + 2
	y := n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + line / 2
	for ms in ([3]u64{10, 100, 200}) {
		tsel_down(t, r, x, y + line, ms)
	}
	testing.expect_value(t, tsel_selected(r), "three")
	tsel_move(t, r, x, y)
	testing.expect_value(t, tsel_selected(r), "one two\nthree")
	tsel_move(t, r, x, y + 2 * line)
	testing.expect_value(t, tsel_selected(r), "three\nfour")
}

@(test)
test_shift_click_and_drag_keep_the_anchor :: proc(t: ^testing.T) {
	r := tsel_make(t, "alpha beta gamma")
	defer rig_free(r)
	x0, _, y := tsel_view(r)
	tsel_down(t, r, x0 + 2 * 6, y, 10)
	tsel_up(t, r, x0 + 2 * 6, y, 20)
	tsel_down(t, r, x0 + 9 * 6, y, 2000, {.Shift})
	testing.expect_value(t, tsel_selected(r), "pha bet")
	tsel_move(t, r, x0, y)
	testing.expect_value(t, tsel_selected(r), "al")
	testing.expect_value(t, te_node(r).anchor, 2)
}

@(test)
test_drag_past_field_edge_scrolls_by_the_clock :: proc(t: ^testing.T) {
	r := tsel_make(t, LONG)
	defer rig_free(r)
	context_tick(&r.ctx, 1000)
	x0, w, y := tsel_view(r)
	tsel_down(t, r, x0 + 6, y, 10)
	rig_frame(t, r, tsel_field)
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, !active, "no timer for a resting press")
	tsel_move(t, r, x0 + w + 40, y)
	rig_frame(t, r, tsel_field)
	at, on := context_next_frame_at(&r.ctx)
	testing.expect(t, on && at > 1000, "timer while the pointer rests past the edge")
	caret, scroll := te_node(r).caret, r.ctx.edit.scroll
	testing.expect(t, context_tick(&r.ctx, 1040), "a frame is wanted")
	rig_frame(t, r, tsel_field)
	// (60 + 40*12) px/s for 40 ms.
	testing.expect_value(t, r.ctx.edit.scroll - scroll, 21)
	testing.expect(t, te_node(r).caret > caret && te_node(r).anchor == 1, "selection follows")
	for i in u64(1) ..= 200 {
		context_tick(&r.ctx, 1040 + i * 50)
	}
	testing.expect_value(t, int(te_node(r).caret), len(LONG))
	_, on = context_next_frame_at(&r.ctx)
	testing.expect(t, !on, "timer stops at the end of the text")
	tsel_move(t, r, x0 - 40, y)
	context_tick(&r.ctx, 20000)
	context_tick(&r.ctx, 20040)
	testing.expect(t, r.ctx.edit.scroll < i32(len(LONG)) * 6 - w, "scrolls back")
	tsel_up(t, r, x0 - 40, y, 30)
	_, on = context_next_frame_at(&r.ctx)
	testing.expect(t, !on, "release stops the timer")
}

@(test)
test_drag_past_edge_without_a_clock_steps_per_move :: proc(t: ^testing.T) {
	r := tsel_make(t, LONG)
	defer rig_free(r)
	x0, w, y := tsel_view(r)
	tsel_down(t, r, x0 + 6, y, 10)
	rig_frame(t, r, tsel_field)
	tsel_move(t, r, x0 + w + 40, y)
	testing.expect_value(t, r.ctx.edit.scroll, 20)
	tsel_move(t, r, x0 + w + 40, y)
	testing.expect_value(t, r.ctx.edit.scroll, 40)
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, !active, "no timer without a clock")
}

@(test)
test_drag_below_text_area_scrolls :: proc(t: ^testing.T) {
	r := tsel_make(t, "1\n2\n3\n4\n5\n6\n7\n8\n9", tsel_area)
	defer rig_free(r)
	context_tick(&r.ctx, 1000)
	n := te_node(r)
	x := n.c_rect.x + cpad_px(&r.ctx, n) + 1
	tsel_down(t, r, x, n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + 2, 10)
	tsel_move(t, r, x, n.c_rect.y + n.c_rect.h + 30)
	caret := n.caret
	testing.expect_value(t, n.scroll_y, 0)
	context_tick(&r.ctx, 1050)
	testing.expect(t, n.scroll_y > 0 && n.caret > caret, "scrolls down and selects")
	for i in u64(2) ..= 100 {
		context_tick(&r.ctx, 1000 + i * 50)
	}
	testing.expect_value(t, int(n.caret) / 2, 8)
	tsel_move(t, r, x, n.c_rect.y - 30)
	for i in u64(101) ..= 200 {
		context_tick(&r.ctx, 1000 + i * 50)
	}
	testing.expect_value(t, n.scroll_y, 0)
	testing.expect_value(t, n.caret, 0)
}

@(test)
test_ctrl_home_end_in_text_area :: proc(t: ^testing.T) {
	r := tsel_make(t, "one\ntwo\nthree", tsel_area)
	defer rig_free(r)
	te_focus(t, r)
	te_set_caret(r, 5)
	te_key(t, r, .End, ctrl = true)
	testing.expect_value(t, te_node(r).caret, 13)
	te_key(t, r, .Home, ctrl = true, shift = true)
	testing.expect(t, te_node(r).caret == 0 && te_node(r).anchor == 13, "Ctrl+Shift+Home selects to the start")
}

@(test)
test_password_is_one_word :: proc(t: ^testing.T) {
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = text_field(&r.ctx, &r.field, {id = "f", password = true})
		end(&r.ctx)
	}
	r := tsel_make(t, "two words", draw)
	defer rig_free(r)
	x0, _, y := tsel_view(r)
	tsel_down(t, r, x0 + 8, y, 10)
	tsel_down(t, r, x0 + 8, y, 100)
	testing.expect_value(t, tsel_selected(r), "two words")
	te_set_caret(r, 9)
	te_key(t, r, .Backspace, ctrl = true)
	testing.expect_value(t, te_text(r), "")
}

@(test)
test_arrows_follow_the_eye_in_rtl_text :: proc(t: ^testing.T) {
	r := tsel_make(t, "مرحبا")
	defer rig_free(r)
	te_focus(t, r)
	te_set_caret(r, 0)
	te_key(t, r, .Left)
	testing.expect_value(t, te_node(r).caret, 2)
	te_key(t, r, .Right)
	testing.expect_value(t, te_node(r).caret, 0)
}

@(test)
test_clusters_and_words_in_four_scripts :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	ctx := &r.ctx
	// Conjuncts, vowel signs and harakat are never split.
	for s in ([]string{"ক্ষি", "क्षि", "بَّ", "e\u0301", "\r\n", "👨\u200d👩\u200d👧"}) {
		testing.expectf(t, next_boundary(ctx, s, 0) == i32(len(s)), "%q forward", s)
		testing.expectf(t, prev_boundary(ctx, s, i32(len(s))) == 0, "%q back", s)
	}
	for c in ([][3]string{{"আমার", " ", "বাংলা।"}, {"हिन्दी", " ", "भाषा।"}, {"مرحبا", " ", "بالعالم،"}, {"one", " ", "two."}}) {
		s := strings.concatenate({c[0], c[1], c[2]}, context.allocator)
		defer delete(s)
		first := i32(len(c[0]))
		lo, hi := word_bounds(ctx, s, 0)
		testing.expectf(t, lo == 0 && hi == first, "%q first word, got %d..%d", s, lo, hi)
		testing.expect_value(t, next_word_offset(ctx, s, 0), first + 1)
		lo, hi = word_bounds(ctx, s, first + 1)
		// The closing mark is punctuation, not part of the word.
		testing.expectf(t, lo == first + 1 && hi < i32(len(s)), "%q second word, got %d..%d", s, lo, hi)
		testing.expect_value(t, word_start_left(ctx, s, hi), lo)
		testing.expect_value(t, word_end_right(ctx, s, first), hi)
	}
}

@(test)
test_unscrolled_field_measures_nothing_on_an_unchanged_frame :: proc(t: ^testing.T) {
	counted :: proc(ctx: rawptr, text: string, style: Text_Style) -> (i32, i32, Error) {
		(cast(^Rig)rawptr(uintptr(ctx) - offset_of(Rig, fake))).step += 1
		return fake_measure(ctx, text, style)
	}
	r := tsel_make(t, "short")
	defer rig_free(r)
	r.ctx.text.measure = counted
	rig_frame(t, r, tsel_field)
	r.step = 0
	rig_frame(t, r, tsel_field)
	unfocused := r.step
	te_focus(t, r)
	te_key(t, r, .End)
	rig_frame(t, r, tsel_field)
	r.step = 0
	rig_frame(t, r, tsel_field)
	// Only layout measures, as for a field nobody edits.
	testing.expect_value(t, r.step, unfocused)
	testing.expect_value(t, r.ctx.edit.scroll, 0)
}

@(test)
test_scrolled_field_partial_repaint_equals_full :: proc(t: ^testing.T) {
	r := tsel_make(t, LONG)
	defer rig_free(r)
	te_focus(t, r)
	te_key(t, r, .End)
	rig_frame(t, r, tsel_field)
	for _ in 0 ..< 30 {
		te_key(t, r, .Left, shift = true)
		rig_frame(t, r, tsel_field)
	}
	partial := make([]u32, len(r.pixels), context.allocator)
	defer delete(partial)
	copy(partial, r.pixels)
	testing.expect(t, context_damage_all(&r.ctx) == nil, "damage all")
	rig_frame(t, r, tsel_field)
	mismatch := 0
	for p, i in r.pixels {
		mismatch += int(p != partial[i])
	}
	testing.expect_value(t, mismatch, 0)
	// Nothing paints past the field.
	n := te_node(r)
	right := n.c_rect.x + n.c_rect.w + 6
	row := int(n.c_rect.y + n.c_rect.h / 2) * 200
	testing.expect_value(t, r.pixels[row + int(right)], r.pixels[row])
}

@(test)
test_search_field_takes_ime_input :: proc(t: ^testing.T) {
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		_ = search_field(&r.ctx, &r.field, {id = "f"})
		end(&r.ctx)
	}
	r := tsel_make(t, "ab", draw)
	defer rig_free(r)
	te_focus(t, r)
	te_set_caret(r, 2)
	send :: proc(r: ^Rig, ev: Event) -> bool {
		h, _ := dispatch(&r.ctx, ev)
		return h
	}
	testing.expect(t, send(r, Ime_Preedit{bytes = transmute([]u8)string("কা"), cursor_begin = 6, cursor_end = 6}), "preedit taken")
	rig_frame(t, r, draw)
	x0, _, _ := tsel_view(r)
	area, ok := ime_caret_rect(&r.ctx)
	testing.expect_value(t, te_text(r), "ab")
	testing.expectf(t, ok && area.x == x0 + 8 * 6, "candidate window after the preedit, got %d", area.x - x0)
	testing.expect(t, send(r, Ime_Cancel{}) && !r.ctx.ime_active, "cancel")
	send(r, Ime_Preedit{bytes = transmute([]u8)string("কা"), cursor_begin = 6, cursor_end = 6})
	testing.expect(t, send(r, Ime_Commit{bytes = transmute([]u8)string("কা")}), "commit taken")
	testing.expect_value(t, te_text(r), "abকা")
}

@(test)
test_ime_commit_filters_a_combo_box :: proc(t: ^testing.T) {
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8})
		item :: proc(user: rawptr, row: int, buf: []u8) -> string { return "কলম" }
		_ = combo_box(&r.ctx, &r.field, 1, nil, item, {id = "f"})
		end(&r.ctx)
	}
	r := tsel_make(t, "", draw)
	defer rig_free(r)
	te_focus(t, r)
	_, _ = dispatch(&r.ctx, Event(Ime_Commit{bytes = transmute([]u8)string("ক")}))
	testing.expect(t, te_node(r).c_value, "the list opens as for typed text")
}
