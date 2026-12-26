#+build !js
// Dialogs at other screen scales: sizes, hits and partial repaints.
package dialog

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
scaled_cfg :: proc(sc: i32) -> Config {
	cfg := full_cfg()
	cfg.width, cfg.height, cfg.scale = 300, 200, sc
	return cfg
}

@(private = "file")
laid_out :: proc(t: ^testing.T, sc: i32) -> ^Rig {
	k := sc / 1000
	r := rig_make(t, 400 * k, 320 * k)
	r.fake.char_w = 6 * k
	r.th.font_size = 10
	open_draw(r, scaled_cfg(sc))
	return r
}

@(test)
test_double_scale_doubles_every_rect :: proc(t: ^testing.T) {
	one, two := laid_out(t, 1000), laid_out(t, 2000)
	defer rig_free(one)
	defer rig_free(two)
	a, b := &one.st, &two.st
	testing.expect_value(t, b.bounds_rect, doubled(a.bounds_rect))
	testing.expect_value(t, b.header_rect, doubled(a.header_rect))
	testing.expect_value(t, b.content_r, doubled(a.content_r))
	testing.expect_value(t, b.footer_rect, doubled(a.footer_rect))
	testing.expect_value(t, b.close_r, doubled(a.close_r))
	testing.expect_value(t, b.primary_r, doubled(a.primary_r))
	testing.expect_value(t, b.secondary_r, doubled(a.secondary_r))
}

@(test)
test_click_hits_the_scaled_button :: proc(t: ^testing.T) {
	r := laid_out(t, 2000)
	defer rig_free(r)
	x, y := center_of(r.st.primary_r)
	send_down(r, x, y)
	testing.expect_value(t, send_up(r, x, y).action, Action.Primary)
}

@(test)
test_scaled_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for sc in ([]i32{1250, 1500, 2000}) {
		p := page_make()
		defer page_free(p)
		s: State
		cfg := scaled_cfg(1000)
		open(&s, cfg)
		step :: proc(t: ^testing.T, p: ^Page, s: ^State, cfg: Config, sc: i32, name: string) {
			page_begin(p)
			_, ok := record_frame(s, &p.list, W, H, cfg, p.text, p.th)
			_, drawn := draw_frame(s, page_full(p), cfg, p.text, p.th)
			testing.expect(t, ok && drawn)
			page_match(t, p, sc, name)
		}
		step(t, p, &s, cfg, sc, "opened at 100%")
		cfg.scale = sc
		step(t, p, &s, cfg, sc, "scale changed while open")
		x, y := center_of(s.primary_r)
		_ = input(&s, ui.Event(ui.Pointer_Move{x = x, y = y}))
		step(t, p, &s, cfg, sc, "button hovered")
		_ = input(&s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
		step(t, p, &s, cfg, sc, "button pressed")
	}
}
