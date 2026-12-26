#+build !js
// Opening menus, submenus and popups.
package overlay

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
open_items := [2]Menu_Item{{label = "One"}, {label = "Two"}}

@(private = "file")
rich_items := [2]Menu_Item{{label = "More", children = open_items[:]}, {label = "Save"}}

@(private = "file")
menu_config := Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = rich_items[:]}

@(private = "file")
frame :: proc(t: ^testing.T, p: ^Open_Page, s: ^State, cfg: Config, now: u64) -> int {
	page_begin(p)
	testing.expect(t, record(s, &p.list, W, H, cfg, p.text, p.th, now))
	return page_end(t, p)
}

@(test)
test_menu_fades_in_and_ends_settled :: proc(t: ^testing.T) {
	p, settled := page_make(), page_make()
	defer page_free(p)
	defer page_free(settled)
	s, still: State
	open(&s, menu_config)
	open(&still, menu_config)
	frame(t, settled, &still, menu_config, 0)
	testing.expect(t, !opening(&still), "no clock, no opening")
	frame(t, p, &s, menu_config, 1000 * MS)
	testing.expect(t, opening(&s))
	// Opacity 0: only the background.
	testing.expect(t, slice.all_of(p.pixels[:], p.pixels[0]), "first frame is invisible")
	testing.expect(t, s.bounds_rect == still.bounds_rect, "hit area is final from the first frame")
	frame(t, p, &s, menu_config, 1050 * MS)
	testing.expect(t, opening(&s) && !slice.all_of(p.pixels[:], p.pixels[0]))
	testing.expect(t, !slice.equal(p.pixels[:], settled.pixels[:]), "middle value")
	frame(t, p, &s, menu_config, 1100 * MS)
	testing.expect(t, !opening(&s), "no wake after the end")
	testing.expect(t, slice.equal(p.pixels[:], settled.pixels[:]), "ends settled")
	testing.expect(t, frame(t, p, &s, menu_config, 0) == 0, "records equal the settled ones")
	// Opening again starts again.
	open(&s, menu_config)
	frame(t, p, &s, menu_config, 2000 * MS)
	testing.expect(t, opening(&s) && slice.all_of(p.pixels[:], p.pixels[0]))
}

@(test)
test_submenu_opens_on_its_own :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	s: State
	open(&s, menu_config)
	frame(t, p, &s, menu_config, 1000 * MS)
	frame(t, p, &s, menu_config, 1100 * MS)
	open_submenu_at(&s, 0, 0)
	frame(t, p, &s, menu_config, 1200 * MS)
	testing.expect(t, opening(&s) && s.subs[0].appear.phase == .Running)
	frame(t, p, &s, menu_config, 1300 * MS)
	testing.expect(t, !opening(&s))
	// Asking for the open submenu again keeps it as it is.
	open_submenu_at(&s, 0, 0)
	testing.expect(t, frame(t, p, &s, menu_config, 1400 * MS) == 0 && !opening(&s))
	close_submenu(&s)
	open_submenu_at(&s, 0, 0)
	frame(t, p, &s, menu_config, 1500 * MS)
	testing.expect(t, opening(&s), "a reopened submenu fades in again")
}

@(test)
test_popup_backdrop_appears_at_once_and_clicks_work :: proc(t: ^testing.T) {
	p := page_make()
	defer page_free(p)
	cfg := Config{kind = .Popup, anchor = {20, 20, 100, 24}, title = "Clear?", body = "Remove all?", confirm = "Clear"}
	s: State
	open(&s, cfg)
	frame(t, p, &s, cfg, 1000 * MS)
	testing.expect(t, p.pixels[0] != u32(canvas.rgba(30, 34, 40, 255)), "backdrop at once")
	testing.expect(t, slice.all_of(p.pixels[:], p.pixels[0]), "panel still invisible")
	x, y := s.btn1.x + s.btn1.w / 2, s.btn1.y + s.btn1.h / 2
	_ = input(&s, ui.Pointer_Down{x = x, y = y, button = 1})
	res := input(&s, ui.Pointer_Up{x = x, y = y, button = 1})
	testing.expect(t, res.closed && !opening(&s))
}

@(test)
test_menu_custom_motion_overshoots :: proc(t: ^testing.T) {
	p, settled := page_make(), page_make()
	defer page_free(p)
	defer page_free(settled)
	p.th.motion.mid = {curve = {0.3, 3, 0.6, 1}, ms = 100}
	s, still: State
	open(&s, menu_config)
	open(&still, menu_config)
	frame(t, settled, &still, menu_config, 0)
	for i in 0 ..= 10 {
		frame(t, p, &s, menu_config, (1000 + u64(i) * 10) * MS)
	}
	testing.expect(t, !opening(&s) && slice.equal(p.pixels[:], settled.pixels[:]))
}
