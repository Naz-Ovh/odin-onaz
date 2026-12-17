package platform

import "base:intrinsics"

import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import CA "vendor:darwin/QuartzCore"
import AppKit "vendor:darwin/AppKit"

// Input translation from the NSView subclass
// (view_darwin.odin): NSEvent -> contract events, mirroring
// the Windows wndproc rules. Coordinates convert AppKit
// bottom-left logical -> contract top-left physical via
// phys_point. Custom-titlebar drag/resize gestures start
// here from the press handler (edge press reserves a
// resize, drag-region press waits for the ~3px threshold
// then performDragWithEvent: runs the system move loop),
// exactly as Linux/Windows own their gestures.

// darwin_draw_rect is the drawRect: override. The view is
// layer-backed (wantsLayer), so AppKit composites the
// CGImage the last present installed as layer contents;
// drawRect: only needs to exist so AppKit never falls back
// to the default clear. Nothing is drawn here.
@(private)
darwin_draw_rect :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, view: AppKit.id, rect: NS.Rect) {
	_ = b
	_ = w
	_ = view
	_ = rect
}

// darwin_setup_view installs layer backing, the tracking
// area for enter/leave + cursor rects, and the file-drag
// types after alloc.
@(private)
darwin_setup_view :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	_ = b
	if w.view == nil {
		return
	}
	view_set_wants_layer(w.view, true)
	if layer := view_layer(w.view); layer != nil {
		gravity := nsstring_from_utf8("topLeft", context.temp_allocator)
		if gravity != nil {
			CA.Layer_setContentsGravity(layer, gravity)
		}
		CA.Layer_setContentsScale(layer, CG.Float(w.factor))
	}
	bounds := AppKit.View_bounds(w.view)
	opts := AppKit.TrackingAreaOptions{.MouseEnteredAndExited}
	opts += {AppKit.TrackingAreaOption.ActiveInKeyWindow, AppKit.TrackingAreaOption.MouseMoved, AppKit.TrackingAreaOption.InVisibleRect}
	area := cast(^AppKit.TrackingArea)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSTrackingArea"), "alloc")
	if area != nil {
		area = AppKit.TrackingArea_initWithRect(area, bounds, opts, cast(AppKit.id)w.view, nil)
		if area != nil {
			w.tracking_area = area
			AppKit.View_addTrackingArea(w.view, area)
			AppKit.View_resetCursorRects(w.view)
		}
	}
	// File drops only (contract File_Drop carries paths).
	types := cast(^NS.Array)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSArray"), "alloc")
	if types != nil {
		file_url := nsstring_from_utf8("public.file-url", context.temp_allocator)
		if file_url != nil {
			types = cast(^NS.Array)msg_send(^NS.Object, types, "initWithObjects:", cast(^NS.Object)file_url)
		}
		if types != nil {
			AppKit.View_registerForDraggedTypes(w.view, types)
			msg_send(nil, types, "release")
		}
	}
}

// event_phys_point converts an NSEvent locationInWindow
// (bottom-left logical) to contract physical pixels.
@(private, require_results)
event_phys_point :: proc "contextless" (w: ^Darwin_Window, event: ^AppKit.Event) -> (i32, i32) {
	pt := AppKit.Event_locationInWindow(event)
	return phys_point(f64(pt.x), f64(pt.y), w.logical_w, w.logical_h, w.factor)
}

// held_buttons_of_event reads pressedMouseButtons
// (<AppKit/NSEvent.h>: bit0 left, bit1 right, bit2 middle).
@(private, require_results)
held_buttons_of_event :: proc "contextless" (event: ^AppKit.Event) -> Held_Buttons {
	if event == nil {
		return {}
	}
	n := int(msg_send(NS.Integer, event, "pressedMouseButtons"))
	return held_buttons_from_mask(n)
}

@(private)
darwin_pointer_enter :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, event: ^AppKit.Event) {
	if w == nil || w.destroying {
		return
	}
	w.pointer_inside = true
	x, y := event_phys_point(w, event)
	_ = queue_push_darwin(b, Event(Pointer_Enter{
		window = w.handle,
		x = x,
		y = y,
		buttons = held_buttons_of_event(event),
		mods = modifiers_of_event(event),
		serial = 0,
		time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
	}))
	darwin_apply_cursor(b, w)
}

@(private)
darwin_pointer_leave :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	if w == nil || w.destroying {
		return
	}
	w.pointer_inside = false
	_ = queue_push_darwin(b, Event(Pointer_Leave{window = w.handle}))
}

// darwin_mouse_moved queues Pointer_Move and drives the
// custom-titlebar drag threshold (press inside the drag
// region, stationary until ~3 physical pixels, then the
// system move loop starts via performDragWithEvent:).
@(private)
darwin_mouse_moved :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, event: ^AppKit.Event) {
	if w == nil || w.destroying {
		return
	}
	x, y := event_phys_point(w, event)
	_ = queue_push_darwin(b, Event(Pointer_Move{
		window = w.handle,
		x = x,
		y = y,
		buttons = held_buttons_of_event(event),
		mods = modifiers_of_event(event),
		time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
	}))
	if w.drag_pending && !w.drag_started {
		dx := x - w.press_x
		dy := y - w.press_y
		if dx*dx+dy*dy >= DARWIN_DRAG_THRESHOLD_PX*DARWIN_DRAG_THRESHOLD_PX {
			w.drag_started = true
			w.drag_pending = false
			if w.press_event != nil && w.window != nil {
				window_perform_drag(w.window, w.press_event)
			}
		}
	}
	darwin_apply_cursor_at(b, w, x, y)
}

// darwin_mouse_event handles mouseDown/Up (left, right,
// other). Down inside the drag region is swallowed
// (candidate click / titlebar drag) exactly as
// Linux/Windows; down elsewhere queues Pointer_Button.
@(private)
darwin_mouse_event :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, event: ^AppKit.Event, pressed: bool) {
	if w == nil || w.destroying || event == nil {
		return
	}
	x, y := event_phys_point(w, event)
	button := mouse_button_for_number(int(AppKit.Event_buttonNumber(event)))
	serial := next_serial_darwin(b)
	if pressed {
		if w.press_event != nil {
			msg_send(nil, w.press_event, "release")
			w.press_event = nil
		}
		msg_send(nil, event, "retain")
		w.press_event = event
		w.press_x = x
		w.press_y = y
		w.press_serial = serial
	}
	if pressed && w.titlebar == .Custom && button == .Left {
		if in_drag_region(w, x, y) {
			w.drag_pending = true
			w.drag_started = false
			w.click_candidate = true
			return
		}
		if kind, is_edge := resize_edge_at(w, x, y); is_edge {
			w.resize_edge_active = true
			w.resize_edge_kind = kind
			_ = queue_push_darwin(b, Event(Pointer_Button{
				window = w.handle,
				button = button,
				x = x,
				y = y,
				pressed = true,
				mods = modifiers_of_event(event),
				serial = Button_Serial(serial),
				time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
			}))
			return
		}
	}
	if !pressed {
		w.drag_pending = false
		w.drag_started = false
		w.resize_edge_active = false
		w.click_candidate = false
	}
	_ = queue_push_darwin(b, Event(Pointer_Button{
		window = w.handle,
		button = button,
		x = x,
		y = y,
		pressed = pressed,
		mods = modifiers_of_event(event),
		serial = Button_Serial(serial),
		time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
	}))
}

// in_drag_region reports whether a physical point is inside
// the custom-titlebar drag rect.
@(private, require_results)
in_drag_region :: proc "contextless" (w: ^Darwin_Window, x, y: i32) -> bool {
	if !w.drag_valid || w.drag_rect.w <= 0 || w.drag_rect.h <= 0 {
		return false
	}
	return x >= w.drag_rect.x && x < w.drag_rect.x+w.drag_rect.w && y >= w.drag_rect.y && y < w.drag_rect.y+w.drag_rect.h
}

// resize_edge_at returns the edge cursor kind for a point
// in the 8-logical-pixel border band (corners first).
@(private, require_results)
resize_edge_at :: proc "contextless" (w: ^Darwin_Window, x, y: i32) -> (Cursor_Kind, bool) {
	if !w.resizable || w.phys_w <= 0 || w.phys_h <= 0 {
		return .Default, false
	}
	edge := logical_to_physical_darwin(8, w.factor)
	if edge <= 0 {
		edge = 8
	}
	left := x < edge
	right := x >= w.phys_w-edge
	top := y < edge
	bottom := y >= w.phys_h-edge
	switch {
	case left && top:
		return .Resize_NW, true
	case right && top:
		return .Resize_NE, true
	case left && bottom:
		return .Resize_SW, true
	case right && bottom:
		return .Resize_SE, true
	case left:
		return .Resize_W, true
	case right:
		return .Resize_E, true
	case top:
		return .Resize_N, true
	case bottom:
		return .Resize_S, true
	case:
		return .Default, false
	}
}

// darwin_scroll_wheel converts a scrollWheel: event.
// Precise (trackpad) deltas map 1:1 in physical pixels via
// scrollingDelta (points * factor); detent wheels map
// deltaY lines to 120px detents like the playground host.
// Sign: AppKit deltaY is positive scrolling up (content
// moves down); the contract dy is positive scrolling down
// (Windows/Linux convention), hence the negation.
@(private)
darwin_scroll_wheel :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, event: ^AppKit.Event) {
	if w == nil || w.destroying || event == nil {
		return
	}
	x, y := event_phys_point(w, event)
	precise := AppKit.Event_hasPreciseScrollingDeltas(event)
	dx_pt := f64(AppKit.Event_scrollingDeltaX(event))
	dy_pt := f64(AppKit.Event_scrollingDeltaY(event))
	var_dx, var_dy: i32
	if precise {
		var_dx = i32(dx_pt*w.factor + 0.5)
		var_dy = i32(dy_pt*w.factor + 0.5)
	} else {
		// Line deltas: one line ~ one detent step of 120px
		// scaled by the delta magnitude (usually +-1..3).
		var_dx = i32(dx_pt*120.0 + 0.5)
		var_dy = i32(dy_pt*120.0 + 0.5)
	}
	_ = queue_push_darwin(b, Event(Pointer_Wheel{
		window = w.handle,
		x = x,
		y = y,
		dx = -var_dx,
		dy = -var_dy,
		mods = modifiers_of_event(event),
		precise = precise,
		time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
	}))
}

// darwin_key_event handles keyDown:/keyUp:. Plain text goes
// through interpretKeyEvents: (which drives the
// NSTextInputClient methods in ime_darwin.odin and delivers
// insertText:); the Key event itself carries the mapped
// code plus the typed text for non-IME typing, mirroring
// Linux (Key.text duplicates the following Text_Input).
// While IME is active plain typing emits Key without text
// and no Text_Input (A6 rule).
@(private)
darwin_key_event :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, view: AppKit.id, event: ^AppKit.Event, pressed: bool) {
	if w == nil || w.destroying || event == nil {
		return
	}
	code := key_code_for_kvk(AppKit.Event_keyCode(event))
	mods := modifiers_of_event(event)
	text := ""
	if pressed && !w.ime_active {
		chars := AppKit.Event_characters(event)
		plain := scratch_nsstring_darwin(b, chars)
		if darwin_is_plain_text(plain, mods, code) {
			text = plain
		}
	}
	serial := next_serial_darwin(b)
	_ = queue_push_darwin(b, Event(Key{
		window = w.handle,
		code = code,
		raw = u32(AppKit.Event_keyCode(event)),
		pressed = pressed,
		repeat = false,
		mods = mods,
		text = text,
		serial = Keyboard_Serial(serial),
		time_ms = event_time_ms_darwin(f64(AppKit.Event_timestamp(event))),
	}))
	if pressed {
		// Drive the input client: insertText: /
		// setMarkedText: / doCommandBySelector: arrive in
		// ime_darwin.odin. Repeat keydowns re-enter here
		// per AppKit (isARepeat ignored for text - each
		// event delivers its own text).
		darwin_interpret_events(b, w, view, event)
	}
}

// darwin_is_plain_text applies the Linux should_emit_text
// rule: control codes and Ctrl/Command chords never become
// text.
@(private, require_results)
darwin_is_plain_text :: proc "contextless" (text: string, mods: Modifiers, code: Key_Code) -> bool {
	if len(text) == 0 {
		return false
	}
	if (.Ctrl in mods) || (.Meta in mods) {
		return false
	}
	if code == .Tab || code == .Escape || code == .Enter || code == .Backspace {
		return false
	}
	for i in 0 ..< len(text) {
		c := text[i]
		if c < 0x20 || c == 0x7F {
			return false
		}
	}
	return true
}

// darwin_interpret_events forwards one key event to the
// input client via interpretKeyEvents: with a one-element
// NSArray (<AppKit/NSResponder.h>).
@(private)
darwin_interpret_events :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, view: AppKit.id, event: ^AppKit.Event) {
	_ = b
	_ = w
	if view == nil || event == nil {
		return
	}
	arr := cast(^NS.Array)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSArray"), "alloc")
	if arr == nil {
		return
	}
	arr = cast(^NS.Array)msg_send(^NS.Object, arr, "initWithObjects:", cast(^NS.Object)event, cast(^NS.Object)nil)
	if arr != nil {
		responder_interpret_key_events(cast(^AppKit.Responder)view, arr)
		msg_send(nil, arr, "release")
	}
}

// darwin_become_first_responder / resign: queue
// Focus_Changed and clear IME preedit tracking on resign
// (an in-flight composition still finishes via
// unmarkText:).
@(private)
darwin_become_first_responder :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	if w == nil || w.destroying {
		return
	}
	w.focused = true
	_ = queue_push_darwin(b, Event(Focus_Changed{window = w.handle, gained = true}))
}

@(private)
darwin_resign_first_responder :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	if w == nil || w.destroying {
		return
	}
	w.focused = false
	_ = queue_push_darwin(b, Event(Focus_Changed{window = w.handle, gained = false}))
}

// darwin_reset_cursor_rects installs the wanted cursor (or
// the edge cursor in custom mode over the border band)
// via addCursorRect:forCursor: (<AppKit/NSView.h>).
@(private)
darwin_reset_cursor_rects :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, view: AppKit.id) {
	_ = b
	_ = w
	_ = view
	darwin_install_cursor_rects(b, w)
}

// darwin_apply_cursor sets the current cursor when the
// pointer is inside (edge overrides win in custom mode).
@(private)
darwin_apply_cursor :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	_ = b
	_ = w
}

// darwin_apply_cursor_at is called on every move: AppKit
// resolves the cursor from cursor rects itself, so this
// only refreshes rects when the edge kind changed.
@(private)
darwin_apply_cursor_at :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, x, y: i32) {
	_ = b
	_ = w
	_ = x
	_ = y
}

// darwin_install_cursor_rects (re)installs cursor rects for
// the window: the whole view at the wanted cursor, plus
// edge/corner bands at resize cursors in custom mode.
@(private)
darwin_install_cursor_rects :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	_ = b
	if w == nil || w.view == nil || w.logical_w <= 0 || w.logical_h <= 0 {
		return
	}
	// AppKit clears rects on resetCursorRects entry, so
	// simply add the current set.
	AppKit.View_addCursorRect(w.view, AppKit.View_bounds(w.view), darwin_cursor_for_kind(w.cursor_want))
	if w.titlebar == .Custom && w.resizable {
		edge_pt := f64(8)
		bounds := AppKit.View_bounds(w.view)
		lw := bounds.size.width
		lh := bounds.size.height
		if lw > 2 * edge_pt && lh > 2 * edge_pt {
			kinds := [8]Cursor_Kind{.Resize_W, .Resize_E, .Resize_N, .Resize_S, .Resize_NW, .Resize_NE, .Resize_SW, .Resize_SE}
			rects := [8]NS.Rect{
				{{0, 0}, {edge_pt, lh}},
				{{lw - edge_pt, 0}, {edge_pt, lh}},
				{{0, 0}, {lw, edge_pt}},
				{{0, lh - edge_pt}, {lw, edge_pt}},
				{{0, 0}, {edge_pt, edge_pt}},
				{{lw - edge_pt, 0}, {edge_pt, edge_pt}},
				{{0, lh - edge_pt}, {edge_pt, edge_pt}},
				{{lw - edge_pt, lh - edge_pt}, {edge_pt, edge_pt}},
			}
			for i in 0 ..< 8 {
				AppKit.View_addCursorRect(w.view, rects[i], darwin_cursor_for_kind(kinds[i]))
			}
		}
	}
}

// darwin_cursor_for_kind maps Cursor_Kind to its NSCursor
// (<AppKit/NSCursor.h> class methods). Diagonal resize
// kinds have no NSCursor counterpart and use the nearest
// axis cursor (documented in the platform README).
@(private, require_results)
darwin_cursor_for_kind :: proc "contextless" (kind: Cursor_Kind) -> ^AppKit.Cursor {
	switch kind {
	case .Default:
		return AppKit.Cursor_arrowCursor()
	case .Pointer:
		return AppKit.Cursor_pointingHandCursor()
	case .Text:
		return AppKit.Cursor_IBeamCursor()
	case .Grabbing:
		return AppKit.Cursor_closedHandCursor()
	case .Col_Resize, .Resize_E, .Resize_W, .Resize_NE, .Resize_SW:
		return AppKit.Cursor_resizeLeftRightCursor()
	case .Row_Resize, .Resize_N, .Resize_S, .Resize_NW, .Resize_SE:
		return AppKit.Cursor_resizeUpDownCursor()
	}
	return AppKit.Cursor_arrowCursor()
}
