#+build !js
// UIM overlay tests: menu item leading icons + danger ink
// (M4) and the select dropdown wrapper (M9).
package overlay

import "core:testing"
import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

@(test)
test_uim_menu_item_icon_and_danger :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	fill_all(r, 0xffffffff)
	items := [2]Menu_Item{
		{label = "Delete this download forever", danger = true, icon_ref = ui.icon_ref_builtin(.Trash)},
		{label = "Keep"},
	}
	open(&r.st, Config{kind = .Context_Menu, anchor = {10, 10, 0, 0}, menu_items = items[:]})
	ok := draw_cfg(r, Config{kind = .Context_Menu, anchor = {10, 10, 0, 0}, menu_items = items[:]})
	testing.expect(t, ok, "danger menu draws")
	danger_col := u32(theme.danger_of(&r.th))
	// Danger row label block carries the danger ink.
	row := r.st.row0
	found := false
	for y in row.y..<row.y + row.h {
		for x in row.x + 30..<row.x + 30 + 40 {
			if px_at(r, x, y) == danger_col {
				found = true
			}
		}
	}
	testing.expect(t, found, "danger item paints in danger ink")
	// The icon slot widens the panel vs an icon-less menu.
	plain := rig_make(t)
	defer rig_free(plain)
	fill_all(plain, 0xffffffff)
	plain_items := [2]Menu_Item{{label = "Delete this download forever"}, {label = "Keep"}}
	open(&plain.st, Config{kind = .Context_Menu, anchor = {10, 10, 0, 0}, menu_items = plain_items[:]})
	_ = draw_cfg(plain, Config{kind = .Context_Menu, anchor = {10, 10, 0, 0}, menu_items = plain_items[:]})
	testing.expect(t, r.st.bounds_rect.w > plain.st.bounds_rect.w, "icon slot widens the menu")
	testing.expect(t, r.st.bounds_rect.w - plain.st.bounds_rect.w >= MENU_ICON_SIZE, "icon slot is at least the glyph size")
}

@(test)
test_uim_select_dropdown_choice :: proc(t: ^testing.T) {
	r := rig_make(t)
	defer rig_free(r)
	fill_all(r, 0xffffffff)
	sd: Select_Dropdown
	items := [3]string{"Day", "Week", "Month"}
	select_dropdown_open(&sd, {10, 10, 120, 24}, items[:], 0)
	testing.expect(t, select_dropdown_is_open(&sd), "select list opens")
	ok := select_dropdown_draw(&sd, rig_canvas(r), iface_of(r), r.th)
	testing.expect(t, ok, "select list draws")
	// Keyboard: Down then Enter picks index 1.
	select_dropdown_tick(&sd, 0)
	_ = select_dropdown_input(&sd, ui.Event(ui.Key{code = .Down, down = true}))
	choice := select_dropdown_input(&sd, ui.Event(ui.Key{code = .Enter, down = true}))
	testing.expect(t, choice.closed && choice.accepted, "enter accepts the pick")
	testing.expect(t, choice.chosen == 1 && choice.changed, "down+enter chooses index 1")
	testing.expect(t, select_dropdown_selected(&sd) == 1, "selection updated")
	testing.expect(t, !select_dropdown_is_open(&sd), "list closes after pick")
	// Reopen and dismiss with Escape: no choice, selection kept.
	select_dropdown_open(&sd, {10, 10, 120, 24}, items[:], sd.selected)
	_ = select_dropdown_input(&sd, ui.Event(ui.Key{code = .Down, down = true}))
	choice = select_dropdown_input(&sd, ui.Event(ui.Key{code = .Escape, down = true}))
	testing.expect(t, choice.closed && !choice.accepted && choice.chosen == -1, "escape dismisses without a choice")
	testing.expect(t, select_dropdown_selected(&sd) == 1, "dismissal keeps the selection")
	_ = canvas.Color(0)
}