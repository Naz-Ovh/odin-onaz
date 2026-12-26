package platform

import "core:sys/linux"
import "onaz:platform/linux/wayland"

// wait_events/wake: one epoll over the display fd, the key-repeat
// timerfd, the wake eventfd and the app's external fds
// (external_linux.odin). wait_events blocks in epoll
// (0% idle CPU) until at least one event is queued, a frame is
// deliverable, or the timeout expires (empty batch, nil error).
// The returned batch and its strings live in per-platform scratch
// storage reset at the start of the next wait_events call; queued
// texts are copied there when the batch is built. Wake events
// coalesce into one per batch.

@(private, require_results)
monotonic_ms :: proc() -> (i64, bool) {
	now, err := linux.clock_gettime(.MONOTONIC)
	if err != nil {
		return 0, false
	}
	return i64(now.time_sec) * 1000 + i64(now.time_nsec) / 1000000, true
}

@(private, require_results)
frame_deliverable :: proc(w: ^Linux_Window) -> bool {
	if !w.occupied || !w.frame_wanted || !w.configured || w.closed || w.size_pending || w.ack_pending || w.scale_pending || w.draw_active {
		return false
	}
	if !buffer_free(w) {
		return false
	}
	if w.ever_presented && !w.callback_ready {
		return false
	}
	return true
}

@(private, require_results)
queue_has_frame :: proc(b: ^Linux_Backend, handle: Window_Handle) -> bool {
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head + i) % QUEUE_CAP]
		if f, is_frame := entry.ev.(Frame); is_frame && f.window == handle {
			return true
		}
	}
	return false
}

// synthesize_frames turns pending frame requests into queued Frame
// events without clearing callback_ready: only an actual surface
// commit (send_frame_and_commit) starts a new wl_surface.frame
// callback, so an idle/cancelled Frame that does not present must
// leave callback_ready intact or later requests would deadlock.
@(private, require_results)
synthesize_frames :: proc(b: ^Linux_Backend) -> int {
	pushed := 0
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if frame_deliverable(w) && !queue_has_frame(b, w.handle) && b.queue_count < QUEUE_CAP {
			w.frame_wanted = false
			now_ns := mono_now_ns()
			target_ns := predict_present_ns(now_ns, w.timing.last_present_ns, w.timing.refresh_ns, 0)
			time_ms := target_ns / 1_000_000 if now_ns > 0 else u64(w.callback_time)
			_ = queue_push(b, Event(Frame{
				window = w.handle,
				time_ms = time_ms,
				time_ns = target_ns if now_ns > 0 else 0,
				refresh_ns = w.timing.refresh_ns,
			}))
			pushed += 1
		}
	}
	return pushed
}

@(private, require_results)
any_pending_configure :: proc(b: ^Linux_Backend) -> bool {
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && (w.ack_pending || w.scale_pending) {
			return true
		}
	}
	return false
}

@(private, require_results)
try_complete_pendings :: proc(b: ^Linux_Backend) -> (done: bool, fatal: bool) {
	for i in 0 ..< MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && (w.ack_pending || w.scale_pending) {
			d, f := complete_pending(b, w)
			if f {
				return false, true
			}
			if !d {
				return false, false
			}
		}
	}
	return true, false
}

@(private, require_results)
queue_has_close :: proc(b: ^Linux_Backend) -> bool {
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head + i) % QUEUE_CAP]
		if _, is_close := entry.ev.(Close_Request); is_close {
			return true
		}
	}
	return false
}

// drain_read_events consumes already-read wire events, pausing
// at QUEUE_PAUSE queued entries (or right after a close request)
// so the caller makes progress and nothing is lost.
@(private, require_results)
drain_read_events :: proc(b: ^Linux_Backend) -> (drained: bool, ok: bool) {
	if !b.conn.open {
		// A Platform with external waits but no window has no
		// display connection yet: epoll still drives the wait.
		return false, true
	}
	for {
		ev, ev_ok, ee := wayland.next_event(&b.conn)
		if ee != nil {
			return drained, false
		}
		if !ev_ok {
			break
		}
		drained = true
		if !handle_wire_event(b, &ev) {
			return drained, false
		}
		if b.queue_count >= QUEUE_PAUSE || queue_has_close(b) {
			break
		}
	}
	if drained && wayland.flush(&b.conn) != nil {
		return drained, false
	}
	return drained, true
}

@(private)
read_wake_fd :: proc(b: ^Linux_Backend) {
	buf: [8]u8
	for {
		n, e := linux.read(b.wake_fd, buf[:])
		if e == .EINTR {
			continue
		}
		if e != nil || n < 8 {
			break
		}
	}
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head + i) % QUEUE_CAP]
		if _, is_wake := entry.ev.(Wake); is_wake {
			return
		}
	}
	_ = queue_push(b, Event(Wake{}))
}

@(private, require_results)
process_ready :: proc(b: ^Linux_Backend, ready: []linux.EPoll_Event, n: int) -> bool {
	for i in 0 ..< n {
		if ready[i].data.u64 >= TAG_CLIP_WRITE_BASE && ready[i].data.u64 < TAG_CLIP_WRITE_BASE + MAX_CLIP_WRITES {
			_ = clip_write_ready(b, int(ready[i].data.u64 - TAG_CLIP_WRITE_BASE))
			continue
		}
		if ready[i].data.u64 >= TAG_EXTERNAL_BASE && ready[i].data.u64 < TAG_EXTERNAL_BASE + EXT_MAX_WAITS {
			external_ready(b, int(ready[i].data.u64 - TAG_EXTERNAL_BASE))
			continue
		}
		switch ready[i].data.u64 {
		case TAG_REPEAT:
			if !read_repeat(b) {
				return false
			}
		case TAG_WAKE:
			read_wake_fd(b)
		case TAG_DISPLAY:
			if _, re := wayland.read_events(&b.conn); re != nil {
				return false
			}
		case:
		}
	}
	return true
}

// wait_buffer_free pumps display/repeat/wake readiness until a
// pool buffer is free (used by present; pumped events queue for
// the next wait_events batch).
@(private, require_results)
wait_buffer_free :: proc(b: ^Linux_Backend, w: ^Linux_Window) -> bool {
	for !buffer_free(w) {
		if w.closed {
			return false
		}
		_, dok := drain_read_events(b)
		if !dok {
			return false
		}
		if buffer_free(w) {
			return true
		}
		ready: [8]linux.EPoll_Event
		n, e := linux.epoll_wait(b.epoll_fd, raw_data(ready[:]), len(ready), -1)
		if e == .EINTR {
			continue
		}
		if e != nil {
			return false
		}
		if !process_ready(b, ready[:], int(n)) {
			return false
		}
	}
	return true
}

@(private, require_results)
scratch_copy :: proc(b: ^Linux_Backend, s: string) -> string {
	room := SCRATCH_CAP - b.scratch_used
	n := min(len(s), room)
	start := b.scratch_used
	if n > 0 {
		copy(b.scratch[start:], transmute([]byte)s[:n])
		b.scratch_used += n
	}
	return string(b.scratch[start:][:n])
}

@(private, require_results)
build_batch :: proc(b: ^Linux_Backend) -> []Event {
	n := 0
	for b.queue_count > 0 {
		entry := &b.queue[b.queue_head]
		ev := entry.ev
		ntext := entry.text_len
		if k, is_key := ev.(Key); is_key && ntext > 0 {
			k.text = scratch_copy(b, string(entry.text[:ntext]))
			ev = Event(k)
		}
		if t, is_text := ev.(Text_Input); is_text && ntext > 0 {
			t.text = scratch_copy(b, string(entry.text[:ntext]))
			ev = Event(t)
		}
		if pre, is_pre := ev.(Ime_Preedit); is_pre && ntext > 0 {
			pre.text = scratch_copy(b, string(entry.text[:ntext]))
			ev = Event(pre)
		}
		if com, is_com := ev.(Ime_Commit); is_com && ntext > 0 {
			com.text = scratch_copy(b, string(entry.text[:ntext]))
			ev = Event(com)
		}
		if fd_ev, is_drop := ev.(File_Drop); is_drop && entry.path_count > 0 {
			ndrop := min(entry.path_count, len(b.batch_paths))
			for pi in 0 ..< ndrop {
				b.batch_paths[pi] = scratch_copy(b, b.drop_slots[entry.drop_slot].paths[pi])
			}
			fd_ev.paths = b.batch_paths[:ndrop]
			ev = Event(fd_ev)
		}
		b.queue_head = (b.queue_head + 1) % QUEUE_CAP
		b.queue_count -= 1
		b.batch[n] = ev
		n += 1
	}
	return b.batch[:n]
}

// wait_events blocks in epoll until events are ready, a frame is
// deliverable, or timeout_ms elapses (empty batch, nil error).
// A negative timeout blocks forever; 0 is a poll. The batch and
// its texts stay valid until the next wait_events call on this
// Platform. A fatal connection failure reports Os_Failed.
//
// The epoll set holds the display fd (once a window connected),
// the repeat timerfd, the wake eventfd and every fd registered
// with external_wait_register, so one blocked epoll_wait serves
// windows, wake and app fds together; a ready app fd arrives as
// External_Ready in the batch (external_linux.odin). Before any
// of that exists the call reports Unsupported.
@(require_results)
wait_events :: proc(p: ^Platform, timeout_ms: i32) -> ([]Event, Error) {
	if err := check_platform(p); err != nil {
		return nil, err
	}
	b := backend_of(p)
	if b == nil {
		return nil, Platform_Error.Bad_Input
	}
	if !b.epoll_open {
		return nil, Platform_Error.Unsupported
	}
	b.scratch_used = 0
	deadline: i64 = -1
	if timeout_ms >= 0 {
		start, sok := monotonic_ms()
		if !sok {
			return nil, Platform_Error.Os_Failed
		}
		deadline = start + i64(timeout_ms)
	}
	epoll_polled := false
	for {
		_ = synthesize_frames(b)
		if b.queue_count > 0 {
			drained, dok := drain_read_events(b)
			if !dok {
				return nil, Platform_Error.Os_Failed
			}
			_ = drained
			_ = synthesize_frames(b)
			break
		}
		if any_pending_configure(b) {
			done, fatal := try_complete_pendings(b)
			if fatal {
				return nil, Platform_Error.Os_Failed
			}
			if done {
				continue
			}
		}
		drained, dok := drain_read_events(b)
		if !dok {
			return nil, Platform_Error.Os_Failed
		}
		if b.queue_count > 0 || queue_has_close(b) {
			continue
		}
		if synthesize_frames(b) > 0 {
			continue
		}
		if drained && any_pending_configure(b) {
			continue
		}
		wait_ms: i32 = -1
		if timeout_ms >= 0 {
			now, nok := monotonic_ms()
			if !nok {
				return nil, Platform_Error.Os_Failed
			}
			remaining := deadline - now
			if remaining <= 0 {
				if epoll_polled {
					return b.batch[:0], nil
				}
				wait_ms = 0
			} else if remaining > i64(max(i32)) {
				wait_ms = max(i32)
			} else {
				wait_ms = i32(remaining)
			}
		}
		ready: [8]linux.EPoll_Event
		n, e := linux.epoll_wait(b.epoll_fd, raw_data(ready[:]), len(ready), wait_ms)
		epoll_polled = true
		if e == .EINTR {
			continue
		}
		if e != nil {
			return nil, Platform_Error.Os_Failed
		}
		if n == 0 {
			return b.batch[:0], nil
		}
		if !process_ready(b, ready[:], int(n)) {
			return nil, Platform_Error.Os_Failed
		}
	}
	return build_batch(b), nil
}

// wake writes one value to the wake eventfd. It is safe from any
// thread: no allocation, no lock. Multiple wakes coalesce into
// one Wake event in the next batch. Unsupported before the first
// window_open has connected the backend.
@(require_results)
wake :: proc(p: ^Platform) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	b := backend_of(p)
	if b == nil {
		return Platform_Error.Bad_Input
	}
	if !b.wake_open {
		return Platform_Error.Unsupported
	}
	buf := [8]byte{1, 0, 0, 0, 0, 0, 0, 0}
	total := 0
	for total < 8 {
		n, e := linux.write(b.wake_fd, buf[total:])
		if e == .EINTR {
			continue
		}
		if e == .EAGAIN {
			return nil
		}
		if e != nil || n <= 0 {
			return Platform_Error.Os_Failed
		}
		total += n
	}
	return nil
}
