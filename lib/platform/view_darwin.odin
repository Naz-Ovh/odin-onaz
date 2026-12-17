package platform

import "base:intrinsics"
import "base:runtime"

import cffi "core:c"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AppKit "vendor:darwin/AppKit"

// The OnazDarwinView NSView subclass (<AppKit/NSView.h>,
// <AppKit/NSTextInputClient.h>): drawRect: repaints the
// layer contents the present path installed, mouse/key/
// scroll events translate to contract events exactly like
// the Windows wndproc, and the NSTextInputClient methods
// (insertText:/setMarkedText:/unmarkText and friends) drive
// IME preedit/commit (ime_darwin.odin). The class is
// allocated with objc_allocateClassPair and methods added
// with class_addMethod, the same pattern AppKit_extras
// uses for delegates; per-instance state is the indexed
// ivar (a ^Darwin_View_State holding backend + window slot
// + the Odin context captured at allocation).
//
// Method encodings (the type strings class_addMethod
// expects): void methods "v@:@@..." etc. Rect args use the
// {CGRect={CGPoint=dd}{CGSize=dd}} encoding AppKit_extras
// spells out.

// Darwin_View_State is the indexed ivar of every view
// instance. Written once at allocation; read by every
// method trampoline.
Darwin_View_State :: struct {
	backend: ^Darwin_Backend,
	slot:    int,
	ctx:     runtime.Context,
	a11y_provider: rawptr,
}

// view_state_of extracts the indexed ivar from self.
@(private, require_results)
view_state_of :: proc "contextless" (self: AppKit.id) -> ^Darwin_View_State {
	if self == nil {
		return nil
	}
	return cast(^Darwin_View_State)ObjC.object_getIndexedIvars(self)
}

// a11y_provider_of returns the opaque accessibility
// provider bound to a view (nil when unattached). The
// onaz:platform/a11y package casts it to its bridge type.
@(require_results)
a11y_provider_of :: proc "contextless" (self: AppKit.id) -> rawptr {
	st := view_state_of(self)
	if st == nil {
		return nil
	}
	return st.a11y_provider
}

// a11y_view_state_of exposes the indexed-ivar state for
// the a11y package's IMPs (backend+slot+ctx). Public
// within the platform tree via this proc only.
@(require_results)
a11y_view_state_of :: proc "contextless" (self: AppKit.id) -> ^Darwin_View_State {
	return view_state_of(self)
}

// window_set_a11y_provider binds the opaque accessibility
// provider for one darwin window's view (nil clears).
@(require_results)
window_set_a11y_provider :: proc(p: ^Platform, h: Window_Handle, provider: rawptr) -> Error {
	context = runtime.default_context()
	b, idx, err := lookup_window_darwin(p, h)
	if err != nil {
		return err
	}
	if b.windows[idx].view != nil {
		st := view_state_of(cast(AppKit.id)b.windows[idx].view)
		if st != nil {
			st.a11y_provider = provider
		}
	}
	return nil
}

// a11y_view_window exposes (backend, window slot) lookup
// for the a11y package's IMPs.
@(require_results)
a11y_view_window :: proc "contextless" (self: AppKit.id) -> (state: ^Darwin_View_State, w: ^Darwin_Window, ok: bool) {
	return view_window(self)
}

// darwin_view_class_of returns the registered content-view
// class (for the a11y package to install its IMPs on).
@(require_results)
darwin_view_class_of :: proc(p: ^Platform) -> ObjC.Class {
	b := backend_of_darwin(p)
	if b == nil {
		return nil
	}
	return b.view_class
}

// view_window gets the state plus its Darwin_Window slot.
@(private, require_results)
view_window :: proc "contextless" (self: AppKit.id) -> (state: ^Darwin_View_State, w: ^Darwin_Window, ok: bool) {
	state = view_state_of(self)
	if state == nil || state.backend == nil || state.slot < 0 || state.slot >= DARWIN_MAX_WINDOWS {
		return nil, nil, false
	}
	candidate := &state.backend.windows[state.slot]
	if !candidate.occupied {
		return state, nil, false
	}
	return state, candidate, true
}

// --- trampolines ---------------------------------------------------
// Each is a "c" proc (self, cmd, ...) installed as an IMP.
// They restore the captured Odin context, then run the
// shared translation in darwin_*_impl procs below so the
// logic stays in normal Odin (and testable shape).

draw_rect_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, rect: NS.Rect) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_draw_rect(state.backend, w, self, rect)
}

mouse_down_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, true)
}

mouse_up_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, false)
}

right_mouse_down_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, true)
}

right_mouse_up_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, false)
}

other_mouse_down_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, true)
}

other_mouse_up_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_event(state.backend, w, event, false)
}

mouse_moved_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_moved(state.backend, w, event)
}

mouse_dragged_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_moved(state.backend, w, event)
}

right_mouse_dragged_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_moved(state.backend, w, event)
}

other_mouse_dragged_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_mouse_moved(state.backend, w, event)
}

scroll_wheel_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_scroll_wheel(state.backend, w, event)
}

key_down_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_key_event(state.backend, w, self, event, true)
}

key_up_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_key_event(state.backend, w, self, event, false)
}

mouse_entered_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_pointer_enter(state.backend, w, event)
}

mouse_exited_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, event: ^AppKit.Event) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_pointer_leave(state.backend, w)
}

reset_cursor_rects_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_reset_cursor_rects(state.backend, w, self)
}

accepts_first_responder_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> bool {
	state, _, ok := view_window(self)
	if !ok {
		return false
	}
	context = state.ctx
	return true
}

become_first_responder_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> bool {
	state, w, ok := view_window(self)
	if !ok {
		return false
	}
	context = state.ctx
	darwin_become_first_responder(state.backend, w)
	return true
}

resign_first_responder_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> bool {
	state, w, ok := view_window(self)
	if !ok {
		return false
	}
	context = state.ctx
	darwin_resign_first_responder(state.backend, w)
	return true
}

is_flipped_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) -> bool {
	return true
}

view_did_change_backing_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	sync_on_resize_darwin(state.backend, w)
}

// --- drag and drop (<AppKit/NSDragging.h>) ----------------------

dragging_entered_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, sender: AppKit.id) -> cffi.ulonglong {
	state, w, ok := view_window(self)
	if !ok {
		return 0
	}
	context = state.ctx
	return darwin_dragging_entered(state.backend, w, sender)
}

dragging_exited_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, sender: AppKit.id) {
	state, w, ok := view_window(self)
	if !ok {
		return
	}
	context = state.ctx
	darwin_dragging_exited(state.backend, w)
}

prepare_for_drag_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, sender: AppKit.id) -> bool {
	return true
}

perform_drag_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, sender: AppKit.id) -> bool {
	state, w, ok := view_window(self)
	if !ok {
		return false
	}
	context = state.ctx
	return darwin_perform_drag(state.backend, w, sender)
}

dragging_updated_imp :: proc "c" (self: AppKit.id, cmd: ObjC.SEL, sender: AppKit.id) -> cffi.ulonglong {
	state, w, ok := view_window(self)
	if !ok {
		return 0
	}
	context = state.ctx
	return darwin_dragging_updated(state.backend, w, sender)
}

// --- class registration --------------------------------------------

RECT_ENCODING :: "{CGRect={CGPoint=dd}{CGSize=dd}}"
POINT_ENCODING :: "{CGPoint=dd}"
RANGE_ENCODING :: "{_NSRange=QQ}"

// darwin_register_view_class allocates the NSView subclass
// and installs every IMP. extraBytes reserves the indexed
// ivar for Darwin_View_State.
@(private, require_results)
darwin_register_view_class :: proc(name: cstring) -> ObjC.Class {
	super := intrinsics.objc_find_class("NSView")
	if super == nil {
		return nil
	}
	cls := ObjC.objc_allocateClassPair(super, name, size_of(Darwin_View_State))
	if cls == nil {
		return nil
	}
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("drawRect:"), cast(ObjC.IMP)cast(rawptr)draw_rect_imp, "v@:"+RECT_ENCODING)
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseDown:"), cast(ObjC.IMP)cast(rawptr)mouse_down_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseUp:"), cast(ObjC.IMP)cast(rawptr)mouse_up_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("rightMouseDown:"), cast(ObjC.IMP)cast(rawptr)right_mouse_down_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("rightMouseUp:"), cast(ObjC.IMP)cast(rawptr)right_mouse_up_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("otherMouseDown:"), cast(ObjC.IMP)cast(rawptr)other_mouse_down_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("otherMouseUp:"), cast(ObjC.IMP)cast(rawptr)other_mouse_up_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseMoved:"), cast(ObjC.IMP)cast(rawptr)mouse_moved_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseDragged:"), cast(ObjC.IMP)cast(rawptr)mouse_dragged_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("rightMouseDragged:"), cast(ObjC.IMP)cast(rawptr)right_mouse_dragged_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("otherMouseDragged:"), cast(ObjC.IMP)cast(rawptr)other_mouse_dragged_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("scrollWheel:"), cast(ObjC.IMP)cast(rawptr)scroll_wheel_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("keyDown:"), cast(ObjC.IMP)cast(rawptr)key_down_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("keyUp:"), cast(ObjC.IMP)cast(rawptr)key_up_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseEntered:"), cast(ObjC.IMP)cast(rawptr)mouse_entered_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("mouseExited:"), cast(ObjC.IMP)cast(rawptr)mouse_exited_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("resetCursorRects"), cast(ObjC.IMP)cast(rawptr)reset_cursor_rects_imp, "v@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("acceptsFirstResponder"), cast(ObjC.IMP)cast(rawptr)accepts_first_responder_imp, "B@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("becomeFirstResponder"), cast(ObjC.IMP)cast(rawptr)become_first_responder_imp, "B@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("resignFirstResponder"), cast(ObjC.IMP)cast(rawptr)resign_first_responder_imp, "B@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("isFlipped"), cast(ObjC.IMP)cast(rawptr)is_flipped_imp, "B@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("viewDidChangeBackingProperties"), cast(ObjC.IMP)cast(rawptr)view_did_change_backing_imp, "v@:")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("draggingEntered:"), cast(ObjC.IMP)cast(rawptr)dragging_entered_imp, "Q@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("draggingExited:"), cast(ObjC.IMP)cast(rawptr)dragging_exited_imp, "v@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("prepareForDragOperation:"), cast(ObjC.IMP)cast(rawptr)prepare_for_drag_imp, "B@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("performDragOperation:"), cast(ObjC.IMP)cast(rawptr)perform_drag_imp, "B@:@@")
	_ = ObjC.class_addMethod(cls, intrinsics.objc_find_selector("draggingUpdated:"), cast(ObjC.IMP)cast(rawptr)dragging_updated_imp, "Q@:@@")
	// NSAccessibility IMPs are installed by onaz:platform/a11y
	// at bridge attach time (it owns the bridge type); this
	// class is registered before any bridge exists.
	darwin_register_ime_methods(cls)
	if proto := ObjC.objc_getProtocol("NSTextInputClient"); proto != nil {
		_ = ObjC.class_addProtocol(cls, proto)
	}
	ObjC.objc_registerClassPair(cls)
	return cls
}

// darwin_alloc_view creates one subclass instance sized to
// the window's logical size and stamps its indexed ivar.
@(private, require_results)
darwin_alloc_view :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) -> ^AppKit.View {
	if b.view_class == nil {
		return nil
	}
	inst := ObjC.class_createInstance(b.view_class, size_of(Darwin_View_State))
	if inst == nil {
		return nil
	}
	state := cast(^Darwin_View_State)ObjC.object_getIndexedIvars(inst)
	slot := -1
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		if &b.windows[i] == w {
			slot = i
			break
		}
	}
	state^ = {backend = b, slot = slot, ctx = context}
	view := cast(^AppKit.View)inst
	frame := NS.Rect{{0, 0}, {f64(max(w.logical_w, 1)), f64(max(w.logical_h, 1))}}
	// initWithFrame: via the generated binding.
	view = AppKit.View_initWithFrame(view, frame)
	if view == nil {
		return nil
	}
	return view
}


