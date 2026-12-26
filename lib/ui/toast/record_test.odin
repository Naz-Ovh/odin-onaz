#+build !js
// Display-list recording parity and zero-damage tests for toast.
package toast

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
test_record_matches_draw_and_zero_damage :: proc(t: ^testing.T) {
	w, h: i32 = 420, 260
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(24, 28, 34, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)

	s_draw: State
	s_dl: State
	for sp in ([]^State{&s_draw, &s_dl}) {
		sp.corner = .Bottom_Right
		_ = push(sp, .Info, "Download started", 100, 0, "Open")
		_ = push(sp, .Success, "Done!", 100, 0, "")
		_ = push(sp, .Warning, "Disk almost full", 100, 0, "Retry")
		_ = push(sp, .Error, "Transfer failed", 100, 0, "Details")
	}

	testing.expect(t, draw(&s_draw, c_draw, ti, th), "draw succeeds")

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record(&s_dl, &list, w, h, ti, th), "record succeeds")
	dmg_store: [16]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)

	testing.expect(t, slice.equal(px_draw, px_dl), "record+dl.paint is bit-identical to draw")

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record(&s_dl, &list, w, h, ti, th), "record frame 2")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expect(t, len(canvas.damage_rects(&dmg)) == 0, "unchanged second frame has 0 damage")
}
