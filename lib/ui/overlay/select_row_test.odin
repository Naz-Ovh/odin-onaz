#+build !js
// The open list of a select: chosen row look, text alignment with
// the button and the chosen state in the accessibility tree.
package overlay

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// ink_left is the leftmost column of rect holding col, else -1.
ink_left :: proc(r: ^Rig, rect: canvas.Rect, col: u32) -> i32 {
	for x in rect.x..<rect.x + rect.w {
		if count_color_in(r, {x, rect.y, 1, rect.h}, col) > 0 {
			return x
		}
	}
	return -1
}

// expect_chosen wants the selected fill, green text and no tick.
expect_chosen :: proc(t: ^testing.T, r: ^Rig, row: canvas.Rect, loc := #caller_location) {
	fill := over(theme.menu_bg_of(&r.th), r.th.selection)
	testing.expect_value(t, px_at(r, row.x + 2, row.y + row.h / 2), fill, loc = loc)
	testing.expect(t, count_color_in(r, row, u32(theme.accent_ink_of(&r.th))) > 0, "green row text", loc = loc)
	testing.expect_value(t, count_color_in(r, row, u32(r.th.accent)), 0, loc = loc)
}

// expect_plain wants an unfilled row without green text.
expect_plain :: proc(t: ^testing.T, r: ^Rig, row: canvas.Rect, loc := #caller_location) {
	testing.expect_value(t, px_at(r, row.x + 2, row.y + row.h / 2), u32(theme.menu_bg_of(&r.th)), loc = loc)
	testing.expect_value(t, count_color_in(r, row, u32(theme.accent_ink_of(&r.th))), 0, loc = loc)
}

@(test)
test_select_row_text_lines_up_with_button :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Select, anchor = {20, 20, 240, 32}, items = menu_items[:], selected = 1}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	b := bounds(&r.st)
	testing.expect_value(t, b.x, cfg.anchor.x)
	testing.expect_value(t, b.y, cfg.anchor.y + cfg.anchor.h + 4)
	testing.expect_value(t, b.w, cfg.anchor.w)
	text_x := cfg.anchor.x + ui.BORDER_W + ui.SELECT_PAD_L
	testing.expect_value(t, text_x, cfg.anchor.x + 13)
	row := canvas.Rect{r.st.row0.x, r.st.row0.y, r.st.row0.w, r.st.row0.h}
	testing.expect_value(t, ink_left(r, row, u32(r.th.text)), text_x)
	row.y += row.h
	testing.expect_value(t, ink_left(r, row, u32(theme.accent_ink_of(&r.th))), text_x)
}

@(test)
test_select_row_chosen_in_a11y :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	cfg := Config{kind = .Select, anchor = {20, 20, 120, 24}, items = menu_items[:], selected = 2}
	open(&r.st, cfg)
	_ = draw_cfg(r, cfg)
	_ = send_key(r, .Down) // the highlight leaves the chosen row
	out: [8]ui.A11y_Node
	n := a11y_snapshot(&r.st, cfg, out[:])
	testing.expect_value(t, n, 5)
	for i in 1..<n {
		testing.expect_value(t, .Checked in out[i].states, i == 3)
	}
}
