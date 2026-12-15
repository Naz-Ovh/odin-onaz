package loop

// cork starts batching small writes to one socket. Pair with uncork.
@(require_results)
cork :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Open || p.closing || l.corked != 0 {
		return .Invalid
	}
	l.corked = s
	l.cork_auto = false
	return .None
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
	l.cork_auto = false
	if l.cork_len == 0 {
		return .None
	}
	return flush(l, s, p, false)
}

// uncork sends the final batch without MSG_MORE. Queued bytes drain on OUT.
@(require_results)
uncork :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || l.corked != s {
		return .Invalid
	}
	return uncork_slot(l, s, p)
}

// queued_bytes returns the backpressure bytes currently held for s:
// the bounded queue occupancy plus any bytes still in the cork
// buffer when s is the corked socket. Unknown sockets report 0.
queued_bytes :: proc(l: ^Loop, s: Socket) -> int {
	p := lookup(l, s)
	if p == nil {
		return 0
	}
	n := p.end - p.start
	if l.corked == s {
		n += l.cork_len
	}
	return n
}

// write returns bytes accepted, including buffered bytes. On Backpressure
// retry only data[written:] after on_writable. No borrowed slice is retained.
@(require_results)
write :: proc(l: ^Loop, s: Socket, data: []u8) -> (written: int, err: Error) {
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
		// The first write under automatic corking sends directly, avoiding a
		// copy for callbacks that write once. Later writes batch as usual.
		if l.cork_auto {
			l.cork_auto = false
			if p.start == p.end {
				return send(l, s, p, data, false)
			}
		}
		return write_corked(l, s, p, data)
	}
	return send(l, s, p, data, false)
}

@(private, require_results)
write_corked :: #force_no_inline proc(l: ^Loop, s: Socket, p: ^Slot, data: []u8) -> (int, Error) {
	// Reserve enough queue room to retain the whole cork on EAGAIN.
	space := min(len(l.buffers.cork), len(p.queue) - (p.end - p.start))
	if len(data) <= space - l.cork_len && len(data) < len(l.buffers.cork) {
		l.cork_len += copy(l.buffers.cork[l.cork_len:], data)
		return len(data), .None
	}
	if l.cork_len > 0 && len(data) >= len(l.buffers.cork) && p.start == p.end {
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
			p.end = copy(p.queue, prefix[sent:])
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
	if p.start != 0 && len(data) - written > len(p.queue) - p.end {
		p.end = copy(p.queue, p.queue[p.start:p.end])
		p.start = 0
	}
	copied := copy(p.queue[p.end:], data[written:])
	p.end += copied
	written += copied
	if !p.waiting {
		p.waiting = true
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
	p := lookup(l, s)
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
	if err != .None || p.ended {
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
	}
	p.waiting = false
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
