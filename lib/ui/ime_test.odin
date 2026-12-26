#+build !js
// IME preedit tests (U4): fake event stream (preedit update,
// commit, cancel) against text_field and text_area. The
// committed buffer must not change until commit.
package ui

import "core:testing"

ime_dispatch :: proc(t: ^testing.T, r: ^Rig, ev: Event) -> bool {
	h, err := dispatch(&r.ctx, ev)
	testing.expect(t, err == nil, "ime dispatch")
	return h
}

ime_field_frame :: proc(t: ^testing.T, r: ^Rig, value: string) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ime begin")
	column(&r.ctx, {id = "root", pad = 8})
	_ = text_field(&r.ctx, rig_text(r, value), {id = "f", grow = 1})
	end(&r.ctx)
	c, ferr := frame_end(&r.ctx)
	testing.expect(t, c && ferr == nil, "ime frame commits")
	_ = context_present_ack(&r.ctx, true)
}

ime_area_frame :: proc(t: ^testing.T, r: ^Rig, value: string) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "ime area begin")
	column(&r.ctx, {id = "root", pad = 8})
	_ = text_area(&r.ctx, rig_text(r, value), {id = "ta", rows = 3, grow = 1})
	end(&r.ctx)
	c, ferr := frame_end(&r.ctx)
	testing.expect(t, c && ferr == nil, "ime area commits")
	_ = context_present_ack(&r.ctx, true)
}

@(test)
test_ime_preedit_shows_without_committing :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "hi"
	ime_field_frame(t, r, value)
	te_focus(t, r)
	n := te_node(r)
	n.caret = 2
	n.anchor = 2
	// Composition "ka" with caret after the first rune.
	h := ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("ka"), cursor_begin = 1, cursor_end = 1}))
	testing.expect(t, h, "preedit consumed")
	testing.expect(t, r.ctx.ime_active, "composition active")
	testing.expect(t, te_text(r) == "hi", "committed buffer untouched during preedit")
	lo, hi, active := ime_range(&r.ctx, n)
	testing.expect(t, active && lo == 2 && hi == 2, "preedit anchored at caret")
	testing.expect(t, ime_disp_caret(&r.ctx, n) == 3, "display caret inside preedit")
	testing.expect(t, ime_text(&r.ctx) == "ka", "preedit text held")
	// The host sees a caret rect for the candidate window.
	rect, ok := ime_caret_rect(&r.ctx)
	testing.expect(t, ok && rect.w > 0 && rect.h > 0, "caret rect reported")
	testing.expect(t, rect.x > n.c_rect.x, "caret rect inside field")
	ime_field_frame(t, r, value) // paint frame must not lose the composition
	testing.expect(t, r.ctx.ime_active, "composition survives a paint frame")
	testing.expect(t, te_text(r) == "hi", "still uncommitted after paint")
}

@(test)
test_ime_preedit_update_then_commit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "hi"
	ime_field_frame(t, r, value)
	te_focus(t, r)
	n := te_node(r)
	n.caret = 2
	n.anchor = 2
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("k"), cursor_begin = 1, cursor_end = 1}))
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("ka"), cursor_begin = 2, cursor_end = 2}))
	testing.expect(t, ime_text(&r.ctx) == "ka", "second preedit replaces the first")
	// Platform order: clear preedit, then commit the result.
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = nil, cursor_begin = -1, cursor_end = -1}))
	testing.expect(t, !r.ctx.ime_active, "clear ends composition")
	h := ime_dispatch(t, r, Event(Ime_Commit{bytes = transmute([]u8)string("ka")}))
	testing.expect(t, h, "commit consumed")
	testing.expect(t, te_text(r) == "hika", "commit inserts at caret")
	testing.expect(t, te_node(r).caret == 4, "caret after committed text")
	ime_field_frame(t, r, te_text(r))
	testing.expect(t, te_text(r) == "hika", "committed text stable across frames")
}

@(test)
test_ime_commit_replaces_selection :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "hello"
	ime_field_frame(t, r, value)
	te_focus(t, r)
	n := te_node(r)
	// Select "ll" (2..4), then compose over it.
	n.caret = 4
	n.anchor = 2
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("r"), cursor_begin = 1, cursor_end = 1}))
	lo, hi, active := ime_range(&r.ctx, n)
	testing.expect(t, active && lo == 2 && hi == 4, "preedit replaces the selection range")
	// Direct commit (Windows order: commit carries the clear).
	h := ime_dispatch(t, r, Event(Ime_Commit{bytes = transmute([]u8)string("r")}))
	testing.expect(t, h, "direct commit consumed")
	testing.expect(t, !r.ctx.ime_active, "commit ends composition")
	testing.expect(t, te_text(r) == "hero", "commit replaced selection")
}

@(test)
test_ime_cancel_paths :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "hi"
	ime_field_frame(t, r, value)
	te_focus(t, r)
	n := te_node(r)
	n.caret = 2
	n.anchor = 2
	// Cancel event.
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("x"), cursor_begin = 1, cursor_end = 1}))
	h := ime_dispatch(t, r, Event(Ime_Cancel{}))
	testing.expect(t, h && !r.ctx.ime_active, "cancel ends composition")
	testing.expect(t, te_text(r) == "hi", "cancel leaves buffer untouched")
	// Escape key cancels and keeps focus.
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("x"), cursor_begin = 1, cursor_end = 1}))
	h2 := ime_dispatch(t, r, Event(Key{code = .Escape, down = true}))
	testing.expect(t, h2, "escape consumed by composition")
	testing.expect(t, !r.ctx.ime_active, "escape cancelled composition")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "f"), "escape keeps focus while composing")
	testing.expect(t, te_text(r) == "hi", "buffer untouched after escape cancel")
	// Empty commit also cancels.
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("x"), cursor_begin = 1, cursor_end = 1}))
	_ = ime_dispatch(t, r, Event(Ime_Commit{bytes = nil}))
	testing.expect(t, !r.ctx.ime_active && te_text(r) == "hi", "empty commit cancels only")
}

@(test)
test_ime_text_area_preedit_commit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	value := "ab\ncd"
	ime_area_frame(t, r, value)
	_, kerr := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, kerr == nil, "tab to area")
	idx := find_id(&r.ctx, "ta")
	n := &r.ctx.nodes[idx]
	n.caret = 1
	n.anchor = 1
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("Z"), cursor_begin = 1, cursor_end = 1}))
	testing.expect(t, committed_text(&r.ctx, n) == "ab\ncd", "area buffer untouched during preedit")
	rect, ok := ime_caret_rect(&r.ctx)
	testing.expect(t, ok && rect.h > 0, "area caret rect reported")
	h := ime_dispatch(t, r, Event(Ime_Commit{bytes = transmute([]u8)string("Z")}))
	testing.expect(t, h, "area commit consumed")
	testing.expect(t, committed_text(&r.ctx, n) == "aZb\ncd", "area commit inserts mid-line")
	ime_area_frame(t, r, committed_text(&r.ctx, n))
	testing.expect(t, committed_text(&r.ctx, &r.ctx.nodes[idx]) == "aZb\ncd", "area text stable")
}

@(test)
test_ime_plain_text_input_ends_composition :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	ime_field_frame(t, r, "hi")
	te_focus(t, r)
	n := te_node(r)
	n.caret = 2
	n.anchor = 2
	_ = ime_dispatch(t, r, Event(Ime_Preedit{bytes = transmute([]u8)string("x"), cursor_begin = 1, cursor_end = 1}))
	testing.expect(t, te_type(t, r, "!"), "plain typing handled")
	testing.expect(t, !r.ctx.ime_active, "plain typing ends composition")
	testing.expect(t, te_text(r) == "hi!", "plain text inserted at caret")
}
