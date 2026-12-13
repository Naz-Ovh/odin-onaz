package platform

import win "core:sys/windows"

// Windows mapping of the external-wait contract
// (external_wait.odin): external_wait_register adds the app's
// HANDLE to the object list wait_events passes to
// MsgWaitForMultipleObjectsEx, next to the wake event, so one
// blocking call serves window input, wake and app objects
// together. No thread, no polling, no extra message window.
//
// The platform never resets, duplicates or closes the handle: an
// auto-reset event clears itself when the wait returns, a
// manual-reset event or a thread/process handle stays signalled
// until the app clears it, and until then every wait reports
// External_Ready again (level-triggered, like epoll on Linux).
// Readiness coalesces to one event per registered object per
// batch, and a closed handle left registered fails the whole wait
// with Os_Failed, so unregister before closing it.

@(require_results)
external_wait_register :: proc(p: ^Platform, src: External_Handle, token: u64) -> (External_Wait_Id, Error) {
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_external_handle(src); err != nil {
		return 0, err
	}
	b := backend_of(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	h := win.HANDLE(uintptr(src))
	if !handle_is_valid(h) {
		return 0, Platform_Error.Bad_Input
	}
	// One registration per object: a duplicated handle in the
	// wait list is a caller bug, not a second notification.
	for i in 0..<EXT_MAX_WAITS {
		if b.waits.slots[i].used && b.wait_handles[i] == h {
			return 0, Platform_Error.Bad_Input
		}
	}
	slot, id, ok := external_wait_add(&b.waits, token)
	if !ok {
		return 0, Platform_Error.Limit_Reached
	}
	b.wait_handles[slot] = h
	return id, nil
}

// external_wait_unregister forgets the handle. It never closes it
// (the app owns it) and never resets its state.
@(require_results)
external_wait_unregister :: proc(p: ^Platform, id: External_Wait_Id) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	b := backend_of(p)
	if b == nil {
		return Platform_Error.Bad_Input
	}
	slot, ok := external_wait_find(&b.waits, id)
	if !ok {
		return Platform_Error.Bad_Input
	}
	b.wait_handles[slot] = {}
	_, _, _ = external_wait_remove(&b.waits, id)
	return nil
}

// build_wait_handles fills the object list for
// MsgWaitForMultipleObjectsEx: the wake event first when it is
// valid, then every registered handle in slot order. wake_count
// is how many leading handles are not external (0 or 1), which is
// what maps a wait result index back to external_slot_for_index.
@(private, require_results)
build_wait_handles :: proc(b: ^Windows_Backend, handles: []win.HANDLE) -> (n: win.DWORD, wake_count: int) {
	if handle_is_valid(b.wake_event) && len(handles) > 0 {
		handles[0] = b.wake_event
		n = 1
		wake_count = 1
	}
	for i in 0..<EXT_MAX_WAITS {
		if !b.waits.slots[i].used || !handle_is_valid(b.wait_handles[i]) {
			continue
		}
		if int(n) >= len(handles) {
			break
		}
		handles[n] = b.wait_handles[i]
		n += 1
	}
	return n, wake_count
}

// queue_push_external coalesces readiness of one registration
// into at most one queued External_Ready.
@(private)
queue_push_external :: proc(b: ^Windows_Backend, id: External_Wait_Id, token: u64) {
	for i in 0..<b.queue_count {
		entry := &b.queue[(b.queue_head + i) % WIN_QUEUE_CAP]
		if ready, is_ready := entry^.(External_Ready); is_ready && ready.id == id {
			return
		}
	}
	_ = queue_push(b, Event(External_Ready{id = id, token = token}))
}

// wait_object_event turns one MsgWaitForMultipleObjectsEx result
// into its event: a wake or external readiness. Input availability
// and timeouts are not object results and produce nothing here.
@(private)
wait_object_event :: proc(b: ^Windows_Backend, object: int, wake_count: int) {
	if object < wake_count {
		_ = win.ResetEvent(b.wake_event)
		queue_push_wake(b)
		return
	}
	slot, ok := external_slot_for_index(&b.waits, object - wake_count)
	if !ok {
		return
	}
	wait := &b.waits.slots[slot]
	queue_push_external(b, wait.id, wait.token)
}