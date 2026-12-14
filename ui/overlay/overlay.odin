// Portable in-window overlay controls (dropdown/select/context
// menus, anchored popovers, centred modal popups) for onaz:ui hosts.
//
// The caller owns the trigger widget, the selected index and the
// event loop: open() a State, forward ui.Events to input() while
// it is open (base widgets receive nothing — no click-through),
// paint the base UI, then draw() the overlay on top every frame.
// Strings in Config are borrowed and must stay valid until the
// next draw, exactly as with ui widget calls. No OS code, no
// allocation, no dependencies beyond onaz:gfx/canvas and onaz:ui.
package overlay

import "onaz:gfx/canvas"
import ui "onaz:ui"

// Kind selects the overlay behaviour and painting.
Kind :: enum {
	Dropdown,
	Select,
	Context_Menu,
	Popover,
	Popup,
}

// Menu_Item is one rich menu row. label is the row text;
// shortcut is an optional right-aligned hint (e.g. "Ctrl+C")
// drawn muted (disabled-toned when disabled); disabled rows are
// painted in the disabled ink, never highlighted/hovered and
// skipped by keyboard navigation; separator rows are compact
// non-focusable divider rows (label/shortcut ignored).
// children (U9) makes the row a submenu parent: non-empty
// children open a nested panel on hover (after the delay, see
// input_tick), arrow-right/Enter, or click, and the row itself
// never activates. checked paints a check mark (checkable) or
// a filled mark (radio); checkable rows toggle checked on
// activation and radio rows check exclusively within their
// group — the overlay mutates checked in the caller's slice, so
// the slice must reference a mutable array the app keeps.
Menu_Item :: struct {
	label:     string,
	shortcut:  string,
	action:    string,
	children:  []Menu_Item,
	checked:   bool,
	checkable: bool,
	radio:     bool,
	group:     int,
	disabled:  bool,
	separator: bool,
	// UIM M4: leading glyph (built-in or app icon; empty = no
	// icon slot) and the red danger ink for destructive rows.
	icon_ref:  ui.Icon_Ref,
	danger:    bool,
}

// Config is supplied on open() and on every draw(). anchor is the
// trigger rect in canvas pixels (dropdown/select/popover align
// to it and flip when the panel would leave the canvas; popup
// ignores it and centres; Context_Menu instead anchors its
// top-left at (anchor.x, anchor.y), the pointer point, and
// flips left/up past the canvas edges). items is the menu list
// for Dropdown/Select (ignored otherwise); when menu_items is
// non-empty it drives the rows for Dropdown/Select/Context_Menu
// instead, with Result.index counting into menu_items.
// selected is the caller's current choice index for Select
// (checkmark + initial highlight) and the initial highlight for
// Dropdown/Context_Menu. title/body are the Popover/Popup
// heading and wrapped body text. confirm labels the accepting
// action ("Dismiss" default for Popover, "OK" default for
// Popup); Popup's other action is "Cancel".
Config :: struct {
	kind:       Kind,
	shortcut_ctx: ^ui.Context,
	shortcut_buf: []u8,
	// scale is the frame scale in permille (1000 = 1x) every
	// panel metric follows, like base widgets: <= 0 falls back
	// to shortcut_ctx's scale, then to 1000. New optional field;
	// existing callers keep the shipped 1x look until they pass
	// their frame scale (ui.scale_of(ctx)).
	scale:      i32,
	anchor:     canvas.Rect,
	items:      []string,
	menu_items: []Menu_Item,
	selected:   int,
	title:      string,
	body:       string,
	confirm:    string,
}

// Result is returned by input(). closed is true exactly once, on
// the event that closes the overlay; accepted marks the
// confirm/activate path (vs Escape, outside click, focus loss,
// Cancel). index is the activated item for Dropdown/Select and
// -1 for Popover/Popup and for every non-closing result.
// button/clicks describe the closing press (1 primary, 3 right;
// 0 for keyboard/focus-loss closings with clicks 1) and its
// click count, so a right-click release selecting a menu item
// is distinguishable from a primary click. For a submenu leaf,
// path[0:path_len] is the full index chain from the root menu
// to the leaf (index == path[path_len-1]); plain menus report
// path_len 1. checked is the item's post-toggle state when a
// checkable/radio item activated, else false.
Result :: struct {
	closed:   bool,
	accepted: bool,
	index:    int,
	button:   i32,
	clicks:   i32,
	path:     [RESULT_PATH_MAX]int,
	path_len: int,
	checked:  bool,
}

// SUBMENU_MAX bounds nested submenu depth beyond the root menu;
// RESULT_PATH_MAX is the matching Result.path capacity.
SUBMENU_MAX :: 3
RESULT_PATH_MAX :: SUBMENU_MAX + 1

// SUBMENU_DELAY_MS is the hover delay before a submenu opens
// (or a sibling hover closes deeper levels), measured on the
// host-supplied clock advanced by input_tick. Diagonal pointer
// travel inside the safe triangle never starts the delay.
SUBMENU_DELAY_MS :: 250

// MAX_VISIBLE_ROWS is the pre-draw fallback window (open()
// seeds visible_n with it until the first draw fits the window
// to the canvas). It does not cap menu height: draw() sizes
// the visible window to the space available on screen, and
// longer lists scroll with the keyboard/pointer highlight
// (see input, paint_menu_scrollbar).
MAX_VISIBLE_ROWS :: 8

// SCROLLBAR_MIN_THUMB is the smallest painted scrollbar thumb
// height (px), matching ui.list.
SCROLLBAR_MIN_THUMB :: 12

// MAX_BODY_LINES bounds wrapped Popover/Popup body text.
MAX_BODY_LINES :: 8

// SEPARATOR_HEIGHT is the compact Menu_Item separator row
// height in px (vs a full text row).
SEPARATOR_HEIGHT :: 9

// SHORTCUT_GAP is the px gap reserved between a Menu_Item label
// and its right-aligned shortcut hint when sizing the menu.
SHORTCUT_GAP :: 12

// MENU_ICON_SIZE is the leading menu glyph box (px); the slot
// reserved menu-wide is size + MENU_ICON_GAP when any row at
// that level carries an icon.
MENU_ICON_SIZE :: 16
MENU_ICON_GAP :: 8

MENU_GAP :: 4 // px between anchor and an anchored panel
ACTION_GAP :: 8 // px between info body text and the action row
EDGE_MARGIN :: 8 // px kept from the canvas edge when clamping

@(private)
Arm :: enum {
	None,
	Item,
	Action,
}

// Sub_Frame is one open submenu level (U9): its items, keyboard
// highlight, scroll window, last-drawn geometry, and press arm.
Sub_Frame :: struct {
	items:      []Menu_Item,
	parent_idx: int, // highlighted index in the parent frame
	highlight:  int,
	hover:      int,
	scroll_off: int,
	visible_n:  int,
	bounds:     canvas.Rect,
	row0:       canvas.Rect,
	geom_valid: bool,
	row_h:      i32,
	sep_h:      i32,
	armed:      bool,
	arm_idx:    int,
	arm_button: i32,
	arm_clicks: i32,
}

// State is the retained overlay state. The zero value is a valid
// closed state; open() resets it for reuse.
State :: struct {
	open:        bool,
	kind:        Kind,
	anchor:      canvas.Rect,
	item_count:  int,
	highlight:   int,
	scroll_off:  int,
	hover_item:  int,
	hover_act:   int,
	focus_act:   int,
	arm:         Arm,
	arm_index:   int,
	arm_button:  i32,
	arm_clicks:  i32,
	last_ms:     u64,
	last_x:      i32,
	last_y:      i32,
	last_button: i32,
	last_count:  i32,
	last_valid:  bool,
	ptr_x:       i32,
	ptr_y:       i32,
	ptr_valid:   bool,
	ptr_prev_x:  i32,
	ptr_prev_y:  i32,
	geom_valid:  bool,
	bounds_rect: canvas.Rect,
	row0:        canvas.Rect,
	visible_n:   int,
	btn0:        canvas.Rect,
	btn1:        canvas.Rect,
	has_btn1:    bool,
	menu_items:  []Menu_Item,
	shortcut_ctx: ^ui.Context,
	shortcut_buf: []u8,
	row_h:       i32,
	sep_h:       i32,
	// scale is the permille frame scale from the last draw
	// (1000 at 1x); geometry helpers read it via spx.
	scale:       i32,
	// Root-menu scrollbar geometry from the last draw (zero
	// when no lane is showing) and drag state.
	sb_lane:      canvas.Rect,
	sb_thumb:     canvas.Rect,
	sb_drag:      bool,
	sb_grab_off:  i32,
	// Submenu stack (U9): subs[sub_depth-1] is deepest open.
	subs:         [SUBMENU_MAX]Sub_Frame,
	sub_depth:    int,
	// Pending hover switch: at pend_depth, item pend_idx (-1 =
	// close deeper levels) takes effect at pend_due.
	pend_valid:   bool,
	pend_depth:   int,
	pend_idx:     int,
	pend_due:     u64,
	last_tick_ms: u64,
}

// open resets s for cfg and marks it open. The initial highlight
// is cfg.selected clamped into range, then moved to the nearest
// selectable row (forward first); it is -1 when no row is
// selectable. For list kinds cfg.menu_items (when non-empty) is
// retained by reference, not copied — like Config strings it
// must stay valid and unchanged until close or the next open.
// Popup focus starts on Cancel, Popover focus on dismiss.
open :: proc(s: ^State, cfg: Config) {
	if s != nil {
		s.shortcut_ctx = cfg.shortcut_ctx
		s.shortcut_buf = cfg.shortcut_buf
	}
	if s == nil {
		return
	}
	s^ = State{
		open = true,
		kind = cfg.kind,
		anchor = cfg.anchor,
		item_count = cfg_item_count(cfg) if is_list_kind(cfg.kind) else len(cfg.items),
		menu_items = cfg.menu_items if is_list_kind(cfg.kind) else nil,
		highlight = -1,
		hover_item = -1,
		hover_act = -1,
		arm_index = -1,
		visible_n = MAX_VISIBLE_ROWS,
	}
	if s.item_count > 0 {
		h := clamp_int(cfg.selected, 0, s.item_count - 1)
		s.highlight = nearest_selectable(s, h)
	}
	ensure_visible(s)
}

// close dismisses s without a result. Safe on nil/closed state.
close :: proc(s: ^State) {
	if s == nil {
		return
	}
	s.open = false
	s.arm = .None
	s.arm_button = 0
	s.arm_clicks = 0
	s.sub_depth = 0
	s.pend_valid = false
}

// is_open reports whether s is currently open.
is_open :: proc(s: ^State) -> bool {
	return s != nil && s.open
}

// bounds returns the panel rect from the last draw, or the zero
// rect when closed or not yet drawn. For Popup this is the
// centred panel, not the full-canvas backdrop.
bounds :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.open || !s.geom_valid {
		return {}
	}
	return s.bounds_rect
}

// cursor_kind reports the pointer intent for the last tracked
// pointer position: Pointer over a menu row or action button,
// Default everywhere else (including closed/not-yet-drawn).
// cursor_kind reports the pointer intent for the last tracked
// pointer position: Pointer over a menu row or action button,
// Default everywhere else (including closed/not-yet-drawn).
cursor_kind :: proc(s: ^State) -> ui.Cursor_Kind {
	if s == nil || !s.open || !s.ptr_valid || !s.geom_valid {
		return .Default
	}
	if is_list_kind(s.kind) {
		for d := s.sub_depth; d >= 0; d -= 1 {
			if frame_item_at(s, d, s.ptr_x, s.ptr_y) >= 0 {
				return .Pointer
			}
		}
		return .Default
	}
	if action_at(s, s.ptr_x, s.ptr_y) >= 0 {
		return .Pointer
	}
	return .Default
}

is_list_kind :: proc(kind: Kind) -> bool {
	return kind == .Dropdown || kind == .Select || kind == .Context_Menu
}

// cfg_item_count is the effective row count: menu_items wins
// over items when non-empty.
cfg_item_count :: proc(cfg: Config) -> int {
	return len(cfg.menu_items) if len(cfg.menu_items) > 0 else len(cfg.items)
}

is_separator_index :: proc(s: ^State, idx: int) -> bool {
	return idx >= 0 && idx < len(s.menu_items) && s.menu_items[idx].separator
}

// item_selectable reports whether idx is an in-range row the
// keyboard/pointer may land on (enabled, not a separator).
item_selectable :: proc(s: ^State, idx: int) -> bool {
	if idx < 0 || idx >= s.item_count {
		return false
	}
	if idx < len(s.menu_items) {
		return !s.menu_items[idx].disabled && !s.menu_items[idx].separator
	}
	return true
}

first_selectable :: proc(s: ^State) -> int {
	for i in 0..<s.item_count {
		if item_selectable(s, i) {
			return i
		}
	}
	return -1
}

last_selectable :: proc(s: ^State) -> int {
	for i := s.item_count - 1; i >= 0; i -= 1 {
		if item_selectable(s, i) {
			return i
		}
	}
	return -1
}

// nearest_selectable_in prefers start, then forward, then back.
nearest_selectable_in :: proc(s: ^State, start: int, lo: int, hi: int) -> int {
	if item_selectable(s, start) && start >= lo && start < hi {
		return start
	}
	for i := max(start, lo); i < hi; i += 1 {
		if item_selectable(s, i) {
			return i
		}
	}
	for i := min(start - 1, hi - 1); i >= lo; i -= 1 {
		if item_selectable(s, i) {
			return i
		}
	}
	return -1
}

nearest_selectable :: proc(s: ^State, start: int) -> int {
	return nearest_selectable_in(s, start, 0, s.item_count)
}

// next_selectable wraps from `from` in dir, skipping ineligible
// rows; -1 when none is selectable.
next_selectable :: proc(s: ^State, from: int, dir: int) -> int {
	if s.item_count <= 0 {
		return -1
	}
	step := 1 if dir >= 0 else -1
	i := from
	for _ in 0..<s.item_count {
		i += step
		if i < 0 {
			i += s.item_count
		}
		if i >= s.item_count {
			i -= s.item_count
		}
		if item_selectable(s, i) {
			return i
		}
	}
	return -1
}

// row_height_at is the drawn height of row idx: compact for
// separators, the normal text row otherwise.
row_height_at :: proc(s: ^State, idx: int) -> i32 {
	if is_separator_index(s, idx) {
		return s.sep_h if s.sep_h > 0 else SEPARATOR_HEIGHT
	}
	return s.row_h if s.row_h > 0 else s.row0.h
}

point_in :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	return r.w > 0 && r.h > 0 && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

clamp_int :: proc(v: int, lo: int, hi: int) -> int {
	if hi < lo {
		return lo
	}
	return min(max(v, lo), hi)
}

// ensure_visible scrolls the window so highlight is visible.
ensure_visible :: proc(s: ^State) {
	if s.highlight < 0 || s.item_count == 0 {
		return
	}
	vis := s.visible_n
	if vis < 1 {
		vis = 1
	}
	if s.highlight < s.scroll_off {
		s.scroll_off = s.highlight
	}
	if s.highlight >= s.scroll_off + vis {
		s.scroll_off = s.highlight - vis + 1
	}
	max_off := s.item_count - vis
	if max_off < 0 {
		max_off = 0
	}
	s.scroll_off = clamp_int(s.scroll_off, 0, max_off)
}

// item_at returns the selectable item index under (x,y) in the
// last drawn geometry, or -1. Disabled rows and separators are
// never returned, so hover/click/cursor ignore them.
item_at :: proc(s: ^State, x: i32, y: i32) -> int {
	if !s.geom_valid || !is_list_kind(s.kind) || s.row0.h <= 0 {
		return -1
	}
	if x < s.row0.x || x >= s.row0.x + s.row0.w {
		return -1
	}
	if y < s.row0.y {
		return -1 // above the first row: truncating division would hit row 0
	}
	cy := s.row0.y
	for row in 0..<s.visible_n {
		idx := s.scroll_off + row
		if idx < 0 || idx >= s.item_count {
			return -1
		}
		rh := row_height_at(s, idx)
		if y >= cy && y < cy + rh {
			return idx if item_selectable(s, idx) else -1
		}
		cy += rh
	}
	return -1
}

// action_at returns 0/1 for the popover/popup action buttons
// under (x,y) in the last drawn geometry, or -1.
action_at :: proc(s: ^State, x: i32, y: i32) -> int {
	if !s.geom_valid || is_list_kind(s.kind) {
		return -1
	}
	if point_in(s.btn0, x, y) {
		return 0
	}
	if s.has_btn1 && point_in(s.btn1, x, y) {
		return 1
	}
	return -1
}

action_count :: proc(s: ^State) -> int {
	return 2 if (s.kind == .Popup && s.has_btn1) else 1
}

advance :: proc(s: ^State, dir: int) {
	if s.sub_depth > 0 {
		advance_frame(s, dir)
		return
	}
	if s.item_count == 0 && is_list_kind(s.kind) {
		return
	}
	if is_list_kind(s.kind) {
		if s.highlight < 0 {
			s.highlight = first_selectable(s) if dir >= 0 else last_selectable(s)
		} else if nxt := next_selectable(s, s.highlight, dir); nxt >= 0 {
			s.highlight = nxt
		} else {
			s.highlight = -1
		}
		ensure_visible(s)
		return
	}
	n := action_count(s)
	s.focus_act = (s.focus_act + dir) %% n
	if s.focus_act < 0 {
		s.focus_act += n
	}
}

no_result :: proc() -> Result {
	return Result{index = -1}
}

// input consumes one event while open and mutates s. Every event
// is consumed (nothing clicks through to base widgets): outside
// Pointer_Down dismisses, matched primary-or-right down/up on
// the same row or button activates, pointer leave (move off-surface then
// Cancel) only disarms and clears hover, Escape and window
// focus loss dismiss unaccepted, Tab/arrows/Home/End
// navigate, Enter/Space activate. Returns the closing result
// exactly once; input on a closed state is a no-op.
input :: proc(s: ^State, ev: ui.Event) -> Result {
	if s == nil || !s.open {
		return Result{index = -1}
	}
	#partial switch e in ev {
	case ui.Pointer_Move:
		input_pointer_move(s, e)
	case ui.Pointer_Down:
		if r, done := input_pointer_down(s, e); done {
			return r
		}
	case ui.Pointer_Up:
		if r, done := input_pointer_up(s, e); done {
			return r
		}
	case ui.Pointer_Wheel:
		input_pointer_wheel(s, e)
	case ui.Key:
		if e.down && (ui.mods_empty(e) || (e.code == .Tab && ui.mods_of(e) == {.Shift})) {
			if r, done := handle_key(s, e); done {
				return r
			}
		}
	case ui.Window_Focus:
		if !e.gained {
			return finish(s, false, -1, 0, 1)
		}
	case ui.Cancel:
		// Host lost-grab/pointer-leave signal (Linux sends
		// Pointer_Move{-100,-100} then Cancel): clear the
		// armed press and hover only — never a dismissal.
		// Escape, window focus loss and outside clicks dismiss.
		s.arm = .None
		s.sb_drag = false
		s.hover_item = -1
		s.hover_act = -1
		s.ptr_valid = false
	case ui.Text_Input:
		// Consumed: overlays take no text.
	}
	return no_result()
}

input_pointer_move :: proc(s: ^State, e: ui.Pointer_Move) {
	if s.ptr_valid {
		s.ptr_prev_x, s.ptr_prev_y = s.ptr_x, s.ptr_y
	} else {
		s.ptr_prev_x, s.ptr_prev_y = e.x, e.y
	}
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if s.sb_drag && is_list_kind(s.kind) {
		scrollbar_drag_to(s, e.y)
		return
	}
	if !is_list_kind(s.kind) {
		s.hover_item = -1
		s.hover_act = action_at(s, e.x, e.y)
		return
	}
	s.hover_act = -1
	for d := s.sub_depth; d >= 0; d -= 1 {
		bounds, gok := frame_bounds(s, d)
		if !gok || !point_in(bounds, e.x, e.y) {
			continue
		}
		idx := frame_item_at(s, d, e.x, e.y)
		if d == s.sub_depth {
			// Deepest open frame: hover highlights immediately.
			if d == 0 {
				s.hover_item = idx
			} else {
				s.subs[d - 1].hover = idx
			}
			if idx >= 0 {
				frame_set_highlight(s, d, idx)
				if frame_has_children(s, d, idx) && !frame_is_open_for(s, d, idx) {
					schedule_switch(s, d, idx) // hover-open after the delay
					return
				}
			}
			s.pend_valid = false
			return
		}
		// An ancestor frame while deeper levels are open:
		// diagonal travel inside the safe triangle is ignored;
		// otherwise highlight and schedule the switch.
		if in_safe_triangle(s, e.x, e.y) {
			return
		}
		if d == 0 {
			s.hover_item = idx
		} else {
			s.subs[d - 1].hover = idx
		}
		if idx >= 0 {
			frame_set_highlight(s, d, idx)
			if frame_has_children(s, d, idx) && !frame_is_open_for(s, d, idx) {
				schedule_switch(s, d, idx)
			} else if !frame_has_children(s, d, idx) {
				schedule_switch(s, d, -1)
			} else {
				s.pend_valid = false
			}
		} else {
			schedule_switch(s, d, -1)
		}
		return
	}
	// Outside every panel.
	s.hover_item = -1
	for k in 0..<s.sub_depth {
		s.subs[k].hover = -1
	}
	if s.sub_depth > 0 && !in_safe_triangle(s, e.x, e.y) {
		schedule_switch(s, 0, -1)
	}
}

input_pointer_down :: proc(s: ^State, e: ui.Pointer_Down) -> (Result, bool) {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if !is_menu_button(e.button) || !s.geom_valid {
		return no_result(), false
	}
	clicks := compute_clicks(s, e)
	if is_list_kind(s.kind) {
		if in_lane, on_thumb := scrollbar_at(s, e.x, e.y); in_lane {
			if on_thumb {
				s.sb_drag = true
				s.sb_grab_off = sat_sub(e.y, s.sb_thumb.y)
			} else {
				dir := -1 if e.y < s.sb_thumb.y else 1
				scroll_window_by(s, dir * max(1, s.visible_n))
			}
			return no_result(), false
		}
		for d := s.sub_depth; d >= 0; d -= 1 {
			bounds, gok := frame_bounds(s, d)
			if !gok || !point_in(bounds, e.x, e.y) {
				continue
			}
			idx := frame_item_at(s, d, e.x, e.y)
			if idx >= 0 && frame_has_children(s, d, idx) {
				// Submenu parent: open on press, never arm.
				clear_frame_arms(s)
				open_submenu_at(s, d, idx)
				return no_result(), false
			}
			if idx >= 0 {
				arm_frame_item(s, d, idx, e.button, clicks)
				frame_set_highlight(s, d, idx)
			} else if d == 0 {
				s.arm = .None // panel but no row: consume, stay open
				s.arm_button, s.arm_clicks = 0, 0
			} else {
				s.subs[d - 1].armed = false
			}
			return no_result(), false
		}
		return finish(s, false, -1, e.button, clicks), true // outside click dismisses
	}
	act := action_at(s, e.x, e.y)
	if act >= 0 {
		s.arm, s.arm_index = .Action, act
		s.arm_button, s.arm_clicks = e.button, clicks
		s.focus_act = act
	} else if point_in(s.bounds_rect, e.x, e.y) {
		s.arm = .None
		s.arm_button, s.arm_clicks = 0, 0
	} else {
		return finish(s, false, -1, e.button, clicks), true
	}
	return no_result(), false
}

// arm_frame_item arms a leaf press in frame depth.
arm_frame_item :: proc(s: ^State, depth: int, idx: int, button: i32, clicks: i32) {
	clear_frame_arms(s)
	if depth <= 0 {
		s.arm, s.arm_index = .Item, idx
		s.arm_button, s.arm_clicks = button, clicks
		return
	}
	f := &s.subs[depth - 1]
	f.armed = true
	f.arm_idx = idx
	f.arm_button = button
	f.arm_clicks = clicks
}

clear_frame_arms :: proc(s: ^State) {
	s.arm = .None
	s.arm_button, s.arm_clicks = 0, 0
	for k in 0..<SUBMENU_MAX {
		s.subs[k].armed = false
	}
}

input_pointer_up :: proc(s: ^State, e: ui.Pointer_Up) -> (Result, bool) {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if s.sb_drag {
		s.sb_drag = false
		return no_result(), false
	}
	if is_list_kind(s.kind) {
		for d := s.sub_depth; d >= 0; d -= 1 {
			armed, aidx, btn, clicks := frame_arm(s, d)
			if !armed {
				continue
			}
			if e.button != btn {
				return no_result(), false // only the matching release activates; arm stays
			}
			clear_frame_arms(s)
			if frame_item_at(s, d, e.x, e.y) == aidx && aidx >= 0 {
				return activate_leaf(s, d, aidx, btn, clicks), true
			}
			return no_result(), false
		}
		return no_result(), false
	}
	if s.arm == .None || e.button != s.arm_button {
		return no_result(), false // only the matching release activates
	}
	if s.arm == .Action {
		act := action_at(s, e.x, e.y)
		armed, btn, clicks := s.arm_index, s.arm_button, s.arm_clicks
		s.arm = .None
		s.arm_button, s.arm_clicks = 0, 0
		if act >= 0 && act == armed {
			return activate_action(s, act, btn, clicks), true
		}
	}
	return no_result(), false
}

// frame_arm reads one frame's press arm.
frame_arm :: proc(s: ^State, depth: int) -> (armed: bool, idx: int, button: i32, clicks: i32) {
	if depth <= 0 {
		if s.arm == .Item {
			return true, s.arm_index, s.arm_button, s.arm_clicks
		}
		return false, -1, 0, 0
	}
	f := &s.subs[depth - 1]
	if f.armed {
		return true, f.arm_idx, f.arm_button, f.arm_clicks
	}
	return false, -1, 0, 0
}

