// The default style of menus and submenus, shared by the canvas drawing
// and the display-list recording so both make the same pixels.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// MENU_MIN_W is the narrowest menu; a select list follows its button.
MENU_MIN_W :: 180

// menu_inset is the distance from a panel edge to its rows: the
// border and the menu padding.
menu_inset :: proc(sc: i32) -> i32 {
	return spx(sc, ui.MENU_PAD) + spx(sc, ui.BORDER_W)
}

// Menu_Look is the scaled measures and colours of one menu frame.
Menu_Look :: struct {
	inset:       i32,
	row_h:       i32,
	sep_h:       i32,
	pad_h:       i32,
	gap:         i32,
	radius:      i32,
	item_radius: i32,
	style:       ui.Text_Style,
	ascent:      i32,
	line_h:      i32,
	bg:          canvas.Color,
	hover:       canvas.Color,
}

menu_look :: proc(th: theme.Theme, sc: i32, text: ui.Text_Iface) -> (m: Menu_Look) {
	t := th
	m.style = {size_px = spx(sc, th.font_size), weight = ui.BUTTON_WEIGHT}
	m.ascent, m.line_h = metrics_of(text, m.style)
	m.inset = menu_inset(sc)
	m.row_h = max(spx(sc, ui.MENU_ITEM_H), m.line_h)
	m.sep_h = spx(sc, SEPARATOR_HEIGHT)
	m.pad_h = spx(sc, ui.MENU_ITEM_PAD)
	m.gap = spx(sc, max(0, th.gap))
	m.radius = spx(sc, theme.menu_radius_of(&t))
	m.item_radius = spx(sc, theme.item_radius_of(&t))
	m.bg = theme.menu_bg_of(&t)
	m.hover = theme.hover_weak_of(&t)
	return m
}

// row_fill is the fill of one selectable row: pressed beats highlight,
// highlight beats hover, and fills never stack.
row_fill :: proc(m: Menu_Look, th: theme.Theme, highlighted, armed, hovered: bool) -> (canvas.Color, bool) {
	switch {
	case armed:
		return th.pressed, true
	case highlighted:
		return th.selection, true
	case hovered:
		return m.hover, true
	}
	return {}, false
}

// chosen_row is the row a select list shows as its value, else -1.
chosen_row :: proc(s: ^State, cfg: Config) -> int {
	if s.kind == .Select && cfg.selected >= 0 && cfg.selected < s.item_count {
		return cfg.selected
	}
	return -1
}

// menu_row_fill is row idx's fill. In a select list the chosen row
// keeps the selected fill and the keyboard highlight reads as hover.
menu_row_fill :: proc(s: ^State, m: Menu_Look, th: theme.Theme, idx, chosen: int) -> (canvas.Color, bool) {
	armed := s.arm == .Item && s.arm_index == idx
	if chosen < 0 {
		return row_fill(m, th, idx == s.highlight, armed, idx == s.hover_item)
	}
	return row_fill(m, th, idx == chosen, armed, idx == s.highlight || idx == s.hover_item)
}

// chosen_ink is the text colour of a select list's chosen row.
chosen_ink :: proc(it_ink: canvas.Color, th: theme.Theme) -> canvas.Color {
	t := th
	return it_ink if it_ink != th.text else theme.accent_ink_of(&t)
}
