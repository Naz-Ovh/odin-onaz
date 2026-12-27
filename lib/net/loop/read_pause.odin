package loop

// pause_read stops reading from an open socket until resume_read. Writes, timeouts and close
// still work. Bytes that wait in the kernel stay there, so a slow receiver slows the sender.
// A peer that closes during the pause loses nothing: resume_read delivers the waiting bytes
// and then on_end. On Linux a paused socket with nothing to write leaves epoll, so a hang-up
// does not wake the loop. A pause does not cancel the on_data call that is running.
@(require_results)
pause_read :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Open {
		return .Closed
	}
	// A socket whose peer has ended is not read any more. There is nothing to pause.
	if p.ended {
		return .None
	}
	// `ended` is what the backends already read, so want_read stays one check.
	p.ended, p.paused = true, true
	if err := backend_watch(l, s, p, false); err != .None {
		p.ended, p.paused = false, false
		return err
	}
	return .None
}

// resume_read watches a socket again after pause_read. Waiting bytes arrive as usual.
// It does nothing for a socket that is not paused.
@(require_results)
resume_read :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Open {
		return .Closed
	}
	if !p.paused {
		return .None
	}
	// `paused` stays set during the call: a backend that took the socket out of its poller
	// (see backend_watch) puts it back when it sees `paused` and an interest.
	p.ended = false
	if err := backend_watch(l, s, p, false); err != .None {
		p.ended = true
		return err
	}
	p.paused = false
	return .None
}

// ext_capacity returns the bytes of extension storage that each socket of the loop has.
// It is 0 for a loop that is not started.
ext_capacity :: proc(l: ^Loop) -> int {
	if l == nil || owner != l {
		return 0
	}
	return l.stride - HEADER
}
