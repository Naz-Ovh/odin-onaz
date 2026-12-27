package ono

import "core:mem"
import vmem "core:mem/virtual"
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
	arena:        vmem.Arena,
	arena_alloc:  runtime.Allocator,
	arena_ready:  bool,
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
) {
	if w == nil || w.app == nil {
		return
	}
	root := w.app
	w.dispatched = true
	defer vmem.arena_free_all(&w.arena)
	// The big arrays of the context (params, headers) are not cleared: only what was written is read.
	ctx: Ctx(S) = ---
	allow_buf: [ALLOW_BUF_BYTES]u8 = ---
	method := method
	path := path
	client_path := path
	if root._url_rules_active {
		begun := url_rules_begin(root, method, path, query, headers, w.arena_alloc)
		method = begun.method
		path = begun.path
		if begun.redirect != nil {
			url_redirect_dispatch(w, req, begun.redirect, method, path, client_path, query, headers, body_data)
			return
		}
	}
	routes := &root.routes
	host_view := 0
	mres: Router_Result
	if len(root.hosts) == 0 {
		mres = router_match(&root.router, method, path, &ctx.params, allow_buf[:])
	} else {
		mres, routes, host_view = match_hosts(root, method, path, headers, &ctx.params, allow_buf[:])
	}
	chain: []Chain_Entry(S) = nil
	allow := ""
	pattern: ^Route_Pattern = nil
	switch mres.status {
	case .Found:
		if mres.route_index >= 0 && mres.route_index < len(routes) {
			chain = routes[mres.route_index].chain
			pattern = &routes[mres.route_index].label
		} else {
			chain = root.not_found_chain
		}
	case .Method_Not_Allowed:
		chain = root.method_not_allowed_chain
		allow = mres.allow
		if len(root.fallbacks) != 0 {
			if group_chain := fallback_chain(root, path, host_view, true); group_chain != nil {
				chain = group_chain
			}
		}
	case .Not_Found:
		chain = root.not_found_chain
		if len(root.fallbacks) != 0 {
			if group_chain := fallback_chain(root, path, host_view, false); group_chain != nil {
				chain = group_chain
			}
		}
		if root.options.redirect_slash != .Off {
			if red := url_rules_slash_redirect(root, method, path, query, headers, w.arena_alloc); red != nil {
				url_redirect_dispatch(w, req, red, method, path, client_path, query, headers, body_data)
				return
			}
		}
	}
	ctx_begin(&ctx, w, req, method, path, client_path, query, headers, body_data)
	ctx.param_count, ctx._pattern, ctx._allow, ctx._chain = mres.param_count, pattern, allow, chain
	res := next(&ctx)
	if e, is_err := res.(Http_Error); is_err && root.error_handler != nil {
		res = root.error_handler(&ctx, e)
	}
	if ctx._hooks == nil {
		_, _ = flush_outcome(&ctx, res)
		return
	}
	flush_with_hooks(&ctx, &res)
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
	ctx._loops, ctx._request_id, ctx._url_prefix = &w.loop_run, "", ""
	ctx.app, ctx._root, ctx._chain, ctx._cursor, ctx._frame = &root.state, root, nil, 0, nil
	ctx._sse_buf, ctx.jwt_claims, ctx.jwt_header, ctx.jwt_payload, ctx.jwt_verified = {}, {}, {}, nil, false
}

// flush_with_hooks sends the final answer between the answer hooks and the finish hooks. An Http_Error
// that nobody handled becomes its plain Body first, so a hook always sees a Body.
@(private)
flush_with_hooks :: proc(r: ^Request, res: ^Res) {
	if e, is_err := res.(Http_Error); is_err {
		res^ = error_body(e)
	}
	if !r.stream_active && !r._stream_open {
		hooks_answer(r, res)
	}
	status, body_bytes := flush_outcome(r, res^)
	hooks_finish(r, status, body_bytes)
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
	req.user_data = rawptr(p)
}

@(private)
worker_on_body :: proc(w: ^Loop_Worker($S), req: ^server.Request, data: []u8, last: bool) {
	p := cast(^Pending_Req)req.user_data
	if p == nil {
		return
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
	dispatch_request(w, req, p.method, p.path, p.query, p.headers[:], p.body[:])
	worker_pending_release(w, p)
}

// worker_on_sweep gives back what went unused since the last sweep; it runs on the loop thread.
@(private)
worker_on_sweep :: proc(w: ^Loop_Worker($S)) {
	worker_sweep_pool(w)
	mw_loop_run_sweep(&w.loop_run)
	if !w.dispatched && w.arena.curr_block != nil && w.arena.curr_block.committed > ARENA_KEEP_BYTES {
		vmem.arena_destroy(&w.arena)
		// A failed init leaves an empty arena, which takes a block at its next checked allocation.
		_ = vmem.arena_init_growing(&w.arena)
	}
	w.dispatched = false
	w.sweeps += 1
}

@(private)
worker_run :: proc(w: ^Loop_Worker($S)) {
	if !mw_loop_run_init(&w.loop_run, w.app._loop_tree[:], w.allocator) {
		w.err = .Allocation
		sync.atomic_store(&w.ready, 1)
		return
	}
	perr: mem.Allocator_Error
	w.pending_all, perr = make([dynamic]^Pending_Req, 0, 4, w.allocator)
	if perr != nil {
		mw_loop_run_destroy(&w.loop_run)
		w.err = .Allocation
		sync.atomic_store(&w.ready, 1)
		return
	}
	if aerr := vmem.arena_init_growing(&w.arena); aerr != .None {
		mw_loop_run_destroy(&w.loop_run)
		w.err = .Allocation
		sync.atomic_store(&w.ready, 1)
		return
	}
	w.arena_ready = true
	w.arena_alloc = vmem.arena_allocator(&w.arena)
	if warm := worker_alloc_pending(w); warm != nil {
		worker_pending_release(w, warm)
	}
	handler := server.Handler{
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
			p := cast(^Pending_Req)req.user_data
			if p == nil {
				return
			}
			ww := cast(^Loop_Worker(S))p.worker
			if ww != nil {
				worker_pending_release(ww, p)
			}
			req.user_data = nil
		},
	}
	options := server.Server_Options{
		capacity = w.app.options.capacity,
		max_backpressure = w.app.options.max_backpressure,
		max_head_bytes = w.app.options.max_head_bytes,
		max_body_bytes = w.app.options.max_body_bytes,
		max_pending_bytes = w.app.options.max_pending_bytes,
		idle_timeout_seconds = w.app.options.idle_timeout_seconds,
		header_timeout_seconds = w.app.options.header_timeout_seconds,
		reuse_port = w.reuse_port,
		handler = handler,
	}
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
	if err != .None {
		if w.server.initialized {
			server.server_destroy(&w.server)
		}
		mw_loop_run_destroy(&w.loop_run)
		worker_cleanup_pool(w)
		if w.arena_ready {
			vmem.arena_destroy(&w.arena)
			w.arena_ready = false
		}
		w.err = err
		sync.atomic_store(&w.ready, 1)
		return
	}
	w.err = .None
	w.server.lp.sweep_data = w
	w.server.lp.on_sweep = proc(l: ^loop.Loop, data: rawptr) {
		_ = l
		worker_on_sweep(cast(^Loop_Worker(S))data)
	}
	sync.atomic_store(&w.running, 1)
	sync.atomic_store(&w.ready, 1)
	sync.atomic_store(&w.end_err, server.server_run(&w.server))
	sync.atomic_store(&w.running, 0)
	if w.server.initialized {
		server.server_destroy(&w.server)
	}
	mw_loop_run_destroy(&w.loop_run)
	worker_cleanup_pool(w)
	if w.arena_ready {
		vmem.arena_destroy(&w.arena)
		w.arena_ready = false
	}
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
) {
	for i in 0 ..< len(workers) {
		workers[i].app = root
		workers[i].allocator = allocator
		workers[i].endpoint = ep
		workers[i].reuse_port = reuse
	}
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
	init_workers(workers, root, ep, reuse, allocator)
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
