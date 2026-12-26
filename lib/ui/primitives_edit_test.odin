#+build !js
// A full fixed builder never loses text, and a written value asks for one more frame.
package ui

import "core:strings"
import "core:testing"

pt_clip :: proc(ctx: rawptr, dst: []u8) -> (int, bool) {
	return copy(dst, (^string)(ctx)^), true
}

pt_area :: proc(ctx: ^Context, s: ^Pt) {
	s.changed = text_area(ctx, &s.text, {id = "field", rows = 2})
}

pt_full :: proc(t: ^testing.T, r: ^Rig, s: ^Pt, value: string, draw := pt_texts) {
	s.text = strings.builder_from_bytes(s.store[:])
	strings.write_string(&s.text, value)
	pt_frame(t, r, s, draw)
	pt_click(t, r, "field")
	pt_key(r, .End)
}

pt_expect_text :: proc(t: ^testing.T, r: ^Rig, s: ^Pt, want: string, draw := pt_texts, loc := #caller_location) {
	pt_frame(t, r, s, draw)
	got := strings.to_string(s.text)
	testing.expectf(t, got == want, "builder %q, want %q", got, want, loc = loc)
	i := find_id(&r.ctx, "field")
	testing.expect(t, committed_text(&r.ctx, &r.ctx.nodes[i]) == want, "shown text", loc = loc)
}

pt_left :: proc(r: ^Rig, n: int, shift := false) {
	for _ in 0 ..< n {
		_, _ = dispatch(&r.ctx, Event(Key{code = .Left, down = true, shift = shift}))
	}
}

@(test)
test_full_field_typing_and_selection :: proc(t: ^testing.T) {
	draws := [?]proc(ctx: ^Context, s: ^Pt){pt_texts, pt_area}
	for draw in draws {
		r := rig_make(t)
		defer rig_free(r)
		s: Pt
		pt_full(t, r, &s, "abcdefgh", draw)
		pt_left(r, 4)
		pt_type(r, "XY")
		pt_expect_text(t, r, &s, "abcdefgh", draw)
		pt_left(r, 1, true) // select "d"
		pt_type(r, "\u00e9") // two bytes into one byte of room
		pt_expect_text(t, r, &s, "abcdefgh", draw)
		pt_type(r, "XY") // only X replaces the selection
		pt_expect_text(t, r, &s, "abcXefgh", draw)
	}
}

@(test)
test_full_field_paste_cuts_at_a_character :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	paste := "12\u00e9z"
	r.ctx.clipboard = {ctx = &paste, get = pt_clip}
	pt_full(t, r, &s, "abcde")
	pt_left(r, 2)
	_, _ = dispatch(&r.ctx, Event(Key{code = .V, down = true, ctrl = true}))
	pt_expect_text(t, r, &s, "abc12de") // the second byte of é does not fit
}

@(test)
test_full_field_ime_commit :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	pt_full(t, r, &s, "abcdefg")
	pt_left(r, 3)
	pre := "\u00e9"
	_, _ = dispatch(&r.ctx, Event(Ime_Preedit{bytes = transmute([]u8)pre, cursor_begin = 0, cursor_end = 0}))
	_, _ = dispatch(&r.ctx, Event(Ime_Commit{bytes = transmute([]u8)pre}))
	pt_expect_text(t, r, &s, "abcdefg")
	testing.expect(t, !r.ctx.ime_active, "composition ended")
	two := "Q\u00e9"
	_, _ = dispatch(&r.ctx, Event(Ime_Commit{bytes = transmute([]u8)two}))
	pt_expect_text(t, r, &s, "abcdQefg")
}

@(test)
test_full_field_undo_redo :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	bytes: [4][16]u8
	snaps: [4]Undo_Snap
	for &snap, i in snaps {
		snap.bytes = bytes[i][:]
	}
	r.ctx.undo_snaps = snaps[:]
	s: Pt
	pt_full(t, r, &s, "abcdefg")
	pt_type(r, "h")
	pt_expect_text(t, r, &s, "abcdefgh")
	undo := Key{code = .Z, down = true, ctrl = true}
	redo := Key{code = .Y, down = true, ctrl = true}
	_, _ = dispatch(&r.ctx, Event(undo))
	pt_expect_text(t, r, &s, "abcdefg")
	_, _ = dispatch(&r.ctx, Event(redo))
	pt_expect_text(t, r, &s, "abcdefgh")
	// The app moves to a smaller buffer: a longer history step is refused, not cut.
	small: [3]u8
	s.text = strings.builder_from_bytes(small[:])
	strings.write_string(&s.text, "ab")
	pt_frame(t, r, &s, pt_texts)
	_, _ = dispatch(&r.ctx, Event(undo))
	pt_expect_text(t, r, &s, "ab")
}

@(test)
test_full_field_a11y_and_combo :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	store: [2]u8
	s.text = strings.builder_from_bytes(store[:])
	draw :: proc(ctx: ^Context, s: ^Pt) {
		s.combo = combo_box(ctx, &s.text, 3, nil, pt_row, {id = "field"})
	}
	pt_frame(t, r, &s, draw)
	pt_click(t, r, "field")
	pt_key(r, .Down)
	pt_key(r, .Enter)
	pt_expect_text(t, r, &s, "ro", draw)
}

// One extra frame after a write, none when idle.
@(test)
test_write_asks_for_one_more_frame :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	draw :: proc(ctx: ^Context, s: ^Pt) {
		column(ctx)
		_ = radio(ctx, "a", &s.choice, 0, {id = "a"})
		_ = radio(ctx, "b", &s.choice, 1, {id = "b"})
		end(ctx)
	}
	wants :: proc(r: ^Rig) -> bool {
		_, active := context_next_frame_at(&r.ctx)
		return active
	}
	pt_frame(t, r, &s, draw)
	testing.expect(t, !wants(r), "idle")
	pt_click(t, r, "b")
	pt_frame(t, r, &s, draw)
	testing.expect(t, wants(r) && !context_anim_active(&r.ctx), "one more frame")
	a := find_id(&r.ctx, "a")
	testing.expect(t, r.ctx.nodes[a].c_value, "the earlier radio is still old")
	pt_frame(t, r, &s, draw)
	testing.expect(t, !r.ctx.nodes[a].c_value, "and now shows the new value")
	testing.expect(t, !wants(r), "exactly one")
}

@(test)
test_typing_asks_for_one_more_frame :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	s: Pt
	s.text = strings.builder_from_bytes(s.store[:])
	pt_frame(t, r, &s, pt_texts)
	pt_click(t, r, "field")
	pt_type(r, "a")
	pt_frame(t, r, &s, pt_texts)
	_, active := context_next_frame_at(&r.ctx)
	testing.expect(t, active)
	pt_frame(t, r, &s, pt_texts)
	_, active = context_next_frame_at(&r.ctx)
	testing.expect(t, !active)
}
