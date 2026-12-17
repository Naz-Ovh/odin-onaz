package platform

import "base:intrinsics"

import cffi "core:c"

import CF "core:sys/darwin/CoreFoundation"
import posix "core:sys/posix"

// wait_events/wake: the current run loop drives AppKit
// events (NSApplication's event queue is a run-loop source
// in the default mode) plus our CFSocket sources (the wake
// pipe and every external_wait_register fd). One
// CFRunLoopRunInMode call therefore serves windows, wake
// and app fds together with 0% idle CPU and no polling:
// <CoreFoundation/CFRunLoop.h> CFRunLoopRunInMode runs until
// a source fires or the timeout elapses. AppKit dispatches
// NSEvent mouse/key/scroll events to the view subclass
// from that same loop, which queues contract events; the
// loop here repeats until the queue is non-empty or the
// deadline passes. timeout_ms -1 blocks forever, 0 polls
// once, expiry returns an empty batch with nil error.
// Wake events coalesce per batch. Texts and File_Drop
// paths live in the backend scratch arena, reset when a
// wait starts with an empty queue, so a batch stays valid
// until the next wait_events call as contracted.

@(private, require_results)
synthesize_frames_darwin :: proc(b: ^Darwin_Backend) -> int {
	pushed := 0
	for i in 0 ..< DARWIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.frame_wanted && w.configured && !w.destroying {
			w.frame_wanted = false
			_ = queue_push_darwin(b, Event(Frame{window = w.handle, time_ms = darwin_now_ms()}))
			pushed += 1
		}
	}
	return pushed
}

// pump_runloop_once runs the default run-loop mode until
// one source fires (or timeout). Returns true when a
// source fired (events may be queued).
@(private, require_results)
pump_runloop_once :: proc(b: ^Darwin_Backend, seconds: f64) -> bool {
	_ = b
	result := CF.RunLoopRunInMode(runloop_default_mode(), CF.TimeInterval(seconds), true)
	return result != CF.RunLoopRunResult.TimedOut
}

// build_batch_darwin drains the queue into the batch
// slice, remapping File_Drop paths into batch_paths with
// fresh scratch strings.
@(private, require_results)
build_batch_darwin :: proc(b: ^Darwin_Backend) -> []Event {
	b.batch_paths_used = 0
	n := 0
	for b.queue_count > 0 {
		ev := b.queue[b.queue_head]
		b.queue_head = (b.queue_head + 1) % DARWIN_QUEUE_CAP
		b.queue_count -= 1
		if fd, is_drop := ev.(File_Drop); is_drop {
			room := DARWIN_MAX_BATCH_PATHS - b.batch_paths_used
			take := min(len(fd.paths), room)
			start := b.batch_paths_used
			for i in 0 ..< take {
				b.batch_paths[start+i] = scratch_copy_darwin(b, fd.paths[i])
			}
			b.batch_paths_used += take
			fd.paths = b.batch_paths[start:start+take]
			ev = Event(fd)
		}
		b.batch[n] = ev
		n += 1
	}
	return b.batch[:n]
}

// runloop_seconds converts timeout_ms (and the remaining
// budget) to CFRunLoopRunInMode seconds: -1 => large finite
// (the loop re-checks the queue after every source);
// 0 => poll once with a zero timeout.
@(private, require_results)
timeout_seconds :: proc "contextless" (timeout_ms: i32, elapsed_ms: u64) -> (f64, bool) {
	if timeout_ms < 0 {
		return 3600.0, false
	}
	if elapsed_ms >= u64(timeout_ms) {
		return 0, true
	}
	return f64(u64(timeout_ms)-elapsed_ms) / 1000.0, false
}

// darwin_now_ms is a monotonic millisecond timestamp for
// Frame events (mach_absolute_time via CFRunLoopTimer-free
// clock: CFAbsoluteTimeGetCurrent offset by a fixed epoch
// is fine - only deltas are consumed, and Frame.time_ms
// follows the event-time convention of the other backends).
@(private, require_results)
darwin_now_ms :: proc "contextless" () -> u64 {
	abs := f64(CF.AbsoluteTimeGetCurrent())
	if !(abs > 0) {
		return 0
	}
	return u64(abs*1000.0)
}

// wait_events blocks in the run loop until a batch is
// ready or timeout_ms elapses (empty batch, nil error).
// Unsupported before the first window_open or the first
// external registration, mirroring Linux/Windows (external
// waits alone can drive the loop before the first window).
@(require_results)
wait_events :: proc(p: ^Platform, timeout_ms: i32) -> ([]Event, Error) {
	if err := check_platform(p); err != nil {
		return nil, err
	}
	b := backend_of_darwin(p)
	if b == nil {
		return nil, Platform_Error.Bad_Input
	}
	if !b.ready && b.waits.count == 0 {
		return nil, Platform_Error.Unsupported
	}
	if b.queue_count == 0 {
		b.scratch_used = 0
	}
	start_ms := darwin_now_ms()
	for {
		_ = synthesize_frames_darwin(b)
		// One run-loop burst: AppKit + socket sources
		// dispatch into the queue via view/callbacks.
		elapsed := darwin_now_ms() - start_ms
		secs, expired := timeout_seconds(timeout_ms, elapsed)
		if b.queue_count == 0 && !expired {
			_ = pump_runloop_once(b, secs)
		} else if b.queue_count == 0 && timeout_ms == 0 {
			// Poll: one zero-timeout burst.
			_ = pump_runloop_once(b, 0)
		}
		_ = synthesize_frames_darwin(b)
		if b.queue_count > 0 {
			break
		}
		if timeout_ms >= 0 && darwin_now_ms()-start_ms >= u64(timeout_ms) {
			return b.batch[:0], nil
		}
		// timeout_ms < 0: keep blocking (the run loop
		// returned because a source fired that queued
		// nothing consumable, e.g. a wake consumed by a
		// coalesced Wake already queued - loop again).
	}
	return build_batch_darwin(b), nil
}

// wake writes one byte to the wake pipe. Safe from any
// thread: no allocation, no lock (the CFSocket callback
// queues the Wake on the owner thread). Multiple wakes
// coalesce into one Wake in the next batch. Unsupported
// before the first window_open.
@(require_results)
wake :: proc(p: ^Platform) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	b := backend_of_darwin(p)
	if b == nil {
		return Platform_Error.Bad_Input
	}
	if (!b.ready && b.waits.count == 0) || b.wake_w < 0 {
		return Platform_Error.Unsupported
	}
	byte := WAKE_BYTE
	buf := &byte
	for {
		n := write_fd(b.wake_w, buf, 1)
		if n == 1 {
			return nil
		}
		if n == -2 {
			// EAGAIN: pipe full of wake bytes; the queued
			// Wake already covers this wake (coalesced).
			return nil
		}
		return Platform_Error.Os_Failed
	}
}

// write_fd writes count bytes to fd; returns bytes
// written, -2 on EAGAIN (wake pipe full: an earlier wake
// byte already guarantees delivery), -1 otherwise.
@(private, require_results)
write_fd :: proc(fd: posix.FD, buf: ^byte, count: int) -> int {
	n := posix.write(fd, cast([^]byte)buf, cffi.size_t(count))
	if n < 0 {
		if posix.get_errno() == posix.Errno(posix.EAGAIN) {
			return -2
		}
		return -1
	}
	return int(n)
}
