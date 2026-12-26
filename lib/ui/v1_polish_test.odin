#+build !js
// v1 polish: center/stack containers, tri-state checkbox,
// indeterminate progress, text_field password/read_only/invalid
// and Ctrl+C/X/V clipboard via Config.clipboard. Headless, fake
// text interface, scripted events (see ui_test.odin Rig).
package ui

import "core:strings"
import "core:testing"
import "onaz:gfx/canvas"

VP_Clip :: struct {
	buf:       [1024]u8,
	n:         int,
	set_calls: int,
	get_calls: int,
	fail_set:  bool,
	fail_get:  bool,
}

vp_clip_get :: proc(ctx: rawptr, buf: []u8) -> (int, bool) {
	c := cast(^VP_Clip)ctx
	c.get_calls += 1
	if c.fail_get {
		return 0, false
	}
	n := min(c.n, len(buf))
	copy(buf, c.buf[:n])
	return n, true
}

vp_clip_set :: proc(ctx: rawptr, text: string) -> bool {
	c := cast(^VP_Clip)ctx
	if c.fail_set {
		return false
	}
	c.set_calls += 1
	n := min(len(text), len(c.buf))
	copy(c.buf[:n], transmute([]u8)text)
	c.n = n
	return true
}

vp_attach_clip :: proc(r: ^Rig, c: ^VP_Clip) {
	r.ctx.clipboard = Clipboard_Iface{ctx = c, get = vp_clip_get, set = vp_clip_set}
}

vp_node :: proc(r: ^Rig, id: string) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, id)]
}

vp_text :: proc(r: ^Rig, id: string) -> string {
	return committed_text(&r.ctx, vp_node(r, id))
}

vp_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code, ctrl := false, shift := false) -> bool {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true, ctrl = ctrl, shift = shift}))
	testing.expect(t, err == nil, "vp key dispatch")
	return h
}

vp_type :: proc(t: ^testing.T, r: ^Rig, s: string) -> bool {
	h, err := dispatch(&r.ctx, Event(Text_Input{bytes = transmute([]u8)s}))
	testing.expect(t, err == nil, "vp text dispatch")
	return h
}

vp_focus :: proc(t: ^testing.T, r: ^Rig) {
	th, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil && th, "tab focuses the field")
}

vp_set_sel :: proc(r: ^Rig, anchor: i32, caret: i32) {
	n := vp_node(r, "f")
	n.anchor = anchor
	n.caret = caret
}

@(test)
test_vp_center_centers_child :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		center(&r.ctx, {id = "c", grow = 1})
		label(&r.ctx, "hi", {id = "l"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	cn := vp_node(r, "c")
	ln := vp_node(r, "l")
	testing.expect(t, cn.c_rect == canvas.Rect{0, 0, 200, 200}, "center fills grown slot")
	testing.expect(t, ln.c_rect.w == 28 && ln.c_rect.h == 23, "label at preferred size")
	testing.expect(t, ln.c_rect == canvas.Rect{86, 88, 28, 23}, "label centered both axes")
	draw_pad :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		center(&r.ctx, {id = "c", pad = 10, grow = 1})
		label(&r.ctx, "hi", {id = "l"})
		label(&r.ctx, "a much longer hidden label", {id = "ghost", hidden = true})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw_pad)
	testing.expect(t, vp_node(r, "c").c_pad == 10, "pad commits")
	testing.expect(t, vp_node(r, "l").c_rect == canvas.Rect{86, 88, 28, 23}, "hidden child ignored, still centered")
	draw_negpad :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		center(&r.ctx, {id = "c", pad = -5, grow = 1})
		label(&r.ctx, "hi2", {id = "l"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw_negpad)
	testing.expect(t, vp_node(r, "c").c_pad == 0, "negative pad clamps to 0")
}

@(test)
test_vp_center_rollback_keeps_rects :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		center(&r.ctx, {id = "c", grow = 1})
		label(&r.ctx, "hi", {id = "l"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	before := vp_node(r, "l").c_rect
	r.fake.fail_measure = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw(r)
	committed, _ := frame_end(&r.ctx)
	testing.expect(t, !committed, "measure failure rolls back")
	testing.expect(t, vp_node(r, "l").c_rect == before, "rollback keeps committed rects")
	r.fake.fail_measure = false
	draw_retry :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		center(&r.ctx, {id = "c", grow = 1})
		label(&r.ctx, "hi!", {id = "l"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw_retry)
	testing.expect(t, vp_node(r, "l").c_rect.w == 34, "retry commits the new layout")
}

@(test)
test_vp_stack_same_rect_and_top_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		stack(&r.ctx, {id = "s", grow = 1})
		_ = button(&r.ctx, "U", {id = "under"})
		_ = button(&r.ctx, "O", {id = "over", kind = .Primary})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	full := canvas.Rect{0, 0, 200, 200}
	testing.expect(t, vp_node(r, "under").c_rect == full, "stack under layer fills the rect")
	testing.expect(t, vp_node(r, "over").c_rect == full, "stack over layer shares the same rect")
	testing.expect(t, px_at(r, 100, 100) == u32(r.theme.accent), "last child paints on top")
}

@(test)
test_vp_stack_top_child_wins_click :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		stack(&r.ctx, {id = "s", grow = 1})
		_ = button(&r.ctx, "U", {id = "under"})
		_ = button(&r.ctx, "O", {id = "over", kind = .Primary})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	click(t, r, 100, 100)
	testing.expect(t, vp_node(r, "over").pending_act, "top layered child receives the click")
	testing.expect(t, !vp_node(r, "under").pending_act, "covered layer does not activate")
	rig_frame(t, r, draw)
	testing.expect(t, !vp_node(r, "over").pending_act, "commit consumes pending activation")
}

@(test)
test_vp_stack_hidden_top_falls_through :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 0, gap = 0, grow = 1})
		stack(&r.ctx, {id = "s", grow = 1})
		_ = button(&r.ctx, "U", {id = "under"})
		_ = button(&r.ctx, "O", {id = "over", hidden = true})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	click(t, r, 100, 100)
	testing.expect(t, vp_node(r, "under").pending_act, "hidden top layer falls through")
	testing.expect(t, !vp_node(r, "over").pending_act, "hidden layer never activates")
}

@(test)
test_vp_checkbox_indeterminate_dash :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_indet :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		on := false
		_ = checkbox(&r.ctx, "Amb", &on, {id = "cb", indeterminate = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_indet)
	n := vp_node(r, "cb")
	testing.expect(t, n.c_indet && !n.c_value, "indeterminate commits without checking")
	pad := cpad_px(&r.ctx, n)
	bx := n.c_rect.x + pad
	by := n.c_rect.y + (n.c_rect.h - scale_px(&r.ctx, 16)) / 2
	testing.expect(t, px_at(r, bx + 2, by + 2) == u32(r.theme.accent), "indeterminate box is accented")
	testing.expect(t, px_at(r, bx + 5, by + 8) == u32(r.theme.accent_text), "crisp horizontal dash (check would miss here)")
	testing.expect(t, px_at(r, bx + 8, by + 8) == u32(r.theme.accent_text), "dash spans the box midline")
	draw_both :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		on := true
		_ = checkbox(&r.ctx, "Amb", &on, {id = "cb", indeterminate = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_both)
	n2 := vp_node(r, "cb")
	testing.expect(t, n2.c_indet && n2.c_value, "value and indeterminate both commit")
	testing.expect(t, px_at(r, bx + 5, by + 8) == u32(r.theme.accent_text), "dash wins over checkmark")
	draw_checked :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		on := true
		_ = checkbox(&r.ctx, "Amb", &on, {id = "cb"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_checked)
	testing.expect(t, !vp_node(r, "cb").c_indet, "clearing indeterminate commits")
}

@(test)
test_vp_progress_indeterminate_slides :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_det :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		progress(&r.ctx, 0.5, {id = "p"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_det)
	n := vp_node(r, "p")
	y := n.c_rect.y + n.c_rect.h / 2
	testing.expect(t, px_at(r, n.c_rect.x + 2, y) == u32(r.theme.accent), "determinate fill at left")
	testing.expect(t, px_at(r, n.c_rect.x + n.c_rect.w - 3, y) == u32(r.theme.track), "determinate track at right")
	draw_i0 :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		progress(&r.ctx, 0, {id = "p", indeterminate = true, phase = 0})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_i0)
	testing.expect(t, vp_node(r, "p").c_prog_indet, "indeterminate mode commits")
	testing.expect(t, px_at(r, n.c_rect.x + 2, y) == u32(r.theme.accent), "segment starts at phase 0")
	testing.expect(t, px_at(r, n.c_rect.x + n.c_rect.w - 3, y) == u32(r.theme.track), "no fill at right at phase 0")
	draw_i50 :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		progress(&r.ctx, 0, {id = "p", indeterminate = true, phase = 0.5})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_i50)
	testing.expect(t, px_at(r, n.c_rect.x + n.c_rect.w / 2, y) == u32(r.theme.accent), "segment centered at phase .5")
	testing.expect(t, px_at(r, n.c_rect.x + 2, y) == u32(r.theme.track), "track exposed at left at phase .5")
	draw_i125 :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		progress(&r.ctx, 0, {id = "p", indeterminate = true, phase = 1.25})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_i125)
	testing.expect(t, vp_node(r, "p").c_phase == 0.25, "phase wraps into [0,1)")
	testing.expect(t, px_at(r, n.c_rect.x + 2, y) == u32(r.theme.track), "wrapped segment left the start")
	testing.expect(t, px_at(r, n.c_rect.x + 40, y) == u32(r.theme.accent), "wrapped segment at quarter travel")
	draw_ineg :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		progress(&r.ctx, 0, {id = "p", indeterminate = true, phase = -0.25})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_ineg)
	testing.expect(t, vp_node(r, "p").c_phase == 0.75, "negative phase wraps up")
}

@(test)
test_vp_text_field_password_mask_measure :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_pw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "pässw"), {id = "f", password = true, align = .Start})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_pw)
	n := vp_node(r, "f")
	testing.expect(t, n.c_password, "password flag commits")
	testing.expect(t, vp_text(r, "f") == "pässw", "actual UTF-8 buffer preserved")
	// 5 runes masked (5*6px) + theme pad 8px per side; the real
	// buffer is 6 bytes and would measure 52px wide unmasked.
	testing.expect(t, n.c_rect.w == 48, "measure uses the masked rune count")
	click(t, r, n.c_rect.x + 8 + 13, n.c_rect.y + n.c_rect.h / 2)
	testing.expect(t, n.caret == 3 && n.anchor == 3, "pointer caret maps through the mask (2 runes = 3 bytes)")
	draw_plain :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "pässw"), {id = "f", align = .Start})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_plain)
	testing.expect(t, vp_node(r, "f").c_rect.w == 54, "unmasked measures the byte length")
}

@(test)
test_vp_password_copy_blocked_paste_and_type_allowed :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	_ = vp_clip_set(&clip, "keep")
	clip.set_calls = 0
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "secret"), {id = "f", password = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	vp_focus(t, r)
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "ctrl+a still selects in password field")
	testing.expect(t, !vp_key(t, r, .C, ctrl = true), "copy blocked when password")
	testing.expect(t, string(clip.buf[:clip.n]) == "keep" && clip.set_calls == 0, "blocked copy leaves clipboard untouched")
	testing.expect(t, !vp_key(t, r, .X, ctrl = true), "cut blocked when password")
	testing.expect(t, vp_text(r, "f") == "secret", "blocked cut leaves the buffer alone")
	_ = vp_clip_set(&clip, "xy")
	clip.set_calls = 0
	vp_set_sel(r, 6, 6)
	testing.expect(t, vp_key(t, r, .V, ctrl = true), "paste allowed when password")
	testing.expect(t, vp_text(r, "f") == "secretxy", "paste inserts real clipboard bytes")
	testing.expect(t, vp_type(t, r, "!"), "typing allowed when password")
	testing.expect(t, vp_text(r, "f") == "secretxy!", "typed bytes join the real buffer")
}

@(test)
test_vp_read_only_select_copy_edit_blocked :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	draw_ro :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "hello"), {id = "f", read_only = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_ro)
	testing.expect(t, vp_node(r, "f").c_read_only, "read_only flag commits")
	vp_focus(t, r)
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "f"), "read_only field is focusable")
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "ctrl+a selects in read_only")
	testing.expect(t, vp_key(t, r, .C, ctrl = true), "copy allowed in read_only")
	testing.expect(t, string(clip.buf[:clip.n]) == "hello" && clip.set_calls == 1, "copy reached the clipboard")
	testing.expect(t, !vp_type(t, r, "X"), "typing blocked in read_only")
	testing.expect(t, !vp_key(t, r, .Backspace), "backspace blocked in read_only")
	testing.expect(t, !vp_key(t, r, .Delete), "delete blocked in read_only")
	testing.expect(t, vp_text(r, "f") == "hello", "blocked edits leave the buffer alone")
	testing.expect(t, !vp_key(t, r, .X, ctrl = true), "cut blocked in read_only")
	testing.expect(t, clip.set_calls == 1, "blocked cut does not write the clipboard")
	_ = vp_clip_set(&clip, "zz")
	clip.set_calls = 0
	testing.expect(t, !vp_key(t, r, .V, ctrl = true), "paste blocked in read_only")
	testing.expect(t, vp_text(r, "f") == "hello", "blocked paste leaves the buffer alone")
	testing.expect(t, vp_key(t, r, .Left), "caret motion still allowed")
	testing.expect(t, vp_node(r, "f").caret == 0, "left collapses the selection")
	draw_ro2 :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "bye"), {id = "f", read_only = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_ro2)
	testing.expect(t, vp_text(r, "f") == "bye", "app-driven external set still applies")
}

@(test)
test_vp_text_field_invalid_danger_border :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw_inv :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "bad"), {id = "f", invalid = true})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_inv)
	n := vp_node(r, "f")
	testing.expect(t, n.c_invalid, "invalid flag commits")
	topx := n.c_rect.x + n.c_rect.w / 2
	testing.expect(t, px_at(r, topx, n.c_rect.y) == u32(r.theme.danger_border), "invalid paints the danger border")
	testing.expect(t, px_at(r, topx, n.c_rect.y + n.c_rect.h - 1) == u32(r.theme.danger_border), "invalid bottom edge is the danger border")
	draw_ok :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "bad"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw_ok)
	n2 := vp_node(r, "f")
	testing.expect(t, px_at(r, topx, n2.c_rect.y) == u32(r.theme.line_strong), "valid field returns to the theme border")
}

@(test)
test_vp_clipboard_copy_cut_paste :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "hello world"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	vp_focus(t, r)
	vp_set_sel(r, 0, 5)
	testing.expect(t, vp_key(t, r, .C, ctrl = true), "ctrl+c copies the selection")
	testing.expect(t, string(clip.buf[:clip.n]) == "hello", "clipboard holds the selected word")
	clip.fail_set = true
	testing.expect(t, !vp_key(t, r, .C, ctrl = true), "failing clipboard set reports unhandled")
	clip.fail_set = false
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "ctrl+a selects all")
	testing.expect(t, vp_key(t, r, .X, ctrl = true), "ctrl+x cuts the selection")
	testing.expect(t, string(clip.buf[:clip.n]) == "hello world", "cut copied the whole buffer")
	testing.expect(t, vp_text(r, "f") == "" && vp_node(r, "f").caret == 0, "cut deletes and collapses")
	_ = vp_clip_set(&clip, "bye")
	testing.expect(t, vp_key(t, r, .V, ctrl = true), "ctrl+v pastes at the caret")
	testing.expect(t, vp_text(r, "f") == "bye" && vp_node(r, "f").caret == 3, "paste inserts and advances the caret")
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "ctrl+a again")
	_ = vp_clip_set(&clip, "XY")
	testing.expect(t, vp_key(t, r, .V, ctrl = true), "paste replaces the selection")
	testing.expect(t, vp_text(r, "f") == "XY", "selection replaced by paste")
	calls := clip.set_calls
	vp_set_sel(r, 2, 2)
	testing.expect(t, !vp_key(t, r, .C, ctrl = true), "copy with no selection is a no-op")
	testing.expect(t, clip.set_calls == calls, "empty copy never calls set")
	clip.fail_get = true
	testing.expect(t, !vp_key(t, r, .V, ctrl = true), "failing clipboard get reports unhandled")
	testing.expect(t, vp_text(r, "f") == "XY", "failed paste changes nothing")
}

@(test)
test_vp_no_clipboard_is_safe_noop :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "hello"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	vp_focus(t, r)
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "select all without clipboard")
	testing.expect(t, !vp_key(t, r, .C, ctrl = true), "copy no-ops without clipboard")
	testing.expect(t, !vp_key(t, r, .X, ctrl = true), "cut no-ops without clipboard")
	testing.expect(t, !vp_key(t, r, .V, ctrl = true), "paste no-ops without clipboard")
	testing.expect(t, vp_text(r, "f") == "hello", "buffer untouched with no clipboard")
}

@(test)
test_vp_clipboard_paste_rollback_exactly_once :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	clip: VP_Clip
	vp_attach_clip(r, &clip)
	_ = vp_clip_set(&clip, "XY")
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", pad = 8, gap = 0})
		_ = text_field(&r.ctx, rig_text(r, "ab"), {id = "f"})
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	vp_focus(t, r)
	testing.expect(t, vp_key(t, r, .A, ctrl = true), "ctrl+a selects")
	testing.expect(t, vp_key(t, r, .V, ctrl = true), "paste replaces the selection")
	testing.expect(t, vp_text(r, "f") == "XY", "paste edit lands in the committed buffer")
	r.fake.fail_measure = true
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	changed2 := text_field(&r.ctx, rig_text(r, "ab"), {id = "f"})
	end(&r.ctx)
	testing.expect(t, changed2 && strings.to_string(r.field) == "XY", "pending paste wins over the stale echo")
	committed, _ := frame_end(&r.ctx)
	testing.expect(t, !committed, "measure failure rolls back")
	testing.expect(t, vp_text(r, "f") == "XY", "rollback keeps the committed paste")
	r.fake.fail_measure = false
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	changed3 := text_field(&r.ctx, rig_text(r, "ab"), {id = "f"})
	end(&r.ctx)
	c3, e3 := frame_end(&r.ctx)
	testing.expect(t, c3 && e3 == nil, "retry commits")
	testing.expect(t, changed3 && strings.to_string(r.field) == "XY", "paste applied exactly once")
	testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	testing.expect(t, vp_text(r, "f") == "XY", "committed text is the paste")
}
