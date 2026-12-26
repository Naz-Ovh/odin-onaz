// OS-agnostic window and event contract: the types every backend
// implements and every app (and onaz:ui, later) consumes. This file
// is portable: no OS types, no foreign imports, no backend
// selection. The backend procs live in one file per OS inside this
// package (window_linux.odin in A2, window_windows.odin in W1) or,
// until then, in window_stub.odin, which builds on every OS and
// returns Unsupported. Selection is compile-time by file suffix /
// build tag only, never proc-pointer tables.
//
// Ownership: the app creates one Platform with platform_init and
// destroys it with platform_destroy after every window it opened
// is closed. There is no hidden global state, so two Platforms can
// coexist (tests use this) and teardown is deterministic. The
// backend keeps its own state behind Platform.backend (a rawptr
// cast only inside the backend file of this package); the stub
// leaves it nil.
//
// Coordinates: every event coordinate, damage rect, drag/IME rect
// and Pixel_Buffer dimension is in physical (device) pixels, the
// space ui dispatches in. Logical pixels appear only in
// Window_Options, Window_Info and Configure, together with
// scale_permille (1000 = 1x, matching ui/frame.odin), so an app
// allocates its buffer at physical size from the latest Configure.
package platform

import "base:runtime"
import "core:os"

// Error is the shared-nil result union of the window/event procs.
// Frame_Error (frame_buffers.odin) stays separate: backends map it
// to Platform_Error at this boundary.
Error :: union #shared_nil {
	Platform_Error,
	os.Error,
	runtime.Allocator_Error,
}

// Platform_Error is the complete failure vocabulary of the
// window/event contract. Not_Configured means present (or a
// size-dependent call) was attempted before the first Configure
// for that window arrived.
Platform_Error :: enum {
	None,
	Unsupported,
	Bad_Handle,
	Bad_Input,
	Bad_Buffer,
	Bad_Scale,
	Not_Configured,
	Os_Failed,
	Limit_Reached,
}

// Platform is the opaque per-instance backend state. The zero
// value is not usable: obtain one from platform_init.
Platform :: struct {
	allocator: runtime.Allocator,
	backend:   rawptr,
}

// Window_Handle identifies one open window inside one Platform.
// Zero is invalid and rejected by every proc. Encoding:
// generation in the high 16 bits (never 0), slot index + 1 in the
// low 16 bits, so a stale handle from a reused slot never matches
// the slot's current generation.
Window_Handle :: distinct u32

// Serials are distinct types: passing a button serial where an
// enter serial is required is a compile error, not a runtime bug.
// Each is 0 when the OS gave the event no serial.
Enter_Serial :: distinct u32
Button_Serial :: distinct u32
Keyboard_Serial :: distinct u32

// PERMILLE_1X is the scale_permille value of a 1x scale.
PERMILLE_1X :: i32(1000)

// Rect is a physical-pixel rectangle (the canvas.Rect layout, kept
// local so this package imports neither canvas nor ui).
Rect :: struct {
	x, y, w, h: i32,
}

// Pixel_Buffer is one caller-owned premultiplied ARGB buffer in
// physical pixels. stride is in pixels per row, not bytes. The
// caller keeps it valid until window_present returns; the backend
// copies out of it synchronously.
Pixel_Buffer :: struct {
	pixels: []u32,
	width:  i32,
	height: i32,
	stride: i32,
}

// Titlebar selects titlebar negotiation at open.
Titlebar :: enum {
	Custom,
	Native,
}

// Window_Options selects titlebar negotiation, resizability,
// optional desktop application id (Linux Wayland xdg app_id;
// empty uses the backend default "onaz") and logical-pixel size
// limits. The zero value is Custom/resizable with no limits; an
// axis of 0 (or an all-zero max) means unset. Limits are logical pixels.
Window_Options :: struct {
	titlebar:  Titlebar,
	resizable: bool,
	app_id:    string,
	min_w:     i32,
	min_h:     i32,
	max_w:     i32,
	max_h:     i32,
}

// Popup_Anchor names the point on the anchor rect the popup
// attaches to (xdg_positioner anchor values). None uses the
// rect's top-left corner.
Popup_Anchor :: enum {
	None,
	Top,
	Bottom,
	Left,
	Right,
	Top_Left,
	Bottom_Left,
	Top_Right,
	Bottom_Right,
}

// Popup_Gravity names the direction the popup extends from the
// anchor point (xdg_positioner gravity values) and, in the
// client-side placement math, which popup corner/edge sits on
// the anchor point: South puts the popup's top edge on the
// point, South_East its top-left corner, North_West its
// bottom-right corner, and so on. None centres the popup on
// the point.
Popup_Gravity :: enum {
	None,
	North,
	North_East,
	East,
	South_East,
	South,
	South_West,
	West,
	North_West,
}

// Popup_Constraint is one xdg_positioner constraint_adjustment
// bit: Flip_X/Flip_Y mirror the gravity when the popup would
// cross the parent edge; Slide_X/Slide_Y slide the popup
// along the parent edge instead of flipping. (Flip and slide
// on the same axis are mutually exclusive in xdg-shell;
// sending both is a protocol error.)
Popup_Constraint :: enum {
	Flip_X,
	Flip_Y,
	Slide_X,
	Slide_Y,
}

Popup_Constraints :: bit_set[Popup_Constraint; u16]

// Popup_Options describes one window_open_popup call. The zero
// value is a tooltip-style popup anchored at the parent's
// top-left corner with no grab. anchor_rect is in parent
// surface-local logical pixels (the space xdg_positioner
// uses); an empty rect anchors at its x/y point. serial is
// the Button_Serial of the press that opened the popup and is
// required when grab is set (menus dismiss on outside press
// through the compositor grab); grab=false popups (tooltips)
// ignore serial. The popup takes a normal Window_Handle:
// present, info, input events and window_close work on it
// exactly like a toplevel, and a compositor dismissal arrives
// as Close_Request for that handle.
Popup_Options :: struct {
	anchor_rect: Rect,
	anchor:      Popup_Anchor,
	gravity:     Popup_Gravity,
	constraints: Popup_Constraints,
	grab:        bool,
	serial:      Button_Serial,
}

// Window_State bit_set reports compositor window state in
// Configure and Window_Info. Focus is reported separately by
// Focus_Changed and Window_Info.focused.
Window_State :: enum {
	Maximized,
	Minimized,
	Fullscreen,
}

Window_Info :: struct {
	logical_w:      i32,
	logical_h:      i32,
	physical_w:     i32,
	physical_h:     i32,
	scale_permille: i32,
	state:          bit_set[Window_State],
	custom_titlebar: bool,
	focused:        bool,
}

// Modifier is one keyboard modifier bit in Modifiers.
Modifier :: enum {
	Shift,
	Ctrl,
	Alt,
	Meta,
}

Modifiers :: bit_set[Modifier; u8]

// Mouse_Button is the portable pointer button vocabulary.
// Other carries button codes with no portable meaning; raw codes
// are backend-specific and deliberately not exposed.
Mouse_Button :: enum {
	Left,
	Middle,
	Right,
	Back,
	Forward,
	Other,
}

// Held_Button is one held-button bit in Held_Buttons, carried by
// Pointer_Move and Pointer_Enter.
Held_Button :: enum {
	Left,
	Middle,
	Right,
}

Held_Buttons :: bit_set[Held_Button; u8]

// Resize_Edges is the edge set for window_start_resize.
Resize_Edge :: enum {
	Top,
	Bottom,
	Left,
	Right,
}

Resize_Edges :: bit_set[Resize_Edge; u8]

// Key_Code is the portable key vocabulary: a superset of the
// ui.Key_Code subset (ui/dispatch.odin) so plain apps need no
// second mapping. raw in Key keeps the OS keycode available.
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

// Cursor_Kind is the portable cursor shape vocabulary: the
// ui.Cursor_Kind intent kinds plus grabbing and the eight resize
// directions a backend needs for edge hover (the playground host
// maps these to wp_cursor_shape values today).
Cursor_Kind :: enum {
	Default,
	Pointer,
	Text,
	Grabbing,
	Col_Resize,
	Row_Resize,
	Resize_N,
	Resize_S,
	Resize_E,
	Resize_W,
	Resize_NE,
	Resize_NW,
	Resize_SE,
	Resize_SW,
}

// Event is one entry of the batch wait_events returns. The zero
// value is a nil union (no variant): backends never emit it in a
// batch, it is only the empty-slot sentinel for callers.
// Text-bearing variants (Key.text, Text_Input.text,
// Ime_Preedit.text, Ime_Commit.text, File_Drop.paths) are owned by
// the backend and stay valid only until the next wait_events call
// on the same Platform; copy what must outlive the batch. All
// coordinates and sizes are physical pixels except the logical_
// fields of Configure/Scale_Changed. time_ms is a monotonic
// millisecond timestamp from the OS event, for double-click and
// repeat timing in the consumer.
Event :: union {
	Configure,
	Scale_Changed,
	Frame,
	Pointer_Enter,
	Pointer_Leave,
	Pointer_Move,
	Pointer_Button,
	Pointer_Wheel,
	Key,
	Text_Input,
	Ime_Preedit,
	Ime_Commit,
	Focus_Changed,
	Close_Request,
	File_Drop,
	Clipboard_Data,
	Wake,
	External_Ready,
}

Configure :: struct {
	window:         Window_Handle,
	logical_w:      i32,
	logical_h:      i32,
	physical_w:     i32,
	physical_h:     i32,
	scale_permille: i32,
	state:          bit_set[Window_State],
}

// Scale_Changed arrives when the scale changes without a resize
// (a Wayland preferred-scale change can do this); a resize that
// also changes scale arrives as Configure carrying the new scale.
Scale_Changed :: struct {
	window:         Window_Handle,
	logical_w:      i32,
	logical_h:      i32,
	physical_w:     i32,
	physical_h:     i32,
	scale_permille: i32,
}

// Frame is a compositor frame opportunity: the next present is
// paced correctly. Ask for one with window_request_frame; a real
// backend also delivers one after each present. time_ns and
// refresh_ns are monotonic nanoseconds (0 when unavailable).
Frame :: struct {
	window:     Window_Handle,
	time_ms:    u64,
	time_ns:    u64,
	refresh_ns: u64,
}

Pointer_Enter :: struct {
	window:  Window_Handle,
	x, y:    i32,
	buttons: Held_Buttons,
	mods:    Modifiers,
	serial:  Enter_Serial,
	time_ms: u64,
}

Pointer_Leave :: struct {
	window: Window_Handle,
}

Pointer_Move :: struct {
	window:  Window_Handle,
	x, y:    i32,
	buttons: Held_Buttons,
	mods:    Modifiers,
	time_ms: u64,
}

Pointer_Button :: struct {
	window:  Window_Handle,
	button:  Mouse_Button,
	x, y:    i32,
	pressed: bool,
	mods:    Modifiers,
	serial:  Button_Serial,
	time_ms: u64,
}

Pointer_Wheel :: struct {
	window:  Window_Handle,
	x, y:    i32,
	dx, dy:  i32,
	// dx_120/dy_120 are signed 1/120th-detent high-resolution
	// wheel deltas (0 when unset).
	dx_120:  i32,
	dy_120:  i32,
	mods:    Modifiers,
	// precise is true for touchpad pixel deltas and false for
	// wheel detents. dx/dy are physical pixels either way; the
	// detent-to-pixel factor is backend-documented (the
	// playground host uses 120 px per detent).
	precise: bool,
	time_ms: u64,
}

Key :: struct {
	window:  Window_Handle,
	code:    Key_Code,
	raw:     u32,
	pressed: bool,
	repeat:  bool,
	mods:    Modifiers,
	// text is the plain (non-IME) typed text for this press,
	// empty on release and for non-text keys.
	text:   string,
	serial: Keyboard_Serial,
	time_ms: u64,
}

// Text_Input is composed text delivered without IME preedit
// (plain typing). With IME active, text arrives as Ime_Commit.
Text_Input :: struct {
	window: Window_Handle,
	text:   string,
}

// Ime_Preedit is the in-progress IME composition. cursor_begin
// and cursor_end are byte offsets into text (-1/-1 hides the
// caret); backends that give only a caret set begin == end.
Ime_Preedit :: struct {
	window:       Window_Handle,
	text:         string,
	cursor_begin: i32,
	cursor_end:   i32,
}

// Ime_Commit is finished IME text, delivered instead of one
// Text_Input per rune. There is deliberately no
// delete-surrounding-text event: an IME delete request has no
// contract representation, so backends drop it (the Linux
// backend counts dropped deletions for debugging; see
// ime_linux.odin). Apps that need surrounding-text edits must
// treat a following preedit/commit as the new state.
Ime_Commit :: struct {
	window: Window_Handle,
	text:   string,
}

Focus_Changed :: struct {
	window: Window_Handle,
	gained: bool,
}

// Close_Request asks the app to close the window (compositor
// close button, not window_close by the app itself).
Close_Request :: struct {
	window: Window_Handle,
}

// File_Drop is emitted once per completed drag-and-drop onto
// the window, with the dropped file paths already decoded
// from the URI list (non-file schemes are rejected whole).
// There is no dedicated drag-hover event in this contract:
// on Linux, drag enter/motion map to Pointer_Move for the
// target window and drag leave to Pointer_Leave, so a UI can
// highlight the drop target but cannot tell a drag hover
// from a real pointer hover.
File_Drop :: struct {
	window:   Window_Handle,
	x, y:     i32,
	paths:    []string,
}

// Clipboard_Data reports that clipboard data arrived or changed;
// read it with clipboard_get.
Clipboard_Data :: struct {
	window: Window_Handle,
}

// Wake reports a wake() call from another thread (or a task
// publish wired to wake): drain pending app work, then redraw
// if needed. It carries no window.
Wake :: struct {}

// External_Ready reports that a registered external wait
// (external_wait_register: an app fd on Linux, a HANDLE on
// Windows) is readable/signalled. Drain the object; readiness is
// level-triggered and coalesces to one event per object per
// batch. id names the registration, token echoes what
// external_wait_register was given. It carries no window.
External_Ready :: struct {
	id:    External_Wait_Id,
	token: u64,
}

@(private, require_results)
make_window_handle :: proc(generation: u32, slot: u32) -> Window_Handle {
	if generation == 0 || generation > 0xFFFF || slot > 0xFFFE {
		return 0
	}
	return Window_Handle((generation << 16) | (slot + 1))
}

@(private, require_results)
window_handle_generation :: proc(h: Window_Handle) -> u32 {
	return u32(h) >> 16
}

@(private, require_results)
window_handle_slot :: proc(h: Window_Handle) -> (u32, bool) {
	low := u32(h) & 0xFFFF
	if low == 0 {
		return 0, false
	}
	return low - 1, true
}

@(private, require_results)
check_platform :: proc(p: ^Platform) -> Error {
	if p == nil {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

@(private, require_results)
check_window :: proc(p: ^Platform, h: Window_Handle) -> Error {
	if p == nil {
		return Platform_Error.Bad_Input
	}
	if h == 0 {
		return Platform_Error.Bad_Handle
	}
	return Platform_Error.None
}

@(private, require_results)
check_logical_size :: proc(w: i32, h: i32) -> Error {
	if w <= 0 || h <= 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

@(private, require_results)
check_size_limit :: proc(w: i32, h: i32) -> Error {
	if w < 0 || h < 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

@(private, require_results)
check_options :: proc(opts: Window_Options) -> Error {
	if opts.min_w < 0 || opts.min_h < 0 || opts.max_w < 0 || opts.max_h < 0 {
		return Platform_Error.Bad_Input
	}
	if opts.max_w > 0 && opts.min_w > opts.max_w {
		return Platform_Error.Bad_Input
	}
	if opts.max_h > 0 && opts.min_h > opts.max_h {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

@(private, require_results)
check_rect :: proc(r: Rect) -> Error {
	if r.w < 0 || r.h < 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

// check_pixel_buffer validates a present buffer with checked
// arithmetic: computing stride*height in i64 before narrowing
// keeps a hostile or buggy size from wrapping into a short read.
@(private, require_results)
check_popup_options :: proc(opts: Popup_Options) -> Error {
	if err := check_rect(opts.anchor_rect); err != nil {
		return err
	}
	if opts.grab && opts.serial == 0 {
		return Platform_Error.Bad_Input
	}
	return Platform_Error.None
}

@(private, require_results)
check_pixel_buffer :: proc(buf: Pixel_Buffer) -> Error {
	if buf.width <= 0 || buf.height <= 0 || buf.stride < buf.width {
		return Platform_Error.Bad_Buffer
	}
	if i64(buf.stride) * i64(buf.height) > i64(len(buf.pixels)) {
		return Platform_Error.Bad_Buffer
	}
	return Platform_Error.None
}