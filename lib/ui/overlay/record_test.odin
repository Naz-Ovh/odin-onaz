#+build !js
// Display-list recording parity and zero-damage tests for overlay.
package overlay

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

@(private="file")
check_overlay_parity :: proc(t: ^testing.T, label: string, cfg: Config, open_sub: bool) {
	w, h: i32 = 420, 260
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(30, 34, 40, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)

	s_draw: State
	s_dl: State
	open(&s_draw, cfg)
	open(&s_dl, cfg)
	if open_sub {
		s_draw.menu_items = cfg.menu_items
		s_dl.menu_items = cfg.menu_items
		s_draw.highlight = 0
		s_dl.highlight = 0
		_ = open_submenu(&s_draw)
		_ = open_submenu(&s_dl)
	}

	testing.expectf(t, draw(&s_draw, c_draw, cfg, ti, th), "%s: draw succeeds", label)

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expectf(t, record(&s_dl, &list, w, h, cfg, ti, th), "%s: record succeeds", label)
	dmg_store: [16]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)

	testing.expectf(t, slice.equal(px_draw, px_dl), "%s: record+dl.paint is bit-identical to draw", label)

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expectf(t, record(&s_dl, &list, w, h, cfg, ti, th), "%s: record frame 2", label)
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expectf(t, len(canvas.damage_rects(&dmg)) == 0, "%s: unchanged second frame has 0 damage", label)
}

@(test)
test_record_matches_draw_and_zero_damage :: proc(t: ^testing.T) {
	items := [3]string{"Alpha", "Beta", "Gamma"}
	sub_items := [2]Menu_Item{{label = "Sub One", checked = true, checkable = true}, {label = "Sub Two", radio = true, checked = true}}
	rich_items := [4]Menu_Item{
		{label = "More", children = sub_items[:]},
		{separator = true},
		{label = "Save", shortcut = "Ctrl+S", icon_ref = ui.icon_ref_builtin(.Folder)},
		{label = "Delete", danger = true},
	}
	check_overlay_parity(t, "select", Config{kind = .Select, anchor = {20, 20, 120, 28}, items = items[:], selected = 1}, false)
	check_overlay_parity(t, "context-submenu", Config{kind = .Context_Menu, anchor = {20, 20, 0, 0}, menu_items = rich_items[:]}, true)
	check_overlay_parity(t, "popover", Config{kind = .Popover, anchor = {20, 20, 100, 24}, title = "Info", body = "Short body text."}, false)
	check_overlay_parity(t, "popup", Config{kind = .Popup, anchor = {20, 20, 100, 24}, title = "Clear?", body = "Remove all items?", confirm = "Clear"}, false)
}

@(test)
test_select_dropdown_record_parity_and_zero_damage :: proc(t: ^testing.T) {
	w, h: i32 = 320, 200
	px_draw := make([]u32, int(w) * int(h))
	defer delete(px_draw)
	px_dl := make([]u32, int(w) * int(h))
	defer delete(px_dl)
	c_draw := canvas.Canvas{pixels = px_draw, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	c_dl := canvas.Canvas{pixels = px_dl, width = w, height = h, stride = w, clip = {0, 0, w, h}}
	bg := canvas.rgba(30, 34, 40, 255)
	canvas.clear(&c_draw, bg)
	canvas.clear(&c_dl, bg)

	ft := Fake_Text{char_w = 7}
	ti := ui.Text_Iface{ctx = &ft, measure = fake_measure, draw = fake_draw, metrics = fake_metrics}
	th: theme.Theme
	theme.init(&th)
	items := [3]string{"Day", "Week", "Month"}

	dd_draw: Select_Dropdown
	dd_dl: Select_Dropdown
	select_dropdown_open(&dd_draw, {20, 20, 100, 24}, items[:], 1)
	select_dropdown_open(&dd_dl, {20, 20, 100, 24}, items[:], 1)
	testing.expect(t, select_dropdown_draw(&dd_draw, c_draw, ti, th), "select_dropdown_draw succeeds")

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, select_dropdown_record(&dd_dl, &list, w, h, ti, th), "select_dropdown_record succeeds")
	dmg_store: [16]canvas.Rect
	dmg: canvas.Damage
	testing.expect(t, canvas.damage_init(&dmg, dmg_store[:], w, h) == .None, "damage init")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 1")
	testing.expect(t, dl.paint(&list, &c_dl, canvas.damage_rects(&dmg), dl_text_cb, &ti) == .None, "paint frame 1")
	dl.commit(&list)
	testing.expect(t, slice.equal(px_draw, px_dl), "select_dropdown_record matches draw")

	_ = canvas.damage_reset(&dmg)
	dl.begin(&list, w, h)
	dl.clear(&list, bg)
	testing.expect(t, select_dropdown_record(&dd_dl, &list, w, h, ti, th), "select_dropdown_record frame 2")
	testing.expect(t, dl.changed(&list, &dmg) == .None, "changed frame 2")
	testing.expect(t, len(canvas.damage_rects(&dmg)) == 0, "unchanged second frame has 0 damage")
}
