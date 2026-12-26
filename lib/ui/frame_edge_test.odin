// The frame of lists and tables stays whole and keeps row fills inside.
package ui

import "core:testing"
import theme "onaz:ui/theme"

@(private = "file")
fe_px :: proc(r: ^Rig, x, y: i32) -> u32 {
	return r.pixels[int(y) * 200 + int(x)]
}

@(private = "file")
fe_expect_frame :: proc(t: ^testing.T, r: ^Rig, id: string) {
	n := &r.ctx.nodes[find_id(&r.ctx, id)]
	c := n.c_rect
	border := u32(r.theme.border)
	testing.expect_value(t, fe_px(r, c.x + c.w / 2, c.y), border)
	testing.expect_value(t, fe_px(r, c.x + c.w / 2, c.y + c.h - 1), border)
	testing.expect_value(t, fe_px(r, c.x, c.y + c.h / 2), border)
	testing.expect_value(t, fe_px(r, c.x + c.w - 1, c.y + c.h / 2), border)
	testing.expect_value(t, fe_px(r, c.x, c.y + 8), border)
	// Outside the corner arc only the window shows.
	window := fe_px(r, c.x - 2, c.y - 2)
	for corner in ([4][2]i32{{c.x, c.y}, {c.x + c.w - 1, c.y}, {c.x, c.y + c.h - 1}, {c.x + c.w - 1, c.y + c.h - 1}}) {
		testing.expect_value(t, fe_px(r, corner.x, corner.y), window)
	}
}

@(test)
test_list_frame_holds_selected_row :: proc(t: ^testing.T) {
	r := rig_make(t, 256, 16384, 200 * 200)
	defer rig_free(r)
	r.theme.radius = 5
	st := LT_App{rows = 20, sel = 0}
	lt_frame_list(t, r, &st)
	fe_expect_frame(t, r, "list")
}

@(test)
test_table_frame_complete :: proc(t: ^testing.T) {
	r := rig_make(t, 256, 16384, 200 * 200)
	defer rig_free(r)
	r.theme.radius = 5
	st := LT_App{rows = 20, sel = 0, min_row = -1}
	st.cols = {{title = "A", width = 60}, {title = "B", width = 60}, {title = "C", width = 40}}
	lt_frame_table(t, r, &st)
	fe_expect_frame(t, r, "table")
	// The header line runs through the scrollbar lane to the frame.
	n := &r.ctx.nodes[find_id(&r.ctx, "table")]
	line := n.c_rect.y + lt_header_h(&r.ctx) - 1
	testing.expect_value(t, fe_px(r, n.c_rect.x + n.c_rect.w - 2, line), u32(theme.grid_line_of(&r.theme)))
}

@(private = "file")
fe_check :: proc(r: ^Rig) {
	column(&r.ctx, {id = "root", pad = 8, gap = 0})
	on := false
	_ = checkbox(&r.ctx, "A long label", &on, {id = "check"})
	end(&r.ctx)
}

@(test)
test_focus_rings_the_checkbox_only :: proc(t: ^testing.T) {
	r := rig_make(t, 256, 16384, 200 * 200)
	defer rig_free(r)
	rig_frame(t, r, fe_check)
	_, err := dispatch(&r.ctx, Event(Key{code = .Tab, down = true}))
	testing.expect(t, err == nil, "tab")
	rig_frame(t, r, fe_check)
	n := &r.ctx.nodes[find_id(&r.ctx, "check")]
	box := check_box_rect(&r.ctx, n)
	ring := u32(r.theme.focus)
	mid := box.y + box.h / 2
	// Two clear pixels, then the two pixel ring.
	testing.expect_value(t, fe_px(r, box.x - 3, mid), ring)
	testing.expect_value(t, fe_px(r, box.x + box.w + 2, mid), ring)
	testing.expect_value(t, fe_px(r, box.x + box.w / 2, box.y - 3), ring)
	testing.expect(t, fe_px(r, box.x - 1, mid) != ring, "gap")
	// Nothing rings the label's end of the row.
	testing.expect(t, fe_px(r, n.c_rect.x + n.c_rect.w + 2, mid) != ring, "row")
}
