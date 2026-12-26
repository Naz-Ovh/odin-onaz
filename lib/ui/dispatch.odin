// Input events, hit-testing, capture, keyboard and text editing.
// Dispatch runs against committed rects before frame_begin (section 5).
package ui


// Pointer_Move carries device-pixel position and held buttons mask.
Pointer_Move :: struct {
	x, y, buttons: i32,
}

// Pointer_Down starts a capture on the hit node. time_ms is a
// host-supplied monotonic timestamp in milliseconds (0 = the
// host passes no timestamps; double-click counting then never
// triggers). button is the host button code (1 = primary,
// 3 = right on the Linux host; see playground/host). mods
// carries the host modifier state at press (Ctrl/Shift drive
// list/table multi-select; see list_table.odin).
Pointer_Down :: struct {
	x, y:    i32,
	button:  i32,
	serial:  u32,
	time_ms: u64,
	mods:    Modifiers,
}

// Pointer_Up ends a capture; inside the pressed node, released
// with the same button that pressed it, it activates.
Pointer_Up :: struct {
	x, y:    i32,
	button:  i32,
	serial:  u32,
	time_ms: u64,
	mods:    Modifiers,
}

// Default double-click thresholds (Config overrides them):
// a repeat press within 400 ms and 4 device px of the previous
// press on the same node with the same button counts up.
DEFAULT_DOUBLE_CLICK_MS :: 400
DEFAULT_DOUBLE_CLICK_DIST :: 4

within_double_click :: proc(prev_ms: u64, prev_x: i32, prev_y: i32, time_ms: u64, x: i32, y: i32, ms_limit: i32, dist_limit: i32) -> bool {
	ms := ms_limit if ms_limit > 0 else DEFAULT_DOUBLE_CLICK_MS
	dist := dist_limit if dist_limit > 0 else DEFAULT_DOUBLE_CLICK_DIST
	if time_ms < prev_ms || time_ms - prev_ms > u64(ms) {
		return false
	}
	dx := i64(x) - i64(prev_x)
	dy := i64(y) - i64(prev_y)
	d := i64(dist)
	return dx * dx + dy * dy <= d * d
}

// Pointer_Wheel deltas are logical pixels (host-scaled). dx_120/dy_120
// carry optional signed 1/120th-detent high-res wheel deltas. precise
// is true for 1:1 touchpad deltas (bypass ease-out smoothing). mods
// carries the host modifier state for this wheel event
// (Shift+wheel scrolls horizontally; see on_pointer_wheel).
Pointer_Wheel :: struct {
	x, y:    i32,
	dx:      i32,
	dy:      i32,
	dx_120:  i32,
	dy_120:  i32,
	precise: bool,
	mods:    Modifiers,
}

// Modifier is one keyboard modifier bit in Modifiers.
Modifier :: enum {
	Shift,
	Ctrl,
	Alt,
	Meta,
}

Modifiers :: bit_set[Modifier; u8]

// Key_Code is the core's portable key vocabulary. It mirrors
// onaz:platform's Key_Code name-for-name and in the same order
// (letters, digits, F1-F12, punctuation, modifiers) so a host
// converts by name; ui never imports platform. Unknown catches
// keys with no portable meaning (hosts map to it, never drop).
Key_Code :: enum {
	None,
	Unknown,
	Escape,
	Enter,
	Space,
	Tab,
	Backspace,
	Delete,
	Insert,
	Home,
	End,
	Page_Up,
	Page_Down,
	Left,
	Right,
	Up,
	Down,
	Shift,
	Ctrl,
	Alt,
	Meta,
	Caps_Lock,
	Num_Lock,
	Print_Screen,
	Scroll_Lock,
	Pause,
	Menu,
	F1,
	F2,
	F3,
	F4,
	F5,
	F6,
	F7,
	F8,
	F9,
	F10,
	F11,
	F12,
	A,
	B,
	C,
	D,
	E,
	F,
	G,
	H,
	I,
	J,
	K,
	L,
	M,
	N,
	O,
	P,
	Q,
	R,
	S,
	T,
	U,
	V,
	W,
	X,
	Y,
	Z,
	Digit_0,
	Digit_1,
	Digit_2,
	Digit_3,
	Digit_4,
	Digit_5,
	Digit_6,
	Digit_7,
	Digit_8,
	Digit_9,
	Comma,
	Period,
	Slash,
	Backslash,
	Semicolon,
	Apostrophe,
	Bracket_Left,
	Bracket_Right,
	Minus,
	Equal,
	Grave,
}

// Key is one key press or release (host-mapped). shift/ctrl/alt
// stay for existing callers; meta and the portable mods set are
// the U1 additions. Hosts should fill mods; mods_of unions both
// spellings so either one alone behaves identically.
Key :: struct {
	code:  Key_Code,
	down:  bool,
	shift: bool,
	ctrl:  bool,
	alt:   bool,
	meta:  bool,
	mods:  Modifiers,
}

// Text_Input carries composed bytes valid for this dispatch call.
Text_Input :: struct {
	bytes: []u8,
}

// Ime_Preedit is one typing-method composition update (U4),
// mirroring onaz:platform.Ime_Preedit: text is the in-progress
// composition valid for this dispatch call, cursor_begin/
// cursor_end are byte offsets into text (-1/-1, or empty text,
// cancels the composition). Hosts copy platform events into
// this shape exactly like Text_Input bytes.
Ime_Preedit :: struct {
	bytes:        []u8,
	cursor_begin: i32,
	cursor_end:   i32,
}

// Ime_Commit is finished IME text (U4), mirroring
// onaz:platform.Ime_Commit: the widget inserts it at the
// caret (replacing any active preedit/selection) and the
// composition ends.
Ime_Commit :: struct {
	bytes: []u8,
}

// Ime_Cancel drops the active composition without inserting.
Ime_Cancel :: struct {}

// Window_Focus reports OS window focus gain/loss.
Window_Focus :: struct {
	gained: bool,
}

// Cancel reports a lost grab/leave from the host.
Cancel :: struct {}

// Drop_Hover reports a host drag hovering at device px.
Drop_Hover :: struct {
	x, y: i32,
}

// Drop_Leave reports the host drag leaving the surface.
Drop_Leave :: struct {}

// File_Drop delivers a dropped file path at device px.
File_Drop :: struct {
	x, y: i32,
	path: string,
}

// Event is one portable input batch entry.
Event :: union {
	Pointer_Move,
	Pointer_Down,
	Pointer_Up,
	Pointer_Wheel,
	Key,
	Text_Input,
	Ime_Preedit,
	Ime_Commit,
	Ime_Cancel,
	Window_Focus,
	Cancel,
	Drop_Hover,
	Drop_Leave,
	File_Drop,
}

