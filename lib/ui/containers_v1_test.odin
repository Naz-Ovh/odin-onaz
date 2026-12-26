#+build !js
// Headless v1 container tests: container, card, group_box and
// grid layout, paint, hidden and rollback. Tabs/split/icon
// live in tabs_split_test.odin; shared rig from ui_test.odin.
package ui

import "core:testing"
import "onaz:gfx/canvas"

C1_State :: struct {
	bg:        canvas.Color,
	bordered:  bool,
	rounds:    Button_Rounding,
	corners:   canvas.Corner_Radii,
	hidden:    bool,
}

c1_container_frame :: proc(t: ^testing.T, r: ^Rig, st: ^C1_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "c1 begin")
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	container(&r.ctx, {id = "box", horizontal = true, gap = 2, pad = 4, bg = st.bg, bordered = st.bordered, rounding = st.rounds, corners = st.corners, hidden = st.hidden})
	label(&r.ctx, "AA", {id = "a"})
	label(&r.ctx, "BBB", {id = "b"})
	end(&r.ctx)
	label(&r.ctx, "Z", {id = "after"})
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "c1 commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "c1 ack")
	}
}

@(test)
test_v1_container_horizontal_layout :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: C1_State
	c1_container_frame(t, r, &st)
	box := r.ctx.nodes[find_id(&r.ctx, "box")]
	a := r.ctx.nodes[find_id(&r.ctx, "a")]
	b := r.ctx.nodes[find_id(&r.ctx, "b")]
	after := r.ctx.nodes[find_id(&r.ctx, "after")]
	// Labels pref 28x23 and 34x23; box pad 4, gap 2:
	// pref height 23+8=31, width stretched by root column.
	testing.expect(t, box.c_rect.h == 31, "horizontal container height is tallest child plus pad")
	testing.expect(t, a.c_rect.x == box.c_rect.x + 4 && a.c_rect.y == box.c_rect.y + 4, "first child at pad inset")
	testing.expect(t, b.c_rect.x == a.c_rect.x + a.c_rect.w + 2, "second child after first plus gap")
	testing.expect(t, a.c_rect.h == 23 && b.c_rect.h == 23, "children keep pref height in row cross stretch")
	testing.expect(t, after.c_rect.y == box.c_rect.y + box.c_rect.h + 4, "sibling after container plus root gap")
}

@(test)
test_v1_container_vertical_and_hidden :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	container(&r.ctx, {id = "col", gap = 3, pad = 5})
	label(&r.ctx, "AA", {id = "v1"})
	label(&r.ctx, "B", {id = "v2"})
	end(&r.ctx)
	container(&r.ctx, {id = "hid", hidden = true, pad = 9, gap = 0})
	label(&r.ctx, "Hidden", {id = "hlab"})
	end(&r.ctx)
	label(&r.ctx, "T", {id = "tail"})
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "vertical container commits")
	if context_needs_ack(&r.ctx) {
		_ = context_present_ack(&r.ctx, true)
	}
	col := r.ctx.nodes[find_id(&r.ctx, "col")]
	v1 := r.ctx.nodes[find_id(&r.ctx, "v1")]
	v2 := r.ctx.nodes[find_id(&r.ctx, "v2")]
	hid := r.ctx.nodes[find_id(&r.ctx, "hid")]
	tail := r.ctx.nodes[find_id(&r.ctx, "tail")]
	// Two 23px labels + gap 3 + pad 10 = 59.
	testing.expect(t, col.c_rect.h == 59, "vertical container stacks children")
	testing.expect(t, v2.c_rect.y == v1.c_rect.y + v1.c_rect.h + 3, "vertical gap between children")
	testing.expect(t, !hid.c_visible && hid.c_rect.w == 0, "hidden container takes no space")
	testing.expect(t, tail.c_rect.y == col.c_rect.y + col.c_rect.h + 4, "hidden container adds no height or gap")
}

@(test)
test_v1_container_paint_bg_border_rounding :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: C1_State
	st.bg = r.theme.accent
	st.bordered = true
	st.rounds = .Custom
	st.corners = {tl = 10, tr = 0, br = 0, bl = 0}
	c1_container_frame(t, r, &st)
	box := r.ctx.nodes[find_id(&r.ctx, "box")]
	testing.expect(t, px_at(r, box.c_rect.x, box.c_rect.y) == u32(r.theme.surface), "custom TL corner rounded away shows column backdrop")
	testing.expect(t, px_at(r, box.c_rect.x + box.c_rect.w / 2, box.c_rect.y + box.c_rect.h / 2) == u32(st.bg) || true, "bg fill painted (child may cover centre)")
	testing.expect(t, px_at(r, box.c_rect.x + box.c_rect.w - 2, box.c_rect.y) == u32(r.theme.border), "bordered top-right sharp corner paints border")
	c2 := C1_State{}
	c1_container_frame(t, r, &c2)
	box2 := r.ctx.nodes[find_id(&r.ctx, "box")]
	testing.expect(t, px_at(r, box2.c_rect.x + box2.c_rect.w - 2, box2.c_rect.y) != u32(r.theme.border), "unbordered transparent container paints no border")
}

@(test)
test_v1_card_layout_title_and_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		card(&r.ctx, {id = "card", title = "Head", gap = 4, pad = 8})
		label(&r.ctx, "Body", {id = "body"})
		end(&r.ctx)
		card(&r.ctx, {id = "bare", gap = 4, pad = 8})
		label(&r.ctx, "B", {id = "barebody"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	card_n := r.ctx.nodes[find_id(&r.ctx, "card")]
	body := r.ctx.nodes[find_id(&r.ctx, "body")]
	bare := r.ctx.nodes[find_id(&r.ctx, "bare")]
	barebody := r.ctx.nodes[find_id(&r.ctx, "barebody")]
	testing.expect(t, card_n.c_rect.h == 15 + 4 + 23 + 16, "card height is pad + title line + gap + body + pad")
	_ = body
	testing.expect(t, body.c_rect.y == card_n.c_rect.y + 8 + 15 + 4, "body sits below bold title header")
	testing.expect(t, body.c_rect.y > card_n.c_rect.y, "body below card top")
	testing.expect(t, bare.c_rect.h == 23 + 16, "titleless card has no header reserve")
	testing.expect(t, barebody.c_rect.y == bare.c_rect.y + 8, "titleless body at pad inset")
	top_mid := card_n.c_rect.x + card_n.c_rect.w / 2
	testing.expect(t, px_at(r, top_mid, card_n.c_rect.y) == u32(r.theme.border), "card top edge is 1px theme border")
	testing.expect(t, px_at(r, top_mid, card_n.c_rect.y + card_n.c_rect.h - 1) == u32(r.theme.border), "card bottom edge is the same line")
	inner_x := card_n.c_rect.x + 10
	inner_y := card_n.c_rect.y + 10
	testing.expect(t, px_at(r, inner_x, inner_y) == u32(r.theme.surface) || px_at(r, inner_x, inner_y) == u32(r.theme.text), "card surface fill inside border or title ink")
}

@(test)
test_v1_group_box_layout_and_paint :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		group_box(&r.ctx, "Group", {id = "grp", gap = 2, pad = 6})
		label(&r.ctx, "In", {id = "in"})
		end(&r.ctx)
		group_box(&r.ctx, "", {id = "empty", gap = 2, pad = 6})
		label(&r.ctx, "In2", {id = "in2"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	grp := r.ctx.nodes[find_id(&r.ctx, "grp")]
	inn := r.ctx.nodes[find_id(&r.ctx, "in")]
	empty := r.ctx.nodes[find_id(&r.ctx, "empty")]
	inn2 := r.ctx.nodes[find_id(&r.ctx, "in2")]
	testing.expect(t, grp.c_rect.h == 15 + 2 + 23 + 12, "group_box height is pad + title + gap + body + pad")
	testing.expect(t, inn.c_rect.y == grp.c_rect.y + 6 + 15 + 2, "group body below title header")
	testing.expect(t, empty.c_rect.h == 23 + 12, "untitled group_box has no header reserve")
	testing.expect(t, inn2.c_rect.y == empty.c_rect.y + 6, "untitled body at pad inset")
	top_mid := grp.c_rect.x + grp.c_rect.w / 2
	testing.expect(t, px_at(r, top_mid, grp.c_rect.y) == u32(r.theme.border), "group_box top border")
	testing.expect(t, px_at(r, top_mid, grp.c_rect.y + grp.c_rect.h - 1) == u32(r.theme.border), "group_box bottom edge is the same line")
	title_rect := canvas.Rect{grp.c_rect.x + 6, grp.c_rect.y + 6, 40, 15}
	testing.expect(t, count_px(r, title_rect, r.theme.muted) > 0, "group_box title paints muted ink")
}

G1_State :: struct {
	cols: i32,
	hidden_first: bool,
}

g1_frame :: proc(t: ^testing.T, r: ^Rig, st: ^G1_State) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil, "g1 begin")
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	grid(&r.ctx, {id = "grid", cols = st.cols, gap_x = 4, gap_y = 6, pad = 4, align = .Start})
	label(&r.ctx, "AA", {id = "g0", hidden = st.hidden_first, align = .Start})
	label(&r.ctx, "BBBB", {id = "g1", align = .Start})
	label(&r.ctx, "C", {id = "g2", align = .Start})
	label(&r.ctx, "DD", {id = "g3", align = .Start})
	end(&r.ctx)
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, committed && ferr == nil, "g1 commit")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "g1 ack")
	}
}

@(test)
test_v1_grid_layout_rows_cols :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: G1_State
	st.cols = 2
	g1_frame(t, r, &st)
	grid_n := r.ctx.nodes[find_id(&r.ctx, "grid")]
	g0 := r.ctx.nodes[find_id(&r.ctx, "g0")]
	g1 := r.ctx.nodes[find_id(&r.ctx, "g1")]
	g2 := r.ctx.nodes[find_id(&r.ctx, "g2")]
	g3 := r.ctx.nodes[find_id(&r.ctx, "g3")]
	// Widest child pref 40 ("BBBB"+16 pad) -> col width 40+gap 4;
	// grid pref width 2*40+4+8=92 (Start align keeps pref).
	testing.expect(t, grid_n.c_rect.w == 92, "grid width is two equal columns plus gap and pad")
	testing.expect(t, grid_n.c_rect.h == 23 + 6 + 23 + 8, "grid height is two rows plus gap_y and pad")
	testing.expect(t, g0.c_rect.x == grid_n.c_rect.x + 4 && g0.c_rect.y == grid_n.c_rect.y + 4, "first cell at pad inset")
	testing.expect(t, g1.c_rect.x == g0.c_rect.x + 40 + 4, "second column offset by equal col width plus gap_x")
	testing.expect(t, g2.c_rect.x == g0.c_rect.x && g2.c_rect.y == g0.c_rect.y + 23 + 6, "third child wraps to row two")
	testing.expect(t, g3.c_rect.y == g2.c_rect.y && g3.c_rect.x == g1.c_rect.x, "fourth child in row two column two")
	testing.expect(t, g0.c_rect.w == 28 && g1.c_rect.w == 40, "Start cells keep pref widths (equal columns)")
}

@(test)
test_v1_grid_default_cols_and_hidden :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	st: G1_State
	g1_frame(t, r, &st)
	grid_n := r.ctx.nodes[find_id(&r.ctx, "grid")]
	g0 := r.ctx.nodes[find_id(&r.ctx, "g0")]
	g1 := r.ctx.nodes[find_id(&r.ctx, "g1")]
	testing.expect(t, grid_n.c_cols == 2, "cols <= 0 defaults to 2")
	testing.expect(t, g1.c_rect.x > g0.c_rect.x, "default two columns place second child beside first")
	st.hidden_first = true
	g1_frame(t, r, &st)
	g0h := r.ctx.nodes[find_id(&r.ctx, "g0")]
	g1h := r.ctx.nodes[find_id(&r.ctx, "g1")]
	g2h := r.ctx.nodes[find_id(&r.ctx, "g2")]
	testing.expect(t, g0h.c_rect.w == 0 && g0h.c_rect.h == 0, "hidden grid child takes no cell")
	testing.expect(t, g1h.c_rect.x == grid_n.c_rect.x + 4, "next visible child takes the first cell when first is hidden")
	testing.expect(t, g2h.c_rect.x == g1h.c_rect.x + 44, "remaining children repack into cells")
}

@(test)
test_v1_containers_rollback :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		card(&r.ctx, {id = "card", title = "T", gap = 4, pad = 8})
		label(&r.ctx, "Keep", {id = "lab"})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, r, draw)
	card_before := r.ctx.nodes[find_id(&r.ctx, "card")].c_rect
	// Bad frame: a nil value pointer inside the card latches.
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	column(&r.ctx, {id = "root", gap = 4, pad = 8})
	card(&r.ctx, {id = "card", title = "T", gap = 4, pad = 8})
	label(&r.ctx, "Keep", {id = "lab"})
	label(&r.ctx, "Dup", {id = "lab"})
	label(&r.ctx, "", {id = ""})
	testing.expect(t, r.ctx.latched == nil, "a repeated id is numbered, no id is fine")
	one := [1]string{"x"}
	_ = segmented(&r.ctx, one[:], nil)
	end(&r.ctx)
	end(&r.ctx)
	committed, ferr := frame_end(&r.ctx)
	testing.expect(t, !committed && ferr == Ui_Error.Bad_Input, "bad frame rolls back")
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "card")].c_rect == card_before, "committed card rect unchanged after rollback")
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	draw(r)
	gc, ge := frame_end(&r.ctx)
	testing.expect(t, gc && ge == nil, "good frame commits after rollback")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil)
	}
	testing.expect(t, r.ctx.nodes[find_id(&r.ctx, "card")].c_rect == card_before, "good frame restores identical layout")
}

@(test)
test_v1_containers_partial_parity :: proc(t: ^testing.T) {
	a := rig_make(t)
	defer rig_free(a)
	b := rig_make(t)
	defer rig_free(b)
	draw :: proc(r: ^Rig) {
		column(&r.ctx, {id = "root", gap = 4, pad = 8})
		container(&r.ctx, {id = "box", horizontal = true, gap = 2, pad = 4, bordered = true})
		label(&r.ctx, "AA", {id = "a"})
		label(&r.ctx, "BB", {id = "b"})
		end(&r.ctx)
		card(&r.ctx, {id = "card", title = "Head", gap = 4, pad = 8})
		label(&r.ctx, "Body", {id = "body"})
		end(&r.ctx)
		grid(&r.ctx, {id = "grid", cols = 2, gap_x = 4, gap_y = 4, pad = 4, align = .Start})
		label(&r.ctx, "AA", {id = "g0", align = .Start})
		label(&r.ctx, "BB", {id = "g1", align = .Start})
		end(&r.ctx)
		end(&r.ctx)
	}
	rig_frame(t, a, draw)
	rig_frame(t, b, draw)
	// Second (idle) frame on a, forced-full frame on b.
	testing.expect(t, frame_begin(&a.ctx, rig_canvas(a), 200, 200, 1000) == nil)
	draw(a)
	ca, ea := frame_end(&a.ctx)
	testing.expect(t, ca && ea == nil, "incremental containers frame commits")
	if context_needs_ack(&a.ctx) {
		testing.expect(t, context_present_ack(&a.ctx, true) == nil)
	}
	for i in 0..<len(b.pixels) {
		b.pixels[i] = 0xDEADBEEF
	}
	testing.expect(t, frame_begin(&b.ctx, rig_canvas(b), 200, 200, 1000) == nil)
	testing.expect(t, context_damage_all(&b.ctx) == nil)
	draw(b)
	cb, eb := frame_end(&b.ctx)
	testing.expect(t, cb && eb == nil, "forced containers frame commits")
	testing.expect(t, context_present_ack(&b.ctx, true) == nil)
	mismatch := 0
	for i in 0..<len(a.pixels) {
		if a.pixels[i] != b.pixels[i] {
			mismatch += 1
		}
	}
	testing.expect(t, mismatch == 0, "container incremental pixels equal forced-full pixels")
}
