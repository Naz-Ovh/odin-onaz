#+build !js
// Hover damage tests: hover transitions repaint only kinds whose
// paint reads hover; plain containers/labels keep flags and
// cursor state without damage.
package ui

import "core:testing"
import "onaz:gfx/canvas"

build_hover_tree :: proc(ctx: ^Context) -> Error {
	if err := column(ctx, "root", {pad = 8, gap = 4, grow = 1}); err != nil {
		return err
	}
	if err := container(ctx, "panel", {pad = 20, gap = 8, grow = 1}); err != nil {
		return err
	}
	if _, err := button(ctx, "ok", "OK"); err != nil {
		return err
	}
	if _, err := checkbox(ctx, "chk", "Check", false); err != nil {
		return err
	}
	if err := label(ctx, "note", "Note"); err != nil {
		return err
	}
	if err := end(ctx); err != nil {
		return err
	}
	return end(ctx)
}

hover_frame :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	testing.expect(t, build_hover_tree(&r.ctx) == nil)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "hover frame commits")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "hover ack")
	}
}

hover_frame_no_ack :: proc(t: ^testing.T, r: ^Rig) {
	testing.expect(t, frame_begin(&r.ctx, rig_canvas(r), 200, 200, 1000) == nil)
	testing.expect(t, build_hover_tree(&r.ctx) == nil)
	cm, fe := frame_end(&r.ctx)
	testing.expect(t, cm && fe == nil, "hover frame commits")
}

@(test)
test_hover_plain_container_no_damage_button_damages :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	hover_frame(t, r)
	panel_idx := find_id(&r.ctx, "panel")
	ok_idx := find_id(&r.ctx, "ok")
	chk_idx := find_id(&r.ctx, "chk")
	note_idx := find_id(&r.ctx, "note")
	testing.expect(t, panel_idx > 0 && ok_idx > 0 && chk_idx > 0 && note_idx > 0, "hover nodes exist")
	panel := r.ctx.nodes[panel_idx].c_rect
	blank := [2]i32{panel.x + panel.w / 2, panel.y + panel.h - 4}
	bx, by := center_of(r.ctx.nodes[ok_idx].c_rect)
	cx, cy := center_of(r.ctx.nodes[chk_idx].c_rect)
	nx, ny := center_of(r.ctx.nodes[note_idx].c_rect)

	_, err := dispatch(&r.ctx, Event(Pointer_Move{x = blank[0], y = blank[1]}))
	testing.expect(t, err == nil, "move to plain container")
	testing.expect(t, r.ctx.hover_idx == panel_idx && r.ctx.nodes[panel_idx].hovered, "container hovered flag")
	testing.expect(t, cursor_kind(&r.ctx) == .Default, "container keeps default cursor")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "plain container hover adds no damage")

	_, err = dispatch(&r.ctx, Event(Pointer_Move{x = nx, y = ny}))
	testing.expect(t, err == nil, "move to label")
	testing.expect(t, r.ctx.hover_idx == note_idx && r.ctx.nodes[note_idx].hovered, "label hovered flag")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "container to label adds no damage")

	_, err = dispatch(&r.ctx, Event(Pointer_Move{x = cx, y = cy}))
	testing.expect(t, err == nil, "move to checkbox")
	testing.expect(t, r.ctx.hover_idx == chk_idx && r.ctx.nodes[chk_idx].hovered, "checkbox hovered flag")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "checkbox cursor still hand without repaint")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "checkbox hover adds no damage")

	_, err = dispatch(&r.ctx, Event(Pointer_Move{x = bx, y = by}))
	testing.expect(t, err == nil, "move to button")
	testing.expect(t, r.ctx.hover_idx == ok_idx && r.ctx.nodes[ok_idx].hovered, "button hovered flag")
	testing.expect(t, cursor_kind(&r.ctx) == .Pointer, "button cursor hand")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "hovering button damages it")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack hover button")
	}

	_, err = dispatch(&r.ctx, Event(Pointer_Move{x = blank[0], y = blank[1]}))
	testing.expect(t, err == nil, "leave button to container")
	testing.expect(t, r.ctx.hover_idx == panel_idx && r.ctx.nodes[panel_idx].hovered, "panel hovered on leave")
	testing.expect(t, !r.ctx.nodes[ok_idx].hovered, "old button unhovered")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) > 0, "leaving button damages it")
	if context_needs_ack(&r.ctx) {
		testing.expect(t, context_present_ack(&r.ctx, true) == nil, "ack leave button")
	}

	_, err = dispatch(&r.ctx, Event(Pointer_Move{x = blank[0] - 1, y = blank[1]}))
	testing.expect(t, err == nil, "move inside same container")
	hover_frame_no_ack(t, r)
	testing.expect(t, len(canvas.damage_rects(&r.ctx.damage)) == 0, "same plain container move adds no damage")
}

// counter_frame builds one short label inside nested containers.
counter_frame :: proc(t: ^testing.T, r: ^Rig, text: string) {
	ctx := &r.ctx
	testing.expect(t, frame_begin(ctx, rig_canvas(r), 200, 200, 1000) == nil)
	testing.expect(t, column(ctx, "root", {pad = 8, gap = 4, grow = 1}) == nil)
	testing.expect(t, container(ctx, "panel", {pad = 20, gap = 8, grow = 1}) == nil)
	testing.expect(t, label(ctx, "count", text) == nil)
	testing.expect(t, end(ctx) == nil && end(ctx) == nil)
	committed, err := frame_end(ctx)
	testing.expect(t, committed && err == nil, "counter frame commits")
	if context_needs_ack(ctx) {
		testing.expect(t, context_present_ack(ctx, true) == nil, "counter ack")
	}
}

// A label that gets wider changes the content size of every container
// around it, but only the label itself may repaint.
@(test)
test_content_size_change_repaints_only_the_label :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	counter_frame(t, r, "9")
	counter_frame(t, r, "9")
	marker := u32(0xff12_3456)
	for &px in r.pixels {
		px = marker
	}
	counter_frame(t, r, "10")
	count_n := &r.ctx.nodes[find_id(&r.ctx, "count")]
	area := count_n.c_rect
	sty := committed_style(&r.ctx, count_n, false)
	ascent, _, line_h := r.ctx.text.metrics(r.ctx.text.ctx, sty)
	pad_y := max(max(ascent / 2, line_h / 2), 4)
	// Allow the padded vertical text bounds reserved for tall Bangla marks.
	text_area := canvas.Rect{area.x - 2, area.y - pad_y, area.w + 4, area.h + pad_y * 2}
	outside := 0
	for px, i in r.pixels {
		if px != marker && !rect_contains(text_area, i32(i % 200), i32(i / 200)) {
			outside += 1
		}
	}
	testing.expect_value(t, outside, 0)
}
