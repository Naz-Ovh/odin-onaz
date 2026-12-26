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

Pending_Req :: struct {
	next_free:  ^Pending_Req,
	worker:     rawptr,
	head_bytes: [dynamic]u8,
	headers:    [dynamic]parse.Header,
	body:       [dynamic]u8,
	method:     string,
	path:       string,
	query:      string,
}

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
	bound_port:   int,
	err:          loop.Error,
	ready:        int,
	running:      int,
}

// worker_alloc_pending builds and registers one pool slot, or returns nil and keeps nothing.
@(private, require_results)
worker_alloc_pending :: proc(w: ^Loop_Worker($S)) -> ^Pending_Req {
	p, perr := new(Pending_Req, w.allocator)
	if perr != nil {
		return nil
	}
	head_err, headers_err, body_err: mem.Allocator_Error
	p.head_bytes, head_err = make([dynamic]u8, 0, 4096, w.allocator)
	p.headers, headers_err = make([dynamic]parse.Header, 0, 16, w.allocator)
	p.body, body_err = make([dynamic]u8, 0, 16384, w.allocator)
	if head_err == nil && headers_err == nil && body_err == nil {
		if _, aerr := append(&w.pending_all, p); aerr == nil {
			return p
		}
	}
	worker_free_pending(w, p)
	return nil
}

// worker_free_pending releases the memory of one slot, complete or partly built.
@(private)
worker_free_pending :: proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	delete(p.head_bytes)
	delete(p.headers)
	delete(p.body)
	free(p, w.allocator)
}

@(private)
worker_pending_acquire :: proc(w: ^Loop_Worker($S)) -> ^Pending_Req {
	p := w.pending_free
	if p != nil {
		w.pending_free = p.next_free
		p.next_free = nil
	} else {
		p = worker_alloc_pending(w)
		if p == nil {
			return nil
		}
	}
	clear(&p.head_bytes)
	clear(&p.headers)
	clear(&p.body)
	p.method = ""
	p.path = ""
	p.query = ""
	p.worker = nil
	return p
}

@(private)
worker_pending_release :: proc(w: ^Loop_Worker($S), p: ^Pending_Req) {
	if w == nil || p == nil {
		return
	}
	if cap(p.body) > 64 * 1024 {
		delete(p.body)
		// A failed make is empty but keeps the allocator, so the next checked append allocates.
		p.body, _ = make([dynamic]u8, 0, 16384, w.allocator)
	}
	p.next_free = w.pending_free
	w.pending_free = p
}

@(private)
worker_cleanup_pool :: proc(w: ^Loop_Worker($S)) {
	for p in w.pending_all {
		if p == nil {
			continue
		}
		worker_free_pending(w, p)
	}
	delete(w.pending_all)
	w.pending_all = nil
	w.pending_free = nil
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
	defer vmem.arena_free_all(&w.arena)
	params := [MAX_PARAMS]Param{}
	allow_buf := [128]u8{}
	mres := router_match(&root.router, method, path, &params, allow_buf[:])
	chain: []proc(c: ^Ctx(S)) -> Res = nil
	allow := ""
	switch mres.status {
	case .Found:
		if mres.route_index >= 0 && mres.route_index < len(root.routes) {
			chain = root.routes[mres.route_index].chain
		} else {
			chain = root.not_found_chain
		}
	case .Method_Not_Allowed:
		chain = root.method_not_allowed_chain
		allow = mres.allow
	case .Not_Found:
		chain = root.not_found_chain
	}
	ctx := Ctx(S){
		app = &root.state,
		arena = w.arena_alloc,
		method = method,
		path = path,
		query = query,
		body = body_data,
		req_headers = headers,
		params = params,
		param_count = mres.param_count,
		raw_resp = req.resp,
		raw_server = req.server,
		_root = root,
		_chain = chain,
		_cursor = 0,
		_allow = allow,
	}
	res := next(&ctx)
	if e, is_err := res.(Http_Error); is_err {
		if root.error_handler != nil {
			handled := root.error_handler(&ctx, e)
			flush_outcome(&ctx, handled)
			return
		}
	}
	flush_outcome(&ctx, res)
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

@(private)
worker_run :: proc(w: ^Loop_Worker($S)) {
	perr: mem.Allocator_Error
	w.pending_all, perr = make([dynamic]^Pending_Req, 0, 4, w.allocator)
	if perr != nil {
		w.err = .Allocation
		sync.atomic_store(&w.ready, 1)
		return
	}
	if aerr := vmem.arena_init_growing(&w.arena); aerr != .None {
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
		err = server.server_listen(&w.server, w.endpoint, w.reuse_port)
	}
	if err == .None {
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
	sync.atomic_store(&w.running, 1)
	sync.atomic_store(&w.ready, 1)
	_ = server.server_run(&w.server)
	sync.atomic_store(&w.running, 0)
	if w.server.initialized {
		server.server_destroy(&w.server)
	}
	worker_cleanup_pool(w)
	if w.arena_ready {
		vmem.arena_destroy(&w.arena)
		w.arena_ready = false
	}
}

@(private)
endpoint_from_host :: proc(host: string, port: int) -> (net.Endpoint, bool) {
	if port < 0 || port > 65535 {
		return {}, false
	}
	addr: net.IP4_Address
	if len(host) == 0 || host == "0.0.0.0" {
		addr = net.IP4_Any
	} else if host == "localhost" {
		addr = net.IP4_Loopback
	} else {
		parsed, ok := net.parse_ip4_address(host)
		if !ok {
			return {}, false
		}
		addr = parsed
	}
	return net.Endpoint{address = addr, port = port}, true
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

// start launches loop_count worker loops and returns once every loop is ready.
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
	workers := make([]Loop_Worker(State), count, allocator)
	threads := make([]^thread.Thread, count, allocator)
	init_workers(workers, root, ep, reuse, allocator)
	rs = Running_Server(State){
		app = root,
		workers = workers,
		threads = threads,
		port = ep.port,
		loop_count = count,
		allocator = allocator,
		started = true,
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

// stop signals every running loop and joins its worker thread.
stop :: proc(rs: ^Running_Server($State)) {
	if rs == nil || !rs.started {
		return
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
	delete(rs.workers, rs.allocator)
	delete(rs.threads, rs.allocator)
	rs^ = {}
}

// listen blocks after starting the server; stop has no handle from here, so
// it is a convenience for a long-lived foreground process.
listen :: proc(a: ^App($State), host: string, port: int, loops := 0) -> loop.Error {
	rs, err := start(a, host, port, loops)
	if err != .None {
		return err
	}
	if len(rs.threads) > 0 && rs.threads[0] != nil {
		t0 := rs.threads[0]
		thread.join(t0)
		thread.destroy(t0)
		rs.threads[0] = nil
	}
	stop(&rs)
	return .None
}
