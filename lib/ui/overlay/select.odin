// Select dropdown (UIM M9): the list half of select_button.
// The app owns the button widget; this wrapper owns the open
// overlay list (Kind.Select), keyboard/pointer navigation and
// the chosen index. Flow: select_button click -> open with the
// button's committed rect as anchor -> forward events to
// select_dropdown_input while open -> draw after the base UI
// every frame. Borrowed items/menu_items must stay valid
// until close, exactly like Config in overlay.odin.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

// Select_Dropdown is the retained select-list state. The zero
// value is a closed list; open resets it for reuse.
Select_Dropdown :: struct {
	ov:           State,
	items:        []string,
	menu_items:   []Menu_Item,
	anchor:       canvas.Rect,
	selected:     int,
	shortcut_ctx: ^ui.Context,
	shortcut_buf: []u8,
	// scale is the frame scale in permille, as in Config.
	scale:        i32,
}

// Select_Choice is select_dropdown_input's return bundle.
// chosen is the picked index (-1 unless accepted); changed is
// true when an accepted pick differs from the open-time
// selection; closed/accepted mirror overlay.Result.
Select_Choice :: struct {
	chosen:   int,
	changed:  bool,
	closed:   bool,
	accepted: bool,
}

// select_anchor returns the committed rect of the widget with
// id (the select_button trigger), for use as the list anchor.
select_anchor :: proc(ctx: ^ui.Context, id: string) -> (canvas.Rect, bool) {
	return ui.node_rect(ctx, ui.handle_of_id(ctx, id))
}

// select_dropdown_open opens the list under anchor with the
// current selection highlighted. menu_items (when non-empty)
// drives the rows instead of items, like Config.
select_dropdown_open :: proc(s: ^Select_Dropdown, anchor: canvas.Rect, items: []string, selected: int, menu_items: []Menu_Item = nil) {
	if s == nil {
		return
	}
	cfg := Config{
		kind = .Select, anchor = anchor, items = items,
		menu_items = menu_items, selected = selected,
		shortcut_ctx = s.shortcut_ctx, shortcut_buf = s.shortcut_buf,
	}
	s.items = items
	s.menu_items = menu_items
	s.anchor = anchor
	s.selected = selected
	open(&s.ov, cfg)
}

// select_dropdown_close dismisses without a choice.
select_dropdown_close :: proc(s: ^Select_Dropdown) {
	if s == nil {
		return
	}
	close(&s.ov)
}

// select_dropdown_is_open reports whether the list is open.
select_dropdown_is_open :: proc(s: ^Select_Dropdown) -> bool {
	return s != nil && is_open(&s.ov)
}

// select_dropdown_selected is the last accepted choice (or the
// open-time selection before any pick).
select_dropdown_selected :: proc(s: ^Select_Dropdown) -> int {
	if s == nil {
		return -1
	}
	return s.selected
}

// select_dropdown_tick advances hover timing (submenu delay);
// call with host milliseconds before input, like input_tick.
select_dropdown_tick :: proc(s: ^Select_Dropdown, now_ms: u64) {
	if s != nil {
		input_tick(&s.ov, now_ms)
	}
}

// select_dropdown_input forwards one event to the list. An
// accepted pick (click, Enter/Space after arrow navigation)
// returns its index in chosen and updates the selection;
// Escape/outside-click/focus-loss close unaccepted.
select_dropdown_input :: proc(s: ^Select_Dropdown, ev: ui.Event) -> Select_Choice {
	out := Select_Choice{chosen = -1}
	if s == nil {
		return out
	}
	res := input(&s.ov, ev)
	if !res.closed {
		return out
	}
	out.closed = true
	out.accepted = res.accepted
	if res.accepted && res.index >= 0 {
		out.chosen = res.index
		out.changed = res.index != s.selected
		s.selected = res.index
	}
	return out
}

// select_dropdown_config rebuilds the per-draw Config.
select_dropdown_config :: proc(s: ^Select_Dropdown) -> Config {
	cfg := Config{
		kind = .Select, anchor = s.anchor, items = s.items,
		menu_items = s.menu_items, selected = s.selected,
		shortcut_ctx = s.shortcut_ctx, shortcut_buf = s.shortcut_buf,
		scale = s.scale,
	}
	return cfg
}

// select_dropdown_draw paints the open list over the base UI.
select_dropdown_draw :: proc(s: ^Select_Dropdown, c: canvas.Canvas, text: ui.Text_Iface, th: theme.Theme) -> bool {
	if s == nil {
		return false
	}
	return draw(&s.ov, c, select_dropdown_config(s), text, th)
}