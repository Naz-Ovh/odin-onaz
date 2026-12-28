package ono

import "core:mem"
import "core:net"
import "base:runtime"
import "core:sync"
import "onaz:net/http/server"
import "onaz:net/loop"

// ARENA_KEEP_BYTES is the committed arena a quiet loop may hold on to; ordinary responses fit.
@(private)
ARENA_KEEP_BYTES :: 256 * 1024

// Internal: one server loop and its worker state, owned by a Running_Server.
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
	json_cache:   Json_Loop, // The njson plan caches of this loop; made on the first JSON call.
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
	cache_alloc := w.allocator
	if cache_alloc.procedure == nil {
		cache_alloc = context.allocator
	}
	w.json_cache.allocator = cache_alloc
	if !mw_loop_run_init(&w.loop_run, w.app._loop_tree[:], w.allocator) {
		return .Allocation
	}
	w.loop_run.json_loop = &w.json_cache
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
			raw := req.user_data
			if raw == nil {
				return
			}
			kind := (cast(^Req_User_Kind)raw)^
			if kind == .Late || kind == .Blocking || kind == .Upload || kind == .Held_Upload {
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
	if w.app._uploads {
		handler.on_request = proc(srv: ^server.Server, req: ^server.Request) {
			_ = srv
			ww := cast(^Loop_Worker(S))req.user_data
			req.user_data = nil
			if !upload_dispatch_head(ww, req) {
				worker_on_request(ww, req)
			}
		}
		handler.on_body = proc(srv: ^server.Server, req: ^server.Request, data: []u8, last: bool) {
			if req.user_data != nil && (cast(^Req_User_Kind)req.user_data)^ == .Upload {
				upload_deliver(cast(^Late_Slot)req.user_data, data, last)
				return
			}
			if req.user_data != nil && (cast(^Req_User_Kind)req.user_data)^ != .Pending {
				return
			}
			p := cast(^Pending_Req)req.user_data
			if p != nil {
				ww := cast(^Loop_Worker(S))p.worker
				if ww != nil {
					worker_on_body(ww, req, data, last)
				}
			}
			_ = srv
		}
	}
	return handler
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
		body_timeout_seconds = w.app.options.body_timeout_seconds,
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
	// Last: a handler that runs while the steps above close connections may still send JSON.
	json_loop_destroy(&w.json_cache)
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
