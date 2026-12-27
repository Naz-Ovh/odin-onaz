package ono

import "onaz:net/http/parse"
import "onaz:net/http/server"
import "onaz:net/loop"

@(private)
copy_str_into :: #force_inline proc(buf: []u8, off: ^int, s: string) -> string {
	start := off^
	end := start + len(s)
	if len(s) > 0 {
		copy(buf[start:end], transmute([]u8)s)
	}
	off^ = end
	return transmute(string)buf[start:end]
}

@(private)
copy_pending_request :: proc(w: ^Loop_Worker($S), p: ^Pending_Req, req: ^server.Request, matched: ^Match_Result(S) = nil, mparams: ^[MAX_PARAMS]Param = nil) -> bool {
	p.worker = cast(rawptr)w
	clear(&p.body)
	clear(&p.headers)
	clear(&p.head_bytes)
	total := len(req.method) + len(req.path) + len(req.query)
	for h in req.headers {
		total += len(h.name) + len(h.value)
	}
	if matched != nil {
		total += len(matched.method) + len(matched.path) + len(matched.allow)
		for i in 0 ..< matched.mres.param_count {
			total += len(mparams[i].key) + len(mparams[i].value)
		}
	}
	if rerr := resize(&p.head_bytes, total); rerr != nil {
		return false
	}
	if rerr := resize(&p.headers, len(req.headers)); rerr != nil {
		return false
	}
	off := 0
	p.method = copy_str_into(p.head_bytes[:], &off, req.method)
	p.path = copy_str_into(p.head_bytes[:], &off, req.path)
	p.query = copy_str_into(p.head_bytes[:], &off, req.query)
	for i in 0 ..< len(req.headers) {
		name := copy_str_into(p.head_bytes[:], &off, req.headers[i].name)
		value := copy_str_into(p.head_bytes[:], &off, req.headers[i].value)
		p.headers[i] = parse.Header{name = name, value = value}
	}
	if matched != nil {
		k := matched_keep(p)
		k.matched = true
		k.route = rawptr(matched.route)
		k.fallback = rawptr(matched.fallback)
		k.redirect = matched.redirect
		k.body_plan = matched.body_plan
		k.status = matched.mres.status
		k.param_count = matched.mres.param_count
		k.method = copy_str_into(p.head_bytes[:], &off, matched.method)
		k.path = copy_str_into(p.head_bytes[:], &off, matched.path)
		k.allow = copy_str_into(p.head_bytes[:], &off, matched.allow)
		for i in 0 ..< matched.mres.param_count {
			key := copy_str_into(p.head_bytes[:], &off, mparams[i].key)
			value := copy_str_into(p.head_bytes[:], &off, mparams[i].value)
			k.params[i] = Param{key = key, value = value}
		}
	}
	return true
}

@(private)
dispatch_request :: proc (
	w: ^Loop_Worker($S),
	req: ^server.Request,
	method: string,
	path: string,
	query: string,
	headers: []parse.Header,
	body_data: []u8,
	$upload: bool,
	pending: ^Pending_Req = nil,
) {
	if w == nil || w.app == nil {
		return
	}
	// The big arrays of the context (params, headers) are not cleared: only what was written is read.
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	m: Match_Result(S) = ---
	match_request(w.app, method, path, query, headers, &ctx.params, allow_buf[:], w.arena_alloc, &m)
	#force_inline dispatch_matched(w, req, &m, &ctx, path, query, headers, body_data, upload, pending)
}

// dispatch_request_live is dispatch_request for a request with no body:
// the strings and headers come from req itself, so nothing is passed by
// value beyond the one request pointer.
@(private)
dispatch_request_live :: proc(w: ^Loop_Worker($S), req: ^server.Request) {
	if w == nil || w.app == nil {
		return
	}
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	m: Match_Result(S) = ---
	match_request(w.app, req.method, req.path, req.query, req.headers, &ctx.params, allow_buf[:], w.arena_alloc, &m)
	#force_inline dispatch_matched(w, req, &m, &ctx, req.path, req.query, req.headers, nil, false)
}

// dispatch_request_pending is dispatch_request for a body request whose
// head was copied into p: the fields come from p itself.
@(private)
dispatch_request_pending :: proc(w: ^Loop_Worker($S), req: ^server.Request, p: ^Pending_Req) {
	if w == nil || w.app == nil {
		return
	}
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	m: Match_Result(S) = ---
	match_request(w.app, p.method, p.path, p.query, p.headers[:], &ctx.params, allow_buf[:], w.arena_alloc, &m)
	#force_inline dispatch_matched(w, req, &m, &ctx, p.path, p.query, p.headers[:], p.body[:], false, p)
}

// dispatch_matched runs one already matched request; the caller filled ctx.params.
@(private)
dispatch_matched :: proc (
	w: ^Loop_Worker($S),
	req: ^server.Request,
	m: ^Match_Result(S),
	ctx: ^Ctx(S),
	client_path: string,
	query: string,
	headers: []parse.Header,
	body_data: []u8,
	$upload: bool,
	pending: ^Pending_Req = nil,
) {
	root := w.app
	w.dispatched = true
	if m.redirect != nil {
		if !url_redirect_dispatch(w, req, m.redirect, m.method, m.path, client_path, query, headers, body_data, pending) {
			req_arena_free_all(&w.arena.arena)
		}
		return
	}
	ctx_begin(ctx, w, req, m.method, m.path, client_path, query, headers, body_data)
	ctx.param_count, ctx._pattern, ctx._allow, ctx._chain = m.mres.param_count, m.pattern, m.allow, m.chain
	res: Res
	when upload {
		if upload_prepare_chain_limit(ctx, m.route) {
			res = next(ctx)
		} else {
			res = Http_Error{status = 500, message = "upload limit out of memory"}
		}
	} else {
		res = next(ctx)
	}
	if w.late_loop != nil && w.late_loop.current_slot != nil {
		if _, is_later := res.(Later); is_later {
			if late_move(w, ctx, req, pending) {
				return
			}
			upload_cut_reserved(w.late_loop, ctx)
			_ = late_cancel_reserved(w.late_loop)
			res = Http_Error{status = 500, message = "deferred reply out of memory"}
		} else {
			upload_cut_reserved(w.late_loop, ctx)
			_ = late_cancel_reserved(w.late_loop)
		}
	}
	if e, is_err := res.(Http_Error); is_err && root._flags & APP_FLAG_ERROR_HANDLER != 0 {
		res = root.error_handler(ctx, e)
	}
	if ctx._hooks == nil {
		_, _ = flush_outcome_ptr(ctx, &res)
		req_arena_free_all(&w.arena.arena)
		return
	}
	if !flush_with_hooks(ctx, &res, w, req, pending) {
		req_arena_free_all(&w.arena.arena)
	}
}

// ctx_begin sets every field of a new context that is read before a handler or middleware writes it.
@(private)
ctx_begin :: #force_inline proc(
	ctx: ^Ctx($S),
	w: ^Loop_Worker(S),
	req: ^server.Request,
	method, path, client_path, query: string,
	headers: []parse.Header,
	body: []u8,
) {
	root := w.app
	ctx.method, ctx.path, ctx._full_path, ctx.query = method, path, client_path, query
	ctx.body, ctx.req_headers, ctx.param_count = body, headers, 0
	ctx.arena, ctx.raw_resp, ctx.raw_server = w.arena_alloc, req.resp, req.server
	ctx.stream_active, ctx.resp_hdr_len, ctx._more_headers = false, 0, nil
	ctx._hooks, ctx._values, ctx._env, ctx._pattern = nil, nil, &root._env, nil
	ctx._language, ctx._allow, ctx._stream_open, ctx._stream_state = nil, "", false, {}
	ctx._form = nil
	ctx._timeout, ctx._block = nil, nil
	ctx._answer_run, ctx._late_slot = nil, nil
	ctx._loops, ctx._request_id, ctx._url_prefix = &w.loop_run, "", ""
	ctx.app, ctx._root, ctx._cursor, ctx._frame = &root.state, root, 0, nil
	ctx._sse_buf, ctx.jwt_claims, ctx.jwt_header, ctx.jwt_payload, ctx.jwt_verified = {}, {}, {}, nil, false
}

// flush_with_hooks sends the final answer between the answer hooks and the finish hooks. An Http_Error
// that nobody handled becomes its plain Body first, so a hook always sees a Body. It returns true when
// an answer hook held the answer: nothing was sent, and the request now lives in its late slot.
@(private)
flush_with_hooks :: proc(c: ^Ctx($S), res: ^Res, w: ^Loop_Worker(S), req: ^server.Request, pending: ^Pending_Req) -> bool {
	r: ^Request = c
	if e, is_err := res.(Http_Error); is_err {
		res^ = error_body(e)
	}
	if !r.stream_active && !r._stream_open {
		run: Answer_Run = ---
		if hooks_answer(r, res, r._hooks, &run) {
			return answer_first_park(c, res, w, req, pending, &run)
		}
	}
	status, body_bytes := flush_outcome_ptr(r, res)
	hooks_finish(r, status, body_bytes)
	return false
}

// worker_send_no_memory answers 500, or closes the connection if the engine cannot answer.
@(private)
worker_send_no_memory :: proc(req: ^server.Request) {
	if !server.response_send(req.resp, 500, transmute([]u8)string("Internal Server Error\n")) {
		loop.close(&req.server.lp, req.sock)
	}
}

@(private)
worker_on_request :: proc(w: ^Loop_Worker($S), req: ^server.Request) {
	req.user_data = nil
	_, has_cl := req.content_length.(u64)
	has_body := req.chunked || has_cl
	if !has_body {
		dispatch_request_live(w, req)
		return
	}
	p := worker_pending_acquire(w)
	if p == nil {
		worker_send_no_memory(req)
		return
	}
	if !copy_pending_request(w, p, req) {
		worker_pending_release(w, p)
		worker_send_no_memory(req)
		return
	}
	if w.app._flags & APP_FLAG_BODY_LIMITS != 0 {
		limited := limited_pending(p)
		body_limit_head(w, req, limited)
		if length, ok := req.content_length.(u64); ok && length > limited.body_limit {
			message := limited.body_message
			worker_pending_release(w, p)
			body_reject(req, message)
			return
		}
	}
	p.kind = .Pending
	req.user_data = rawptr(p)
}

// worker_on_request_matched takes a body request whose head match is already done.
@(private)
worker_on_request_matched :: proc(w: ^Loop_Worker($S), req: ^server.Request, m: ^Match_Result(S), mparams: ^[MAX_PARAMS]Param) {
	p := worker_pending_acquire(w)
	if p == nil {
		worker_send_no_memory(req)
		return
	}
	if !copy_pending_request(w, p, req, m, mparams) {
		worker_pending_release(w, p)
		worker_send_no_memory(req)
		return
	}
	if w.app._flags & APP_FLAG_BODY_LIMITS != 0 {
		limited := limited_pending(p)
		body_limit_head_matched(w, req, limited, m)
		if length, ok := req.content_length.(u64); ok && length > limited.body_limit {
			message := limited.body_message
			worker_pending_release(w, p)
			req_arena_free_all(&w.arena.arena)
			body_reject(req, message)
			return
		}
	}
	p.kind = .Pending
	req.user_data = rawptr(p)
	req_arena_free_all(&w.arena.arena)
}

@(private)
worker_on_body :: proc(w: ^Loop_Worker($S), req: ^server.Request, data: []u8, last: bool) {
	p := cast(^Pending_Req)req.user_data
	if p == nil {
		return
	}
	if w.app._flags & APP_FLAG_BODY_LIMITS != 0 {
		limited := limited_pending(p)
		if u64(len(data)) > limited.body_limit - u64(len(p.body)) {
			message := limited.body_message
			worker_pending_release(w, p)
			req.user_data = nil
			body_reject(req, message)
			return
		}
	}
	if len(data) > 0 {
		if _, aerr := append(&p.body, ..data); aerr != nil {
			// With no slot attached, later pieces and aborts of this request are ignored.
			worker_pending_release(w, p)
			req.user_data = nil
			worker_send_no_memory(req)
			return
		}
	}
	if !last {
		return
	}
	// Detached first: a failed send aborts the request inside dispatch, which must not free the slot.
	req.user_data = nil
	if w.app._flags & APP_FLAG_UPLOADS != 0 && matched_keep(p).matched {
		ctx: Ctx(S) = ---
		ctx.params = matched_keep(p).params
		m := pending_match(p, w.app)
		dispatch_matched(w, req, &m, &ctx, p.path, p.query, p.headers[:], p.body[:], false, p)
	} else {
		dispatch_request_pending(w, req, p)
	}
	worker_pending_release(w, p)
}
