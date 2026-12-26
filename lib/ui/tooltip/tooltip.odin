// Portable hover/focus tooltips for onaz:ui hosts.
//
// The caller owns the trigger widget and the event loop: arm()
// a State whenever the same anchor+text stays hovered/focused,
// tick() it (or arm a one-shot timer from next_deadline_ms())
// until it becomes visible, then draw() it last every frame
// while visible. Strings and anchors are borrowed and must
// stay valid until the next arm/draw, exactly as with ui
// widget calls. No OS code, no allocation, no dependencies
// beyond onaz:gfx/canvas, onaz:ui types and onaz:ui/theme.
package tooltip

import "onaz:gfx/canvas"
import "onaz:ui/motion"

// Side selects which edge of the anchor the tooltip attaches
// to. Auto prefers Top and falls back to Bottom when the top
// placement would leave the canvas.
Side :: enum {
	Auto,
	Top,
	Bottom,
	Left,
	Right,
}

// Config is supplied on every draw(). text is the tooltip
// body (explicit newlines split lines; other text word-wraps
// to max_width). anchor is the trigger rect in canvas pixels.
// delay_ms and max_width are informational here — timing is
// governed by arm() — except max_width, which caps the panel
// width on this draw (<= 0 uses DEFAULT_MAX_WIDTH). scale is the
// frame scale in permille (ui.scale_of; 0 = 1000). anchor is in
// canvas pixels, every other size in logical px.
Config :: struct {
	text:      string,
	anchor:    canvas.Rect,
	side:      Side,
	delay_ms:  u32,
	max_width: i32,
	scale:     i32,
}

// DEFAULT_DELAY_MS is the hover delay used when arm() (or a
// Config) passes 0.
DEFAULT_DELAY_MS :: 250

// DEFAULT_MAX_WIDTH is the panel width cap used when a
// Config passes max_width <= 0.
DEFAULT_MAX_WIDTH :: 260

// MAX_LINES bounds wrapped tooltip text lines.
MAX_LINES :: 6

GAP :: 4 // between anchor and tooltip panel
TIP_PAD_X :: 8 // inside the border, left and right
TIP_PAD_Y :: 4 // inside the border, above and below
TIP_LINE_H :: 18 // least height of one text line
EDGE_MARGIN :: 8 // kept from the canvas edge when clamping

// State is the retained tooltip state. The zero value is a
// valid hidden state; arm() starts timing and hide() resets
// visibility so the state can be reused.
State :: struct {
	visible:     bool,
	armed:       bool,
	armed_ms:    u64,
	delay_ms:    u32,
	anchor:      canvas.Rect,
	text:        string,
	bounds_rect: canvas.Rect,
	geom_valid:  bool,
	placed_side: Side,
	appear:      motion.Appear,
}

effective_delay :: proc(delay_ms: u32) -> u32 {
	return delay_ms if delay_ms > 0 else DEFAULT_DELAY_MS
}

same_target :: proc(s: ^State, anchor: canvas.Rect, text: string) -> bool {
	return (s.armed || s.visible) && s.anchor == anchor && s.text == text
}

// arm begins or maintains hover/focus timing for anchor+text
// at now_ms. Re-arming the same target keeps the original
// armed_ms (only the delay is refreshed), so hosts may call it
// every frame while hovered; a changed anchor or text resets
// the timer and hides any visible tooltip immediately. An
// empty text disarms and hides. delay_ms == 0 uses
// DEFAULT_DELAY_MS.
arm :: proc(s: ^State, anchor: canvas.Rect, text: string, now_ms: u64, delay_ms: u32 = 0) {
	if s == nil {
		return
	}
	if len(text) == 0 {
		s.armed = false
		s.visible = false
		s.geom_valid = false
		s.bounds_rect = {}
		s.text = ""
		s.anchor = anchor
		s.placed_side = .Auto
		return
	}
	if same_target(s, anchor, text) {
		s.delay_ms = effective_delay(delay_ms)
		return
	}
	s.anchor = anchor
	s.text = text
	s.delay_ms = effective_delay(delay_ms)
	s.armed_ms = now_ms
	s.armed = true
	s.visible = false
	s.geom_valid = false
	s.bounds_rect = {}
	s.placed_side = .Auto
}

// tick promotes an armed tooltip to visible once
// now_ms - armed_ms >= delay. It reports true exactly once,
// on the promoting call. A now_ms earlier than armed_ms
// (clock regression) never promotes, and ticking a hidden,
// disarmed or already-visible state is a no-op.
tick :: proc(s: ^State, now_ms: u64) -> (visible_changed: bool) {
	if s == nil || s.visible || !s.armed {
		return false
	}
	if now_ms < s.armed_ms {
		return false
	}
	if now_ms - s.armed_ms >= u64(s.delay_ms) {
		s.visible = true
		s.armed = false
		s.appear = {}
		return true
	}
	return false
}

// hide dismisses s immediately and disarms any pending timer.
// It reports true only when a visible tooltip was hidden.
hide :: proc(s: ^State) -> (visible_changed: bool) {
	if s == nil {
		return false
	}
	was_visible := s.visible
	s.visible = false
	s.armed = false
	s.geom_valid = false
	s.bounds_rect = {}
	s.placed_side = .Auto
	return was_visible
}

// is_visible reports whether s is currently showing.
is_visible :: proc(s: ^State) -> bool {
	return s != nil && s.visible
}

// next_deadline_ms reports when an armed-but-hidden tooltip
// should become visible, so event-driven hosts can arm a
// one-shot timer from it with zero polling. armed is false
// (deadline 0) when hidden-disarmed or already visible. The
// deadline saturates at max(u64) instead of wrapping.
next_deadline_ms :: proc(s: ^State) -> (deadline_ms: u64, armed: bool) {
	if s == nil || s.visible || !s.armed {
		return 0, false
	}
	deadline := s.armed_ms + u64(s.delay_ms)
	if deadline < s.armed_ms {
		deadline = max(u64)
	}
	return deadline, true
}

// bounds returns the panel rect from the last draw, or the
// zero rect when hidden or not yet drawn.
bounds :: proc(s: ^State) -> canvas.Rect {
	if s == nil || !s.visible || !s.geom_valid {
		return {}
	}
	return s.bounds_rect
}
