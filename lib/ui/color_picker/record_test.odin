#+build !js
// Display-list recording parity and zero-damage tests for color_picker.
package color_picker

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
	w, h: i32 = 340, 360
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(32, 36, 44, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)
	cfg := Config{bounds = {10, 10, 280, 320}, show_alpha = true, show_swatches = true}

	s_draw: State
	s_dl: State
	init(&s_draw, canvas.rgba(58, 123, 213, 200))
	init(&s_dl, canvas.rgba(58, 123, 213, 200))

	testing.expect(t, draw(&s_draw, c_draw, cfg, ti, th), "draw succeeds")

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record(&s_dl, &list, cfg, ti, th), "record succeeds")
	dmg_store: [32]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)

	testing.expect(t, slice.equal(px_draw, px_dl), "record+dl.paint is bit-identical to draw")

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record(&s_dl, &list, cfg, ti, th), "record frame 2")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expect(t, len(canvas.damage_rects(&dmg)) == 0, "unchanged second frame has 0 damage")

	// Changing hue must invalidate dl.custom versions and repaint identically.
	set_color(&s_draw, canvas.rgba(213, 58, 90, 180))
	set_color(&s_dl, canvas.rgba(213, 58, 90, 180))
	canvas.clear(&c_draw, bg)
	testing.expect(t, draw(&s_draw, c_draw, cfg, ti, th), "draw after hue change")
	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record(&s_dl, &list, cfg, ti, th), "record after hue change")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed after hue change")
	testing.expect(t, len(canvas.damage_rects(&dmg)) > 0, "hue change produces damage")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint after hue change")
	dl.commit(&list)
	testing.expect(t, slice.equal(px_draw, px_dl), "partial repaint after hue change matches full draw")
}

@(test)
test_record_popover_matches_draw_and_zero_damage :: proc(t: ^testing.T) {
	w, h: i32 = 340, 380
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(32, 36, 44, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)
	anchor := canvas.Rect{20, 20, 90, 28}
	cfg := Config{show_alpha = true, show_swatches = true}

	s_draw: State
	s_dl: State
	init(&s_draw, canvas.rgba(16, 185, 129, 255))
	init(&s_dl, canvas.rgba(16, 185, 129, 255))
	open_popover(&s_draw)
	open_popover(&s_dl)

	testing.expect(t, draw_popover(&s_draw, c_draw, anchor, cfg, ti, th), "draw_popover succeeds")

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record_popover(&s_dl, &list, w, h, anchor, cfg, ti, th), "record_popover succeeds")
	dmg_store: [32]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)

	testing.expect(t, slice.equal(px_draw, px_dl), "record_popover+dl.paint is bit-identical to draw_popover")
	testing.expect(t, popover_bounds(&s_draw) == popover_bounds(&s_dl), "popover bounds match")

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, record_popover(&s_dl, &list, w, h, anchor, cfg, ti, th), "record_popover frame 2")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expect(t, len(canvas.damage_rects(&dmg)) == 0, "unchanged second frame has 0 damage")
}
