package loop

import "core:mem"

// context_of returns the context a live socket runs with, or nil for an unknown or closed socket.
context_of :: proc(l: ^Loop, s: Socket) -> ^Context {
	p := lookup(l, s)
	if p == nil {
		return nil
	}
	return p.ctx
}

// can_rebind tells if rebind would accept s and ctx. It changes nothing.
// A socket that is paused by pause_read is refused: the new owner would not know it is
// not read. Call resume_read first.
@(require_results)
can_rebind :: proc(l: ^Loop, s: Socket, ctx: ^Context) -> bool {
	p := lookup(l, s)
	return p != nil && p.kind == .Open && !p.closing && !p.paused && valid_context(l, ctx)
}

// rebind gives an open socket to another context. The old owner must not touch the
// extension afterwards: it is cleared for the new context and its timers are off.
// Queued writes stay and the new queue limit applies. Events go to ctx from now on.
@(require_results)
rebind :: proc(l: ^Loop, s: Socket, ctx: ^Context) -> Error {
	if !can_rebind(l, s, ctx) {
		return .Invalid
	}
	p := lookup(l, s)
	p.ctx = ctx
	p.short = 0
	p.long = 0
	if ctx.ext_size > 0 {
		mem.zero(socket_ext(l, s), ctx.ext_size)
	}
	return .None
}
