package platform

import "base:intrinsics"
import cffi "core:c"

import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"

// File drag-and-drop (<AppKit/NSDragging.h>): the view
// registered for public.file-url. draggingEntered:/Updated:
// map to Pointer_Move for the target window and
// draggingExited: to Pointer_Leave (the contract has no
// drag-hover event, so a UI cannot tell a drag hover from
// a real pointer hover - same rule as Linux/Windows).
// performDragOperation: reads the file URLs (capped like
// Windows: 16 paths) and emits one File_Drop. Non-file
// promises never reach here (only file-url is registered),
// so the whole-drop rejection rule is structural.

// NSDragOperationCopy is 1 (<AppKit/NSDragging.h>:
// NSDragOperationNone=0, Copy=1, Link=2...).
DRAG_OP_COPY :: cffi.ulonglong(1)

@(private, require_results)
darwin_dragging_entered :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, sender: AppKit.id) -> cffi.ulonglong {
	if w == nil || w.destroying || sender == nil {
		return 0
	}
	pt := msg_send(NS.Point, cast(^NS.Object)sender, "draggingLocation")
	x, y := phys_point(f64(pt.x), f64(pt.y), w.logical_w, w.logical_h, w.factor)
	_ = queue_push_darwin(b, Event(Pointer_Move{
		window = w.handle,
		x = x,
		y = y,
		buttons = held_buttons_from_mask(0),
		mods = {},
		time_ms = 0,
	}))
	return DRAG_OP_COPY
}

@(private, require_results)
darwin_dragging_updated :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, sender: AppKit.id) -> cffi.ulonglong {
	return darwin_dragging_entered(b, w, sender)
}

@(private)
darwin_dragging_exited :: proc(b: ^Darwin_Backend, w: ^Darwin_Window) {
	if w == nil || w.destroying {
		return
	}
	_ = queue_push_darwin(b, Event(Pointer_Leave{window = w.handle}))
}

// darwin_perform_drag reads file URLs from the dragging
// pasteboard (-[NSDraggingInfo draggingPasteboard] ->
// -[NSPasteboard readObjectsForClasses:options:] with
// NSURL classes restricted to file URLs) and emits
// File_Drop. Paths are decoded via
// -[NSURL path] (plain filesystem paths, no percent form).
@(private, require_results)
darwin_perform_drag :: proc(b: ^Darwin_Backend, w: ^Darwin_Window, sender: AppKit.id) -> bool {
	if w == nil || w.destroying || sender == nil {
		return false
	}
	pb := msg_send(^AppKit.Pasteboard, cast(^NS.Object)sender, "draggingPasteboard")
	if pb == nil {
		return false
	}
	url_cls := msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSURL"), "class")
	if url_cls == nil {
		return false
	}
	classes := cast(^NS.Array)msg_send(^NS.Object, cast(^NS.Object)intrinsics.objc_find_class("NSArray"), "alloc")
	if classes == nil {
		return false
	}
	classes = cast(^NS.Array)msg_send(^NS.Object, classes, "initWithObjects:", url_cls, cast(^NS.Object)nil)
	if classes == nil {
		return false
	}
	defer msg_send(nil, classes, "release")
	opts_nil: ^NS.Dictionary = nil
	urls := cast(^NS.Array)msg_send(^NS.Object, pb, "readObjectsForClasses:options:", classes, opts_nil)
	if urls == nil {
		return false
	}
	defer msg_send(nil, urls, "release")
	count := int(msg_send(NS.Integer, urls, "count"))
	pt := msg_send(NS.Point, cast(^NS.Object)sender, "draggingLocation")
	x, y := phys_point(f64(pt.x), f64(pt.y), w.logical_w, w.logical_h, w.factor)
	// Store paths in a ring slot so the batch builder can
	// remap them into scratch (same pattern as Windows).
	slot := b.drop_path_head
	b.drop_path_head = (b.drop_path_head + 1) % len(b.drop_path_sets)
	n_paths := 0
	for i in 0 ..< min(count, DARWIN_MAX_DROP_PATHS) {
		url := msg_send(^NS.Object, urls, "objectAtIndex:", NS.UInteger(i))
		if url == nil {
			continue
		}
		path := msg_send(^NS.String, url, "path")
		if path == nil {
			continue
		}
		p := scratch_nsstring_darwin(b, path)
		if len(p) == 0 {
			continue
		}
		b.drop_path_sets[slot][n_paths] = p
		n_paths += 1
	}
	if n_paths == 0 {
		return false
	}
	_ = queue_push_darwin(b, Event(File_Drop{
		window = w.handle,
		x = x,
		y = y,
		paths = b.drop_path_sets[slot][:n_paths],
	}))
	return true
}
