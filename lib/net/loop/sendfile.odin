package loop

import "core:os"

// sendfile transfers file bytes to a nonblocking socket. Queued output (for
// example response headers) is flushed first so it always precedes file data.
// offset is advanced by the bytes accepted; .Backpressure arms writable
// interest and the caller retries after on_writable.
@(require_results)
sendfile :: proc(l: ^Loop, s: Socket, file: ^os.File, offset: ^i64, count: int) -> (sent: int, err: Error) {
	p := lookup(l, s)
	if p == nil || p.kind != .Open || p.closing {
		return 0, .Closed
	}
	if file == nil || offset == nil || offset^ < 0 || count < 0 {
		return 0, .Invalid
	}
	if count == 0 {
		return 0, .None
	}
	if l.corked == s {
		if e := uncork(l, s); e != .None {
			return 0, e
		}
	}
	if p.start < p.end {
		n, e := backend_send(p, p.queue[p.start:p.end], false)
		if e != .None {
			close(l, s)
			return 0, e
		}
		if n > 0 {
			p.start += n
		}
		if p.start < p.end {
			if !p.waiting {
				p.waiting = true
				l.waiting_count += 1
				if ew := backend_watch(l, s, p, false); ew != .None {
					close(l, s)
					return 0, ew
				}
			}
			return 0, .Backpressure
		}
		p.start, p.end = 0, 0
		if p.waiting {
			p.waiting = false
			l.waiting_count -= 1
			if ew := backend_watch(l, s, p, false); ew != .None {
				close(l, s)
				return 0, ew
			}
		}
	}
	n, e := backend_sendfile(l, s, p, file, offset, count)
	if e == .Backpressure {
		if !p.waiting {
			p.waiting = true
			l.waiting_count += 1
			if ew := backend_watch(l, s, p, false); ew != .None {
				close(l, s)
				return n, ew
			}
		}
		return n, .Backpressure
	}
	if e != .None {
		close(l, s)
		return n, e
	}
	return n, .None
}

// set_tcp_cork batches TCP output in the kernel. Unix sockets and backends
// without a kernel cork option accept the call as a no-op.
@(require_results)
set_tcp_cork :: proc(l: ^Loop, s: Socket, enabled: bool) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Open {
		return .Invalid
	}
	if p.closing {
		return .Closed
	}
	if p.local {
		return .None
	}
	return backend_set_tcp_cork(p, enabled)
}
