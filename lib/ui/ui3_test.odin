#+build !js
// UI3: fallback word wrap + ellipsis, wrapped label sizing,
// soft-wrapped text_area caret motion/hits, menu-bar Alt/arrow
// navigation, and canvas_view draw/event/partial-redraw.
package ui

import "core:testing"
import "onaz:gfx/canvas"

u3_style :: proc() -> Text_Style {
	return Text_Style{size_px = 10}
}

@(test)
test_wrap_fallback_word_breaks :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	buf: [8]Para_Line
	n := para_layout(&r.ctx, "one two three four", u3_style(), {max_w = 36}, buf[:])
	testing.expect(t, n == 4, "four wrapped lines at 6 chars")
	testing.expect(t, buf[0].start == 0 && buf[0].end == 3, "line1 is 'one'")
	testing.expect(t, buf[1].start == 4 && buf[1].end == 7, "line2 is 'two'")
	testing.expect(t, buf[2].start == 8 && buf[2].end == 13, "line3 is 'three'")
	testing.expect(t, buf[3].start == 14 && buf[3].end == 18, "line4 is 'four'")
	testing.expect(t, !buf[3].ellipsized, "no ellipsis without max_lines")
}

@(test)
test_wrap_fallback_hard_break_and_hard_lines :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	buf: [8]Para_Line
	n := para_layout(&r.ctx, "abcdefghij", u3_style(), {max_w = 24}, buf[:])
	testing.expect(t, n == 3, "long word hard-breaks 4/4/2")
	testing.expect(t, buf[0].end == 4 && buf[1].start == 4 && buf[1].end == 8 && buf[2].start == 8, "hard break offsets")
	n2 := para_layout(&r.ctx, "ab\ncd\n", u3_style(), {max_w = 0}, buf[:])
	testing.expect(t, n2 == 3, "trailing newline yields an empty last line")
	testing.expect(t, buf[2].start == 6 && buf[2].end == 6, "empty trailing line offsets")
	n3 := para_layout(&r.ctx, "", u3_style(), {max_w = 60}, buf[:])
	testing.expect(t, n3 == 1 && buf[0].start == 0 && buf[0].end == 0, "empty text is one empty line")
}

@(test)
test_wrap_ellipsis_and_alignment :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	buf: [8]Para_Line
	n := para_layout(&r.ctx, "one two three four five", u3_style(), {max_w = 36, max_lines = 2, ellipsis = true}, buf[:])
	testing.expect(t, n == 2, "max_lines caps the count")
	testing.expect(t, buf[1].ellipsized, "last kept line is ellipsized")
	txt := "one two three four five"
	seg := txt[buf[1].start:buf[1].end]
	testing.expect(t, seg == "two", "ellipsis trims the line to fit the glyph")
	ew := wrap_measure(&r.ctx, "…", u3_style())
	testing.expect(t, buf[1].width + ew <= 36, "content plus ellipsis fits max_w")
	n2 := para_layout(&r.ctx, "ab", u3_style(), {max_w = 60, align = .Center}, buf[:])
	testing.expect(t, n2 == 1 && buf[0].x == 24, "centred line x offset")
	n3 := para_layout(&r.ctx, "ab", u3_style(), {max_w = 60, align = .End}, buf[:])
	testing.expect(t, n3 == 1 && buf[0].x == 48, "end-aligned line x offset")
}

@(test)
test_label_wrap_height_grows :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = label(&r.ctx, "lab", "aaaa bbbb cccc dddd eeee ffff gggg hhhh", {wrap = true})
		_ = label(&r.ctx, "after", "next", {})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	n := &r.ctx.nodes[find_id(&r.ctx, "lab")]
	line_h := para_line_height(&r.ctx, text_style(&r.ctx, false))
	// font 13 rig: line_h 15, half pads 4+4 -> two lines = 38.
	testing.expect(t, n.c_rect.h == 2*line_h+8, "wrapped label height covers two lines")
	after := &r.ctx.nodes[find_id(&r.ctx, "after")]
	testing.expect(t, after.c_rect.y == n.c_rect.y + n.c_rect.h, "sibling pushed below wrapped height (gap 0 in this tree)")
}

@(test)
test_label_wrap_max_lines_height :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		_ = column(&r.ctx, "root", {pad = 8})
		_ = label(&r.ctx, "lab", "aaaa bbbb cccc dddd eeee ffff gggg hhhh", {wrap = true, max_lines = 1, ellipsis = true})
		_ = end(&r.ctx)
	}
	rig_frame(t, r, draw)
	n := &r.ctx.nodes[find_id(&r.ctx, "lab")]
	line_h := para_line_height(&r.ctx, text_style(&r.ctx, false))
	testing.expect(t, n.c_rect.h == line_h+8, "max_lines=1 caps wrapped height to one line")
}

u3_ta_text :: "aaaa bbbb cccc dddd eeee ffff gggg"

@(test)
test_ta_wrap_caret_down_up_goal :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, u3_ta_text, {wrap = true, rows = 3})
	te_focus(t, r)
	tar_set_caret(r, 12)
	testing.expect(t, te_key(t, r, .Down), "down crosses to visual line 2")
	testing.expect(t, tar_node(r).caret == 34, "down clamps to visual line 2 end")
	testing.expect(t, te_key(t, r, .Up), "up returns")
	testing.expect(t, tar_node(r).caret == 12, "goal column restored on visual line 1")
	testing.expect(t, te_key(t, r, .Up), "up on first visual line")
	testing.expect(t, tar_node(r).caret == 0, "up at top goes to text start")
	testing.expect(t, te_key(t, r, .Down), "down again")
	// Home/End are visual-line bounds, not hard-line bounds.
	tar_set_caret(r, 30)
	testing.expect(t, te_key(t, r, .End), "end on visual line 2")
	testing.expect(t, tar_node(r).caret == 34, "end is visual line end")
	testing.expect(t, te_key(t, r, .Home), "home on visual line 2")
	testing.expect(t, tar_node(r).caret == 25, "home is visual line start (after soft break)")
	tar_set_caret(r, 24)
	testing.expect(t, te_key(t, r, .End), "end caret at soft break")
	testing.expect(t, tar_node(r).caret == 24, "end is first visual line end, not text end")
}

@(test)
test_ta_wrap_click_hits_second_line :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, u3_ta_text, {wrap = true, rows = 3})
	n := tar_node(r)
	pad := cpad_px(&r.ctx, n)
	line_h := ta_line_h(&r.ctx)
	x := n.c_rect.x + pad + 13
	y := n.c_rect.y + ta_pad_y(&r.ctx, n.c_pad) + line_h + 2
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = x, y = y, button = 1}))
	testing.expect(t, derr == nil, "pointer dispatch")
	testing.expect(t, tar_node(r).caret == 27, "click maps to visual line 2 offset 27")
}

@(test)
test_ta_unwrapped_unchanged_with_wrap_off :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	tar_frame(t, r, u3_ta_text, {rows = 3})
	te_focus(t, r)
	tar_set_caret(r, 12)
	testing.expect(t, te_key(t, r, .Down), "down without wrap")
	testing.expect(t, tar_node(r).caret == 34, "unwrapped down goes to text end (single hard line)")
}

// ---- menu bar ----

u3_mb_open: int
u3_mb_changed: bool

u3_mb_draw :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {pad = 8})
	open, changed, _ := menu_bar(&r.ctx, "mb", []string{"File", "Edit", "View"})
	u3_mb_open, u3_mb_changed = open, changed
	_ = end(&r.ctx)
}

u3_mb_node :: proc(r: ^Rig) -> ^Node {
	return &r.ctx.nodes[find_id(&r.ctx, "mb")]
}

u3_key :: proc(t: ^testing.T, r: ^Rig, code: Key_Code) -> bool {
	h, err := dispatch(&r.ctx, Event(Key{code = code, down = true}))
	testing.expect(t, err == nil, "key dispatch")
	return h
}

@(test)
test_menu_bar_alt_focus_arrows_open_close :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_open == -1 && !u3_mb_changed, "bar starts closed")
	testing.expect(t, u3_key(t, r, .Alt), "alt keydown handled")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "mb"), "alt focuses the menu bar")
	testing.expect(t, u3_key(t, r, .Right), "right moves active title")
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_node(r).c_active == 1 && u3_mb_open == -1, "active moved without opening")
	testing.expect(t, u3_key(t, r, .Down), "down opens the menu")
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_open == 1 && u3_mb_changed, "build reports opened Edit")
	h := handle_of_id(&r.ctx, "mb")
	rect, ok := menu_bar_item_rect(&r.ctx, h, 1)
	testing.expect(t, ok && rect_area(rect) && rect.x > u3_mb_node(r).c_rect.x, "item rect for anchoring")
	testing.expect(t, u3_key(t, r, .Right), "right moves the open menu")
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_open == 2 && u3_mb_changed, "open menu follows to View")
	testing.expect(t, u3_key(t, r, .Escape), "escape closes the menu")
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_open == -1 && u3_mb_changed, "build reports closed")
	testing.expect(t, u3_key(t, r, .Escape), "escape again unfocuses")
	testing.expect(t, r.ctx.focus_idx < 0, "focus released")
	testing.expect(t, u3_key(t, r, .F10), "F10 focuses the bar again")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "mb"), "F10 focus lands on the bar")
	// Click toggles open on the title.
	n := u3_mb_node(r)
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = n.c_rect.x + 2, y = n.c_rect.y + 2, button = 1}))
	testing.expect(t, derr == nil, "click dispatch")
	rig_frame(t, r, u3_mb_draw)
	testing.expect(t, u3_mb_open == 0 && u3_mb_changed, "click opens File")
}

// ---- canvas view ----

U3_CV :: struct {
	draws:  int,
	events: int,
	rect:   canvas.Rect,
	dmg_n:  int,
	dmg0:   canvas.Rect,
	kind:   Canvas_Event_Kind,
	ex, ey: i32,
	key:    Key_Code,
}

u3_cv: U3_CV

u3_cv_draw :: proc(user: rawptr, c: ^canvas.Canvas, rect: canvas.Rect, damage: []canvas.Rect) {
	_ = user
	_ = c
	u3_cv.draws += 1
	u3_cv.rect = rect
	u3_cv.dmg_n = len(damage)
	if len(damage) > 0 {
		u3_cv.dmg0 = damage[0]
	}
	canvas.fill_rect(c, rect, canvas.rgba(200, 30, 30, 255))
}

u3_cv_event :: proc(user: rawptr, ctx: ^Context, h: Node_Handle, ev: Canvas_Event) {
	_ = user
	u3_cv.events += 1
	u3_cv.kind = ev.kind
	u3_cv.ex, u3_cv.ey = ev.x, ev.y
	if ev.kind == .Key {
		u3_cv.key = ev.key.code
	}
	if ev.kind == .Pointer_Down {
		_ = canvas_view_damage(ctx, h, {2, 3, 10, 10})
	}
}

u3_cv_cbs := Canvas_Cbs{draw = u3_cv_draw, event = u3_cv_event}

u3_cv_draw_tree :: proc(r: ^Rig) {
	_ = column(&r.ctx, "root", {pad = 8})
	_ = canvas_view(&r.ctx, "cv", {user = rawptr(&u3_cv_cbs), focusable = true, width = 120, height = 80, align = .Start})
	_ = end(&r.ctx)
}

@(test)
test_canvas_view_draw_events_partial_damage :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	u3_cv = {}
	rig_frame(t, r, u3_cv_draw_tree)
	n := &r.ctx.nodes[find_id(&r.ctx, "cv")]
	testing.expect(t, u3_cv.draws >= 1, "draw proc invoked at paint")
	testing.expect(t, u3_cv.rect == n.c_rect, "draw receives the node rect")
	testing.expect(t, u3_cv.dmg_n >= 1 && rect_area(u3_cv.dmg0), "draw receives damage")
	testing.expect(t, n.c_rect.w == 120 && n.c_rect.h == 80, "opts size in device px at 1x")
	// Pointer down inside: focused, captured, event in rel coords.
	cx, cy := n.c_rect.x + 30, n.c_rect.y + 20
	_, derr := dispatch(&r.ctx, Event(Pointer_Down{x = cx, y = cy, button = 1}))
	testing.expect(t, derr == nil, "down dispatch")
	testing.expect(t, u3_cv.kind == .Pointer_Down && u3_cv.ex == 30 && u3_cv.ey == 20, "down event relative to rect")
	testing.expect(t, r.ctx.focus_idx == find_id(&r.ctx, "cv"), "focusable view takes focus")
	// The event callback requested a sub-rect redraw.
	rects := canvas.damage_rects(&r.ctx.damage)
	found := false
	for dr in rects {
		// Damage merges overlaps (focus/capture damaged the whole
		// node), so containment is the contract, not equality.
		if dr.x <= n.c_rect.x + 2 && dr.y <= n.c_rect.y + 3 &&
		   dr.x + dr.w >= n.c_rect.x + 12 && dr.y + dr.h >= n.c_rect.y + 13 {
			found = true
		}
	}
	testing.expect(t, found, "partial redraw damage contains the sub-rect")
	_, uerr := dispatch(&r.ctx, Event(Pointer_Up{x = cx, y = cy, button = 1}))
	testing.expect(t, uerr == nil && u3_cv.kind == .Pointer_Up, "up delivered to captured view")
	// Key reaches the focused view.
	testing.expect(t, u3_key(t, r, .A) || u3_cv.kind == .Key, "key delivered")
	testing.expect(t, u3_cv.key == .A, "key code forwarded")
	// Wheel reaches the hovered view.
	_, werr := dispatch(&r.ctx, Event(Pointer_Wheel{x = cx, y = cy, dy = -60}))
	testing.expect(t, werr == nil && u3_cv.kind == .Pointer_Wheel, "wheel delivered")
	// Bad handle is an explicit error, never a silent clamp.
	bad := canvas_view_damage(&r.ctx, Node_Handle{9999, 1}, {0, 0, 5, 5})
	testing.expect(t, bad == Ui_Error.Bad_Handle, "stale handle rejected")
	testing.expect(t, size_of(Node) == 1088, "Node size budget: UI3 kind-scoped storage, UIS Style (48 bytes each), UIM icon refs/rich cells/search hints")
}
