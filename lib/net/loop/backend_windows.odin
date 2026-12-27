#+build windows
#+private package
package loop

import "core:mem"
import "core:sync"
import win "core:sys/windows"
import "core:time"

FD :: struct {
	sock: win.SOCKET,
	poll: ^Win_Poll,
}

// One independent request per slot index. Only io and info are driver-owned
// while issued != 0. A reused index may have a new live generation meanwhile.
Win_Poll :: struct {
	io: win.IO_STATUS_BLOCK,
	info: Afd_Info,
	afd: win.HANDLE,
	base: win.SOCKET,
	live, issued: Socket,
	interest: u32,
	cancelling: bool,
}

Win_Group :: struct {
	afd: win.HANDLE,
	polls: [32]Win_Poll,
}

Backend :: struct {
	port: win.HANDLE,
	groups: []^Win_Group,
	allocator: mem.Allocator,
	in_flight: int,
	dispatching: ^Win_Poll,
	events: [256]win.OVERLAPPED_ENTRY,
	last_tick: time.Tick,
	wake_lock: sync.Mutex,
	wake_pending: bool,
}

@(require_results)
backend_init :: proc(b: ^Backend) -> Error {
	data: win.WSADATA
	if win.WSAStartup(0x0202, &data) != 0 {
		return .System
	}
	port := win.CreateIoCompletionPort(win.INVALID_HANDLE_VALUE, nil, 0, 1)
	if port == nil {
		_ = win.WSACleanup()
		return .System
	}
	b^ = {port = port, last_tick = time.tick_now()}
	return .None
}

backend_close :: proc(fd: FD) {
	if r := fd.poll; r != nil {
		r.live = 0
		// AFD_LOCAL_CLOSE also wakes the poll if cancellation loses a race.
		_ = afd_cancel(r)
	}
	_ = win.closesocket(fd.sock)
}

backend_destroy :: proc(b: ^Backend) {
	// Core has closed all sockets. Even successful cancellation does not
	// release the buffers until the corresponding packet has been consumed.
	for b.in_flight != 0 {
		n: win.DWORD
		if !win.GetQueuedCompletionStatusEx(b.port, &b.events[0], len(b.events), &n, win.INFINITE, false) {
			// A valid, exclusively owned port cannot be closed while draining.
			// Never release kernel-owned memory on an unexpected wait failure.
			panic("IOCP drain failed")
		}
		for event in b.events[:n] {
			if event.lpOverlapped != nil {
				b.in_flight -= 1
			}
		}
	}
	for group in b.groups {
		if group != nil {
			_ = win.CloseHandle(group.afd)
			free(group, b.allocator)
		}
	}
	if b.groups != nil {
		delete(b.groups, b.allocator)
	}
	_ = win.CloseHandle(b.port)
	_ = win.WSACleanup()
	b^ = {}
}

@(require_results)
backend_wakeup :: proc(b: ^Backend) -> Error {
	// Serialize the post with its flag so a failed post cannot strand jobs.
	sync.mutex_lock(&b.wake_lock)
	defer sync.mutex_unlock(&b.wake_lock)
	if !b.wake_pending {
		if !win.PostQueuedCompletionStatus(b.port, 0, 0, nil) {
			return .System
		}
		b.wake_pending = true
	}
	return .None
}

// Bound AFD cancellation scans to 32 polls per file. Allocate groups as
// indices are first touched, keeping their addresses stable through destroy.
@(require_results)
win_poll_for :: proc(l: ^Loop, s: Socket) -> (r: ^Win_Poll, err: Error) {
	b := &l.backend
	count :: len(Win_Group{}.polls)
	i := int(u64(s) & 0xffff_ffff) - 1
	if b.groups == nil {
		groups, e := mem.make_slice([]^Win_Group, 1 + (l.capacity - 1) / count, l.allocator)
		if e != nil {
			return nil, .Allocation
		}
		b.groups, b.allocator = groups, l.allocator
	}
	g := b.groups[i / count]
	if g == nil {
		afd := afd_open(b.port) or_return
		group, e := mem.new(Win_Group, l.allocator)
		if e != nil {
			_ = win.CloseHandle(afd)
			return nil, .Allocation
		}
		group.afd = afd
		b.groups[i / count] = group
		g = group
	}
	r = &g.polls[i % count]
	r.afd = g.afd
	return r, .None
}

@(require_results)
win_arm :: proc(l: ^Loop, r: ^Win_Poll, p: ^Slot) -> Error {
	mask: u32 = AFD_LOCAL_CLOSE | AFD_ABORT | AFD_CONNECT_FAIL
	if p.kind == .Listener {
		// A paused listener is ended: it asks for no accept.
		if !p.ended {
			mask |= AFD_ACCEPT
		}
	} else if want_read(l, p) {
		mask |= AFD_RECEIVE | AFD_DISCONNECT
	}
	if p.waiting || p.kind == .Connecting || p.kind == .Paired {
		mask |= AFD_SEND
	}
	if r.issued != 0 {
		// Removed interests can be filtered on delivery. Added interests
		// need a fresh poll, submitted once cancellation completes.
		if r.live != r.issued || mask &~ r.interest != 0 {
			return afd_cancel(r)
		}
		return .None
	}
	r.interest = mask
	if e := afd_submit(r); e != .None {
		return e
	}
	r.issued = r.live
	l.backend.in_flight += 1
	return .None
}

@(require_results)
backend_watch :: proc(l: ^Loop, s: Socket, p: ^Slot, add: bool) -> (err: Error) {
	if add {
		base := afd_base(p.fd.sock) or_return
		r := win_poll_for(l, s) or_return
		r.live, r.base = s, base
		p.fd.poll = r
	}
	r := p.fd.poll
	if r == nil {
		return .System
	}
	// Callbacks may change interests repeatedly. Rearm once on return.
	if r == l.backend.dispatching {
		return .None
	}
	return win_arm(l, r, p)
}

// backend_pause stops the events of a listener, which is marked ended: it asks for no accept.
// A poll that is already waiting may still complete once. Dispatch then ignores it.
@(require_results)
backend_pause :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	return backend_watch(l, s, p, false)
}

// backend_resume watches a paused listener again; the caller has cleared ended.
@(require_results)
backend_resume :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	return backend_watch(l, s, p, false)
}

@(require_results)
win_complete :: proc(l: ^Loop, r: ^Win_Poll) -> Error {
	b := &l.backend
	b.in_flight -= 1
	s := r.issued
	r.issued, r.cancelling = 0, false
	result := Error.None
	if s == r.live && u32(r.io.Status) != STATUS_CANCELLED {
		events: u32
		fault := r.io.Status < 0
		if !fault && r.info.count != 0 {
			events = r.info.events
			fault = r.info.status < 0 || events & (AFD_ABORT | AFD_CONNECT_FAIL | AFD_LOCAL_CLOSE) != 0
		}
		read := events & (AFD_ACCEPT | AFD_RECEIVE | AFD_DISCONNECT) != 0
		writable := events & AFD_SEND != 0
		if read || writable || fault {
			b.dispatching = r
			result = dispatch(l, s, read, writable, fault)
			b.dispatching = nil
		}
	}
	// This may now be a different socket occupying the same index.
	if p := lookup(l, r.live); p != nil {
		if e := win_arm(l, r, p); e != .None {
			close(l, r.live)
			return e
		}
	}
	return result
}

// backend_now reads the monotonic clock in nanoseconds.
backend_now :: proc "contextless" () -> i64 {
	return i64(time.tick_diff(time.Tick{}, time.tick_now()))
}

SWEEP_INTERVAL :: 4 * time.Second

@(require_results)
backend_wait :: proc(l: ^Loop, timeout: i32) -> Error {
	b := &l.backend
	remaining := max(SWEEP_INTERVAL - time.tick_since(b.last_tick), 0)
	ms := win.DWORD((remaining + time.Millisecond - 1) / time.Millisecond)
	if timeout >= 0 {
		ms = min(ms, win.DWORD(timeout))
	}
	n: win.DWORD
	if !win.GetQueuedCompletionStatusEx(b.port, &b.events[0], len(b.events), &n, ms, false) {
		if win.GetLastError() != win.WAIT_TIMEOUT {
			return .System
		}
		n = 0
	}
	// A busy port may never time out. Advance by whole periods even then,
	// preserving the fractional remainder across long pauses and callbacks.
	ticks := time.tick_since(b.last_tick) / SWEEP_INTERVAL
	swept := Error.None
	if ticks > 0 {
		b.last_tick = time.tick_add(b.last_tick, ticks * SWEEP_INTERVAL)
		swept = sweep(l, u64(ticks))
	}
	result := swept
	for event in b.events[:n] {
		if event.lpOverlapped == nil {
			sync.mutex_lock(&b.wake_lock)
			b.wake_pending = false
			sync.mutex_unlock(&b.wake_lock)
			run_jobs(l)
		} else {
			// Only afd_submit supplies a non-nil context on this private port.
			// It is the exact aligned Win_Poll pointer, never a Slot pointer.
			e := win_complete(l, cast(^Win_Poll)event.lpOverlapped)
			// GQCSEx removed the entire batch. Retire every request even
			// when an earlier accept or rearm failed.
			if result == .None {
				result = e
			}
		}
	}
	return result
}
