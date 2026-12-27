package server

import "onaz:net/loop"

// response_take_over hands the connection of a request to other code: the HTTP server forgets it,
// keeps the socket open and returns the bytes that came after the head. Nothing of this server is
// left on the socket: no state, no timer, no place in server_connection_count or server_drain.
// ctx is the context the socket runs with from now on; its extension is cleared for the new owner.
// Call it from on_request (only for a request with an Upgrade header) or later while the answer is
// still due. ok is false, and nothing changes, when the answer already started to go out, the
// body is not read to its end, the client half-closed, or the bytes after the head cannot be given.
// rest is mutable and valid until the next take-over of this server. In on_request the headers of the
// request stay valid until the caller returns. In a later call they are gone: copy what you need first.
@(require_results)
response_take_over :: proc (h: Response_Handle, ctx: ^loop.Context) -> (sock: loop.Socket, rest: []u8, ok: bool) {
	srv, c, x, valid := get_resp_conn(h)
	if !valid || ctx == nil || !can_take_over(srv, c, x, ctx) {
		return 0, nil, false
	}
	rest, ok = take_rest(x)
	if !ok {
		return 0, nil, false
	}
	sock = c.sock
	remove_conn(srv, c)
	c.extra = nil
	shelve_extra(srv, x)
	// The socket is open and ctx was checked, so this cannot fail. If it does, close it.
	if loop.rebind(&srv.lp, sock, ctx) != .None {
		loop.close(&srv.lp, sock)
		return 0, nil, false
	}
	return sock, rest, true
}

// body_done tells if the request body, if there is one, was read to its end.
@(private)
body_done :: proc (x: ^Conn_Extra) -> bool {
	return x.body_complete || (x.input_state == .Body_Length && x.body_remaining == 0)
}

// can_take_over checks everything that does not depend on where the leftover bytes are.
@(private)
can_take_over :: proc (srv: ^Server, c: ^Conn_State, x: ^Conn_Extra, ctx: ^loop.Context) -> bool {
	if c.shutdown_started || c.shutdown_pending || c.peer_ended || !body_done(x) {
		return false
	}
	r := &x.resp
	if r.head_sent || len(r.pending) > 0 || r.send_file.file != nil {
		return false
	}
	return loop.can_rebind(&srv.lp, c.sock, ctx)
}

// take_rest finds the bytes after the head. Inside on_request the headers are still set and the
// bytes are the tail of the buffer being parsed. Later they are the ones kept in x.carry.
@(private)
take_rest :: proc (x: ^Conn_Extra) -> (rest: []u8, ok: bool) {
	if x.req.headers != nil {
		// A carry that is being parsed has more bytes of this read behind it, which cannot be joined.
		if !x.req.upgrade || (x.in_data && len(x.carry) > 0) {
			return nil, false
		}
		return x.tail, true
	}
	// New bytes of the read in progress are not in the carry yet.
	if x.in_data {
		return nil, false
	}
	return x.carry[:], true
}

// shelve_extra drops the state of a taken connection. The buffers the headers and rest may live in
// stay readable until the next take-over, so the caller can finish its hand-over.
@(private)
shelve_extra :: proc (srv: ^Server, x: ^Conn_Extra) {
	if old := srv.limbo; old != nil {
		srv.limbo = nil
		pool_extra(srv, old)
	}
	if len(x.head_buf) > 0 || len(x.carry) > 0 {
		srv.limbo = x
		return
	}
	pool_extra(srv, x)
}

// pool_extra resets x and puts it on the free list of the server.
@(private)
pool_extra :: proc (srv: ^Server, x: ^Conn_Extra) {
	extra_reset_idle(x)
	x.next_free = srv.extra_free
	srv.extra_free = x
}
