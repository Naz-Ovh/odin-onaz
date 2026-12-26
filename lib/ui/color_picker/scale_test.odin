#+build !js
// The colour picker at other screen scales: sizes, hits and partial repaints.
package color_picker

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
config_at :: proc(sc: i32) -> Config {
	k := sc
	return Config{bounds = {ui.scale_at(k, 10), ui.scale_at(k, 10), ui.scale_at(k, 280), ui.scale_at(k, 320)}, show_alpha = true, show_swatches = true, scale = sc}
}

@(test)
test_double_scale_doubles_every_rect :: proc(t: ^testing.T) {
	a, b := compute_geom(config_at(1000)), compute_geom(config_at(2000))
	testing.expect(t, a.valid && b.valid)
	testing.expect_value(t, b.inner_rect, doubled(a.inner_rect))
	testing.expect_value(t, b.wheel, doubled(a.wheel))
	testing.expect_value(t, b.alpha, doubled(a.alpha))
	testing.expect_value(t, b.curr, doubled(a.curr))
	testing.expect_value(t, b.hex_rect, doubled(a.hex_rect))
	testing.expect_value(t, b.rgba_rect, doubled(a.rgba_rect))
	testing.expect_value(t, b.preset_n, a.preset_n)
	for i in 0 ..< a.preset_n {
		// Swatch widths are whole pixels of a division, so allow the remainder.
		testing.expect_value(t, b.presets[i].h, 2 * a.presets[i].h)
		testing.expect_value(t, b.presets[i].y, 2 * a.presets[i].y)
		testing.expect(t, abs(b.presets[i].w - 2 * a.presets[i].w) <= 1)
	}
}

@(test)
test_click_hits_the_scaled_swatch :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	cfg := config_at(2000)
	s: State
	init(&s, canvas.rgba(58, 123, 213, 255))
	testing.expect(t, draw(&s, page_full(p), cfg, p.text, p.th))
	r := s.geom.presets[s.geom.preset_n - 1]
	x, y := r.x + r.w / 2, r.y + r.h / 2
	_ = input(&s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}), cfg)
	_ = input(&s, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1}), cfg)
	testing.expect_value(t, color(&s), preset_color_at(cfg, s.geom.preset_n - 1))
}

@(test)
test_scaled_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for sc in ([]i32{1250, 1500, 2000}) {
		p := page_make()
		defer page_free(p)
		s: State
		init(&s, canvas.rgba(58, 123, 213, 200))
		step :: proc(t: ^testing.T, p: ^Page, s: ^State, cfg: Config, sc: i32, name: string) {
			page_begin(p)
			testing.expect(t, record(s, &p.list, cfg, p.text, p.th))
			testing.expect(t, draw(s, page_full(p), cfg, p.text, p.th))
			page_match(t, p, sc, name)
		}
		step(t, p, &s, config_at(1000), sc, "drawn at 100%")
		step(t, p, &s, config_at(sc), sc, "scale changed")
		set_color(&s, canvas.rgba(213, 58, 90, 180))
		step(t, p, &s, config_at(sc), sc, "colour changed")
		r := s.geom.presets[0]
		_ = input(&s, ui.Event(ui.Pointer_Move{x = r.x + 1, y = r.y + 1}), config_at(sc))
		step(t, p, &s, config_at(sc), sc, "swatch hovered")
	}
}
