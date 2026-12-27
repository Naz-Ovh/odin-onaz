package ono

import "onaz:net/http/upstream"
import "onaz:net/loop"
import proxy_core "onaz:ono/middleware/proxy"

// PROXY_LATE_SECONDS keeps the late timer out of the way: the upstream client has the real
// connect and answer limits.
@(private)
PROXY_LATE_SECONDS :: 1_000_000_000

// PROXY_BODY_PIECE is the largest request body piece sent to the target at once.
@(private)
PROXY_BODY_PIECE :: 64 * 1024

// PROXY_CONN_MAX is the most names one Connection header list may hold.
PROXY_CONN_MAX :: proxy_core.CONN_MAX

// Proxy_Req is the state of one proxied request in the request arena.
@(private)
Proxy_Req :: struct {
	using core: proxy_core.Req,
	late:           Late(Empty),
	slot:           ^Late_Slot,
	finish:         proc(pr: ^Proxy_Req),
	body:           []u8,
	buf:            []u8,
	small_buf:      []u8,
	body_pos:       int,
	buf_len:        int,
	buf_pos:        int,
	small_len:      int,
	target_sock:    loop.Socket,
	end_err:        upstream.Error,
	finish_status:  u16,
	finish_kind:    Proxy_Finish_Kind,
	x_active:       bool,
	body_wait:      bool,
	body_done:      bool,
	stream_started: bool,
	paused:         bool,
	end_pending:    bool,
	wire_wait:      bool,
	cork_active:    bool,
	cork_owned:     bool,
	client_gone:    bool,
	finish_called:  bool,
}

// Proxy_Finish_Kind says how the deferred answer ends.
@(private)
Proxy_Finish_Kind :: enum u8 {
	None,
	Stream, // The whole answer went to the client.
	Error,  // No answer bytes went out: answer with finish_status.
	Truncate, // The answer broke mid-body: end the fixed length or cut the connection.
	Body,   // A complete small answer is answered as one Body.
}

// proxy_run forwards one request through the upstream client of its loop.
@(private)
proxy_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := cast(^proxy_core.Data)data
	if c == nil {
		return nil
	}
	r := cast(^Request)c
	if d.skip != nil && d.skip(r) {
		return next(c)
	}
	if proxy_core.is_websocket(r) {
		return Http_Error{status = 501, message = "WebSocket proxying is not supported"}
	}
	pl := cast(^proxy_core.Loop_State)loop_state(r, d.loop_slot)
	if pl == nil || pl.client.lp == nil {
		return Http_Error{status = 502, message = "Bad Gateway"}
	}
	late, ok := defer_reply(c, PROXY_LATE_SECONDS)
	if !ok {
		_ = header(c, "Retry-After", "1")
		return Http_Error{status = 503, message = "busy"}
	}
	slot := late_slot_for(cast(Late(Empty))late)
	if slot == nil {
		return Http_Error{status = 502, message = "Bad Gateway"}
	}
	pr, perr := new(Proxy_Req, c.arena)
	if perr != nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	pr.d = d
	pr.late = cast(Late(Empty))late
	pr.slot = slot
	pr.req = &slot.ctx.request
	pr.finish = proc(pr2: ^Proxy_Req) {
		l := Late(S){
			loop       = pr2.late.loop,
			slot       = pr2.late.slot,
			generation = pr2.late.generation,
		}
		_ = late_finish_direct(l, proc(c2: ^Ctx(S), payload: rawptr) -> Res {
			pr3 := cast(^Proxy_Req)payload
			pr3.req = &c2.request
			return proxy_finish_result(&c2.request, pr3)
		}, pr2)
	}
	if berr := proxy_core.build_request(&pr.core, r); berr != .None {
		return proxy_build_error_res(berr)
	}
	pr.body = r.body
	x := &pr.x
	if len(pr.body) > 0 {
		x.has_body = true
		x.body_bytes = u64(len(pr.body))
	}
	x.on_head = proxy_on_head
	x.on_head_done = proxy_on_head_done
	x.on_body = proxy_on_body
	x.on_end = proxy_on_end
	x.on_writable = proxy_on_writable
	x.data = pr
	if err := upstream.start(&pl.client, x); err != .None {
		return proxy_upstream_error_res(c, err)
	}
	pr.x_active = true
	late_set_hooks(slot, proxy_cancel_cb, pr, proxy_client_writable_cb, pr)
	proxy_send_body(pr)
	return later()
}

// proxy_build_error_res turns a refused request or response build into an answer.
@(private)
proxy_build_error_res :: proc(err: proxy_core.Build_Error) -> Res {
	switch err {
	case .Bad_Request:
		return Http_Error{status = 400, message = "bad request"}
	case .Bad_Gateway:
		return Http_Error{status = 502, message = "Bad Gateway"}
	case .Memory:
		return Http_Error{status = 500, message = "out of memory"}
	case .None:
	}
	return nil
}

// proxy_upstream_error_res maps an upstream error to the proxy answer.
@(private)
proxy_upstream_error_res :: proc(c: ^Ctx($S), err: upstream.Error) -> Res {
	switch err {
	case .Connect_Timeout, .Answer_Timeout:
		return Http_Error{status = 504, message = "Gateway Timeout"}
	case .Too_Many_Connections:
		_ = header(c, "Retry-After", "1")
		return Http_Error{status = 503, message = "busy"}
	case .Connect_Failed, .Closed, .Bad_Answer, .Invalid,
	     .Out_Of_Memory, .Too_Large, .Aborted, .Bad_Target, .Unsupported_Scheme,
	     .Resolve_Failed:
		return Http_Error{status = 502, message = "Bad Gateway"}
	case .None:
	}
	return nil
}

// proxy_send_body sends request body pieces to the target, waiting for on_writable when needed.
@(private)
proxy_send_body :: proc(pr: ^Proxy_Req) {
	if pr == nil || pr.body_wait || pr.body_done || !pr.x_active {
		return
	}
	for pr.body_pos < len(pr.body) {
		end := min(pr.body_pos + PROXY_BODY_PIECE, len(pr.body))
		last := end == len(pr.body)
		sent_all, err := upstream.send_body(&pr.x, pr.body[pr.body_pos:end], last)
		if err == .None {
			if last {
				pr.body_pos = end
				pr.body_done = true
				return
			}
			if sent_all {
				pr.body_pos = end
				continue
			}
			pr.body_pos = end
			pr.body_wait = true
			return
		}
		if err == .Aborted {
			pr.body_done = true
			return
		}
		pr.body_wait = true
		return
	}
	pr.body_done = true
}
