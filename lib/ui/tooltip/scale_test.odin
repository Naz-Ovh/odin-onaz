#+build !js
// Tooltips at other screen scales: sizes, hits and partial repaints.
package tooltip

import "core:slice"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private = "file")
W, H :: 800, 640

@(private = "file")
BG :: canvas.Color(0xff1e2228)

// Page keeps one display list and its pixels beside a full repaint.
@(private = "file")
Page :: struct {
	list: dl.List,
	kept: [W * H]u32,
	full: [W * H]u32,
	font: Fake_Text,
	text: ui.Text_Iface,
	th:   theme.Theme,
}

@(private = "file")
page_text :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	ti := cast(^ui.Text_Iface)user
	_, _ = ti.draw(ti.ctx, c, x, baseline, str, ui.unpack_text_style(font), color, max_w)
}

@(private = "file")
page_make :: proc() -> ^Page {
	p := new(Page)
	p.font = Fake_Text{char_w = 6}
	p.text = ui.Text_Iface{ctx = &p.font, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	theme.init(&p.th)
	p.th.font_size = 10
	dl.init(&p.list)
	return p
}

@(private = "file")
page_free :: proc(p: ^Page) {
	dl.destroy(&p.list)
	free(p)
}

@(private = "file")
page_begin :: proc(p: ^Page) {
	dl.begin(&p.list, W, H)
	dl.clear(&p.list, BG)
}

@(private = "file")
page_full :: proc(p: ^Page) -> canvas.Canvas {
	c := canvas.Canvas{pixels = p.full[:], width = W, height = H, stride = W, clip = {0, 0, W, H}}
	canvas.clear(&c, BG)
	return c
}

// page_match paints only the damage and compares with the full repaint.
@(private = "file")
page_match :: proc(t: ^testing.T, p: ^Page, sc: i32, step: string) {
	store: [32]canvas.Rect
	damage: canvas.Damage
	testing.expect(t, canvas.damage_init(&damage, store[:], W, H) == .None)
	testing.expect(t, dl.changed(&p.list, &damage) == .None)
	c := canvas.Canvas{pixels = p.kept[:], width = W, height = H, stride = W, clip = {0, 0, W, H}}
	testing.expect(t, dl.paint(&p.list, &c, canvas.damage_rects(&damage), page_text, &p.text) == .None)
	dl.commit(&p.list)
	testing.expectf(t, slice.equal(p.kept[:], p.full[:]), "partial repaint differs at %d: %s", sc, step)
}

@(private = "file")
doubled :: proc(r: canvas.Rect) -> canvas.Rect {
	return {2 * r.x, 2 * r.y, 2 * r.w, 2 * r.h}
}

@(private = "file")
shown :: proc(s: ^State, anchor: canvas.Rect) {
	arm(s, anchor, "A hint\nand a second line", 0, 1)
	_ = tick(s, 2)
}

@(private = "file")
config_at :: proc(anchor: canvas.Rect, sc: i32) -> Config {
	return Config{text = "A hint\nand a second line", anchor = anchor, side = .Bottom, scale = sc}
}

@(test)
test_double_scale_doubles_the_panel :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	a, b: State
	anchor := canvas.Rect{100, 60, 60, 24}
	shown(&a, anchor)
	shown(&b, doubled(anchor))
	c := page_full(p)
	testing.expect(t, draw(&a, c, config_at(anchor, 1000), p.text, p.th))
	p.font.char_w = 12
	testing.expect(t, draw(&b, c, config_at(doubled(anchor), 2000), p.text, p.th))
	testing.expect_value(t, bounds(&b), doubled(bounds(&a)))
}

@(test)
test_scaled_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for sc in ([]i32{1250, 1500, 2000}) {
		p := page_make()
		defer page_free(p)
		s: State
		anchor := canvas.Rect{100, 60, 60, 24}
		shown(&s, anchor)
		step :: proc(t: ^testing.T, p: ^Page, s: ^State, cfg: Config, sc: i32, name: string) {
			page_begin(p)
			testing.expect(t, record(s, &p.list, W, H, cfg, p.text, p.th))
			testing.expect(t, draw(s, page_full(p), cfg, p.text, p.th))
			page_match(t, p, sc, name)
		}
		step(t, p, &s, config_at(anchor, 1000), sc, "shown at 100%")
		step(t, p, &s, config_at(anchor, sc), sc, "scale changed while shown")
		step(t, p, &s, config_at({300, 200, 60, 24}, sc), sc, "moved")
	}
}
