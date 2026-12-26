package platform

import win "core:sys/windows"

// wait_events/wake: MsgWaitForMultipleObjectsEx over the wake
// event handle and the app's external handles plus all queued
// input wakes immediately (0% idle CPU; no polling). Woken, the
// loop drains the thread queue with PeekMessage (translate +
// dispatch; the WndProc
// queues contract events) and returns one batch. Texts and
// File_Drop paths live in the backend scratch arena, reset at
// the first wait that starts with an empty queue, so a batch
// stays valid until the next wait_events call as contracted.
// timeout_ms -1 blocks forever, 0 polls once, expiry returns an
// empty batch with nil error. Wake events coalesce per batch.

@(private, require_results)
synthesize_frames :: proc(b: ^Windows_Backend) -> int {
	if !any_frame_wanted(b) {
		return 0
	}
	compositor_clock_refresh(&b.comp_clock)
	now_ns := compositor_now_ns(&b.comp_clock)
	if b.comp_clock.next_frame_ns > now_ns {
		return 0
	}
	refresh_ns := b.comp_clock.comp_refresh_ns
	target_ns := predict_present_ns(now_ns, b.comp_clock.comp_last_ns, refresh_ns, 0)
	pushed := 0
	for i in 0 ..< WIN_MAX_WINDOWS {
		w := &b.windows[i]
		if w.occupied && w.frame_wanted && w.configured && !w.destroying {
			w.frame_wanted = false
			_ = queue_push(b, Event(Frame{
				window = w.handle,
				time_ms = target_ns / 1_000_000,
				time_ns = target_ns,
				refresh_ns = refresh_ns,
			}))
			pushed += 1
		}
	}
	if pushed > 0 {
		period := refresh_ns if refresh_ns > 0 else DEFAULT_REFRESH_NS
		b.comp_clock.next_frame_ns = target_ns if target_ns > now_ns else sat_add_u64(now_ns, period)
	}
	return pushed
}

// pump_messages drains queued thread messages into contract
// events, stopping when the OS queue is empty or the event
// ring is full (the rest stays in the OS queue).
@(private)
pump_messages :: proc(b: ^Windows_Backend) {
	_ = b
	for b.queue_count < WIN_QUEUE_CAP {
		msg: win.MSG
		if win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) == false {
			break
		}
		if msg.message == win.WM_QUIT {
			continue
		}
		_ = win.TranslateMessage(&msg)
		_ = win.DispatchMessageW(&msg)
	}
}

// build_batch drains the queue into the batch slice, remapping
// File_Drop paths into batch_paths with fresh scratch strings.
@(private, require_results)
build_batch :: proc(b: ^Windows_Backend) -> []Event {
	b.batch_paths_used = 0
	n := 0
	for b.queue_count > 0 {
		ev := b.queue[b.queue_head]
		b.queue_head = (b.queue_head + 1) % WIN_QUEUE_CAP
		b.queue_count -= 1
		if fd, is_drop := ev.(File_Drop); is_drop {
			room := WIN_MAX_BATCH_PATHS - b.batch_paths_used
			take := min(len(fd.paths), room)
			start := b.batch_paths_used
			for i in 0 ..< take {
				b.batch_paths[start + i] = scratch_copy(b, fd.paths[i])
			}
			b.batch_paths_used += take
			fd.paths = b.batch_paths[start:start + take]
			ev = Event(fd)
		}
		b.batch[n] = ev
		n += 1
	}
	return b.batch[:n]
}

// wait_events blocks in MsgWaitForMultipleObjectsEx until a
// batch is ready or timeout_ms elapses (empty batch, nil
// error). The object list is the wake event plus every
// external_wait_register handle (external_windows.odin), so one
// blocking call serves windows, wake and app objects together.
// Unsupported before the first window_open or the first external
// registration, mirroring Linux. A wait failure (including a
// registered handle the app closed) reports Os_Failed.
@(require_results)
wait_events :: proc(p: ^Platform, timeout_ms: i32) -> ([]Event, Error) {
	if err := check_platform(p); err != nil {
		return nil, err
	}
	b := backend_of(p)
	if b == nil {
		return nil, Platform_Error.Bad_Input
	}
	// External waits alone can drive the loop before the first
	// window exists (an IPC-only app), so readiness is
	// "a window was opened or an object was registered".
	if !b.ready && b.waits.count == 0 {
		return nil, Platform_Error.Unsupported
	}
	if b.queue_count == 0 {
		b.scratch_used = 0
	}
	deadline: u64 = 0
	has_deadline := timeout_ms >= 0
	if has_deadline {
		deadline = u64(GetTickCount64()) + u64(timeout_ms)
	}
	handles: [1 + EXT_MAX_WAITS]win.HANDLE
	n_handles, wake_count := build_wait_handles(b, handles[:])
	handle_ptr := raw_data(handles[:])
	for {
		_ = synthesize_frames(b)
		pump_messages(b)
		_ = synthesize_frames(b)
		if b.queue_count > 0 {
			break
		}
		wait_ms := win.INFINITE
		if has_deadline {
			now := u64(GetTickCount64())
			if now >= deadline {
				wait_ms = 0
			} else {
				remaining := deadline - now
				if remaining > u64(max(win.DWORD)) - 1 {
					wait_ms = win.INFINITE
				} else {
					wait_ms = win.DWORD(remaining)
				}
			}
		}
		wait_ms = compositor_wait_timeout_ms(b, wait_ms)
		result := MsgWaitForMultipleObjectsEx(n_handles, handle_ptr, wait_ms, win.QS_ALLINPUT, MWMO_INPUTAVAILABLE)
		if result == win.WAIT_FAILED {
			return nil, Platform_Error.Os_Failed
		}
		if result == win.WAIT_TIMEOUT {
			return b.batch[:0], nil
		}
		if result >= win.WAIT_OBJECT_0 && result < win.WAIT_OBJECT_0 + n_handles {
			// One object (wake event or a registered external
			// handle) is ready; the slot mapping is in
			// external_windows.odin.
			wait_object_event(b, int(result - win.WAIT_OBJECT_0), wake_count)
		}
		// WAIT_OBJECT_0 + n_handles: input available. Any result
		// loops back to pump at the top.
	}
	return build_batch(b), nil
}

// wake signals the wake event. Safe from any thread: no
// allocation, no lock. Multiple wakes coalesce into one Wake
// in the next batch. Unsupported before the first window_open.
@(require_results)
wake :: proc(p: ^Platform) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	b := backend_of(p)
	if b == nil {
		return Platform_Error.Bad_Input
	}
	if (!b.ready && b.waits.count == 0) || !handle_is_valid(b.wake_event) {
		return Platform_Error.Unsupported
	}
	if win.SetEvent(b.wake_event) == false {
		return Platform_Error.Os_Failed
	}
	return nil
}
