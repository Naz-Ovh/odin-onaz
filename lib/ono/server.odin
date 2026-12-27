package ono

import "core:mem"
import "core:net"
import "base:runtime"
import "core:sync"
import "core:thread"
import "core:time"
import "onaz:net/http/parse"
import "onaz:net/http/server"
import "onaz:net/loop"

// ARENA_KEEP_BYTES is the committed arena a quiet loop may hold on to; ordinary responses fit.
@(private)
ARENA_KEEP_BYTES :: 256 * 1024

Loop_Worker :: struct($State: typeid) {
	app:          ^App(State),
	allocator:    mem.Allocator,
	endpoint:     net.Endpoint,
	reuse_port:   bool,
	arena:        ^Arena_Box,
	arena_alloc:  runtime.Allocator,
	arena_ready:  bool,
	late_loop:    ^Late_Loop,
	live_loop:    ^Live_Loop,
	server:       server.Server,
	pending_all:  [dynamic]^Pending_Req,
	pending_free: ^Pending_Req,
	sweeps:       u64,
	dispatched:   bool, // A request used the arena since the last sweep.
	bound_port:   int,
	err:          loop.Error, // Why the loop could not start.
	end_err:      loop.Error, // How the loop ended. Atomic: the owner reads it while others run.
	// Every loop posts this when it ends. It lives in worker 0, so it costs no allocation.
	ended_sema:   sync.Sema,
	ended:        ^sync.Sema,
	ready:        int,
	running:      int,
	loop_run:     Loop_Run,
	ws:           ^Ws_Loop, // The WebSocket state of this loop, nil when the app has no ws route.
	unix:         ^loop.Unix_Listener, // Shared by all loops; owned by Running_Server.
}

@(private)
copy_str_into :: proc(buf: []u8, off: ^int, s: string) -> string {
	start := off^
	end := start + len(s)
	if len(s) > 0 {
		copy(buf[start:end], transmute([]u8)s)
	}
	off^ = end
	return transmute(string)buf[start:end]
}

@(private)
copy_pending_request :: proc(w: ^Loop_Worker($S), p: ^Pending_Req, req: ^server.Request) -> bool {
	p.worker = cast(rawptr)w
	clear(&p.body)
	clear(&p.headers)
	clear(&p.head_bytes)
	total := len(req.method) + len(req.path) + len(req.query)
	for h in req.headers {
		total += len(h.name) + len(h.value)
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
	pending: ^Pending_Req = nil,
) {
	if w == nil || w.app == nil {
		return
	}
	root := w.app
	w.dispatched = true
	// The big arrays of the context (params, headers) are not cleared: only what was written is read.
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	client_path := path
	m := match_request(root, method, path, query, headers, &ctx.params, allow_buf[:], w.arena_alloc)
	if m.redirect != nil {
		if !url_redirect_dispatch(w, req, m.redirect, m.method, m.path, client_path, query, headers, body_data, pending) {
			req_arena_free_all(&w.arena.arena)
		}
		return
	}
	ctx_begin(&ctx, w, req, m.method, m.path, client_path, query, headers, body_data)
	ctx.param_count, ctx._pattern, ctx._allow, ctx._chain = m.mres.param_count, m.pattern, m.allow, m.chain
	res := next(&ctx)
	if w.late_loop != nil && w.late_loop.current_slot != nil {
		if _, is_later := res.(Later); is_later {
			if late_move(w, &ctx, req, pending) {
				return
			}
			_ = late_cancel_reserved(w.late_loop)
			res = Http_Error{status = 500, message = "deferred reply out of memory"}
		} else {
			_ = late_cancel_reserved(w.late_loop)
		}
	}
	if e, is_err := res.(Http_Error); is_err && root.error_handler != nil {
		res = root.error_handler(&ctx, e)
	}
	if ctx._hooks == nil {
		_, _ = flush_outcome(&ctx, res)
		req_arena_free_all(&w.arena.arena)
		return
	}
	if !flush_with_hooks(&ctx, &res, w, req, pending) {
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
	ctx.app, ctx._root, ctx._chain, ctx._cursor, ctx._frame = &root.state, root, nil, 0, nil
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
	status, body_bytes := flush_outcome(r, res^)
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
		dispatch_request(w, req, req.method, req.path, req.query, req.headers, nil)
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
	if w.app._body_limits {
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

@(private)
worker_on_body :: proc(w: ^Loop_Worker($S), req: ^server.Request, data: []u8, last: bool) {
	p := cast(^Pending_Req)req.user_data
	if p == nil {
		return
	}
	if w.app._body_limits {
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
	dispatch_request(w, req, p.method, p.path, p.query, p.headers[:], p.body[:], p)
	worker_pending_release(w, p)
}

// worker_on_sweep gives back what went unused since the last sweep; it runs on the loop thread.
@(private)
worker_on_sweep :: proc(w: ^Loop_Worker($S)) {
	worker_sweep_pool(w)
	mw_loop_run_sweep(&w.loop_run)
	if !w.dispatched && w.arena != nil &&
	   req_arena_committed(&w.arena.arena) > ARENA_KEEP_BYTES {
		req_arena_destroy(&w.arena.arena)
		// A failed init leaves an empty arena, which takes a block at its next checked allocation.
		_ = req_arena_init(&w.arena.arena, w.allocator)
	}
	if w.late_loop != nil {
		late_pool_sweep(w.late_loop)
		w.late_loop.sweeps += 1
	}
	if w.ws != nil {
		ws_loop_sweep(w.ws)
	}
	w.dispatched = false
	w.sweeps += 1
}

// worker_prepare gives a worker its per-loop middleware state, the pending request pool and the arena.
@(private)
worker_prepare :: proc(w: ^Loop_Worker($S)) -> loop.Error {
	if !mw_loop_run_init(&w.loop_run, w.app._loop_tree[:], w.allocator) {
		return .Allocation
	}
	perr: mem.Allocator_Error
	w.pending_all, perr = make([dynamic]^Pending_Req, 0, 4, w.allocator)
	if perr != nil {
		worker_resources_release(w)
		return .Allocation
	}
	if w.late_loop == nil {
		ll, ok := late_loop_create(&w.app._late_loops, &w.app._late_mu, w.allocator)
		if !ok {
			worker_resources_release(w)
			return .Allocation
		}
		w.late_loop = ll
	}
	w.loop_run.late_loop = w.late_loop
	w.loop_run.answer_hold = answer_hold_impl
	if w.app._ws != nil && w.app._ws.enabled && w.ws == nil {
		ll, lok := ws_loop_create(w.app._ws, w.allocator)
		if !lok {
			worker_resources_release(w)
			return .Allocation
		}
		w.ws = ll
	}
	w.loop_run.ws_loop = w.ws
	if w.live_loop == nil {
		ll, ok := live_loop_create(&w.app._live_loops, &w.app._live_mu, w.allocator)
		if !ok {
			worker_resources_release(w)
			return .Allocation
		}
		w.live_loop = ll
	}
	w.loop_run.live_loop = w.live_loop
	box, bok := late_arena_create(w.allocator)
	if !bok {
		worker_resources_release(w)
		return .Allocation
	}
	w.arena = box
	w.arena_ready = true
	w.arena_alloc = req_arena_allocator(&box.arena)
	if warm := worker_alloc_pending(w); warm != nil {
		worker_pending_release(w, warm)
	}
	return .None
}

// worker_loop_start joins the control block of a worker to its initialized loop.
@(private)
worker_loop_start :: proc(w: ^Loop_Worker($S)) {
	late_loop_start(w.late_loop, w, &w.server.lp, &w.app.options)
	live_loop_start(w.live_loop, &w.server.lp)
}

// worker_handler builds the server callbacks that drive a worker loop.
@(private)
worker_handler :: proc(w: ^Loop_Worker($S)) -> server.Handler {
	return server.Handler{
		user_data = w,
		on_request = proc(srv: ^server.Server, req: ^server.Request) {
			_ = srv
			ww := cast(^Loop_Worker(S))req.user_data
			req.user_data = nil
			worker_on_request(ww, req)
		},
		on_body = proc(srv: ^server.Server, req: ^server.Request, data: []u8, last: bool) {
			_ = srv
			p := cast(^Pending_Req)req.user_data
			if p == nil {
				return
			}
			ww := cast(^Loop_Worker(S))p.worker
			if ww != nil {
				worker_on_body(ww, req, data, last)
			}
		},
		on_aborted = proc(srv: ^server.Server, req: ^server.Request) {
			_ = srv
			raw := req.user_data
			if raw == nil {
				return
			}
			kind := (cast(^Req_User_Kind)raw)^
			if kind == .Late || kind == .Blocking {
				req.user_data = nil
				late_on_abort(cast(^Late_Slot)raw)
				return
			}
			p := cast(^Pending_Req)raw
			ww := cast(^Loop_Worker(S))p.worker
			if ww != nil {
				worker_pending_release(ww, p)
			}
			req.user_data = nil
		},
		on_writable = proc(srv: ^server.Server, req: ^server.Request) {
			_ = srv
			raw := req.user_data
			if raw == nil || (cast(^Req_User_Kind)raw)^ != .Late {
				return
			}
			slot := cast(^Late_Slot)raw
			if slot.writable != nil {
				slot.writable(slot.writable_data)
			}
		},
	}
}

// worker_server_options copies the engine limits of the app for one worker server.
@(private)
worker_server_options :: proc(w: ^Loop_Worker($S)) -> server.Server_Options {
	return server.Server_Options{
		capacity = w.app.options.capacity,
		max_backpressure = w.app.options.max_backpressure,
		max_head_bytes = w.app.options.max_head_bytes,
		max_body_bytes = max(u64) if w.app._body_limits else w.app.options.max_body_bytes,
		max_pending_bytes = w.app.options.max_pending_bytes,
		idle_timeout_seconds = w.app.options.idle_timeout_seconds,
		header_timeout_seconds = w.app.options.header_timeout_seconds,
		reuse_port = w.reuse_port,
		handler = worker_handler(w),
	}
}

// worker_resources_release is the one place that frees the server, late answers, per-loop state,
// pending slots and arena of a worker.
@(private)
worker_resources_release :: proc(w: ^Loop_Worker($S)) {
	if w.late_loop != nil {
		lp := &w.server.lp if w.server.initialized else nil
		// Cancel and wait for blocking handlers before the loop is marked closed, so no
		// handler sees the loop being torn down.
		blocking_loop_cleanup(w.late_loop, lp)
		late_loop_close(w.late_loop)
		late_pool_stop_requests(w.late_loop, lp)
	}
	ws_worker_stop(w)
	if w.live_loop != nil {
		live_loop_close(w.live_loop)
	}
	// Middleware loops may own connections (a proxy client), so free them before the loop.
	mw_loop_run_destroy(&w.loop_run)
	if w.server.initialized {
		server.server_destroy(&w.server)
	}
	if w.late_loop != nil {
		late_loop_free_all(w.late_loop)
	}
	worker_cleanup_pool(w)
	if w.arena_ready && w.arena != nil {
		req_arena_destroy(&w.arena.arena)
		free(w.arena, w.allocator)
		w.arena = nil
		w.arena_ready = false
	}
}

@(private)
worker_run :: proc(w: ^Loop_Worker($S)) {
	if err := worker_prepare(w); err != .None {
		w.err = err
		sync.atomic_store(&w.ready, 1)
		return
	}
	options := worker_server_options(w)
	err := server.server_init(&w.server, options, w.allocator)
	if err == .None {
		if w.unix != nil {
			err = server.server_listen_unix(&w.server, w.unix)
		} else {
			err = server.server_listen(&w.server, w.endpoint, w.reuse_port)
		}
	}
	if err == .None && w.unix == nil {
		port, perr := server.server_local_port(&w.server)
		if perr != .None {
			err = perr
		} else {
			w.bound_port = port
		}
	}
	if err == .None {
		err = ws_worker_start(w)
	}
	if err != .None {
		worker_resources_release(w)
		w.err = err
		sync.atomic_store(&w.ready, 1)
		return
	}
	if serr := mw_loop_run_start(&w.loop_run, &w.server.lp); serr != .None {
		worker_resources_release(w)
		w.err = serr
		sync.atomic_store(&w.ready, 1)
		return
	}
	worker_loop_start(w)
	w.err = .None
	w.server.lp.sweep_data = w
	w.server.lp.on_sweep = proc(l: ^loop.Loop, data: rawptr) {
		_ = l
		worker_on_sweep(cast(^Loop_Worker(S))data)
	}
	sync.atomic_store(&w.running, 1)
	sync.atomic_store(&w.ready, 1)
	if w.ws != nil {
		ws_current_loop = w.ws
	}
	sync.atomic_store(&w.end_err, server.server_run(&w.server))
	ws_current_loop = nil
	sync.atomic_store(&w.running, 0)
	worker_resources_release(w)
	// Last, so that the owner never joins a thread that is still cleaning up.
	sync.sema_post(w.ended)
}

@(private)
probe_ephemeral_port :: proc(ep: net.Endpoint) -> (int, loop.Error) {
	probe, lerr := net.listen_tcp(ep)
	if lerr != nil {
		return 0, .System
	}
	bound, berr := net.bound_endpoint(probe)
	net.close(probe)
	if berr != nil {
		return 0, .System
	}
	return bound.port, .None
}

@(private)
resolve_launch_count :: proc(loops: int) -> (int, bool) {
	count := loops
	if count <= 0 {
		count = 1
	}
	reuse := false
	when ODIN_OS == .Linux {
		if count > 1 {
			reuse = true
		}
	} else {
		count = 1
	}
	return count, reuse
}

@(private)
init_workers :: proc(
	workers: []Loop_Worker($S),
	root: ^App(S),
	ep: net.Endpoint,
	reuse: bool,
	allocator: mem.Allocator,
) -> bool {
	for i in 0 ..< len(workers) {
		workers[i].app = root
		workers[i].allocator = allocator
		workers[i].endpoint = ep
		workers[i].reuse_port = reuse
	}
	return true
}

@(private)
spawn_workers :: proc(workers: []Loop_Worker($S), threads: []^thread.Thread) {
	for i in 0 ..< len(workers) {
		if i >= len(threads) {
			break
		}
		t := thread.create_and_start_with_data(cast(rawptr)&workers[i], proc(data: rawptr) {
			w := cast(^Loop_Worker(S))data
			worker_run(w)
		})
		threads[i] = t
		if t == nil {
			workers[i].err = .Allocation
			sync.atomic_store(&workers[i].ready, 1)
		}
	}
}

@(private)
wait_workers_ready :: proc(workers: []Loop_Worker($S)) -> (bool, loop.Error) {
	wait_start := time.tick_now()
	timed_out := false
	for i in 0 ..< len(workers) {
		for sync.atomic_load(&workers[i].ready) == 0 {
			if time.tick_since(wait_start) > 10 * time.Second {
				timed_out = true
				break
			}
			time.sleep(time.Millisecond)
		}
		if timed_out {
			break
		}
	}
	if timed_out {
		return true, .System
	}
	for i in 0 ..< len(workers) {
		if workers[i].err != .None {
			return true, workers[i].err
		}
	}
	return false, .None
}

@(private)
first_bound_port :: proc(workers: []Loop_Worker($S)) -> int {
	for i in 0 ..< len(workers) {
		if workers[i].bound_port != 0 {
			return workers[i].bound_port
		}
	}
	return 0
}

// launch_workers starts count loops, on unix when it is set and on ep otherwise, and returns
// once every loop is ready. On failure it releases everything, unix included.
@(private)
launch_workers :: proc(
	root: ^App($State),
	ep: net.Endpoint,
	unix: ^loop.Unix_Listener,
	count: int,
	reuse: bool,
	allocator: mem.Allocator,
) -> (Running_Server(State), loop.Error) {
	workers := make([]Loop_Worker(State), count, allocator)
	threads := make([]^thread.Thread, count, allocator)
	if !init_workers(workers, root, ep, reuse, allocator) {
		delete(workers, allocator)
		delete(threads, allocator)
		return {}, .Allocation
	}
	for &w in workers {
		w.unix = unix
	}
	rs := Running_Server(State){
		app = root,
		workers = workers,
		threads = threads,
		port = ep.port,
		loop_count = count,
		allocator = allocator,
		started = true,
		unix = unix,
		path = loop.unix_path(unix),
	}
	for &w in workers {
		w.ended = &workers[0].ended_sema
	}
	spawn_workers(workers, threads)
	failed, fail_err := wait_workers_ready(workers)
	if failed {
		stop(&rs)
		return rs, fail_err
	}
	if rs.port == 0 {
		rs.port = first_bound_port(workers)
	}
	return rs, .None
}

// start launches loop_count worker loops and returns once every loop is ready.
// host is an IPv4 or IPv6 address or "localhost"; "::" also serves IPv4 clients.
start :: proc(a: ^App($State), host: string, port: int, loops := 0) -> (Running_Server(State), loop.Error) {
	rs: Running_Server(State)
	if a == nil {
		return rs, .Invalid
	}
	root := app_root(a)
	if root == nil {
		return rs, .Invalid
	}
	app_compile(root)
	if cerr := app_compile_error(root); cerr != .None {
		return rs, cerr
	}
	count, reuse := resolve_launch_count(loops)
	ep, ep_ok := endpoint_from_host(host, port)
	if !ep_ok {
		return rs, .Invalid
	}
	if ep.port == 0 && count > 1 {
		probed, perr := probe_ephemeral_port(ep)
		if perr != .None {
			return rs, perr
		}
		ep.port = probed
	}
	allocator := root.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	mount_mark_started(root, 1)
	return launch_workers(root, ep, nil, count, reuse, allocator)
}

// server_error reports the first error with which a loop of the running server ended, looking at
// the loops in order, and .None while all is well. Call it from the thread that owns rs.
@(require_results)
server_error :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if rs == nil || !rs.started {
		return .None
	}
	for i in 0 ..< min(rs.loop_count, len(rs.workers)) {
		if err := sync.atomic_load(&rs.workers[i].end_err); err != .None {
			return err
		}
	}
	return .None
}

// stop signals every running loop and joins its worker thread. It cuts every connection at once;
// shutdown lets the running requests finish first.
stop :: proc(rs: ^Running_Server($State)) {
	_ = stop_and_report(rs)
}

// stop_and_report does what stop does and returns server_error, read after every loop has ended.
@(private, require_results)
stop_and_report :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if rs == nil || !rs.started {
		return .None
	}
	// The file goes before the loops, so no new client queues on a closing server.
	// A file left behind is replaced by the next start.
	if rs.unix != nil {
		_ = loop.unix_unlink(rs.unix)
	}
	for i in 0 ..< rs.loop_count {
		if i >= len(rs.workers) {
			break
		}
		w := &rs.workers[i]
		if w.late_loop != nil {
			late_loop_mark_stopping(w.late_loop)
		}
		if sync.atomic_load(&w.running) != 0 {
			_ = server.server_stop(&w.server)
		}
	}
	for i in 0 ..< rs.loop_count {
		if i >= len(rs.threads) {
			break
		}
		t := rs.threads[i]
		if t != nil {
			thread.join(t)
			thread.destroy(t)
			rs.threads[i] = nil
		}
	}
	err := server_error(rs)
	if rs.unix != nil {
		_ = loop.unix_close(rs.unix) // Reports only the removal tried above.
		free(rs.unix, rs.allocator)
	}
	if rs.app != nil {
		mount_mark_started(rs.app, -1)
	}
	delete(rs.workers, rs.allocator)
	delete(rs.threads, rs.allocator)
	rs^ = {}
	return err
}

// listen blocks after starting the server; stop has no handle from here, so
// it is a convenience for a long-lived foreground process. It returns .None after a
// normal stop, or the error with which a loop ended.
listen :: proc(a: ^App($State), host: string, port: int, loops := 0) -> loop.Error {
	rs, err := start(a, host, port, loops)
	if err != .None {
		return err
	}
	return serve_until_exit(&rs)
}

// serve_until_exit waits for any loop to end, stops the rest and returns the first error.
@(private)
serve_until_exit :: proc(rs: ^Running_Server($State)) -> loop.Error {
	if len(rs.workers) > 0 {
		sync.sema_wait(&rs.workers[0].ended_sema)
	}
	return stop_and_report(rs)
}
