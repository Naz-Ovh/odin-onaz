package platform

import "core:sys/linux"

// Linux mapping of the external-wait contract
// (external_wait.odin): external_wait_register adds the app's fd
// to the same epoll instance wait_events blocks in, tagged
// TAG_EXTERNAL_BASE + slot (wire_linux.odin). Registering opens
// the epoll fds on demand (ensure_epoll), so an app can register
// its IPC socket before the first window_open and still block in
// one wait from then on.
//
// EPOLLIN is level-triggered: an event stays ready until the app
// reads it, so a half-drained socket wakes the next wait too. The
// backend never reads the fd, never sets it non-blocking and never
// closes it; every one of those is the app's decision. Readiness is
// reported through the bounded event queue, so the fd's arrival
// keeps its place in the batch order.

@(require_results)
external_wait_register :: proc(p: ^Platform, src: External_Handle, token: u64) -> (External_Wait_Id, Error) {
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_external_handle(src); err != nil {
		return 0, err
	}
	// fds are int-width on Linux; a wider value is a caller bug,
	// not something to truncate into a different descriptor.
	if u64(src) > u64(max(i32)) {
		return 0, Platform_Error.Bad_Input
	}
	b := backend_of(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	if !ensure_epoll(b) {
		return 0, Platform_Error.Os_Failed
	}
	slot, id, ok := external_wait_add(&b.waits, token)
	if !ok {
		return 0, Platform_Error.Limit_Reached
	}
	fd := linux.Fd(i32(src))
	ready := linux.EPoll_Event{events = {.IN}, data = {u64 = TAG_EXTERNAL_BASE + u64(slot)}}
	if e := linux.epoll_ctl(b.epoll_fd, .ADD, fd, &ready); e != nil {
		_, _, _ = external_wait_remove(&b.waits, id)
		// EEXIST is a second registration of the same object (one
		// registration per fd, the first one stays); a bad,
		// unsupported or unreadable fd is a caller error too.
		// Anything else (no memory, no table room in the kernel)
		// is an OS failure.
		#partial switch e {
		case .EEXIST, .EBADF, .EINVAL, .EPERM, .EACCES:
			return 0, Platform_Error.Bad_Input
		case:
			return 0, Platform_Error.Os_Failed
		}
	}
	b.wait_handles[slot] = src
	return id, nil
}

// external_wait_unregister drops the fd from the epoll set. The
// fd itself is untouched. An id that is unknown, already removed,
// or from another Platform is Bad_Input; the epoll_ctl result is
// deliberately ignored (an fd the app already closed is gone from
// the set too, and that is not an error worth failing the loop).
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
	src := b.wait_handles[slot]
	b.wait_handles[slot] = 0
	_, _, _ = external_wait_remove(&b.waits, id)
	if !b.epoll_open || src == 0 {
		return nil
	}
	_ = linux.epoll_ctl(b.epoll_fd, .DEL, linux.Fd(i32(src)), nil)
	return nil
}

// external_ready queues one External_Ready for a ready slot,
// coalescing with an unread event for the same registration. A
// full queue drops it; level-triggered epoll reports the
// readiness again on the next wait, so nothing is lost.
@(private)
external_ready :: proc(b: ^Linux_Backend, slot: int) {
	if slot < 0 || slot >= EXT_MAX_WAITS {
		return
	}
	w := &b.waits.slots[slot]
	if !w.used {
		return
	}
	for i in 0..<b.queue_count {
		entry := &b.queue[(b.queue_head + i) % QUEUE_CAP]
		if ready, is_ready := entry.ev.(External_Ready); is_ready && ready.id == w.id {
			return
		}
	}
	_ = queue_push(b, Event(External_Ready{id = w.id, token = w.token}))
}