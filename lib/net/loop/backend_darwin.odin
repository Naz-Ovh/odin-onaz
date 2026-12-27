#+build darwin
package loop

import "core:c"
import "core:sys/kqueue"
import "core:sys/posix"
import "core:time"

// backend_now reads the monotonic clock in nanoseconds.
@(private = "package")
backend_now :: proc "contextless" () -> i64 {
	return i64(time.tick_diff(time.Tick{}, time.tick_now()))
}

// The descriptor carries its current kqueue interest so backend_watch only
// sends EV_ADD or EV_DELETE when the read or write filter changes.
@(private = "package")
FD :: struct {
	fd:           posix.FD,
	read, write:  bool,
	nopush:       bool,
	unix:         bool,
}

@(private = "package")
Backend :: struct {
	kq: kqueue.KQ,
	events: [1024]kqueue.KEvent,
}

@(private = "package")
WAKE_IDENT :: 0

@(private = "package")
TIMER_IDENT :: 1

@(private = "package")
SWEEP_MS :: 4000

@(private = "package", require_results)
backend_init :: proc(b: ^Backend) -> (result: Error) {
	kq, err := kqueue.kqueue()
	if err != .NONE {
		return .System
	}
	defer if result != .None {
		posix.close(kq)
	}
	changes := [2]kqueue.KEvent{
		{
			ident = WAKE_IDENT,
			filter = .User,
			flags = {.Add, .Enable, .Clear},
		},
		{
			ident = TIMER_IDENT,
			filter = .Timer,
			flags = {.Add, .Enable},
			data = SWEEP_MS,
		},
	}
	if _, e := kqueue.kevent(kq, changes[:], nil, nil); e != .NONE {
		return .System
	}
	b.kq = kq
	return .None
}

@(private = "package")
backend_destroy :: proc(b: ^Backend) {
	posix.close(b.kq)
	b^ = {}
}

@(private = "package", require_results)
kevent_apply :: proc(kq: kqueue.KQ, changes: []kqueue.KEvent) -> Error {
	for {
		_, err := kqueue.kevent(kq, changes, nil, nil)
		if err == .EINTR {
			continue
		}
		if err == .ENOMEM {
			return .Allocation
		}
		if err != .NONE {
			return .System
		}
		return .None
	}
}

@(private = "package", require_results)
backend_wakeup :: proc(b: ^Backend) -> Error {
	trigger := [1]kqueue.KEvent{
		{
			ident = WAKE_IDENT,
			filter = .User,
			fflags = {user = {.Trigger}},
		},
	}
	return kevent_apply(b.kq, trigger[:])
}

@(private = "package", require_results)
backend_watch :: proc(l: ^Loop, s: Socket, p: ^Slot, add: bool) -> Error {
	want_r := want_read(l, p)
	want_w := p.waiting || p.kind == .Connecting || p.kind == .Paired
	old_r, old_w := false, false
	if !add {
		old_r, old_w = p.fd.read, p.fd.write
	}
	changes: [2]kqueue.KEvent
	n := 0
	if want_r != old_r {
		flags: kqueue.Flags
		if want_r {
			flags = {.Add}
		} else {
			flags = {.Delete}
		}
		changes[n] = {
			ident = uintptr(p.fd.fd),
			filter = .Read,
			flags = flags,
			udata = rawptr(uintptr(s)),
		}
		n += 1
	}
	if want_w != old_w {
		flags: kqueue.Flags
		if want_w {
			flags = {.Add}
		} else {
			flags = {.Delete}
		}
		changes[n] = {
			ident = uintptr(p.fd.fd),
			filter = .Write,
			flags = flags,
			udata = rawptr(uintptr(s)),
		}
		n += 1
	}
	if n == 0 {
		return .None
	}
	if e := kevent_apply(l.backend.kq, changes[:n]); e != .None {
		return e
	}
	p.fd.read, p.fd.write = want_r, want_w
	return .None
}

// backend_pause stops the events of a listener, which is marked ended: its read filter goes.
@(private = "package", require_results)
backend_pause :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	return backend_watch(l, s, p, false)
}

// backend_resume watches a paused listener again; the caller has cleared ended.
@(private = "package", require_results)
backend_resume :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	return backend_watch(l, s, p, false)
}

@(private = "package", require_results)
backend_wait :: proc(l: ^Loop, timeout: i32) -> Error {
	b := &l.backend
	ts: posix.timespec
	ts_ptr: ^posix.timespec
	if timeout >= 0 {
		ts = {
			tv_sec  = posix.time_t(timeout / 1000),
			tv_nsec = c.long(timeout % 1000) * 1_000_000,
		}
		ts_ptr = &ts
	}
	n, err := kqueue.kevent(b.kq, nil, b.events[:], ts_ptr)
	if err == .EINTR {
		return .None
	}
	if err != .NONE {
		return .System
	}
	result := Error.None
	for i in 0 ..< int(n) {
		ev := b.events[i]
		#partial switch ev.filter {
		case .User:
			run_jobs(l)
		case .Timer:
			ticks := u64(1)
			if ev.data > 0 {
				ticks = u64(ev.data)
			}
			if e := sweep(l, ticks); e != .None && result == .None {
				result = e
			}
		case .Read, .Write:
			readable := ev.filter == .Read
			writable := ev.filter == .Write
			fault := .Error in ev.flags
			if .EOF in ev.flags {
				if ev.filter == .Write {
					fault = true
				} else {
					readable = true
				}
			}
			s := Socket(uintptr(ev.udata))
			if e := dispatch(l, s, readable, writable, fault); e != .None && result == .None {
				result = e
			}
		case:
		}
	}
	return result
}
