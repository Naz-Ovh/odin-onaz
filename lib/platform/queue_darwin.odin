package platform

import NS "core:sys/darwin/Foundation"
import AppKit "vendor:darwin/AppKit"

// Event queue + scratch arena for the macOS backend:
// the bounded ring wait_events drains, tail coalescing
// for moves/geometry, close purging, and the scratch
// text the batch strings live in (same rules as the
// Windows backend: texts valid until the next wait).

// queue_push_darwin appends one event to the bounded ring.
// Pointer moves and geometry events coalesce at the tail (a
// drag or resize burst must not starve real input). Returns
// false when the ring is full; the caller in wait_events
// stops pumping so the OS queue keeps the rest.
@(private, require_results)
queue_push_darwin :: proc "contextless" (b: ^Darwin_Backend, ev: Event) -> bool {
	if b.queue_count >= DARWIN_QUEUE_CAP {
		return false
	}
	if b.queue_count > 0 {
		tail := &b.queue[(b.queue_head + b.queue_count - 1) % DARWIN_QUEUE_CAP]
		#partial switch e in ev {
		case Pointer_Move:
			if tail_ev, is_move := tail^.(Pointer_Move); is_move && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case Configure:
			if tail_ev, is_cfg := tail^.(Configure); is_cfg && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case Scale_Changed:
			if tail_ev, is_scale := tail^.(Scale_Changed); is_scale && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
			if tail_ev, is_cfg := tail^.(Configure); is_cfg && tail_ev.window == e.window {
				tail^ = ev
				return true
			}
		case:
		}
	}
	idx := (b.queue_head + b.queue_count) % DARWIN_QUEUE_CAP
	b.queue[idx] = ev
	b.queue_count += 1
	return true
}

// queue_push_wake_darwin coalesces wake calls into one
// queued Wake.
@(private)
queue_push_wake_darwin :: proc "contextless" (b: ^Darwin_Backend) {
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head + i) % DARWIN_QUEUE_CAP]
		if _, is_wake := entry^.(Wake); is_wake {
			return
		}
	}
	_ = queue_push_darwin(b, Event(Wake{}))
}

// purge_window_events_darwin drops queued events for a
// closing window.
@(private)
purge_window_events_darwin :: proc "contextless" (b: ^Darwin_Backend, h: Window_Handle) {
	kept: [DARWIN_QUEUE_CAP]Event
	n := 0
	for i in 0 ..< b.queue_count {
		ev := b.queue[(b.queue_head + i) % DARWIN_QUEUE_CAP]
		drop := false
		switch e in ev {
		case Configure:
			drop = e.window == h
		case Scale_Changed:
			drop = e.window == h
		case Frame:
			drop = e.window == h
		case Pointer_Enter:
			drop = e.window == h
		case Pointer_Leave:
			drop = e.window == h
		case Pointer_Move:
			drop = e.window == h
		case Pointer_Button:
			drop = e.window == h
		case Pointer_Wheel:
			drop = e.window == h
		case Key:
			drop = e.window == h
		case Text_Input:
			drop = e.window == h
		case Ime_Preedit:
			drop = e.window == h
		case Ime_Commit:
			drop = e.window == h
		case Focus_Changed:
			drop = e.window == h
		case Close_Request:
			drop = e.window == h
		case File_Drop:
			drop = e.window == h
		case Clipboard_Data:
			drop = e.window == h
		case Wake:
			drop = false
		case External_Ready:
			drop = false
		case:
			drop = false
		}
		if !drop {
			kept[n] = ev
			n += 1
		}
	}
	for i in 0 ..< DARWIN_QUEUE_CAP {
		b.queue[i] = nil
	}
	for i in 0 ..< n {
		b.queue[i] = kept[i]
	}
	b.queue_head = 0
	b.queue_count = n
}

// scratch_copy_darwin appends s to the batch scratch arena
// (truncated at the cap) and returns the stored string.
// Texts stay valid until a later wait_events resets the
// arena. The arena lives in the backend struct (not heap),
// matching the Windows backend, so no allocation happens
// per event.
@(private, require_results)
scratch_copy_darwin :: proc "contextless" (b: ^Darwin_Backend, s: string) -> string {
	room := DARWIN_SCRATCH_CAP - b.scratch_used
	n := min(len(s), room)
	start := b.scratch_used
	if n > 0 {
		copy(b.scratch[start:], transmute([]byte)s[:n])
		b.scratch_used += n
	}
	return string(b.scratch[start:][:n])
}

// scratch_nsstring_darwin copies an NSString's UTF-8 bytes
// into the scratch arena. Returns "" for nil.
@(private, require_results)
scratch_nsstring_darwin :: proc "contextless" (b: ^Darwin_Backend, s: ^NS.String) -> string {
	if s == nil {
		return ""
	}
	length := nsstring_byte_len(s)
	if length <= 0 {
		return ""
	}
	room := DARWIN_SCRATCH_CAP - b.scratch_used
	n := min(length, room)
	start := b.scratch_used
	if n > 0 {
		cstr := NS.String_UTF8String(s)
		if cstr != nil {
			copy(b.scratch[start:], transmute([]byte)string(cstr)[:n])
			b.scratch_used += n
		}
	}
	return string(b.scratch[start:][:n])
}

// scratch_utf16_darwin decodes src into the scratch arena.
@(private, require_results)
scratch_utf16_darwin :: proc "contextless" (b: ^Darwin_Backend, src: []u16) -> string {
	tmp: [1024]byte
	n := utf16_to_utf8_darwin(tmp[:], src)
	return scratch_copy_darwin(b, string(tmp[:n]))
}

// event_time_ms_darwin converts an NSEvent timestamp
// (seconds since boot, from -[NSEvent timestamp]) to a
// monotonic millisecond count. Only deltas matter to
// consumers (double-click / repeat timing).
@(private, require_results)
event_time_ms_darwin :: proc "contextless" (timestamp: f64) -> u64 {
	if !(timestamp > 0) {
		return 0
	}
	return u64(timestamp*1000.0 + 0.5)
}

// modifiers_of_event reads -[NSEvent modifierFlags] masks
// (<AppKit/NSEvent.h>: NSEventModifierFlagShift/Ctrl/
// Control/Option/Command) into the portable set.
@(private, require_results)
modifiers_of_event :: proc "contextless" (event: ^AppKit.Event) -> Modifiers {
	if event == nil {
		return {}
	}
	flags := AppKit.Event_modifierFlags(event)
	shift := AppKit.EventModifierFlag.Shift in flags
	ctrl := AppKit.EventModifierFlag.Control in flags
	alt := AppKit.EventModifierFlag.Option in flags
	meta := AppKit.EventModifierFlag.Command in flags
	return modifiers_from_modflags(shift, ctrl, alt, meta)
}

