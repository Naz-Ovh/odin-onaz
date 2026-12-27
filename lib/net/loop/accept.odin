package loop

// Accept_Result tells what one accept call found.
@(private = "package")
Accept_Result :: enum u8 {
	Empty, // No connection is waiting.
	Taken, // A connection was accepted.
	Short, // The system is out of handles or memory. The connection still waits.
}

// accept_ready takes waiting connections. A full loop or a shortage of handles or memory
// pauses the listener instead: clients wait in the kernel queue and none is dropped.
@(private, require_results)
accept_ready :: proc(l: ^Loop, s: Socket, listener: ^Slot) -> Error {
	for listener.kind == .Listener && !listener.ended {
		if l.free_head == 0 && l.used == l.capacity {
			return pause_listener(l, s, listener)
		}
		fd, result := backend_accept(listener.fd) or_return
		switch result {
		case .Empty:
			return .None
		case .Short:
			return pause_listener(l, s, listener)
		case .Taken:
		}
		ctx := listener.ctx
		client, err := adopt(l, ctx, fd, .Open, listener.local)
		#partial switch err {
		case .None:
		case .Allocation, .Capacity:
			// The kernel could not watch the new socket, which adopt has closed. Wait for room.
			return pause_listener(l, s, listener)
		case:
			return err
		}
		if ctx.on_open != nil {
			ctx.on_open(l, client)
		}
	}
	return .None
}

// drain_listener takes every client that waits in the kernel queue, then closes the listener.
// Each client gets on_open as usual. A client the loop has no room for is reset by the close.
// It works for listeners of listen and listen_shared; the first error is returned after the close.
@(require_results)
drain_listener :: proc(l: ^Loop, s: Socket) -> Error {
	p := lookup(l, s)
	if p == nil || p.kind != .Listener {
		return .Invalid
	}
	err := Error.None
	// A paused listener has no room to take clients, so it only closes.
	if !p.ended {
		err = accept_ready(l, s, p)
	}
	close_shared(l, s)
	return err
}

// pause_listener stops watching a listener. The socket stays open and keeps its queue.
// resume_listeners watches it again when a slot is free, at the latest at the next sweep.
@(private, require_results)
pause_listener :: proc(l: ^Loop, s: Socket, p: ^Slot) -> Error {
	p.ended = true
	if err := backend_pause(l, s, p); err != .None {
		p.ended = false
		return err
	}
	l.paused_top = max(l.paused_top, u32(u64(s) & 0xffff_ffff))
	return .None
}

// resume_listeners watches every paused listener again, unless the loop is still full.
// A listener that is out of memory stays paused and counts as no error: the next try may work.
@(private = "package", require_results)
resume_listeners :: proc(l: ^Loop) -> (err: Error) {
	top := l.paused_top
	if l.free_head == 0 && l.used == l.capacity {
		return .None
	}
	l.paused_top = 0
	for i in 1 ..= top {
		p := slot(l, i)
		// A paused listener may have been closed, and its slot may serve another socket now.
		if p.kind != .Listener || !p.ended {
			continue
		}
		p.ended = false
		if e := backend_resume(l, Socket(u64(p.gen) << 32 | u64(i)), p); e != .None {
			p.ended = true
			l.paused_top = max(l.paused_top, i)
			if e != .Allocation && err == .None {
				err = e
			}
		}
	}
	return err
}
