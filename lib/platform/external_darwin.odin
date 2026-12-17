package platform

import cffi "core:c"

import CF "core:sys/darwin/CoreFoundation"
import posix "core:sys/posix"

// macOS mapping of the external-wait contract
// (external_wait.odin): external_wait_register wraps the
// app's fd in a CFSocket read source (<CoreFoundation/
// CFSocket.h>: CFSocketCreateWithNative +
// CFSocketCreateRunLoopSource) added to the current run
// loop next to the AppKit sources, so one CFRunLoopRunInMode
// in wait_events serves windows, wake and app fds together.
// No thread, no polling. The platform never reads, resets
// or closes the fd: CFSocket only reports readability (the
// callback drains nothing), readiness is level-triggered
// (the source stays enabled until the app drains the fd
// and the next run-loop pass may report it again), and it
// coalesces to one External_Ready per registration per
// batch. The app owns the fd and unregisters before
// closing it; a closed fd left registered makes the socket
// report errors (dropped on unregister; documented in the
// platform README, mirroring the Linux epoll drop).

// external_socket_callback queues one External_Ready for
// its registration. Runs on the run-loop (owner) thread.
@(private)
external_socket_callback :: proc "c" (socket: CF.SocketRef, type: CF.SocketCallBackType, address: CF.DataRef, data: rawptr, info: rawptr) {
	_ = socket
	_ = type
	_ = address
	_ = data
	b := cast(^Darwin_Backend)info
	if b == nil {
		return
	}
	// Find the registration by info pointer equality is
	// impossible here (info is the backend), so matching
	// happens in queue_external_for_socket below via the
	// socket identity: the callback receives its socket,
	// and slots are matched by wait_sockets[slot].
	for i in 0 ..< EXT_MAX_WAITS {
		if b.waits.slots[i].used && b.wait_sockets[i] == socket {
			wait := &b.waits.slots[i]
			queue_push_external_darwin(b, wait.id, wait.token)
			return
		}
	}
}

// queue_push_external_darwin coalesces readiness of one
// registration into at most one queued External_Ready.
@(private)
queue_push_external_darwin :: proc "contextless" (b: ^Darwin_Backend, id: External_Wait_Id, token: u64) {
	for i in 0 ..< b.queue_count {
		entry := &b.queue[(b.queue_head+i)%DARWIN_QUEUE_CAP]
		if ready, is_ready := entry^.(External_Ready); is_ready && ready.id == id {
			return
		}
	}
	_ = queue_push_darwin(b, Event(External_Ready{id = id, token = token}))
}

@(require_results)
external_wait_register :: proc(p: ^Platform, src: External_Handle, token: u64) -> (External_Wait_Id, Error) {
	if err := check_platform(p); err != nil {
		return 0, err
	}
	if err := check_external_handle(src); err != nil {
		return 0, err
	}
	b := backend_of_darwin(p)
	if b == nil {
		return 0, Platform_Error.Bad_Input
	}
	fd := posix.FD(cffi.int(uintptr(src)))
	if fd < 0 {
		return 0, Platform_Error.Bad_Input
	}
	if fd > 0x3FFF_FFFF {
		return 0, Platform_Error.Bad_Input
	}
	// One registration per fd (a duplicated CFSocket would
	// double-report; caller bug, not a second notification).
	for i in 0 ..< EXT_MAX_WAITS {
		if b.waits.slots[i].used && b.wait_fds[i] == fd {
			return 0, Platform_Error.Bad_Input
		}
	}
	ctx: CF.SocketContext
	ctx.version = 0
	ctx.info = rawptr(b)
	sock := CF.SocketCreateWithNative(nil, CF.SocketNativeHandle(fd), CF.OptionFlags(CF.SocketCallBackType.ReadCallBack), external_socket_callback, &ctx)
	if sock == nil {
		return 0, Platform_Error.Os_Failed
	}
	src_ref := CF.SocketCreateRunLoopSource(nil, sock, 0)
	if src_ref == nil {
		CF.Release(cast(CF.TypeRef)sock)
		return 0, Platform_Error.Os_Failed
	}
	slot, id, ok := external_wait_add(&b.waits, token)
	if !ok {
		CF.Release(cast(CF.TypeRef)src_ref)
		CF.Release(cast(CF.TypeRef)sock)
		return 0, Platform_Error.Limit_Reached
	}
	b.wait_sockets[slot] = sock
	b.wait_sources[slot] = src_ref
	b.wait_fds[slot] = fd
	CF.RunLoopAddSource(CF.RunLoopGetCurrent(), src_ref, runloop_default_mode())
	CF.SocketEnableCallBacks(sock, CF.OptionFlags(CF.SocketCallBackType.ReadCallBack))
	return id, nil
}

// external_wait_unregister forgets the fd: the CFSocket
// source is removed from the run loop and released. It
// never closes the fd (the app owns it) and never reads
// or resets it.
@(require_results)
external_wait_unregister :: proc(p: ^Platform, id: External_Wait_Id) -> Error {
	if err := check_platform(p); err != nil {
		return err
	}
	b := backend_of_darwin(p)
	if b == nil {
		return Platform_Error.Bad_Input
	}
	slot, ok := external_wait_find(&b.waits, id)
	if !ok {
		return Platform_Error.Bad_Input
	}
	if b.wait_sources[slot] != nil {
		CF.RunLoopRemoveSource(CF.RunLoopGetCurrent(), b.wait_sources[slot], runloop_default_mode())
		CF.Release(cast(CF.TypeRef)b.wait_sources[slot])
		b.wait_sources[slot] = nil
	}
	if b.wait_sockets[slot] != nil {
		CF.Release(cast(CF.TypeRef)b.wait_sockets[slot])
		b.wait_sockets[slot] = nil
	}
	b.wait_fds[slot] = -1
	_, _, _ = external_wait_remove(&b.waits, id)
	return nil
}
