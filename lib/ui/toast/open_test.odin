#+build !js
// Opening toasts.
package toast

import "core:slice"
import "core:testing"
import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(private = "file")
W, H :: 420, 260

// Open_Page is a retained display list and its pixels.
@(private = "file")
Open_Page :: struct {
	list:   dl.List,
	pixels: [W * H]u32,
	text:   ui.Text_Iface,
	font:   Fake_Text,
	th:     theme.Theme,
}

@(private = "file")
page_text :: proc(user: rawptr, c: ^canvas.Canvas, x, baseline: i32, str: string, color: canvas.Color, max_w: i32, font: u64) {
	ti := cast(^ui.Text_Iface)user
	_, _ = ti.draw(ti.ctx, c, x, baseline, str, ui.unpack_text_style(font), color, max_w)
}

@(private = "file")
page_make :: proc() -> ^Open_Page {
	p := new(Open_Page)
	p.font = Fake_Text{char_w = 7}
	p.text = ui.Text_Iface{ctx = &p.font, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	theme.init(&p.th)
	p.th.motion.mid = {ease = .Linear, ms = 100}
	p.th.motion.slow = {ease = .Linear, ms = 100}
	dl.init(&p.list)
	return p
}

@(private = "file")
page_free :: proc(p: ^Open_Page) {
	dl.destroy(&p.list)
	free(p)
}

@(private = "file")
page_begin :: proc(p: ^Open_Page) {
	dl.begin(&p.list, W, H)
	dl.clear(&p.list, canvas.rgba(30, 34, 40, 255))
}

// page_end paints the changed rects and returns how many there were.
@(private = "file")
page_end :: proc(t: ^testing.T, p: ^Open_Page) -> int {
	store: [32]canvas.Rect
	damage: canvas.Damage
	testing.expect(t, canvas.damage_init(&damage, store[:], W, H) == .None)
	testing.expect(t, dl.changed(&p.list, &damage) == .None)
	c := canvas.Canvas{pixels = p.pixels[:], width = W, height = H, stride = W, clip = {0, 0, W, H}}
	n := len(canvas.damage_rects(&damage))
	testing.expect(t, dl.paint(&p.list, &c, canvas.damage_rects(&damage), page_text, &p.text) == .None)
	dl.commit(&p.list)
	return n
}

@(private = "file")
MS :: u64(1_000_000)

@(private = "file")
frame :: proc(t: ^testing.T, p: ^Open_Page, s: ^State, now: u64) -> int {
	page_begin(p)
	testing.expect(t, record(s, &p.list, W, H, p.text, p.th, now))
	return page_end(t, p)
}

@(test)
test_each_toast_opens_on_its_own :: proc(t: ^testing.T) {
	p, settled := page_make(), page_make()
	defer page_free(p)
	defer page_free(settled)
	s, still: State
	_ = push(&s, .Info, "One", 0)
	_ = push(&still, .Info, "One", 0)
	frame(t, settled, &still, 0)
	testing.expect(t, !opening(&still))
	frame(t, p, &s, 1000 * MS)
	testing.expect(t, opening(&s) && slice.all_of(p.pixels[:], p.pixels[0]))
	testing.expect(t, s.slots[0].rect == still.slots[0].rect, "final hit area")
	frame(t, p, &s, 1050 * MS)
	testing.expect(t, opening(&s) && !slice.equal(p.pixels[:], settled.pixels[:]))
	frame(t, p, &s, 1100 * MS)
	testing.expect(t, !opening(&s) && slice.equal(p.pixels[:], settled.pixels[:]))
	testing.expect(t, frame(t, p, &s, 0) == 0, "records equal the settled ones")
	_ = push(&s, .Error, "Two", 0)
	frame(t, p, &s, 2000 * MS)
	testing.expect(t, s.slots[0].appear.phase == .Settled && s.slots[1].appear.phase == .Running)
	r := s.slots[1].dismiss_rect
	x, y := r.x + r.w / 2, r.y + r.h / 2
	_ = input(&s, ui.Pointer_Down{x = x, y = y, button = 1})
	testing.expect(t, input(&s, ui.Pointer_Up{x = x, y = y, button = 1}).dismissed_id != 0)
	testing.expect(t, !opening(&s))
}
