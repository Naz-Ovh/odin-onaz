package loop

import "core:mem"

// Lazy backpressure queue: a socket's queue is nil until a write is only
// partly sent to the kernel. It then grows geometrically (doubling, with a
// 1024-byte first allocation) up to Context.max_backpressure, which stays the
// hard cap for the .Backpressure error. Once drained, the allocation is kept
// for reuse until the next timeout sweep frees it (see sweep in events.odin),
// so a fill-drain-fill burst allocates once instead of on every cycle, while
// a socket that stays idle gives the memory back within one sweep interval.
// Writes that complete directly never allocate.

// queue_reserve ensures room for need bytes in total (queued plus new),
// allocating or growing the queue with the loop allocator. Occupied bytes
// move to offset zero. need must not exceed max_backpressure. Returns false
// on allocation failure; the old queue is left untouched in that case.
@(private, require_results)
queue_reserve :: #force_no_inline proc(l: ^Loop, p: ^Slot, need: int) -> bool {
	limit := p.ctx.max_backpressure
	if need <= len(p.queue) {
		return true
	}
	if need > limit {
		return false
	}
	size := 1024
	if len(p.queue) > 0 {
		if len(p.queue) <= max(int) / 2 {
			size = 2 * len(p.queue)
		} else {
			size = limit
		}
	}
	if size < need {
		size = need
	}
	if size > limit {
		size = limit
	}
	data, err := mem.alloc_bytes_non_zeroed(size, 16, l.allocator)
	if err != nil {
		return false
	}
	occupied := p.end - p.start
	copy(data, p.queue[p.start:p.end])
	if p.queue != nil {
		delete(p.queue, l.allocator)
	}
	p.queue = data
	p.start = 0
	p.end = occupied
	return true
}

// cork starts batching small writes to one socket. Pair with uncork.
@(require_results)
cork :: proc(l: ^Loop, s: Socket) -> Error {
	p := slot_fast(l, s)
	if p == nil || p.kind != .Open || p.closing || l.corked != 0 {
		return .Invalid
	}
	l.corked = s
	l.cork_slot = p
	l.cork_auto = false
	return .None
}

// is_corked tells whether s is the socket that cork batches now.
is_corked :: proc(l: ^Loop, s: Socket) -> bool {
	return l != nil && s != 0 && l.corked == s
}

// cork_reserve returns the next need bytes of the cork buffer of the corked
// socket s, room that write_corked would accept for one write of need bytes.
// Nothing is committed: the caller fills the slice and calls cork_commit, or
// drops it and keeps writing through write. It reports false when s is not
// corked, is not open, or need does not fit beside what is already batched.
@(require_results)
cork_reserve :: proc(l: ^Loop, s: Socket, need: int) -> ([]u8, bool) {
	if l == nil || need < 0 || l.corked != s || l.cork_slot == nil {
		return nil, false
	}
	p := l.cork_slot
	if p.kind != .Open || p.closing {
		return nil, false
	}
	occupied := p.end - p.start
	if occupied > p.ctx.max_backpressure {
		return nil, false
	}
	space := min(CORK_CAPACITY, p.ctx.max_backpressure - occupied)
	if need >= CORK_CAPACITY || need > space - l.cork_len {
		return nil, false
	}
	if len(l.buffers.cork) == 0 && !alloc_cork_buffer(l) {
		return nil, false
	}
	return l.buffers.cork[l.cork_len:l.cork_len + need], true
}

// cork_commit appends n bytes reserved by cork_reserve to the cork batch of
// s. It reports false and commits nothing when n was not reserved.
@(require_results)
cork_commit :: proc(l: ^Loop, s: Socket, n: int) -> bool {
	if l == nil || s == 0 || n < 0 || l.corked != s {
		return false
	}
	if n > len(l.buffers.cork) - l.cork_len {
		return false
	}
	l.cork_len += n
	l.cork_auto = false
	return true
}

@(private, require_results)
flush :: #force_inline proc(l: ^Loop, s: Socket, p: ^Slot, more: bool) -> Error {
	data := l.buffers.cork[:l.cork_len]
	l.cork_len = 0
	n, err := send(l, s, p, data, more)
	if n != len(data) || err != .None {
		close(l, s)
		return .System
	}
	return .None
}

@(private, require_results)
uncork_slot :: #force_inline proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	l.corked = 0
	l.cork_slot = nil
	l.cork_auto = false
	if l.cork_len == 0 {
		return .None
	}
	return flush(l, s, p, false)
}

// uncork sends the final batch without MSG_MORE. Queued bytes drain on OUT.
@(require_results)
uncork :: proc(l: ^Loop, s: Socket) -> Error {
	if l != nil && l.corked == s && l.cork_slot != nil {
		return uncork_slot(l, s, l.cork_slot)
	}
	p := slot_fast(l, s)
	if p == nil || l.corked != s {
		return .Invalid
	}
	return uncork_slot(l, s, p)
}

// queued_bytes returns the backpressure bytes currently held for s:
// the bounded queue occupancy plus any bytes still in the cork
// buffer when s is the corked socket. Unknown sockets report 0.
queued_bytes :: proc(l: ^Loop, s: Socket) -> int {
	p := slot_fast(l, s)
	if p == nil {
		return 0
	}
	n := p.end - p.start
	if l.corked == s {
		n += l.cork_len
	}
	return n
}

// queued_unsent is queued_bytes without the cork buffer: the bytes that the kernel already
// refused and that on_writable follows once they have left.
queued_unsent :: proc(l: ^Loop, s: Socket) -> int {
	p := slot_fast(l, s)
	if p == nil {
		return 0
	}
	return p.end - p.start
}

// waiting_sockets returns how many open sockets have output that the kernel refused. Zero means
// that no peer of this loop is slow right now.
waiting_sockets :: proc(l: ^Loop) -> int {
	return l.waiting_count if l != nil else 0
}

// write returns bytes accepted, including buffered bytes. On Backpressure
// retry only data[written:] after on_writable. No borrowed slice is retained.
@(require_results)
write :: proc(l: ^Loop, s: Socket, data: []u8) -> (written: int, err: Error) {
	if l != nil && l.corked == s && l.cork_slot != nil {
		p := l.cork_slot
		if p.kind != .Open || p.closing {
			return 0, .Closed
		}
		l.cork_auto = false
		return write_corked(l, s, p, data)
	}
	p: ^Slot
	if l != nil && l.hot_socket == s {
		p = l.hot_slot
		if p == nil || p.gen != u32(u64(s) >> 32) {
			p = lookup(l, s)
		}
	} else {
		p = lookup(l, s)
	}
	if p == nil || p.kind != .Open || p.closing {
		return 0, .Closed
	}
	// Future TLS egress transform goes here, before batching ciphertext.
	if l.corked == s {
		// Automatic and explicit cork both batch writes so a multi-part
		// response reaches the kernel in one send when the callback returns.
		l.cork_auto = false
		return write_corked(l, s, p, data)
	}
	return send(l, s, p, data, false)
}

@(private, require_results)
write_corked :: #force_no_inline proc(l: ^Loop, s: Socket, p: ^Slot, data: []u8) -> (int, Error) {
	if len(data) == 0 {
		return 0, .None
	}
	// Reserve enough queue room to retain the whole cork on EAGAIN. The
	// limit is Context.max_backpressure, not the current allocation: the
	// queue grows lazily when the cork is flushed into a refusing kernel.
	space := min(CORK_CAPACITY, p.ctx.max_backpressure - (p.end - p.start))
	if len(data) <= space - l.cork_len && len(data) < CORK_CAPACITY {
		if len(l.buffers.cork) == 0 && !alloc_cork_buffer(l) {
			return 0, .Allocation
		}
		l.cork_len += copy(l.buffers.cork[l.cork_len:], data)
		return len(data), .None
	}
	if l.cork_len > 0 && len(data) >= CORK_CAPACITY && p.start == p.end {
		// Scatter/gather a short header and a large body without joining them.
		prefix := l.buffers.cork[:l.cork_len]
		l.cork_len = 0
		return send(l, s, p, data, false, prefix)
	}
	if l.cork_len > 0 {
		if e := flush(l, s, p, true); e != .None {
			return 0, e
		}
	}
	return send(l, s, p, data, false)
}

@(private, require_results)
send :: #force_inline proc(l: ^Loop, s: Socket, p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
	if len(data) == 0 {
		return 0, .None
	}
	n := 0
	if p.start == p.end {
		sent, err := backend_send(p, data, more, prefix)
		if err != .None {
			close(l, s)
			return 0, err
		}
		// Cork acceptance already reserved space for any unsent prefix.
		if sent < len(prefix) {
			remain := prefix[sent:]
			if !queue_reserve(l, p, len(remain)) {
				close(l, s)
				return 0, .Allocation
			}
			p.start = 0
			p.end = copy(p.queue, remain)
		} else {
			n = sent - len(prefix)
		}
		if n == len(data) {
			return n, .None
		}
	}
	return send_tail(l, s, p, data, n)
}

@(private, require_results)
send_tail :: #force_no_inline proc(l: ^Loop, s: Socket, p: ^Slot, data: []u8, n: int) -> (int, Error) {
	written := n
	occupied := p.end - p.start
	remaining := len(data) - written
	want := 0
	if p.ctx.max_backpressure > occupied {
		want = min(remaining, p.ctx.max_backpressure - occupied)
	}
	if want > len(p.queue) - p.end {
		if p.start != 0 && want <= len(p.queue) - occupied {
			// Fits once the queued bytes move to the front; no allocation.
			p.end = copy(p.queue, p.queue[p.start:p.end])
			p.start = 0
		} else if !queue_reserve(l, p, occupied + want) {
			close(l, s)
			return written, .Allocation
		}
	}
	copied := copy(p.queue[p.end:], data[written:])
	p.end += copied
	written += copied
	if !p.waiting {
		p.waiting = true
		l.waiting_count += 1
		if err := backend_watch(l, s, p, false); err != .None {
			close(l, s)
			return written - copied, err
		}
	}
	if written < len(data) {
		return written, .Backpressure
	}
	return written, .None
}

// shutdown sends FIN once all accepted bytes have reached the kernel.
@(require_results)
shutdown :: proc(l: ^Loop, s: Socket) -> Error {
	p := slot_fast(l, s)
	if p == nil || p.kind != .Open || p.closing {
		return .Closed
	}
	if l.corked == s {
		if err := uncork(l, s); err != .None {
			return err
		}
	}
	p.closing = true
	if p.start != p.end {
		return .None
	}
	return finish_shutdown(l, s, p)
}

@(private, require_results)
finish_shutdown :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	err := backend_shutdown(p.fd)
	p.shut = true
	if err != .None || (p.ended && !p.paused) {
		close(l, s)
	}
	return err
}

@(private = "package")
drain :: proc(l: ^Loop, s: Socket, p: ^Slot) {
	if p.start < p.end {
		n, err := backend_send(p, p.queue[p.start:p.end], false)
		if err != .None {
			close(l, s)
			return
		}
		p.start += n
		if p.start < p.end {
			return
		}
		p.start, p.end = 0, 0
		// Keep the allocation for a fast refill; sweep frees it if the
		// socket is still empty at the next timeout sweep.
	}
	if p.waiting {
		p.waiting = false
		l.waiting_count -= 1
	}
	if backend_watch(l, s, p, false) != .None {
		close(l, s)
		return
	}
	if p.closing {
		if !p.shut {
			_ = finish_shutdown(l, s, p)
		}
	} else if p.ctx.on_writable != nil {
		p.ctx.on_writable(l, s)
	}
}
