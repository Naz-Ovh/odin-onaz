package loop

import "core:mem"

// Socket pairs a one-based index with a generation. Zero is always invalid.
Socket :: distinct u64

Socket_Hook :: proc(l: ^Loop, s: Socket)

// Keep immutable and alive through close. A zero queue limit enables direct
// writes only; otherwise the queue is allocated lazily on the first partial
// write, grown geometrically to the limit, and released at the next timeout
// sweep after it drains (see write.odin and events.sweep). The callback data
// slice is mutable and expires upon return.
Context :: struct {
	ext_size, max_backpressure: int,
	on_open, on_writable, on_close, on_end: Socket_Hook,
	on_timeout, on_long_timeout, on_connect_error: Socket_Hook,
	on_data: proc(l: ^Loop, s: Socket, data: []u8),
}

@(private = "package")
Kind :: enum u8 {Free, Listener, Connecting, Paired, Open, Closed}

@(private = "package")
Slot :: struct {
	ctx: ^Context,
	queue: []u8,
	start, end: int,
	fd: FD,
	gen, next: u32,
	kind: Kind,
	short, long: u8,
	// ended: no more reads. For a listener it means paused, so it is not watched.
	// paused: ended was set by pause_read, not by the peer (see read_pause.odin).
	// detached: epoll does not watch the descriptor now (a paused socket with nothing to write).
	ended, closing, shut, waiting, local, paused, detached: bool,
}

@(private = "package")
HEADER :: (size_of(Slot) + 15) &~ 15

@(private = "package")
valid_context :: proc(l: ^Loop, ctx: ^Context) -> bool {
	return l != nil && owner == l && ctx != nil && ctx.ext_size >= 0 &&
	       ctx.ext_size <= l.stride - HEADER && ctx.max_backpressure >= 0 &&
	       ctx.max_backpressure <= int(max(i32))
}

// socket_pair opens two local, connected stream endpoints without networking.
// Both endpoints receive on_open asynchronously on the next writable event.
@(require_results)
socket_pair :: proc(l: ^Loop, left, right: ^Context) -> (a, b: Socket, err: Error) {
	if !valid_context(l, left) || !valid_context(l, right) {
		return 0, 0, .Invalid
	}
	pair := backend_pair() or_return
	a, err = adopt(l, left, pair[0], .Paired)
	if err != .None {
		backend_close(pair[1])
		return 0, 0, err
	}
	b, err = adopt(l, right, pair[1], .Paired)
	if err != .None {
		retire(l, a, lookup(l, a), false)
		if !l.dispatching {
			reclaim(l)
		}
		return 0, 0, err
	}
	return a, b, .None
}

// Index is checked by lookup or comes from our own free list. Each disjoint
// record starts on a 16-byte boundary and never moves while the loop lives.
@(private = "package")
slot :: proc(l: ^Loop, index: u32) -> ^Slot {
	return cast(^Slot)&l.memory[(int(index) - 1) * l.stride]
}

@(private = "package")
lookup :: proc(l: ^Loop, s: Socket, closed := false) -> ^Slot {
	i := u32(u64(s) & 0xffff_ffff)
	if l == nil || owner != l || i == 0 || i > u32(l.used) {
		return nil
	}
	p := slot(l, i)
	if p.gen != u32(s >> 32) || p.kind == .Free || (!closed && p.kind == .Closed) {
		return nil
	}
	return p
}

// slot_fast reuses the slot cached by dispatch when the socket generation
// still matches and the slot is live; otherwise it falls back to lookup.
@(private = "package")
slot_fast :: #force_inline proc(l: ^Loop, s: Socket) -> ^Slot {
	if l != nil && l.hot_socket == s {
		p := l.hot_slot
		if p != nil && p.gen == u32(u64(s) >> 32) && p.kind != .Free && p.kind != .Closed {
			return p
		}
	}
	return lookup(l, s)
}

// socket_ext borrows zeroed 16-byte-aligned inline data through the close callback.
socket_ext :: #force_inline proc(l: ^Loop, s: Socket) -> rawptr {
	if l != nil && l.hot_socket == s {
		p := l.hot_slot
		if p != nil && p.gen == u32(u64(s) >> 32) && p.kind != .Free {
			return l.hot_ext
		}
	}
	p := lookup(l, s, true)
	if p == nil || p.ctx.ext_size == 0 {
		return nil
	}
	i := int(u32(u64(s) & 0xffff_ffff)) - 1
	return &l.memory[i * l.stride + HEADER]
}

@(private = "package", require_results)
adopt :: proc(l: ^Loop, ctx: ^Context, fd: FD, kind: Kind, is_local := false) -> (Socket, Error) {
	if l.free_head == 0 && l.used == l.capacity {
		backend_close(fd)
		return 0, .Capacity
	}
	// The backpressure queue stays nil (no allocation) until a write is
	// only partly sent; see queue_reserve in write.odin.
	i := l.free_head
	gen := u32(0)
	if i == 0 {
		l.used += 1
		i = u32(l.used)
	} else {
		p := slot(l, i)
		l.free_head = p.next
		gen = p.gen
	}
	p := slot(l, i)
	p^ = {ctx = ctx, fd = fd, kind = kind, gen = gen + 1, local = kind == .Paired || is_local}
	s := Socket(u64(p.gen) << 32 | u64(i))
	if ctx.ext_size > 0 {
		mem.zero(socket_ext(l, s), ctx.ext_size)
	}
	l.active += 1
	if err := backend_watch(l, s, p, true); err != .None {
		retire(l, s, p, false)
		if !l.dispatching {
			reclaim(l)
		}
		return 0, err
	}
	return s, .None
}

@(private)
retire :: proc(l: ^Loop, s: Socket, p: ^Slot, notify: bool) {
	backend_close(p.fd)
	p.kind = .Closed
	if p.waiting {
		p.waiting = false
		l.waiting_count -= 1
	}
	p.next = l.closed_head
	l.closed_head = u32(u64(s) & 0xffff_ffff)
	l.active -= 1
	if l.corked == s {
		l.corked, l.cork_len = 0, 0
		l.cork_slot = nil
		l.cork_auto = false
	}
	if notify && p.ctx.on_close != nil {
		was := l.dispatching
		l.dispatching = true
		p.ctx.on_close(l, s)
		l.dispatching = was
	}
}

// close invalidates a socket immediately. Storage survives through post.
close :: proc(l: ^Loop, s: Socket) {
	if p := lookup(l, s); p != nil {
		retire(l, s, p, true)
		if !l.dispatching {
			reclaim(l)
		}
	}
}

@(private = "package")
reclaim :: proc(l: ^Loop) {
	for l.closed_head != 0 {
		i := l.closed_head
		p := slot(l, i)
		l.closed_head = p.next
		if p.queue != nil {
			delete(p.queue, l.allocator)
		}
		p^ = {gen = p.gen, next = l.free_head}
		if p.gen != max(u32) {
			l.free_head = i
		}
	}
	if l.paused_top != 0 {
		// A failure is kept: the listener stays paused and the next sweep tries again and reports it.
		_ = resume_listeners(l)
	}
}

// storage_bytes reports the native struct, aligned stride and total bytes
// reserved by the loop including fixed buffers, unused slots and live queue
// allocations. Idle sockets that never had a partial write contribute no
// queue bytes. It excludes allocator metadata, caller contexts and kernel
// TCP state.
@(require_results)
storage_bytes :: proc(l: ^Loop) -> (header, stride: int, total: u64) {
	if l == nil || owner != l {
		return 0, 0, 0
	}
	total = u64(size_of(Loop)) + u64(len(l.memory)) +
	        u64(len(l.buffers.receive)) + u64(len(l.buffers.cork))
	for i in 1 ..= l.used {
		total += u64(len(slot(l, u32(i)).queue))
	}
	return size_of(Slot), l.stride, total
}
