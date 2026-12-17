package platform

import "base:intrinsics"

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"
import CA "vendor:darwin/QuartzCore"

// FFI declarations the shipped bindings lack, plus thin
// objc_send wrappers for the AppKit calls the backend makes
// on hot paths. Every declaration cites the Apple header it
// comes from. vendor:darwin/AppKit already binds
// NSWindow/NSView/NSApplication/NSEvent/NSPasteboard/
// NSCursor methods (call them by their generated names in
// the backend files); core:sys/darwin/CoreFoundation binds
// CFRunLoop/CFSocket. What is missing there is declared
// here: the NSTextInputClient protocol methods (implemented,
// not called, by our view subclass), a handful of NSView/
// NSWindow selectors, and the C pipe helpers used for the
// any-thread wake fd (posix pipe(2) via libc, since the
// darwin backend otherwise talks only to AppKit and
// CoreFoundation).
//
// Header references:
//   <AppKit/NSResponder.h>       - interpretKeyEvents:
//   <AppKit/NSView.h>            - setWantsLayer:, layer
//   <AppKit/NSWindow.h>          - performDragWithEvent:
//   <QuartzCore/CALayer.h>       - setContents:
//   <Foundation/NSString.h>      - lengthOfBytesUsingEncoding:
//   <unistd.h>, <fcntl.h>        - pipe(2), fcntl F_SETFL

// msg_send mirrors vendor:darwin/AppKit's own extras
// (intrinsics.objc_send). The nil first argument selects the
// untyped form; the result type is given explicitly.
msg_send :: intrinsics.objc_send


// <AppKit/NSResponder.h>: interpretKeyEvents: forwards the
// event array to the field editor / input client, which is
// what drives NSTextInputClient insertText:/setMarkedText:
// inside our view subclass. Called from keyDown:. Bound in
// vendor AppKit as Responder_interpretKeyEvents.
@(private)
responder_interpret_key_events :: proc "contextless" (view: ^AppKit.Responder, events: ^NS.Array) {
	AppKit.Responder_interpretKeyEvents(view, events)
}

// <AppKit/NSView.h>: setWantsLayer: / layer are bound as
// View_setWantsLayer / View_layer. The wrappers keep call
// sites reading like the header.
@(private)
view_set_wants_layer :: proc "contextless" (view: ^AppKit.View, wants: bool) {
	AppKit.View_setWantsLayer(view, wants)
}

@(private, require_results)
view_layer :: proc "contextless" (view: ^AppKit.View) -> ^CA.Layer {
	return AppKit.View_layer(view)
}

// <AppKit/NSWindow.h>: performDragWithEvent: starts the
// system window-drag loop (used by window_start_move). No
// generated binding exists, hence objc_send.
@(private)
window_perform_drag :: proc "contextless" (window: ^AppKit.Window, event: ^AppKit.Event) {
	msg_send(nil, window, "performDragWithEvent:", event)
}

// <AppKit/NSWindow.h>: standardWindowButton: (traffic
// lights). Bound in vendor AppKit as
// Window_standardWindowButton_.
@(private, require_results)
window_standard_button :: proc "contextless" (window: ^AppKit.Window, which: AppKit.WindowButton) -> ^AppKit.Button {
	return AppKit.Window_standardWindowButton_(window, which)
}

// <QuartzCore/CALayer.h>: setContents: takes an id; a
// CGImageRef bridges to it. Bound as Layer_setContents.
@(private)
layer_set_contents_image :: proc "contextless" (layer: ^CA.Layer, image: CG.ImageRef) {
	CA.Layer_setContents(layer, cast(NS.id)image)
}

// <Foundation/NSString.h>: lengthOfBytesUsingEncoding: is
// bound in core Foundation. Batch texts are copied into
// Odin-owned scratch (see window_darwin.odin) so they
// outlive the autorelease pool.
@(private, require_results)
nsstring_byte_len :: proc "contextless" (s: ^NS.String) -> int {
	if s == nil {
		return 0
	}
	return int(NS.String_lengthOfBytesUsingEncoding(s, NS.UTF8StringEncoding))
}

// <unistd.h>: pipe(2) via libc. The wake fd is written from
// any thread (wake); the read end joins the run loop through
// CFSocket. fcntl F_GETFL/F_SETFL + O_NONBLOCK from <fcntl.h>
// (Darwin values).
DARWIN_O_NONBLOCK :: 0x0004

// <CoreFoundation/CFRunLoop.h>: kCFRunLoopDefaultMode (bound
// in core as kRunLoopDefaultMode).
@(private, require_results)
runloop_default_mode :: proc "contextless" () -> CF.RunLoopMode {
	return CF.kRunLoopDefaultMode
}

// --- a11y package exports (M3 R3) ----------------------------
// The onaz:platform/a11y bridges use these instead of
// reaching into platform privates. All are thin, documented
// in their contracts; none knows about ui.

// a11y_msg_send is intrinsics.objc_send re-exported.
a11y_msg_send :: intrinsics.objc_send

// a11y_nsstring_from_utf8 copies s into a new NSString.
// allocator storage for the byte buffer only (NSString
// copies the bytes). Nil on allocation failure.
@(require_results)
a11y_nsstring_from_utf8 :: proc(s: string, allocator := context.allocator) -> ^NS.String {
	return nsstring_from_utf8(s, allocator)
}

// a11y_nsstring_byte_len is nsstring_byte_len, exported.
@(require_results)
a11y_nsstring_byte_len :: proc "contextless" (s: ^NS.String) -> int {
	return nsstring_byte_len(s)
}

// a11y_nsstring_to_string copies an NSString's UTF-8 bytes
// into caller storage (allocator; the caller uses it
// synchronously). Empty on nil.
@(require_results)
a11y_nsstring_to_string :: proc(s: ^NS.String, allocator := context.allocator) -> string {
	if s == nil {
		return ""
	}
	n := nsstring_byte_len(s)
	if n <= 0 {
		return ""
	}
	buf := make([]u8, n, allocator)
	cstr := msg_send(cstring, s, "UTF8String")
	if cstr == nil {
		return ""
	}
	src_bytes := cast([^]u8)cast(rawptr)cstr
	src_len := 0
	for src_len < n && src_bytes[src_len] != 0 {
		src_len += 1
	}
	copy(buf, src_bytes[:src_len])
	return string(buf)
}
