#+build !js
// Toasts at other screen scales: sizes, hits and partial repaints.
package toast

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
laid_out :: proc(p: ^Page, s: ^State, sc: i32) {
	k := sc / 1000
	p.font.char_w = 6 * k
	s.scale = sc
	_ = push(s, .Info, "Saved", 100, 0, "Open")
	c := page_full(p)
	c.width, c.height, c.clip = 400 * k, 320 * k, {0, 0, 400 * k, 320 * k}
	_ = draw(s, c, p.text, p.th)
}

@(test)
test_double_scale_doubles_every_rect :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	a, b: State
	laid_out(p, &a, 1000)
	laid_out(p, &b, 2000)
	testing.expect(t, a.slots[0].rect.w > 0)
	testing.expect_value(t, b.slots[0].rect, doubled(a.slots[0].rect))
	testing.expect_value(t, b.slots[0].action_rect, doubled(a.slots[0].action_rect))
	testing.expect_value(t, b.slots[0].dismiss_rect, doubled(a.slots[0].dismiss_rect))
}

@(test)
test_click_hits_the_scaled_button :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	s: State
	laid_out(p, &s, 2000)
	r := s.slots[0].action_rect
	x, y := r.x + r.w - 1, r.y + r.h - 1
	id := s.slots[0].item.id
	_ = input(&s, ui.Event(ui.Pointer_Down{x = x, y = y, button = 1, serial = 1}))
	testing.expect_value(t, input(&s, ui.Event(ui.Pointer_Up{x = x, y = y, button = 1, serial = 1})).action_id, id)
}

@(test)
test_scaled_partial_repaint_matches_full_repaint :: proc(t: ^testing.T) {
	for sc in ([]i32{1250, 1500, 2000}) {
		p := page_make()
		defer page_free(p)
		s: State
		_ = push(&s, .Info, "Download started", 100, 0, "Open")
		_ = push(&s, .Error, "Transfer failed", 100, 0, "Details")
		step :: proc(t: ^testing.T, p: ^Page, s: ^State, sc: i32, name: string) {
			page_begin(p)
			testing.expect(t, record(s, &p.list, W, H, p.text, p.th))
			testing.expect(t, draw(s, page_full(p), p.text, p.th))
			page_match(t, p, sc, name)
		}
		step(t, p, &s, sc, "shown at 100%")
		s.scale = sc
		step(t, p, &s, sc, "scale changed while shown")
		r := s.slots[1].action_rect
		_ = input(&s, ui.Event(ui.Pointer_Move{x = r.x + 1, y = r.y + 1}))
		step(t, p, &s, sc, "button hovered")
		_ = dismiss(&s, s.slots[0].item.id)
		step(t, p, &s, sc, "toast dismissed")
	}
}
