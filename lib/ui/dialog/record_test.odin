#+build !js
// Display-list recording parity and zero-damage tests for dialog.
package dialog

import "core:slice"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private="file")
dl_text_cb :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	ti := cast(^ui.Text_Iface)user
	_, _ = ti.draw(ti.ctx, c, x, baseline, str, ui.unpack_text_style(font), color, max_w)
}

@(test)
test_record_frame_matches_draw_and_zero_damage :: proc(t: ^testing.T) {
	w, h: i32 = 480, 320
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(40, 44, 52, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)
	cfg := Config{
		title = "Confirm download",
		width = 360, height = 220,
		modal = true, show_close = true,
		primary_label = "Download", secondary_label = "Cancel",
	}

	s_draw: State
	s_dl: State
	open(&s_draw, cfg)
	open(&s_dl, cfg)

	content_draw, ok_draw := draw_frame(&s_draw, c_draw, cfg, ti, th)
	testing.expect(t, ok_draw, "draw_frame succeeds")

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	content_dl, ok_dl := record_frame(&s_dl, &list, w, h, cfg, ti, th)
	testing.expect(t, ok_dl, "record_frame succeeds")
	dmg_store: [16]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)

	testing.expect(t, content_draw == content_dl, "content rects match")
	testing.expect(t, slice.equal(px_draw, px_dl), "record_frame+dl.paint is bit-identical to draw_frame")

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	_, ok_dl2 := record_frame(&s_dl, &list, w, h, cfg, ti, th)
	testing.expect(t, ok_dl2, "record_frame frame 2")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expect(t, len(canvas.damage_rects(&dmg)) == 0, "unchanged second frame has 0 damage")
}
