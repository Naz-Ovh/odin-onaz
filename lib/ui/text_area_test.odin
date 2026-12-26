#+build !js
// Multi-line text_area: typing/Enter, line navigation, multi-line
// selection, word deletion, clipboard with newlines, clicks,
// wheel + auto-scroll, read_only/invalid/disabled, rollback and
// partial-vs-full repaint parity. Shared Rig from ui_test.odin.
package ui

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"

tar_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "ta")]
}

tar_text :: proc(r: ^Rig) -> string {
	return committed_text(&r.ctx, tar_node(r))
}

tar_frame :: proc(t: ^testing.T, r: ^Rig, val: string, opts: Text_Area_Opts = {}) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "tar begin")
	column(&r.ctx, {id = "root", pad = 8})
	o := opts
	o.id = "ta"
	_ = text_area(&r.ctx, rig_echo(r, val), o)
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "tar commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "tar ack")
	}
}

tar_set_caret :: proc(r: ^Rig, off: i32) {
	n := tar_node(r)
	n.caret = off
	n.anchor = off
	n.c_gap_y = 0
}

tar_line_h :: proc(r: ^Rig) -> i32 {
	return ta_line_h(&r.ctx)
}

@(test)
test_ta_typing_and_enter_newline :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "ab")
	te_focus(t, r)
	tar_set_caret(r, 2)
	testing.expect(t, te_type(t, r, "X"), "typing handled")
	testing.expect(t, te_key(t, r, .Enter), "enter handled")
	testing.expect(t, te_type(t, r, "cd"), "typing after enter")
	testing.expect(t, tar_text(r) == "abX\ncd", "enter inserted a newline")
	n := tar_node(r)
	testing.expect(t, n.caret == 6 && n.anchor == 6, "caret after typed text on line 2")
	testing.expect(t, te_key(t, r, .Backspace), "backspace")
	testing.expect(t, tar_text(r) == "abX\nc", "backspace deletes one char")
	testing.expect(t, te_key(t, r, .Backspace), "backspace again")
	testing.expect(t, te_key(t, r, .Backspace), "backspace over newline")
	testing.expect(t, tar_text(r) == "abX", "deleting the newline joins the lines")
}

@(test)
test_ta_up_down_home_end_lines :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "abcd\nef\nghijk")
	te_focus(t, r)
	// offsets: line1 0..3 (\n 4), line2 5..6 (\n 7), line3 8..12
	tar_set_caret(r, 3)
	testing.expect(t, te_key(t, r, .Down), "down to short line")
	testing.expect(t, tar_node(r).caret == 7, "down clamps column to short line end")
	testing.expect(t, te_key(t, r, .Down), "down again")
	testing.expect(t, tar_node(r).caret == 11, "goal column restored on long line")
	testing.expect(t, te_key(t, r, .Up), "up")
	testing.expect(t, te_key(t, r, .Up), "up again")
	testing.expect(t, tar_node(r).caret == 3, "goal column preserved back on line 1")
	testing.expect(t, te_key(t, r, .End), "end")
	testing.expect(t, tar_node(r).caret == 4, "end stops before the newline")
	testing.expect(t, te_key(t, r, .Right), "right crosses newline")
	testing.expect(t, tar_node(r).caret == 5, "right lands at next line start")
	testing.expect(t, te_key(t, r, .End), "end line 2")
	testing.expect(t, tar_node(r).caret == 7, "line 2 end")
	testing.expect(t, te_key(t, r, .Home), "home")
	testing.expect(t, tar_node(r).caret == 5, "home is current line start, not text start")
	testing.expect(t, te_key(t, r, .Down, shift = true), "shift+down extends")
	n := tar_node(r)
	testing.expect(t, n.anchor == 5 && n.caret == 8, "shift+down selects across the newline")
}

@(test)
test_ta_ctrl_a_shift_down_replace :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "ab\ncd\nef")
	te_focus(t, r)
	tar_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Down, shift = true), "shift+down")
	testing.expect(t, te_key(t, r, .Down, shift = true), "shift+down again")
	n := tar_node(r)
	testing.expect(t, n.anchor == 0 && n.caret == 6, "selection spans three lines")
	testing.expect(t, te_type(t, r, "Z"), "typing replaces multi-line selection")
	testing.expect(t, tar_text(r) == "Zef", "lines joined by the replacement")
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	n2 := tar_node(r)
	testing.expect(t, n2.anchor == 0 && n2.caret == 3, "ctrl+a selects all lines")
	testing.expect(t, te_key(t, r, .Up, shift = true), "shift+up shrinks from the end")
	testing.expect(t, tar_node(r).caret == 0, "shift+up on the first line collapses to its start")
	testing.expect(t, te_type(t, r, "q"), "typing at the collapsed caret")
	testing.expect(t, tar_text(r) == "qZef", "typed at the line start")
}

@(test)
test_ta_ctrl_backspace_delete_words :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "hello world\nfoo bar")
	te_focus(t, r)
	tar_set_caret(r, i32(len(tar_text(r))))
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace")
	testing.expect(t, tar_text(r) == "hello world\nfoo ", "deletes last word")
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "ctrl+backspace again")
	testing.expect(t, tar_text(r) == "hello world\n", "deletes space plus word")
	testing.expect(t, te_key(t, r, .Backspace, ctrl = true), "across the newline")
	testing.expect(t, tar_text(r) == "hello ", "newline plus previous word deleted")
	tar_set_caret(r, 0)
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete")
	testing.expect(t, tar_text(r) == " ", "deletes next word")
	testing.expect(t, te_key(t, r, .Delete, ctrl = true), "ctrl+delete again")
	testing.expect(t, tar_text(r) == "", "space plus word deleted")
}

@(test)
test_ta_clipboard_preserves_newlines :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	tar_frame(t, r, "ab\ncd\nef")
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	testing.expect(t, te_key(t, r, .C, ctrl = true), "ctrl+c copies all lines")
	testing.expect(t, string(clip.buf[:clip.n]) == "ab\ncd\nef", "clipboard keeps newlines")
	testing.expect(t, tar_text(r) == "ab\ncd\nef", "copy leaves the buffer")
	testing.expect(t, te_key(t, r, .X, ctrl = true), "ctrl+x cuts all")
	testing.expect(t, tar_text(r) == "", "cut clears the buffer")
	testing.expect(t, te_key(t, r, .V, ctrl = true), "ctrl+v pastes all lines back")
	testing.expect(t, tar_text(r) == "ab\ncd\nef", "paste restores newlines")
	tar_set_caret(r, 3)
	tar_node(r).caret = 5
	testing.expect(t, te_key(t, r, .C, ctrl = true), "copy line 2")
	testing.expect(t, string(clip.buf[:clip.n]) == "cd", "line 2 copied")
	ok := vp_clip_set(&clip, "X\nY")
	testing.expect(t, ok, "preset clipboard")
	tar_set_caret(r, 2)
	testing.expect(t, te_key(t, r, .V, ctrl = true), "paste multi-line at caret")
	testing.expect(t, tar_text(r) == "abX\nY\ncd\nef", "pasted newline splits the line")
}

@(test)
test_ta_click_line2_and_drag_selection :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "abcd\nefgh\nijkl", {rows = 4})
	rect := tar_node(r).c_rect
	pad := cpad_px(&r.ctx, tar_node(r))
	half := ta_pad_y(&r.ctx, tar_node(r).c_pad)
	lh := tar_line_h(r)
	// Click line 2 at column 2 (fake text: 6px per byte).
	cx := rect.x + pad + 2*r.fake.char_w + 1
	cy := rect.y + half + lh + 2
	click(t, r, cx, cy)
	testing.expect(t, tar_node(r).caret == 7, "click on line 2 places caret in line 2")
	testing.expect(t, tar_node(r).anchor == 7, "click collapses the anchor")
	// Drag from line 1 col 1 to line 3 col 2.
	dx := rect.x + pad + r.fake.char_w + 1
	dy1 := rect.y + half + 2
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = dx, y = dy1, button = 1, serial = 9}))
	testing.expect(t, derr == nil, "drag down")
	dx2 := rect.x + pad + 2*r.fake.char_w + 1
	dy2 := rect.y + half + 2*lh + 2
	_, merr := dispatch(&r.ctx, Event(Pointer_Move{x = dx2, y = dy2, buttons = 1}))
	testing.expect(t, merr == nil, "drag move")
	_, uerr := dispatch(&r.ctx, Event(Pointer_Up{x = dx2, y = dy2, button = 1, serial = 9}))
	testing.expect(t, uerr == nil, "drag up")
	n := tar_node(r)
	testing.expect(t, n.anchor == 1 && n.caret == 12, "drag selects across lines")
	te_focus(t, r)
	testing.expect(t, te_type(t, r, "Z"), "replace drag selection")
	testing.expect(t, tar_text(r) == "aZkl", "dragged multi-line selection replaced")
}

@(test)
test_ta_wheel_and_autoscroll :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "1\n2\n3\n4\n5\n6", {rows = 2})
	n0 := tar_node(r)
	lh := tar_line_h(r)
	testing.expect(t, n0.content_h == 6*lh, "content height covers all lines")
	testing.expect(t, n0.scroll_y == 0, "starts unscrolled")
	g, ok := ta_scrollbar_geom(&r.ctx, find_id(&r.ctx, "ta"))
	testing.expect(t, ok && g.track.w == 6 && g.thumb.w == 6, "slim 6px scrollbar geometry")
	rect := n0.c_rect
	cx, cy := center_of(rect)
	h1, _ := dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = 1000}))
	testing.expect(t, h1, "wheel down handled")
	max_s := ta_max_scroll_text(&r.ctx, tar_node(r), tar_text(r))
	testing.expect(t, max_s > 0 && tar_node(r).scroll_y == max_s, "wheel clamps at the bottom")
	h2, _ := dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = -1000}))
	testing.expect(t, h2 && tar_node(r).scroll_y == 0, "wheel up returns to top")
	// Auto-scroll: typing new lines pushes the caret into view.
	te_focus(t, r)
	tar_set_caret(r, i32(len(tar_text(r))))
	for _ in 0..<3 {
		testing.expect(t, te_key(t, r, .Enter), "enter adds a line")
		testing.expect(t, te_type(t, r, "x"), "type on the new line")
	}
	n := tar_node(r)
	view := ta_view_h(&r.ctx, n)
	caret_top := i64(ta_line_index(tar_text(r), n.caret)) * i64(lh)
	testing.expect(t, n.scroll_y > 0, "auto-scrolled down")
	testing.expect(t, caret_top >= i64(n.scroll_y) && caret_top + i64(lh) <= i64(n.scroll_y) + i64(view), "caret line fully visible after auto-scroll")
	// Ctrl+A lands the caret at the end, also auto-scrolled.
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	testing.expect(t, tar_node(r).scroll_y == ta_max_scroll_text(&r.ctx, tar_node(r), tar_text(r)), "ctrl+a scrolls to the last line")
}

@(test)
test_ta_read_only_selects_and_copies_only :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	tar_frame(t, r, "ab\ncd", {read_only = true})
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a in read_only")
	n := tar_node(r)
	testing.expect(t, n.anchor == 0 && n.caret == 5, "read_only selection works")
	testing.expect(t, te_key(t, r, .C, ctrl = true), "ctrl+c in read_only")
	testing.expect(t, string(clip.buf[:clip.n]) == "ab\ncd", "read_only copy works")
	testing.expect(t, !te_type(t, r, "x"), "typing blocked in read_only")
	testing.expect(t, !te_key(t, r, .Enter), "enter blocked in read_only")
	testing.expect(t, !te_key(t, r, .Backspace), "delete blocked in read_only")
	testing.expect(t, !te_key(t, r, .X, ctrl = true), "cut blocked in read_only")
	testing.expect(t, !te_key(t, r, .V, ctrl = true), "paste blocked in read_only")
	testing.expect(t, tar_text(r) == "ab\ncd", "read_only buffer unchanged")
}

@(test)
test_ta_invalid_border_placeholder_and_rows :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "", {placeholder = "type here", invalid = true})
	n := tar_node(r)
	lh := tar_line_h(r)
	testing.expect(t, n.pref_h == sat_add(4*lh, sat_add(ta_pad_y(&r.ctx, n.c_pad), ta_pad_y(&r.ctx, n.c_pad))), "default rows is 4 lines")
	mid_x := n.c_rect.x + n.c_rect.w/2
	testing.expect(t, px_at(r, mid_x, n.c_rect.y) == u32(danger_border_of(&r.ctx)), "invalid paints the danger border")
	pad := cpad_px(&r.ctx, n)
	inner := canvas.Rect{n.c_rect.x + pad, n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad), n.c_rect.w - 2*pad, lh}
	testing.expect(t, count_px(r, inner, r.theme.muted) > 0, "placeholder paints muted when empty")
	tar_frame(t, r, "x", {rows = 2})
	testing.expect(t, tar_node(r).pref_h == sat_add(2*lh, sat_add(ta_pad_y(&r.ctx, n.c_pad), ta_pad_y(&r.ctx, n.c_pad))), "rows=2 sizes two lines")
}

@(test)
test_ta_disabled_cursor_and_focus :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "ab\ncd", {disabled = true})
	th, _ := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, !th, "disabled area is not focusable")
	testing.expect(t, !te_type(t, r, "x"), "typing ignored while disabled")
	rect := tar_node(r).c_rect
	cx, cy := center_of(rect)
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "disabled area cursor is Default")
	tar_frame(t, r, "ab\ncd", {})
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, cursor_kind(&r.ctx) == .Text, "enabled area cursor is Text")
	testing.expect(t, cursor_for_kind(.Text_Area) == .Text, "kind maps to Text cursor")
}

@(test)
test_ta_selection_paint_and_focus_loss :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "ab\ncd\nef")
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	tar_frame(t, r, tar_text(r), {})
	n := tar_node(r)
	pad := cpad_px(&r.ctx, n)
	lh := tar_line_h(r)
	probe_x := n.c_rect.x + pad + 1
	probe_y := n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + lh + 1
	want := te_over(u32(r.theme.surface), u32(r.theme.selection))
	testing.expect(t, px_at(r, probe_x, probe_y) == want, "line 2 selection highlight painted")
	eh, _ := dispatch(&r.ctx, Event(Key{code = .Escape, down = true}))
	testing.expect(t, eh, "escape clears focus")
	n2 := tar_node(r)
	testing.expect(t, n2.anchor == n2.caret, "focus loss clears the selection")
	tar_frame(t, r, tar_text(r), {})
	testing.expect(t, px_at(r, probe_x, probe_y) == u32(r.theme.surface), "highlight gone after focus loss")
}

// tar_row_colors reads one pixel per line at x_off from the text start.
tar_row_colors :: proc(r: ^Rig, x_off: i32) -> (rows: [3]u32) {
	n := tar_node(r)
	x := n.c_rect.x + cpad_px(&r.ctx, n) + x_off
	y := n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + 1
	for i in i32(0) ..< 3 {
		rows[i] = px_at(r, x, y + i * tar_line_h(r))
	}
	return
}

// tar_drag selects from one offset of text to another with the pointer.
tar_drag :: proc(t: ^testing.T, r: ^Rig, text: string, from, to: i32) {
	n := tar_node(r)
	at :: proc(r: ^Rig, n: ^Node, text: string, off: i32) -> (x, y: i32) {
		x = n.c_rect.x + cpad_px(&r.ctx, n) + ta_col_px(&r.ctx, text, off, text_style(&r.ctx, false))
		y = n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + ta_line_index(text, off) * tar_line_h(r) + 1
		return
	}
	x0, y0 := at(r, n, text, from)
	x1, y1 := at(r, n, text, to)
	_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = x0, y = y0, button = 1}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Move{x = x1, y = y1}))
	_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = x1, y = y1, button = 1}))
	testing.expectf(t, tar_node(r).anchor == from && tar_node(r).caret == to, "drag %v to %v selects %v to %v", from, to, tar_node(r).anchor, tar_node(r).caret)
}

@(test)
test_ta_selection_marks_only_its_lines :: proc(t: ^testing.T) {
	Case :: struct {
		lo, hi:  i32,
		start:   [3]bool, // marked at the start of the line
		tail:    [3]bool, // marked right of the text
	}
	// offsets: line 1 is 0..<2, line 2 is 3..<5, line 3 is 6..<8
	cases := [?]Case{
		{6, 8, {false, false, true}, {false, false, false}},
		{4, 8, {false, false, true}, {false, true, false}},
		{3, 8, {false, true, true}, {false, true, false}},
		{2, 4, {false, true, false}, {true, false, false}},
		{0, 2, {true, false, false}, {false, false, false}},
		{0, 8, {true, true, true}, {true, true, false}},
	}
	for wrap in ([?]bool{false, true}) {
		r := rig_make(t)
		defer rig_free(r)
		tar_frame(t, r, "ab\ncd\nef", {wrap = wrap})
		te_focus(t, r)
		mark := te_over(u32(r.theme.surface), u32(r.theme.selection))
		for c in cases {
			for backwards in ([?]bool{false, true}) {
				from, to := c.lo, c.hi
				if backwards {
					from, to = to, from
				}
				tar_drag(t, r, "ab\ncd\nef", from, to)
				tar_frame(t, r, "ab\ncd\nef", {wrap = wrap})
				start, tail := tar_row_colors(r, 1), tar_row_colors(r, 60)
				for i in 0 ..< 3 {
					testing.expectf(t, (start[i] == mark) == c.start[i], "wrap %v, %v..%v: start of line %v", wrap, c.lo, c.hi, i + 1)
					testing.expectf(t, (tail[i] == mark) == c.tail[i], "wrap %v, %v..%v: tail of line %v", wrap, c.lo, c.hi, i + 1)
				}
			}
		}
	}
}

@(test)
test_ta_click_puts_caret_on_the_clicked_line :: proc(t: ^testing.T) {
	for wrap in ([?]bool{false, true}) {
		r := rig_make(t)
		defer rig_free(r)
		tar_frame(t, r, "ab\ncd\nef", {wrap = wrap})
		te_focus(t, r)
		n := tar_node(r)
		lh := tar_line_h(r)
		x := n.c_rect.x + cpad_px(&r.ctx, n)
		top := n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad)
		for line in i32(0) ..< 3 {
			for y in ([?]i32{0, lh / 2, lh - 1}) {
				_, _ = dispatch(&r.ctx, Event(Pointer_Down{x = x, y = top + line * lh + y, button = 1}))
				_, _ = dispatch(&r.ctx, Event(Pointer_Up{x = x, y = top + line * lh + y, button = 1}))
				testing.expectf(t, tar_node(r).caret == line * 3, "wrap %v: line %v, y %v gives caret %v", wrap, line + 1, y, tar_node(r).caret)
			}
			tar_frame(t, r, "ab\ncd\nef", {wrap = wrap})
			rect, ok := ime_caret_rect(&r.ctx)
			testing.expectf(t, ok && rect.y == top + line * lh && rect.h == lh, "wrap %v: input caret of line %v is at %v", wrap, line + 1, rect)
			testing.expectf(t, px_at(r, x, top + line * lh) == u32(r.theme.focus), "wrap %v: caret painted at the top of line %v", wrap, line + 1)
			testing.expectf(t, px_at(r, x, top + line * lh + lh - 1) == u32(r.theme.focus), "wrap %v: caret painted at the end of line %v", wrap, line + 1)
		}
	}
}

@(test)
test_ta_rollback_pending_edit_once :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "ab\ncd")
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	testing.expect(t, te_type(t, r, "XY\nZ"), "typing replaces selection")
	testing.expect(t, tar_text(r) == "XY\nZ", "pending edit in committed buffer")
	r.fake.fail_measure = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed := text_area(&r.ctx, rig_echo(r, "ab\ncd"), {id = "ta"})
	end(&r.ctx)
	testing.expect(t, changed && strings.to_string(r.field) == "XY\nZ", "edit written during build")
	c2, _ := frame_end(&r.ctx)
	testing.expect(t, !c2, "measure failure rolls back")
	testing.expect(t, tar_text(r) == "XY\nZ", "rollback keeps the committed edit")
	r.fake.fail_measure = false
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8})
	changed = text_area(&r.ctx, rig_echo(r, "ab\ncd"), {id = "ta"})
	end(&r.ctx)
	c3, e3 := frame_end(&r.ctx)
	testing.expect(t, c3 && e3 == nil, "retry commits")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, changed && strings.to_string(r.field) == "XY\nZ" && tar_text(r) == "XY\nZ", "edit applied exactly once")
}

@(test)
test_ta_external_shorter_clamps_caret :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, "hello\nworld")
	te_focus(t, r)
	testing.expect(t, te_key(t, r, .A, ctrl = true), "ctrl+a")
	tar_frame(t, r, "hi", {})
	n := tar_node(r)
	testing.expect(t, tar_text(r) == "hi", "external shorter value committed")
	testing.expect(t, n.caret >= 0 && n.caret <= 2 && n.anchor >= 0 && n.anchor <= 2, "caret clamped to new length")
}

tar_parity_frame :: proc(t: ^testing.T, r: ^Rig, full: bool) {
	vals := [3]string{"one\ntwo\nthree\nfour\nfive", "one\ntwo", ""}
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "parity begin")
	if full {
		testing.expect(t, context_damage_all(&r.ctx) == nil, "parity damage_all")
	}
	column(&r.ctx, {id = "root", pad = 8})
	_ = text_area(&r.ctx, rig_echo(r, vals[r.step]), {id = "ta", rows = 2, placeholder = "hint", invalid = r.step == 1})
	label(&r.ctx, "tail", {id = "lab"})
	end(&r.ctx)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "parity commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "parity ack")
	}
}

@(test)
test_ta_partial_vs_full_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	b := rig_make(t)
	defer rig_free(a)
	defer rig_free(b)
	for step in 0..<3 {
		a.step = step
		b.step = step
		tar_parity_frame(t, a, false)
		for i in 0..<len(b.pixels) {
			b.pixels[i] = 0xDEADBEEF
		}
		tar_parity_frame(t, b, true)
		mismatch := 0
		for i in 0..<len(a.pixels) {
			if a.pixels[i] != b.pixels[i] {
				mismatch += 1
			}
		}
		testing.expect(t, mismatch == 0, "partial repaint equals forced full repaint")
	}
}