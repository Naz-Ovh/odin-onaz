package platform

import "base:intrinsics"

import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"

// Per-window NSWindowDelegate (vendor:darwin/AppKit's
// WindowDelegateTemplate + window_delegate_register_and_alloc).
// The template procs receive only the notification/window,
// so each window gets its own delegate instance whose
// template closures capture (backend, slot) through the
// template's stored user data... the generated helper
// stores only the template + context in indexed ivars, so
// per-window identity comes from the window pointer in the
// callback (window_from_ns). The delegate class is
// registered once per process under a unique name; later
// windows reuse it (objc_allocateClassPair returns nil for
// a duplicate name, and the helper returns nil then - so
// we register our own thin subclass instead, below).

// darwin_install_delegate creates and installs the window
// delegate. Returns false on failure (window_open cleans
// up). The delegate object's indexed ivars hold a
// ^Darwin_Delegate_State? The generated helper's internal
// struct is private, so instead we allocate a plain
// delegate via the helper with a process-unique class name
// per window (slot-derived) - registration is cheap and
// bounded by DARWIN_MAX_WINDOWS live windows; closed
// slots reuse their name only after dispose (the helper
// cannot dispose, so names incorporate the generation).
@(private, require_results)
darwin_install_delegate :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) -> bool {
	if w.window == nil {
		return false
	}
	slot := -1
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		if &b.windows[i] == w {
			slot = i
			break
		}
	}
	if slot < 0 {
		return false
	}
	name := darwin_delegate_class_name(b, slot)
	template := AppKit.WindowDelegateTemplate{
		windowShouldClose = darwin_window_should_close,
		windowDidResize = darwin_window_did_resize,
		windowDidBecomeKey = darwin_window_did_become_key,
		windowDidResignKey = darwin_window_did_resign_key,
		windowDidMiniaturize = darwin_window_did_miniaturize,
		windowDidDeminiaturize = darwin_window_did_deminiaturize,
		windowDidEnterFullScreen = darwin_window_did_enter_fullscreen,
		windowDidExitFullScreen = darwin_window_did_exit_fullscreen,
		windowDidChangeBackingProperties = darwin_window_did_change_backing,
	}
	// The template procs are plain Odin procs (not "c"):
	// the generated trampolines restore the captured
	// context and call them. Backend+slot travel through
	// the window pointer lookup instead of closure state.
	del := AppKit.window_delegate_register_and_alloc(template, name, context)
	if del == nil {
		// Class name already taken by a previous window in
		// this slot generation: fall back to a fresh name.
		name2 := darwin_delegate_class_name(b, slot + 100)
		del = AppKit.window_delegate_register_and_alloc(template, name2, context)
		if del == nil {
			return false
		}
	}
	w.delegate = del
	AppKit.Window_setDelegate(w.window, del)
	return true
}

// darwin_delegate_class_name formats
// "OnazDarwinWinDel.<slot>.<generation-ish seed>".
@(private, require_results)
darwin_delegate_class_name :: proc (b: ^Darwin_Backend, slot: int) -> string {
	// The helper clones the name to a cstring at
	// registration; return a temp string. Written into a
	// small static-ish buffer on the backend would race
	// across windows, so build into temp memory via the
	// caller's allocator by using a fixed-size stack copy
	// returned as string over a thread-local... Odin has
	// no TLS strings; the helper copies immediately, so a
	// temp-allocator string here is safe (registration
	// clones it synchronously).
	buf := make([]byte, 48, context.temp_allocator)
	prefix := "OnazDarwinWinDel."
	n := 0
	for i in 0 ..< len(prefix) {
		buf[n] = prefix[i]
		n += 1
	}
	digits := "0123456789abcdef"
	tmp: [16]byte
	t := 0
	v := uintptr(slot) * 2654435761 + uintptr(cast(rawptr)b) + uintptr(next_serial_seed(b))
	if v == 0 {
		tmp[t] = '0'
		t += 1
	}
	for v > 0 {
		tmp[t] = digits[int(v & 0xF)]
		t += 1
		v >>= 4
	}
	for t > 0 {
		t -= 1
		buf[n] = tmp[t]
		n += 1
	}
	return string(buf[:n])
}

// next_serial_seed bumps the backend serial so delegate
// class names stay unique across slot reuse within one
// backend lifetime.
@(private, require_results)
next_serial_seed :: proc "contextless" (b: ^Darwin_Backend) -> u32 {
	return next_serial_darwin(b)
}

// --- template procs (plain Odin; called by generated
// trampolines with the captured context) -------------------

darwin_window_should_close :: proc(sender: ^AppKit.Window) -> bool {
	// The app decides: queue Close_Request once and refuse
	// the close (the app calls window_close itself), like
	// the other backends' close-request path.
	b := darwin_backend_for_window(sender)
	if b == nil {
		return false
	}
	idx := window_from_ns(b, sender)
	if idx < 0 {
		return false
	}
	w := &b.windows[idx]
	if w.close_delivered {
		return false
	}
	w.close_delivered = true
	_ = queue_push_darwin(b, Event(Close_Request{window = w.handle}))
	return false
}

darwin_window_did_resize :: proc(notification: ^NS.Notification) {
	darwin_delegate_geometry(notification)
}

darwin_window_did_change_backing :: proc(notification: ^NS.Notification) {
	darwin_delegate_geometry(notification)
}

darwin_window_did_miniaturize :: proc(notification: ^NS.Notification) {
	darwin_delegate_geometry(notification)
}

darwin_window_did_deminiaturize :: proc(notification: ^NS.Notification) {
	darwin_delegate_geometry(notification)
}

darwin_window_did_enter_fullscreen :: proc(notification: ^NS.Notification) {
	b := darwin_backend_for_notification(notification)
	if b == nil {
		return
	}
	idx := window_from_ns(b, darwin_notification_window(notification))
	if idx >= 0 {
		b.windows[idx].fullscreen = true
	}
	darwin_delegate_geometry(notification)
}

darwin_window_did_exit_fullscreen :: proc(notification: ^NS.Notification) {
	b := darwin_backend_for_notification(notification)
	if b == nil {
		return
	}
	idx := window_from_ns(b, darwin_notification_window(notification))
	if idx >= 0 {
		b.windows[idx].fullscreen = false
	}
	darwin_delegate_geometry(notification)
}

darwin_window_did_become_key :: proc(notification: ^NS.Notification) {
	b := darwin_backend_for_notification(notification)
	if b == nil {
		return
	}
	idx := window_from_ns(b, darwin_notification_window(notification))
	if idx < 0 {
		return
	}
	w := &b.windows[idx]
	if !w.focused {
		w.focused = true
		_ = queue_push_darwin(b, Event(Focus_Changed{window = w.handle, gained = true}))
	}
}

darwin_window_did_resign_key :: proc(notification: ^NS.Notification) {
	b := darwin_backend_for_notification(notification)
	if b == nil {
		return
	}
	idx := window_from_ns(b, darwin_notification_window(notification))
	if idx < 0 {
		return
	}
	w := &b.windows[idx]
	if w.focused {
		w.focused = false
		_ = queue_push_darwin(b, Event(Focus_Changed{window = w.handle, gained = false}))
	}
}

// darwin_delegate_geometry refreshes geometry after any
// delegate size/state notification.
@(private)
darwin_delegate_geometry :: proc(notification: ^NS.Notification) {
	b := darwin_backend_for_notification(notification)
	if b == nil {
		return
	}
	idx := window_from_ns(b, darwin_notification_window(notification))
	if idx < 0 {
		return
	}
	sync_on_resize_darwin(b, &b.windows[idx])
}

// darwin_backend_for_notification finds the backend owning
// the notification's window. The delegate template carries
// no backend pointer, so this scans every live Platform's
// windows... there is no global registry (by design), but
// the delegate instance knows its window, and only ONE
// backend can own a given NSWindow. The scan therefore
// needs the candidate backends: it keeps a process-wide
// weak list of live backends (appended at platform_init,
// removed at platform_destroy) - see
// darwin_backend_for_window.
@(private, require_results)
darwin_backend_for_notification :: proc(notification: ^NS.Notification) -> ^Darwin_Backend {
	return darwin_backend_for_window(darwin_notification_window(notification))
}

// darwin_notification_window reads notification.object.
@(private, require_results)
darwin_notification_window :: proc "contextless" (notification: ^NS.Notification) -> ^AppKit.Window {
	if notification == nil {
		return nil
	}
	obj := msg_send(^NS.Object, notification, "object")
	return cast(^AppKit.Window)obj
}

// darwin_backend_for_window scans the live-backend list.
@(private, require_results)
darwin_backend_for_window :: proc(window: ^AppKit.Window) -> ^Darwin_Backend {
	if window == nil {
		return nil
	}
	for i in 0 ..< darwin_live_count {
		b := darwin_live_backends[i]
		if b == nil {
			continue
		}
		if window_from_ns(b, window) >= 0 {
			return b
		}
	}
	return nil
}

// Live-backend list for delegate callbacks (the one
// process-global the darwin backend needs; bounded and
// append/remove only at init/destroy on the owner thread).
DARWIN_LIVE_MAX :: 16

darwin_live_backends: [DARWIN_LIVE_MAX]^Darwin_Backend
darwin_live_count: int

@(private)
darwin_live_add :: proc "contextless" (b: ^Darwin_Backend) {
	if darwin_live_count >= DARWIN_LIVE_MAX {
		return
	}
	darwin_live_backends[darwin_live_count] = b
	darwin_live_count += 1
}

@(private)
darwin_live_remove :: proc "contextless" (b: ^Darwin_Backend) {
	for i in 0 ..< darwin_live_count {
		if darwin_live_backends[i] == b {
			darwin_live_backends[i] = darwin_live_backends[darwin_live_count-1]
			darwin_live_count -= 1
			return
		}
	}
}
