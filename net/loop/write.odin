package loop

// cork starts batching small writes to one socket. Pair with uncork.
@(require_results)
cork :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Open || p.closing || l.corked != 0 {
		return .Invalid
	}
	l.corked = s
	return .None
}

@(private, require_results)
flush :: proc(l: ^Loop, s: Socket, p: ^Slot, more: bool) -> Error {
	data := l.buffers.cork[:l.cork_len]
	l.cork_len = 0
	n, err := send(l, s, p, data, more)
	if n != len(data) || err != .None {
		close(l, s)
		return .System
	}
	return .None
}

// uncork sends the final batch without MSG_MORE. Queued bytes drain on OUT.
@(require_results)
uncork :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || l.corked != s {
		return .Invalid
	}
	l.corked = 0
	return flush(l, s, p, false)
}

// write returns bytes accepted, including buffered bytes. On Backpressure
// retry only data[written:] after on_writable. No borrowed slice is retained.
@(require_results)
write :: proc(l: ^Loop, s: Socket, data: []u8) -> (written: int, err: Error) {
	p := lookup(l, s)
	if p == nil || p.kind != .Open || p.closing {
		return 0, .Closed
	}
	// Future TLS egress transform goes here, before batching ciphertext.
	if l.corked == s {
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
	}
	return send(l, s, p, data, false)
}

@(private, require_results)
send :: proc(l: ^Loop, s: Socket, p: ^Slot, data: []u8, more: bool, prefix: []u8 = nil) -> (int, Error) {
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
	if p.start != 0 && len(data) - n > len(p.queue) - p.end {
		p.end = copy(p.queue, p.queue[p.start:p.end])
		p.start = 0
	}
	copied := copy(p.queue[p.end:], data[n:])
	p.end += copied
	n += copied
	if !p.waiting {
		p.waiting = true
		if err := backend_watch(l, s, p, false); err != .None {
			close(l, s)
			return n - copied, err
		}
	}
	if n < len(data) {
		return n, .Backpressure
	}
	return n, .None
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
