#+build !js
// Menus and panels at other screen scales: sizes, hits and partial repaints.
package overlay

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
ITEMS := [3]string{"Day", "Week", "Month"}

@(private = "file")
RICH := [3]Menu_Item{{label = "Open", shortcut = "Ctrl+O"}, {separator = true}, {label = "Delete", danger = true}}

@(private = "file")
config_at :: proc(kind: Kind, sc: i32) -> Config {
	k := max(sc / 1000, 1)
	cfg := Config{kind = kind, anchor = {40 * k, 40 * k, 120 * k, 24 * k}, scale = sc}
	switch kind {
	case .Select, .Dropdown:
		cfg.items = ITEMS[:]
	case .Context_Menu:
		cfg.menu_items = RICH[:]
	case .Popover, .Popup:
		cfg.title, cfg.body, cfg.confirm = "Clear?", "Remove all items?", "Clear"
	}
	return cfg
}

@(private = "file")
laid_out :: proc(p: ^Page, s: ^State, kind: Kind, sc: i32) {
	k := sc / 1000
	p.font.char_w = 6 * k
	cfg := config_at(kind, sc)
	open(s, cfg)
	c := page_full(p)
	c.width, c.height, c.clip = 400 * k, 320 * k, {0, 0, 400 * k, 320 * k}
	_ = draw(s, c, cfg, p.text, p.th)
}

@(test)
test_double_scale_doubles_every_panel :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	for kind in Kind {
		a, b: State
		laid_out(p, &a, kind, 1000)
		laid_out(p, &b, kind, 2000)
		testing.expect(t, a.bounds_rect.w > 0)
		testing.expectf(t, b.bounds_rect == doubled(a.bounds_rect), "%v bounds %v %v", kind, a.bounds_rect, b.bounds_rect)
		testing.expectf(t, b.row0 == doubled(a.row0), "%v row %v %v", kind, a.row0, b.row0)
		testing.expectf(t, b.btn0 == doubled(a.btn0), "%v button %v %v", kind, a.btn0, b.btn0)
		testing.expectf(t, b.btn1 == doubled(a.btn1), "%v button %v %v", kind, a.btn1, b.btn1)
	}
}

@(test)
test_click_hits_the_scaled_row :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	s: State
	laid_out(p, &s, .Select, 2000)
	x, y := s.row0.x + s.row0.w / 2, s.row0.y + 2 * s.row_h + s.row_h / 2
	_ = input(&s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
	res := input(&s, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1}))
	testing.expect(t, res.accepted)
	testing.expect_value(t, res.index, 2)
}

@(test)
test_scaled_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for sc in ([]i32{1250, 1500, 2000}) {
		for kind in Kind {
			p := page_make()
			defer page_free(p)
			s: State
			open(&s, config_at(kind, 1000))
			step :: proc(t: ^testing.T, p: ^Page, s: ^State, cfg: Config, sc: i32, name: string) {
				page_begin(p)
				testing.expect(t, record(s, &p.list, W, H, cfg, p.text, p.th))
				testing.expect(t, draw(s, page_full(p), cfg, p.text, p.th))
				page_match(t, p, sc, name)
			}
			step(t, p, &s, config_at(kind, 1000), sc, "opened at 100%")
			cfg := config_at(kind, sc)
			step(t, p, &s, cfg, sc, "scale changed while open")
			_ = input(&s, ui.Event(ui.Pointer_Move{x = s.bounds_rect.x + s.bounds_rect.w / 2, y = s.bounds_rect.y + s.bounds_rect.h - 12}))
			step(t, p, &s, cfg, sc, "pointer moved")
			_ = input(&s, ui.Event(ui.Key{code = .Down, down = true}))
			step(t, p, &s, cfg, sc, "key moved")
		}
	}
}
