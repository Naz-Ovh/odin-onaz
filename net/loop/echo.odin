package loop

import "core:bytes"
import "core:net"

// echo_server starts a streaming echo listener. Close its handle to stop accepting.
@(require_results)
echo_server :: proc(l: ^Loop, ep: net.Endpoint, reuse_port := false) -> (Socket, Error) {
	if l == nil || owner != l {
		return 0, .Invalid
	}
	init_echo(l)
	return listen(l, &l.echo_server_ctx, ep, reuse_port)
}

@(private)
echo_data :: proc(l: ^Loop, s: Socket, data: []u8) {
	n, err := write(l, s, data)
	if err != .None || n != len(data) {
		close(l, s)
	}
}

// Echo_Done runs once on close. None means the entire message matched.
Echo_Done :: proc(l: ^Loop, s: Socket, err: Error)

@(private)
Request :: struct {
	data: []u8,
	sent, received: int,
	done: Echo_Done,
}

// echo_client verifies one nonempty message. Borrow data unchanged through done.
@(require_results)
echo_client :: proc(l: ^Loop, ep: net.Endpoint, data: []u8, done: Echo_Done) -> (s: Socket, err: Error) {
	if l == nil || owner != l || len(data) == 0 || done == nil {
		return 0, .Invalid
	}
	init_echo(l)
	s = connect(l, &l.echo_client_ctx, ep) or_return
	begin_echo(l, s, data, done)
	return s, .None
}

// echo_pair runs the same exchange as echo_client over a local stream pair.
@(require_results)
echo_pair :: proc(l: ^Loop, data: []u8, done: Echo_Done) -> (s: Socket, err: Error) {
	if l == nil || owner != l || len(data) == 0 || done == nil {
		return 0, .Invalid
	}
	init_echo(l)
	s, _ = socket_pair(l, &l.echo_client_ctx, &l.echo_server_ctx) or_return
	begin_echo(l, s, data, done)
	return s, .None
}

@(private)
init_echo :: proc(l: ^Loop) {
	if l.echo_client_ctx.on_open == nil {
		l.echo_server_ctx = {max_backpressure = 16384, on_data = echo_data}
		l.echo_client_ctx = {
			ext_size = size_of(Request),
			max_backpressure = 16384,
			on_open = echo_send,
			on_writable = echo_send,
			on_data = echo_check,
			on_close = echo_finish,
			on_timeout = close,
		}
	}
}

@(private)
begin_echo :: proc(l: ^Loop, s: Socket, data: []u8, done: Echo_Done) {
	r := cast(^Request)socket_ext(l, s)
	r^ = {data = data, done = done}
	_ = timeout(l, s, 32)
}

@(private)
echo_send :: proc(l: ^Loop, s: Socket) {
	r := cast(^Request)socket_ext(l, s)
	n, err := write(l, s, r.data[r.sent:])
	if err == .None || err == .Backpressure {
		r.sent += n
	} else {
		close(l, s)
	}
}

@(private)
echo_check :: proc(l: ^Loop, s: Socket, data: []u8) {
	r := cast(^Request)socket_ext(l, s)
	if len(data) > len(r.data) - r.received ||
	   !bytes.equal(data, r.data[r.received:r.received + len(data)]) {
		close(l, s)
		return
	}
	r.received += len(data)
	if r.received == len(r.data) {
		close(l, s)
	}
}

@(private)
echo_finish :: proc(l: ^Loop, s: Socket) {
	r := cast(^Request)socket_ext(l, s)
	result := Error.System
	if r.received == len(r.data) {
		result = .None
	}
	r.done(l, s, result)
}
