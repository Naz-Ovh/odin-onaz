// Portable arbitrary-content dialog frames for onaz:ui hosts:
// a centred Precision Compact panel with a title bar (optional
// × close button), an optional modal backdrop wash, an
// optional footer with primary/secondary action buttons, and a
// caller-filled content rect between header and footer.
//
// The caller owns the event loop and paints the base UI first
// every frame. While open, forward events to input() before the
// base UI: input() consumes events outside the content rect
// when modal (no click-through), and returns handled=false for
// events inside content so the caller can forward them to an
// inner ui.Context or custom widgets drawn in the rect returned
// by layout()/draw_frame(). Modeless dialogs consume only the
// panel itself; events outside the panel pass through.
//
// Strings in Config are borrowed and must stay valid until the
// next open/layout/draw_frame, exactly as with ui widget calls.
// No OS code, no foreign, no heap allocation: dependencies are
// only onaz:gfx/canvas, onaz:ui and onaz:ui/theme.
package dialog

import "onaz:gfx/canvas"
import ui "onaz:ui"
import "onaz:ui/motion"

// Every size here is in logical px (see Config.scale).

// DEFAULT_WIDTH and DEFAULT_HEIGHT are the panel size used when
// Config.width/height are <= 0 (clamped to the canvas minus the
// edge margin on small canvases).
DEFAULT_WIDTH :: 360
DEFAULT_HEIGHT :: 260

// EDGE_MARGIN is the px kept from the canvas edge when clamping
// the panel (8px, matching overlay).
// Padding inside the border, gaps under the title and above the buttons,
// how much larger the title text is, and the close button inset.
DIALOG_PAD :: 16
TITLE_GAP :: 4
ACTIONS_GAP :: 14
TITLE_GROW :: 2
CLOSE_INSET :: 8

EDGE_MARGIN :: 8

// Config is supplied on open() and on every layout()/draw_frame().
// title is the header text, centred in the title bar;
// show_close draws a compact × button at the header's right
// edge. width/height <= 0 use DEFAULT_WIDTH/DEFAULT_HEIGHT.
// modal paints a backdrop wash and blocks events outside the
// content rect; dismiss_on_backdrop additionally closes on a
// backdrop Pointer_Down. primary_label/secondary_label, when
// non-empty, paint footer buttons at the panel's right inset
// (secondary left of primary); danger_primary paints the
// primary button with the theme danger tokens instead of accent.
// scale is the frame scale in permille; 0 takes the scale of the
// bound context (bind_context), then 1000. Sizes are logical px.
Config :: struct {
	title:               string,
	width:               i32,
	height:              i32,
	modal:               bool,
	dismiss_on_backdrop:  bool,
	show_close:          bool,
	primary_label:       string,
	secondary_label:     string,
	danger_primary:      bool,
	scale:               i32,
}

// Action identifies what closed (or was activated in) a dialog.
Action :: enum {
	None,
	Primary,
	Secondary,
	Close,
	Escape,
	Backdrop,
}

// Result is returned by input(). handled is true when the event
// was consumed by the dialog and must not reach base widgets
// (events inside the content rect return handled=false for the
// caller to forward). closed is true exactly once, on the event
// that closes the dialog, with action naming the cause.
// button/clicks describe the closing press (1 primary, 3 right;
// 0 for keyboard closings with clicks 1) and its click count.
Result :: struct {
	handled: bool,
	closed:  bool,
	action:  Action,
	button:  i32,
	clicks:  i32,
}

@(private)
Target :: enum {
	None,
	Close,
	Primary,
	Secondary,
}

// State is the retained dialog state. The zero value is a valid
// closed state; open() resets it for reuse. cfg is the last
// Config from open/layout/draw_frame (strings borrowed).
State :: struct {
	open_flag:   bool,
	cfg:         Config,
	// scale is the permille scale of the last layout.
	scale:       i32,
	geom_valid:  bool,
	bounds_rect: canvas.Rect,
	header_rect: canvas.Rect,
	content_r:   canvas.Rect,
	footer_rect: canvas.Rect,
	close_r:     canvas.Rect,
	primary_r:   canvas.Rect,
	secondary_r: canvas.Rect,
	has_primary: bool,
	has_secondary: bool,
	ptr_x:       i32,
	ptr_y:       i32,
	ptr_valid:   bool,
	arm:         Target,
	focus:       Target,
	arm_button:  i32,
	arm_clicks:  i32,
	last_ms:     u64,
	last_x:      i32,
	last_y:      i32,
	last_button: i32,
	last_count:  i32,
	last_valid:  bool,
	// Optional ui.Context binding (bind_context): while a
	// modal dialog is open, keyboard focus is trapped inside
	// the bound subtree and restored on close.
	ctx:         ^ui.Context,
	root:        ui.Node_Handle,
	bound:       bool,
	pushed:      bool,
	// Opening transition and the pose of the last record.
	appear:      motion.Appear,
	pose:        motion.Pose,
}

// open resets s for cfg and marks it open. Keyboard focus starts
// on the primary button, else secondary, else the close button.
// A bound modal dialog (see bind_context) pushes its focus
// trap here; re-opening first pops any previous trap.
open :: proc(s: ^State, cfg: Config) {
	if s == nil {
		return
	}
	if s.pushed {
		ui.pop_modal(s.ctx)
	}
	bctx, broot, bbound := s.ctx, s.root, s.bound
	s^ = State{open_flag = true, cfg = cfg}
	s.ctx, s.root, s.bound = bctx, broot, bbound
	s.focus = default_focus(cfg)
	if s.bound && cfg.modal {
		s.pushed = ui.push_modal(s.ctx, s.root)
	}
}

// close dismisses s without a result, popping the focus trap
// (and restoring the pre-dialog focus) when one is active.
// Safe on nil/closed state.
close :: proc(s: ^State) {
	if s == nil {
		return
	}
	if s.pushed {
		ui.pop_modal(s.ctx)
		s.pushed = false
	}
	s.open_flag = false
	s.arm = .None
	s.arm_button = 0
	s.arm_clicks = 0
	s.focus = .None
	s.ptr_valid = false
}

// bind_context ties s to a ui.Context subtree root (typically
// the handle of the container holding the dialog content
// widgets, from ui.handle_of_id). While a modal dialog is
// open, Tab/Shift+Tab in that context cycle only inside the
// subtree; closing the dialog restores the focus saved at
// open. Binding survives open(); rebinding pops any active
// trap first. A stale root simply never pushes (the dialog's
// own footer focus still works). Nil-safe.
bind_context :: proc(s: ^State, ctx: ^ui.Context, root: ui.Node_Handle) {
	if s == nil {
		return
	}
	if s.pushed {
		ui.pop_modal(s.ctx)
		s.pushed = false
	}
	s.ctx, s.root, s.bound = ctx, root, ctx != nil
	if s.bound && s.open_flag && s.cfg.modal {
		s.pushed = ui.push_modal(s.ctx, s.root)
	}
}

// scale_for resolves the permille scale cfg is laid out at.
scale_for :: proc(s: ^State, cfg: Config) -> i32 {
	if cfg.scale > 0 {
		return cfg.scale
	}
	if sc := ui.scale_of(s.ctx); sc > 0 {
		return sc
	}
	return 1000
}

// is_open reports whether s is currently open.
is_open :: proc(s: ^State) -> bool {
	return s != nil && s.open_flag
}

// bounds returns the panel rect from the last layout/draw_frame,
// or the zero rect when closed or not yet laid out.
bounds :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.open_flag || !s.geom_valid {
		return {}
	}
	return s.bounds_rect
}

// content_rect returns the caller-filled content rect from the
// last layout/draw_frame, or the zero rect when closed or not
// yet laid out. Pointer events inside it are not consumed.
content_rect :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.open_flag || !s.geom_valid {
		return {}
	}
	return s.content_r
}

// cursor_kind reports Pointer over the close or footer buttons
// at the last tracked pointer position, Default elsewhere
// (including inside content, where inner widgets decide).
cursor_kind :: proc(s: ^State) -> ui.Cursor_Kind {
	if s == nil || !s.open_flag || !s.ptr_valid || !s.geom_valid {
		return .Default
	}
	if button_at(s, s.ptr_x, s.ptr_y) != .None {
		return .Pointer
	}
	return .Default
}

point_in :: proc(r: canvas.Rect, x: i32, y: i32) -> bool {
	return r.w > 0 && r.h > 0 && x >= r.x && x < r.x + r.w && y >= r.y && y < r.y + r.h
}

target_available :: proc(cfg: Config, t: Target) -> bool {
	switch t {
	case .Close:
		return cfg.show_close
	case .Primary:
		return len(cfg.primary_label) > 0
	case .Secondary:
		return len(cfg.secondary_label) > 0
	case .None:
	}
	return false
}

default_focus :: proc(cfg: Config) -> Target {
	if target_available(cfg, .Primary) {
		return .Primary
	}
	if target_available(cfg, .Secondary) {
		return .Secondary
	}
	if target_available(cfg, .Close) {
		return .Close
	}
	return .None
}

action_of :: proc(t: Target) -> Action {
	switch t {
	case .Primary:
		return .Primary
	case .Secondary:
		return .Secondary
	case .Close:
		return .Close
	case .None:
	}
	return .None
}

// button_at returns the close/footer target under (x,y) in the
// last laid-out geometry, or None.
button_at :: proc(s: ^State, x: i32, y: i32) -> Target {
	if s == nil || !s.geom_valid {
		return .None
	}
	if s.cfg.show_close && point_in(s.close_r, x, y) {
		return .Close
	}
	if s.has_primary && point_in(s.primary_r, x, y) {
		return .Primary
	}
	if s.has_secondary && point_in(s.secondary_r, x, y) {
		return .Secondary
	}
	return .None
}

// finish closes s and builds the one-shot closing result.
finish :: proc(s: ^State, act: Action, button: i32, clicks: i32) -> Result {
	close(s)
	return Result{handled = true, closed = true, action = act, button = button, clicks = clicks}
}

// is_menu_button reports whether a pointer button may arm and
// activate a dialog button (primary 1, right 3).
is_menu_button :: proc(button: i32) -> bool {
	return button == 1 || button == 3
}

// compute_clicks folds a press into the click count, mirroring
// the ui core (ui.within_double_click, default thresholds).
compute_clicks :: proc(s: ^State, e: ui.Pointer_Down) -> i32 {
	clicks: i32 = 1
	if s.last_valid && e.button == s.last_button && !(e.time_ms == 0 && s.last_ms == 0) &&
	   ui.within_double_click(s.last_ms, s.last_x, s.last_y, e.time_ms, e.x, e.y, 0, 0) {
		clicks = s.last_count + 1
	}
	s.last_ms = e.time_ms
	s.last_x, s.last_y = e.x, e.y
	s.last_button = e.button
	s.last_count = clicks
	s.last_valid = true
	return clicks
}

in_content :: proc(s: ^State, x: i32, y: i32) -> bool {
	return s.geom_valid && point_in(s.content_r, x, y)
}

// consumed_outside reports whether a pointer event at (x,y) that
// hit no button is consumed: always inside the panel, and
// everywhere when modal; modeless events outside pass through.
consumed_at :: proc(s: ^State, x: i32, y: i32) -> bool {
	if s.cfg.modal {
		return true
	}
	return s.geom_valid && point_in(s.bounds_rect, x, y)
}

advance_focus :: proc(s: ^State, dir: int) -> bool {
	targets := [3]Target{.Close, .Secondary, .Primary}
	cur := -1
	for i in 0 ..< 3 {
		if targets[i] == s.focus {
			cur = i
		}
	}
	for step in 0 ..< 3 {
		idx := cur + dir * (step + 1)
		idx %%= 3
		if idx < 0 {
			idx += 3
		}
		if target_available(s.cfg, targets[idx]) {
			s.focus = targets[idx]
			return true
		}
	}
	if cur < 0 {
		s.focus = default_focus(s.cfg)
		return s.focus != .None
	}
	return false
}

// input consumes one event while open and mutates s. Escape
// closes with .Escape; backdrop Pointer_Down outside the panel
// closes with .Backdrop when modal && dismiss_on_backdrop; the
// close/footer buttons activate on a matched primary-or-right
// down/up pair on the same target (.Close/.Primary/.Secondary).
// A bound ui.Context (bind_context) traps Tab inside its
// subtree while modal is open. When
// modal every event outside content is consumed; events inside
// content return handled=false so the caller forwards them to
// its inner widgets. Modeless events outside the panel are not
// consumed. Keys other than Escape/Tab/Enter/Space, Text_Input
// and key releases are never consumed (inner-widget input).
// Cancel and window-focus loss only clear the armed press and
// tracked pointer. Returns the closing result exactly once;
// input on a closed state is a no-op. All procs are nil-safe.
input :: proc(s: ^State, ev: ui.Event) -> Result {
	if s == nil || !s.open_flag {
		return {}
	}
	#partial switch e in ev {
	case ui.Pointer_Move:
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
		if in_content(s, e.x, e.y) {
			return {}
		}
		return Result{handled = consumed_at(s, e.x, e.y)}
	case ui.Pointer_Down:
		return input_pointer_down(s, e)
	case ui.Pointer_Up:
		return input_pointer_up(s, e)
	case ui.Pointer_Wheel:
		s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
		if in_content(s, e.x, e.y) {
			return {}
		}
		return Result{handled = consumed_at(s, e.x, e.y)}
	case ui.Key:
		return input_key(s, e)
	case ui.Window_Focus:
		if !e.gained {
			s.arm = .None
			s.ptr_valid = false
		}
		return Result{handled = s.cfg.modal}
	case ui.Cancel:
		s.arm = .None
		s.ptr_valid = false
	case ui.Text_Input:
	}
	return {}
}

input_pointer_down :: proc(s: ^State, e: ui.Pointer_Down) -> Result {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if in_content(s, e.x, e.y) {
		s.arm = .None
		s.arm_button, s.arm_clicks = 0, 0
		return {}
	}
	if !is_menu_button(e.button) {
		return Result{handled = consumed_at(s, e.x, e.y)}
	}
	clicks := compute_clicks(s, e)
	if !s.geom_valid {
		return Result{handled = s.cfg.modal}
	}
	if !point_in(s.bounds_rect, e.x, e.y) {
		if s.cfg.modal && s.cfg.dismiss_on_backdrop {
			return finish(s, .Backdrop, e.button, clicks)
		}
		return Result{handled = s.cfg.modal}
	}
	if tgt := button_at(s, e.x, e.y); tgt != .None {
		s.arm = tgt
		s.arm_button, s.arm_clicks = e.button, clicks
		s.focus = tgt
	} else {
		s.arm = .None
		s.arm_button, s.arm_clicks = 0, 0
	}
	return Result{handled = true}
}

input_pointer_up :: proc(s: ^State, e: ui.Pointer_Up) -> Result {
	s.ptr_x, s.ptr_y, s.ptr_valid = e.x, e.y, true
	if in_content(s, e.x, e.y) {
		s.arm = .None
		s.arm_button, s.arm_clicks = 0, 0
		return {}
	}
	if !is_menu_button(e.button) || s.arm == .None || e.button != s.arm_button {
		return Result{handled = consumed_at(s, e.x, e.y)}
	}
	armed, btn, clicks := s.arm, s.arm_button, s.arm_clicks
	s.arm = .None
	s.arm_button, s.arm_clicks = 0, 0
	if s.geom_valid && button_at(s, e.x, e.y) == armed {
		return finish(s, action_of(armed), btn, clicks)
	}
	return Result{handled = consumed_at(s, e.x, e.y)}
}

input_key :: proc(s: ^State, e: ui.Key) -> Result {
	if !e.down || !(ui.mods_empty(e) || (e.code == .Tab && ui.mods_of(e) == {.Shift})) {
		return {}
	}
	switch e.code {
	case .Escape:
		return finish(s, .Escape, 0, 1)
	case .Tab:
		if advance_focus(s, -1 if .Shift in ui.mods_of(e) else 1) {
			return Result{handled = true}
		}
	case .Enter, .Space:
		if s.focus != .None && target_available(s.cfg, s.focus) {
			return finish(s, action_of(s.focus), 0, 1)
		}
	case .None, .Backspace, .Delete, .Left, .Right, .Up, .Down, .Home, .End, .A, .C, .X, .V, .Unknown, .Insert, .Page_Up, .Page_Down, .Shift, .Ctrl, .Alt, .Meta, .Caps_Lock, .Num_Lock, .Print_Screen, .Scroll_Lock, .Pause, .Menu, .F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12, .B, .D, .E, .F, .G, .H, .I, .J, .K, .L, .M, .N, .O, .P, .Q, .R, .S, .T, .U, .W, .Y, .Z, .Digit_0, .Digit_1, .Digit_2, .Digit_3, .Digit_4, .Digit_5, .Digit_6, .Digit_7, .Digit_8, .Digit_9, .Comma, .Period, .Slash, .Backslash, .Semicolon, .Apostrophe, .Bracket_Left, .Bracket_Right, .Minus, .Equal, .Grave:
	}
	return {}
}
