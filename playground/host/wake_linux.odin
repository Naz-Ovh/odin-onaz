// One-shot wake waiting for the Linux host: next_timeout layers
// an epoll_wait timeout (or an infinite block) over the queued
// input/frame delivery, so a caller-armed deadline (e.g. a hover
// tooltip) wakes the loop at expiry with a Timer event instead
// of polling. Kept out of host_linux.odin, which is at the
// 800-line cap.
package host

import "core:sys/linux"
import "onaz:platform/linux/wayland"

// next blocks indefinitely; see next_timeout.
@(require_results)
next :: proc(h: ^Host) -> (Event, bool) {
	return next_timeout(h, -1)
}

// next_timeout blocks until input, a deliverable Frame, Quit, or
// timeout_ms elapses with nothing ready. A negative timeout_ms
// blocks indefinitely (idle, 0% CPU); a non-negative timeout_ms
// bounds the epoll_wait, and an expiry with no ready fd returns
// a Timer event so the caller can tick one-shot deadlines
// (e.g. inspector.next_wake_ms) and re-arm. A false return is
// fatal; the caller closes the host.
@(require_results)
next_timeout :: proc(h: ^Host, timeout_ms: i32) -> (Event, bool) {
	if h == nil || !h.opened {
		return {}, false
	}
	for {
		if ev, ok := queue_pop(h); ok {
			return ev, true
		}
		if h.quit_pending {
			return Event{kind = .Quit}, true
		}
		if frame_deliverable(h) {
			h.frame_wanted = false
			h.callback_ready = false
			return Event{kind = .Frame}, true
		}
		if h.ack_pending || h.scale_pending {
			done, fatal := complete_pending(h)
			if fatal {
				return {}, false
			}
			if done {
				continue
			}
		}
		// Drain already-read wire events before reading the
		// socket again; pause at QUEUE_PAUSE queued entries so
		// the caller makes progress and nothing is lost.
		drained := false
		for {
			ev, ev_ok, ee := wayland.next_event(&h.conn)
			if ee != nil {
				return {}, false
			}
			if !ev_ok {
				break
			}
			drained = true
			if !handle_wire_event(h, &ev) {
				return {}, false
			}
			if h.queue_count >= QUEUE_PAUSE || h.quit_pending {
				break
			}
		}
		if drained && wayland.flush(&h.conn) != nil {
			return {}, false
		}
		if h.queue_count > 0 || h.quit_pending {
			continue
		}
		if frame_deliverable(h) {
			continue
		}
		if drained && (h.ack_pending || h.scale_pending) {
			continue
		}
		ready: [8]linux.EPoll_Event
		n, e := linux.epoll_wait(h.epoll_fd, raw_data(ready[:]), len(ready), timeout_ms)
		if e == .EINTR {
			continue
		}
		if e != nil {
			return {}, false
		}
		if n == 0 {
			return Event{kind = .Timer}, true
		}
		for i in 0 ..< int(n) {
			switch ready[i].data.u64 {
			case TAG_REPEAT:
				if !read_repeat(h) {
					return {}, false
				}
			case TAG_DISPLAY:
				if _, re := wayland.read_events(&h.conn); re != nil {
					return {}, false
				}
			case:
			}
		}
	}
}
