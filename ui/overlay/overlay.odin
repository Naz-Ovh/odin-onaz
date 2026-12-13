// Portable in-window overlay controls (dropdown/select menus,
// anchored popovers, centred modal popups) for onaz:ui hosts.
//
// The caller owns the trigger widget, the selected index and the
// event loop: open() a State, forward ui.Events to input() while
// it is open (base widgets receive nothing — no click-through),
// paint the base UI, then draw() the overlay on top every frame.
// Strings in Config are borrowed and must stay valid until the
// next draw, exactly as with ui widget calls. No OS code, no
// allocation, no dependencies beyond onaz:canvas and onaz:ui.
package overlay

import "onaz:canvas"
import ui "onaz:ui"

// Kind selects the overlay behaviour and painting.
Kind :: enum {
	Dropdown,
	Select,
	Popover,
	Popup,
}

// Config is supplied on open() and on every draw(). anchor is the
// trigger rect in canvas pixels (dropdown/select/popover align
// to it and flip when the panel would leave the canvas; popup
// ignores it and centres). items is the menu list for
// Dropdown/Select (ignored otherwise). selected is the caller's
// current choice index for Select (checkmark + initial
// highlight) and the initial highlight for Dropdown. title/body
// are the Popover/Popup heading and wrapped body text. confirm
// labels the accepting action ("Dismiss" default for Popover,
// "OK" default for Popup); Popup's other action is "Cancel".
Config :: struct {
	kind:     Kind,
	anchor:   canvas.Rect,
	items:    []string,
	selected: int,
	title:    string,
	body:     string,
	confirm:  string,
}

// Result is returned by input(). closed is true exactly once, on
// the event that closes the overlay; accepted marks the
// confirm/activate path (vs Escape, outside click, focus loss,
// Cancel). index is the activated item for Dropdown/Select and
// -1 for Popover/Popup and for every non-closing result.
Result :: struct {
	closed:   bool,
	accepted: bool,
	index:    int,
}

// MAX_VISIBLE_ROWS bounds menu height; longer lists scroll with
// the keyboard/pointer highlight (see input).
MAX_VISIBLE_ROWS :: 8

// MAX_BODY_LINES bounds wrapped Popover/Popup body text.
MAX_BODY_LINES :: 8

MENU_GAP :: 4 // px between anchor and an anchored panel
ACTION_GAP :: 8 // px between info body text and the action row
EDGE_MARGIN :: 8 // px kept from the canvas edge when clamping

@(private)
Arm :: enum {
	None,
	Item,
	Action,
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
	ptr_x:       i32,
	ptr_y:       i32,
	ptr_valid:   bool,
	geom_valid:  bool,
	bounds_rect: canvas.Rect,
	row0:        canvas.Rect,
	visible_n:   int,
	btn0:        canvas.Rect,
	btn1:        canvas.Rect,
	has_btn1:    bool,
}

// open resets s for cfg and marks it open. The initial highlight
// is cfg.selected clamped into range (0 when items exist and
// selected is out of range). Popup focus starts on Cancel,
// Popover focus on its dismiss action.
open :: proc(s: ^State, cfg: Config) {
	if s == nil {
		return
	}
	s^ = State{
		open = true,
		kind = cfg.kind,
		anchor = cfg.anchor,
		item_count = len(cfg.items),
		highlight = -1,
		hover_item = -1,
		hover_act = -1,
		arm_index = -1,
		visible_n = MAX_VISIBLE_ROWS,
	}
	if s.item_count > 0 {
		h := cfg.selected
		if h < 0 {
			h = 0
		}
		if h > s.item_count - 1 {
			h = s.item_count - 1
		}
		s.highlight = h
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
cursor_kind :: proc(s: ^State) -> ui.Cursor_Kind {
	if s == nil || !s.open || !s.ptr_valid || !s.geom_valid {
		return .Default
	}
	if is_list_kind(s.kind) {
		if item_at(s, s.ptr_x, s.ptr_y) >= 0 {
			return .Pointer
		}
		return .Default
	}
	if action_at(s, s.ptr_x, s.ptr_y) >= 0 {
		return .Pointer
	}
	return .Default
}

is_list_kind :: proc(kind: Kind) -> bool {
	return kind == .Dropdown || kind == .Select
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

// item_at returns the item index under (x,y) in the last drawn
// geometry, or -1.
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
	row := int((i64(y) - i64(s.row0.y)) / i64(s.row0.h))
	if row < 0 || row >= s.visible_n {
		return -1
	}
	idx := s.scroll_off + row
	if idx < 0 || idx >= s.item_count {
		return -1
	}
	return idx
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

// finish closes s and builds the one-shot closing result.
finish :: proc(s: ^State, accepted: bool, index: int) -> Result {
	s.open = false
	s.arm = .None
	return Result{closed = true, accepted = accepted, index = index}
}

activate_action :: proc(s: ^State, act: int) -> Result {
	// Popover action 0 is its dismiss action (accepted); Popup
	// action 0 is Cancel, action 1 is Confirm.
	if s.kind == .Popup && act == 0 {
		return finish(s, false, -1)
	}
	return finish(s, true, -1)
}

advance :: proc(s: ^State, dir: int) {
	if s.item_count == 0 && is_list_kind(s.kind) {
		return
	}
	if is_list_kind(s.kind) {
		if s.highlight < 0 {
			s.highlight = 0
		} else {
			s.highlight = (s.highlight + dir) %% s.item_count
			if s.highlight < 0 {
				s.highlight += s.item_count
			}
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
// Pointer_Down dismisses, matched primary down/up on the same
// row or button activates, pointer leave (move off-surface then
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
		if e.down && !e.ctrl && !e.alt {
			if r, done := handle_key(s, e); done {
				return r
			}
		}
	case ui.Window_Focus:
		if !e.gained {
			return finish(s, false, -1)
		}
	case ui.Cancel:
		// Host lost-grab/pointer-leave signal (Linux sends
		// Pointer_Move{-100,-100} then Cancel): clear the
		// armed press and hover only — never a dismissal.
		// Escape, window focus loss and outside clicks dismiss.
		s.arm = .None
		s.hover_item = -1
		s.hover_act = -1
		s.ptr_valid = false
	case ui.Text_Input:
		// Consumed: overlays take no text.
	}
	return no_result()
}

input_pointer_move :: proc(s: ^State, e: ui.Pointer_Move) {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	s.hover_item = item_at(s, e.x, e.y)
	if s.hover_item >= 0 {
		s.highlight = s.hover_item
		ensure_visible(s)
	}
	s.hover_act = action_at(s, e.x, e.y)
}

input_pointer_down :: proc(s: ^State, e: ui.Pointer_Down) -> (Result, bool) {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if e.button != 1 || !s.geom_valid {
		return no_result(), false
	}
	if is_list_kind(s.kind) {
		idx := item_at(s, e.x, e.y)
		if idx >= 0 {
			s.arm, s.arm_index = .Item, idx
			s.highlight = idx
			ensure_visible(s)
		} else if point_in(s.bounds_rect, e.x, e.y) {
			s.arm = .None // panel but no row: consume, stay open
		} else {
			return finish(s, false, -1), true // outside click dismisses
		}
	} else {
		act := action_at(s, e.x, e.y)
		if act >= 0 {
			s.arm, s.arm_index = .Action, act
			s.focus_act = act
		} else if point_in(s.bounds_rect, e.x, e.y) {
			s.arm = .None
		} else {
			return finish(s, false, -1), true
		}
	}
	return no_result(), false
}

input_pointer_up :: proc(s: ^State, e: ui.Pointer_Up) -> (Result, bool) {
	if e.button != 1 {
		return no_result(), false // only the matching primary release activates
	}
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if s.arm == .Item {
		idx := item_at(s, e.x, e.y)
		armed := s.arm_index
		s.arm = .None
		if idx >= 0 && idx == armed {
			return finish(s, true, idx), true
		}
	} else if s.arm == .Action {
		act := action_at(s, e.x, e.y)
		armed := s.arm_index
		s.arm = .None
		if act >= 0 && act == armed {
			return activate_action(s, act), true
		}
	}
	return no_result(), false
}

input_pointer_wheel :: proc(s: ^State, e: ui.Pointer_Wheel) {
	if !is_list_kind(s.kind) || s.item_count == 0 {
		return
	}
	steps := int(e.dy) / 60
	if e.dy > 0 && steps < 1 {
		steps = 1
	}
	if e.dy < 0 && steps > -1 {
		steps = -1
	}
	vis := max(1, s.visible_n)
	s.scroll_off = clamp_int(s.scroll_off + steps, 0, max(0, s.item_count - vis))
	if s.highlight >= 0 {
		if s.highlight < s.scroll_off {
			s.highlight = s.scroll_off
		}
		if s.highlight >= s.scroll_off + vis {
			s.highlight = s.scroll_off + vis - 1
		}
	}
}

handle_key :: proc(s: ^State, e: ui.Key) -> (Result, bool) {
	switch e.code {
	case .Escape:
		return finish(s, false, -1), true
	case .Tab:
		advance(s, -1 if e.shift else 1)
	case .Down:
		advance(s, 1)
	case .Up:
		advance(s, -1)
	case .Home:
		if is_list_kind(s.kind) {
			if s.item_count > 0 {
				s.highlight = 0
				ensure_visible(s)
			}
		} else {
			s.focus_act = 0
		}
	case .End:
		if is_list_kind(s.kind) {
			if s.item_count > 0 {
				s.highlight = s.item_count - 1
				ensure_visible(s)
			}
		} else {
			s.focus_act = action_count(s) - 1
		}
	case .Left:
		if !is_list_kind(s.kind) {
			s.focus_act = 0
		}
	case .Right:
		if !is_list_kind(s.kind) {
			s.focus_act = action_count(s) - 1
		}
	case .Enter, .Space:
		if is_list_kind(s.kind) {
			if s.highlight >= 0 && s.highlight < s.item_count {
				return finish(s, true, s.highlight), true
			}
		} else {
			return activate_action(s, s.focus_act), true
		}
	case .None, .Backspace, .Delete:
	}
	return no_result(), false
}