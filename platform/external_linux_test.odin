#+build linux
// A real pipe on the real epoll: registering a read fd makes
// wait_events block on it next to the window system (no
// compositor needed, the epoll fds open on demand), a write wakes
// the wait with External_Ready carrying the caller token, the
// unread readiness repeats (level-triggered), and unregistering
// stops it.
package platform

import "core:sys/linux"
import "core:testing"

@(test)
test_linux_external_pipe_wakes_wait :: proc(t: ^testing.T) {
	fds: [2]linux.Fd
	if linux.pipe2(&fds, {.NONBLOCK, .CLOEXEC}) != nil {
		return
	}
	defer _ = linux.close(fds[0])
	defer _ = linux.close(fds[1])
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	read_handle := External_Handle(uintptr(fds[0]))
	// Nothing registered yet: the platform has no wait machinery,
	// so the call reports Unsupported instead of blocking.
	_, pre := wait_events(p, 0)
	testing.expect(t, pre == Error(Platform_Error.Unsupported), "wait_events before any registration")
	id, rerr := external_wait_register(p, read_handle, 4242)
	testing.expect(t, rerr == nil && id != 0, "register pipe read fd")
	if rerr != nil {
		return
	}
	// A poll with no data queued returns an empty batch, not an
	// error: the fd is in the set but not ready.
	batch, werr := wait_events(p, 0)
	testing.expect(t, werr == nil && len(batch) == 0, "registered but idle fd produces no event")
	// The second registration of the same fd is rejected, and
	// does not disturb the first.
	_, dup := external_wait_register(p, read_handle, 1)
	testing.expect(t, dup == Error(Platform_Error.Bad_Input), "duplicate fd registration rejected")
	msg := [4]u8{'p', 'i', 'n', 'g'}
	n, we := linux.write(fds[1], msg[:])
	testing.expect(t, n == len(msg) && we == nil, "write the pipe")
	batch, werr = wait_events(p, 1000)
	testing.expect(t, werr == nil, "wait_events returns on external readiness")
	ready_ok := false
	for ev in batch {
		if ready, is_ready := ev.(External_Ready); is_ready {
			ready_ok = ready.id == id && ready.token == 4242
		}
	}
	testing.expect(t, ready_ok, "External_Ready carries the registration id and token")
	// Still unread: level-triggered readiness repeats.
	batch, werr = wait_events(p, 0)
	repeated := false
	for ev in batch {
		if ready, is_ready := ev.(External_Ready); is_ready && ready.id == id {
			repeated = true
		}
	}
	testing.expect(t, werr == nil && repeated, "unread readiness repeats")
	// Drain, then a timeout poll is empty again.
	drain: [8]u8
	_, _ = linux.read(fds[0], drain[:])
	batch, werr = wait_events(p, 0)
	testing.expect(t, werr == nil && len(batch) == 0, "drained fd produces no event")
	// Unregistered: a write no longer wakes the wait, and the
	// stale id cannot be unregistered twice.
	testing.expect(t, external_wait_unregister(p, id) == nil, "unregister the fd")
	testing.expect(t, external_wait_unregister(p, id) == Error(Platform_Error.Bad_Input), "double unregister is Bad_Input")
	n, we = linux.write(fds[1], msg[:])
	testing.expect(t, n == len(msg) && we == nil, "write after unregister")
	batch, werr = wait_events(p, 50)
	testing.expect(t, werr == nil && len(batch) == 0, "unregistered fd no longer wakes the wait")
	// Registration is bounded per Platform: duplicate the read fd
	// so every registration is a distinct descriptor (the dups
	// stay open, an epoll entry outlives a closed dup of the same
	// file), fill the table, and the next one reports
	// Limit_Reached.
	ids: [EXT_MAX_WAITS]External_Wait_Id
	dups: [EXT_MAX_WAITS + 1]linux.Fd
	dup_n := 0
	defer {
		for d in dups[:dup_n] {
			if d != 0 {
				_ = linux.close(d)
			}
		}
	}
	for i in 0..<EXT_MAX_WAITS {
		duped, de := linux.dup(fds[0])
		testing.expect(t, de == nil, "dup the read fd")
		if de != nil {
			break
		}
		dups[dup_n] = duped
		dup_n += 1
		rid, rerr2 := external_wait_register(p, External_Handle(uintptr(duped)), u64(i))
		testing.expect(t, rerr2 == nil, "registration accepted up to the cap")
		ids[i] = rid
	}
	extra, extra_err := linux.dup(fds[0])
	if extra_err == nil {
		dups[dup_n] = extra
		dup_n += 1
		_, full_err := external_wait_register(p, External_Handle(uintptr(extra)), 99)
		testing.expect(t, full_err == Error(Platform_Error.Limit_Reached), "a full table reports Limit_Reached")
	}
	for rid in ids {
		if rid != 0 {
			testing.expect(t, external_wait_unregister(p, rid) == nil, "every cap slot unregisters")
		}
	}
}

@(test)
test_linux_external_wait_validation :: proc(t: ^testing.T) {
	p, err := platform_init()
	testing.expect(t, err == nil && p != nil, "platform_init")
	defer platform_destroy(p)
	_, zero := external_wait_register(p, 0, 1)
	testing.expect(t, zero == Error(Platform_Error.Bad_Input), "zero handle rejected")
	_, nil_platform := external_wait_register(nil, External_Handle(1), 1)
	testing.expect(t, nil_platform == Error(Platform_Error.Bad_Input), "nil platform rejected")
	// A fd wider than int is a caller bug, never truncated.
	_, wide := external_wait_register(p, External_Handle(uintptr(max(i32)) + 1), 1)
	testing.expect(t, wide == Error(Platform_Error.Bad_Input), "over-wide handle rejected")
	testing.expect(t, external_wait_unregister(p, 0) == Error(Platform_Error.Bad_Input), "zero id rejected")
	testing.expect(t, external_wait_unregister(p, 12345) == Error(Platform_Error.Bad_Input), "unknown id rejected")
}