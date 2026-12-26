// Accessors for the default-style tokens: an unset token resolves to the
// closest older one, so a hand-built Theme paints as it always has.
package theme

import "onaz:gfx/canvas"

control_bg_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.control_bg, t.surface)
}

field_bg_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.field_bg, t.surface)
}

hover_weak_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.hover_weak, t.hover)
}

// on_danger_of is the ink on a danger fill; with no fill the surface shows,
// so it is the danger text ink.
on_danger_of :: proc(t: ^Theme) -> canvas.Color {
	text := set_or(t.danger_text, t.text)
	if u32(t.danger_bg) == 0 {
		return text
	}
	return set_or(t.on_danger, text)
}

menu_bg_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.menu_bg, t.surface)
}

dialog_bg_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.dialog_bg, t.surface)
}

tooltip_bg_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.tooltip_bg, t.surface)
}

tooltip_text_of :: proc(t: ^Theme) -> canvas.Color {
	return set_or(t.tooltip_text, t.text)
}

// menu_radius_of is the corner of menus: 3 more than a button's.
menu_radius_of :: proc(t: ^Theme) -> i32 {
	return t.radius + 3 if t.radius > 0 else 0
}

// item_radius_of is the corner of rows inside menus and side lists.
item_radius_of :: proc(t: ^Theme) -> i32 {
	return max(0, t.radius - 2)
}

// dialog_radius_of is the corner of dialogs: 2 more than a card's.
dialog_radius_of :: proc(t: ^Theme) -> i32 {
	l := radius_l_of(t)
	return l + 2 if l > 0 else 0
}
