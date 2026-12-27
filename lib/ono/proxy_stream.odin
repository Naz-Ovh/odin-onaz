package ono

import "onaz:net/http/parse"
import "onaz:net/http/upstream"
import "onaz:net/loop"
import proxy_core "onaz:ono/middleware/proxy"

// PROXY_HOLD_MAX is the largest answer piece that can wait for a slow client: the loop receive buffer.
@(private)
PROXY_HOLD_MAX :: 512 * 1024

// PROXY_SMALL_BYTES is the largest complete answer body that is answered as one Body.
@(private)
PROXY_SMALL_BYTES :: 8 * 1024

// proxy_on_writable is the upstream callback that resumes the request body after backpressure.
@(private)
proxy_on_writable :: proc(x: ^upstream.Exchange) {
	pr := cast(^Proxy_Req)x.data
	if pr == nil {
		return
	}
	pr.body_wait = false
	proxy_send_body(pr)
}

// proxy_on_head receives the target answer head and checks the response headers.
@(private)
proxy_on_head :: proc(x: ^upstream.Exchange, status: int, reason: string, headers: []parse.Header) {
	_ = reason
	pr := cast(^Proxy_Req)x.data
	if pr == nil || pr.finish_kind != .None {
		return
	}
	late_hold(pr.slot)
	defer late_unhold(pr.slot)
	pr.target_sock = x.socket
	if berr := proxy_core.build_response(&pr.core, status, headers); berr != .None {
		proxy_fail_before_stream(pr, berr)
	}
}

// proxy_on_head_done runs at the end of the read that brought the head when the answer
// is not finished: the head texts die with that read, so the client stream starts and
// its head goes out now. An answer finished in that read never comes here.
@(private)
proxy_on_head_done :: proc(x: ^upstream.Exchange) {
	pr := cast(^Proxy_Req)x.data
	if pr == nil || pr.stream_started || pr.finish_kind != .None || pr.finish_called || pr.client_gone {
		return
	}
	late_hold(pr.slot)
	defer late_unhold(pr.slot)
	pr.target_sock = x.socket
	if serr := proxy_start_stream(pr); serr != .None {
		proxy_fail_before_stream(pr, serr)
		return
	}
	// The head sits in the connection buffer after stream_begin; send it at once so a
	// slow first body piece cannot hold the answer open. A failed flush is retried by
	// the first body write or by the stream end.
	_ = stream_flush_head(pr.req)
}

// proxy_cork_client releases the target receive cork and batches writes to the client socket.
@(private)
proxy_cork_client :: proc(pr: ^Proxy_Req) -> bool {
	if pr == nil || pr.req == nil || pr.req.raw_server == nil {
		return false
	}
	if pr.cork_active {
		return true
	}
	lp := &pr.req.raw_server.lp
	client := pr.req.raw_resp.sock
	if loop.is_corked(lp, client) {
		pr.cork_active = true
		pr.cork_owned = false
		return true
	}
	if pr.target_sock != 0 && loop.is_corked(lp, pr.target_sock) {
		_ = loop.uncork(lp, pr.target_sock)
	}
	if loop.cork(lp, client) == .None {
		pr.cork_active = true
		pr.cork_owned = true
		return true
	}
	return false
}

// proxy_uncork_client flushes a client cork that this proxy owns.
@(private)
proxy_uncork_client :: proc(pr: ^Proxy_Req) {
	if pr == nil || !pr.cork_active {
		return
	}
	owned := pr.cork_owned
	pr.cork_active = false
	pr.cork_owned = false
	if owned && pr.req != nil && pr.req.raw_server != nil {
		_ = loop.uncork(&pr.req.raw_server.lp, pr.req.raw_resp.sock)
	}
}

// proxy_queued_bytes counts bytes still waiting in the client loop queue.
@(private)
proxy_queued_bytes :: proc(pr: ^Proxy_Req) -> int {
	if pr == nil || pr.req == nil || pr.req.raw_server == nil {
		return 0
	}
	return loop.queued_bytes(&pr.req.raw_server.lp, pr.req.raw_resp.sock)
}

// proxy_on_body passes one decoded answer piece on to the client or keeps a small complete body.
@(private)
proxy_on_body :: proc(x: ^upstream.Exchange, data: []u8) {
	pr := cast(^Proxy_Req)x.data
	if pr == nil || pr.finish_kind != .None || pr.client_gone || pr.bodyless || len(data) == 0 {
		return
	}
	late_hold(pr.slot)
	defer late_unhold(pr.slot)
	pr.target_sock = x.socket
	if !pr.stream_started {
		if x.body_finished && len(data) <= PROXY_SMALL_BYTES {
			// on_end follows in this target read, so the loop receive bytes stay valid until the Body is sent.
			pr.small_buf, pr.small_len = data, len(data)
			return
		}
		if serr := proxy_start_stream(pr); serr != .None {
			proxy_fail_before_stream(pr, serr)
			return
		}
	}
	_ = proxy_cork_client(pr)
	proxy_write_piece(pr, data)
	keep_cork := x.body_finished && !pr.finish_called && !pr.client_gone && !pr.end_pending
	if !keep_cork {
		proxy_uncork_client(pr)
	}
}

// proxy_write_piece writes data to the client and holds what did not fit.
@(private)
proxy_write_piece :: proc(pr: ^Proxy_Req, data: []u8) {
	if pr == nil || pr.req == nil || len(data) == 0 {
		return
	}
	n, werr := write(pr.req, data)
	if n < 0 {
		n = 0
	}
	if n > len(data) {
		n = len(data)
	}
	if werr == .None {
		if n < len(data) {
			if pr.x_active {
				proxy_pause_upstream(pr)
			}
			proxy_hold_written(pr, data[n:])
		}
		return
	}
	if werr == .Backpressure {
		pr.wire_wait = true
		if pr.x_active {
			proxy_pause_upstream(pr)
		}
		if n < len(data) {
			proxy_hold_written(pr, data[n:])
		}
		return
	}
	proxy_cancel_client_gone(pr)
}

// proxy_pause_upstream pauses reading the target and marks the downstream side as blocked.
@(private)
proxy_pause_upstream :: proc(pr: ^Proxy_Req) {
	if pr.paused {
		return
	}
	pr.paused = true
	upstream.pause(&pr.x)
}

// proxy_hold_written copies bytes that must be written after the client socket drains.
@(private)
proxy_hold_written :: proc(pr: ^Proxy_Req, data: []u8) {
	if len(data) == 0 {
		return
	}
	if len(pr.buf) < len(data) {
		size := len(pr.buf)
		if size == 0 {
			size = 4096
		}
		for size < len(data) {
			if size >= PROXY_HOLD_MAX / 2 {
				size = PROXY_HOLD_MAX
				break
			}
			size *= 2
		}
		if size < len(data) {
			// The loop receive buffer keeps every piece within PROXY_HOLD_MAX.
			size = len(data)
		}
		buf, err := make([]u8, size, pr.req.arena)
		if err != nil {
			proxy_cancel_client_gone(pr)
			return
		}
		pr.buf = buf
	}
	copy(pr.buf[:len(data)], data)
	pr.buf_len = len(data)
	pr.buf_pos = 0
}

// proxy_flush_held writes the held answer bytes to the client.
@(private)
proxy_flush_held :: proc(pr: ^Proxy_Req) {
	for pr.buf_pos < pr.buf_len {
		data := pr.buf[pr.buf_pos:pr.buf_len]
		n, werr := write(pr.req, data)
		if n < 0 {
			n = 0
		}
		if n > len(data) {
			n = len(data)
		}
		pr.buf_pos += n
		if werr == .None {
			if n == 0 {
				pr.wire_wait = true
				return
			}
			continue
		}
		if werr == .Backpressure {
			pr.wire_wait = true
			if pr.buf_pos >= pr.buf_len {
				pr.buf_pos, pr.buf_len = 0, 0
			}
			return
		}
		proxy_cancel_client_gone(pr)
		return
	}
	pr.buf_pos, pr.buf_len = 0, 0
}

// proxy_client_writable_cb flushes held answer bytes and resumes or finishes the answer.
@(private)
proxy_client_writable_cb :: proc(data: rawptr) {
	pr := cast(^Proxy_Req)data
	if pr == nil || pr.req == nil {
		return
	}
	late_hold(pr.slot)
	defer late_unhold(pr.slot)
	if pr.finish_called || pr.client_gone {
		proxy_uncork_client(pr)
		return
	}
	pr.wire_wait = false
	if !pr.cork_active {
		_ = proxy_cork_client(pr)
	}
	proxy_flush_held(pr)
	if pr.finish_called || pr.client_gone {
		proxy_uncork_client(pr)
		return
	}
	if pr.buf_pos < pr.buf_len {
		proxy_uncork_client(pr)
		return
	}
	if pr.paused {
		pr.paused = false
		if pr.x_active {
			upstream.resume(&pr.x)
		}
	}
	if pr.end_pending {
		err := pr.end_err
		pr.end_pending = false
		if err == .None {
			proxy_end_success(pr)
		} else {
			proxy_end_error(pr, err)
		}
	}
	proxy_uncork_client(pr)
}

// proxy_cancel_client_gone aborts the upstream exchange when the client end disappeared.
@(private)
proxy_cancel_client_gone :: proc(pr: ^Proxy_Req) {
	if pr == nil || pr.slot == nil {
		return
	}
	pr.client_gone = true
	if pr.x_active {
		pr.x_active = false
		upstream.abort(&pr.x)
	}
	if !pr.slot.aborted {
		late_on_abort(pr.slot)
	}
}

// proxy_call_finish runs the final answer once.
@(private)
proxy_call_finish :: proc(pr: ^Proxy_Req) {
	if pr == nil || pr.finish_called {
		return
	}
	pr.finish_called = true
	if pr.finish != nil {
		pr.finish(pr)
	}
}

// proxy_on_end receives the final upstream result and finishes or waits for held bytes.
@(private)
proxy_on_end :: proc(x: ^upstream.Exchange, err: upstream.Error) {
	pr := cast(^Proxy_Req)x.data
	if pr == nil {
		return
	}
	late_hold(pr.slot)
	defer late_unhold(pr.slot)
	pr.x_active = false
	pr.paused = false
	if pr.finish_called || pr.client_gone {
		proxy_uncork_client(pr)
		return
	}
	if pr.buf_pos < pr.buf_len {
		pr.end_pending = true
		pr.end_err = err
		proxy_uncork_client(pr)
		return
	}
	pr.buf_pos, pr.buf_len = 0, 0
	if err == .None {
		_ = proxy_cork_client(pr)
		proxy_end_success(pr)
	} else {
		proxy_end_error(pr, err)
	}
	proxy_uncork_client(pr)
}

// proxy_end_success finishes a complete answer as a small Body or a stream.
@(private)
proxy_end_success :: proc(pr: ^Proxy_Req) {
	if !pr.stream_started {
		if !pr.bodyless {
			pr.finish_kind = .Body
			proxy_call_finish(pr)
			return
		}
		if serr := proxy_start_stream(pr); serr != .None {
			proxy_fail_before_stream(pr, serr)
			return
		}
	}
	pr.finish_kind = .Stream
	proxy_call_finish(pr)
}

// proxy_end_error cuts a broken answer after the bytes that already reached the client.
@(private)
proxy_end_error :: proc(pr: ^Proxy_Req, err: upstream.Error) {
	if !pr.stream_started {
		proxy_fail_upstream(pr, err)
		return
	}
	if !pr.has_length {
		proxy_uncork_client(pr)
		if pr.wire_wait || proxy_queued_bytes(pr) > 0 {
			pr.end_pending = true
			pr.end_err = err
			return
		}
	}
	pr.finish_kind = .Truncate
	proxy_call_finish(pr)
}

// proxy_abort_exchange drops the running target exchange without a callback.
@(private)
proxy_abort_exchange :: proc(pr: ^Proxy_Req) {
	if pr == nil || !pr.x_active {
		return
	}
	pr.x_active = false
	upstream.abort(&pr.x)
}

// proxy_response_rollback removes headers that were applied before the answer turned into an error.
@(private)
proxy_response_rollback :: proc(pr: ^Proxy_Req) {
	if pr.down_applied && !pr.stream_started && pr.req != nil {
		pr.req.resp_hdr_len = pr.resp_base
		pr.down_applied = false
	}
}

// proxy_start_stream gives the checked answer headers to the client stream.
@(private)
proxy_start_stream :: proc(pr: ^Proxy_Req) -> proxy_core.Build_Error {
	if pr.stream_started {
		return .None
	}
	if !proxy_core.response_headers_apply(&pr.core) {
		return .Memory
	}
	if !stream_begin(pr.req, pr.down.status) {
		proxy_response_rollback(pr)
		return .Bad_Gateway
	}
	pr.stream_started = true
	return .None
}

// proxy_fail_before_stream posts a 502 or 500 error when no answer byte went out yet.
@(private)
proxy_fail_before_stream :: proc(pr: ^Proxy_Req, berr: proxy_core.Build_Error) {
	proxy_abort_exchange(pr)
	proxy_response_rollback(pr)
	status := u16(502)
	if berr == .Bad_Request {
		status = 400
	} else if berr == .Memory {
		status = 500
	}
	pr.finish_kind = .Error
	pr.finish_status = status
	proxy_call_finish(pr)
}

// proxy_error_status maps an upstream error after the start to a proxy status.
@(private)
proxy_error_status :: proc(err: upstream.Error) -> u16 {
	switch err {
	case .Connect_Timeout, .Answer_Timeout:
		return 504
	case .Too_Many_Connections:
		return 503
	case .None, .Invalid, .Bad_Target, .Unsupported_Scheme, .Resolve_Failed, .Connect_Failed,
	     .Closed, .Bad_Answer, .Aborted, .Out_Of_Memory, .Too_Large:
	}
	return 502
}

// proxy_fail_upstream finishes a 502, 503 or 504 when the answer never started.
@(private)
proxy_fail_upstream :: proc(pr: ^Proxy_Req, err: upstream.Error) {
	proxy_abort_exchange(pr)
	proxy_response_rollback(pr)
	pr.finish_kind = .Error
	pr.finish_status = proxy_error_status(err)
	proxy_call_finish(pr)
}

// proxy_cancel_cb aborts the target exchange when the client leaves, stop cuts or time runs out.
@(private)
proxy_cancel_cb :: proc(data: rawptr) {
	pr := cast(^Proxy_Req)data
	if pr == nil {
		return
	}
	pr.client_gone = true
	proxy_abort_exchange(pr)
}

// proxy_close_idle_if_draining drops target connections kept across requests during shutdown.
@(private)
proxy_close_idle_if_draining :: proc(r: ^Request, pr: ^Proxy_Req) {
	if r == nil || pr == nil || pr.d == nil || r.raw_server == nil || !r.raw_server.draining {
		return
	}
	if r._loops == nil || pr.d.loop_slot < 0 || pr.d.loop_slot >= len(r._loops.states) {
		return
	}
	pl := cast(^proxy_core.Loop_State)r._loops.states[pr.d.loop_slot]
	if pl != nil {
		upstream.client_close_idle(&pl.client)
	}
}

// proxy_finish_result runs on the loop thread and turns the proxy outcome into the final Res.
@(private)
proxy_finish_result :: proc(r: ^Request, pr: ^Proxy_Req) -> Res {
	proxy_close_idle_if_draining(r, pr)
	switch pr.finish_kind {
	case .Body:
		if !proxy_core.response_headers_apply(&pr.core) {
			proxy_response_rollback(pr)
			return Http_Error{status = 500, message = "out of memory"}
		}
		data: []u8
		if pr.small_len > 0 {
			data = pr.small_buf[:pr.small_len]
		}
		return Body{status = pr.down.status, data = data}
	case .Stream:
		// flush_outcome ends the active stream after this direct finish returns.
		return streamed()
	case .Error:
		proxy_response_rollback(pr)
		if pr.finish_status == 503 {
			_ = header(r, "Retry-After", "1")
		}
		return Http_Error{status = pr.finish_status, message = proxy_status_message(pr.finish_status)}
	case .Truncate:
		if pr.has_length {
			// response_end sees the short body and closes the connection after it.
			return streamed()
		}
		// Without a length the answer is chunked; ending it would look complete. Cut the socket.
		loop.close(&r.raw_server.lp, r.raw_resp.sock)
		return streamed()
	case .None:
	}
	return nil
}

// proxy_status_message returns the short text of a proxy error status.
@(private)
proxy_status_message :: proc(status: u16) -> string {
	if status == 504 {
		return "Gateway Timeout"
	}
	if status == 503 {
		return "busy"
	}
	if status == 500 {
		return "out of memory"
	}
	if status == 400 {
		return "bad request"
	}
	return "Bad Gateway"
}
