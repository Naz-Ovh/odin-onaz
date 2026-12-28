package ono

// ws_space_call_free releases one call job without running it.
@(private)
ws_space_call_free :: proc(call: ^Ws_Space_Call) {
	ws_space_release(call.space)
	free(call, call.allocator)
}

// ws_space_call_drop runs one dropped call job with a nil space, then releases it.
// A dropped job is one of a stopping loop: the caller of space_call was promised exactly
// one run once the call returned true, and its data must not leak with the job.
@(private)
ws_space_call_drop :: proc(data: rawptr) {
	call := cast(^Ws_Space_Call)data
	sp := call.space
	route := sp.route
	if route.call_run != nil && call.run != nil {
		sp.busy += 1
		route.call_run(nil, call.run, call.data)
		sp.busy -= 1
	}
	ws_space_call_free(call)
}

// ws_space_call_run runs one space_call job on the owner loop.
@(private)
ws_space_call_run :: proc(_l: ^Ws_Loop, call: ^Ws_Space_Call) {
	sp := call.space
	route := sp.route
	live: rawptr
	if !ws_space_ended_t(sp) {
		live = sp.live
	}
	if route.call_run != nil && call.run != nil {
		sp.busy += 1
		route.call_run(live, call.run, call.data)
		sp.busy -= 1
		if live != nil {
			ws_space_drain(sp)
		}
	}
	// The space reference of the call falls only after the run: the live value stayed valid.
	ws_space_call_free(call)
}

// ws_space_call queues run for the space at path, on its owner loop. The first argument may
// be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: false without calling run when no such space lives at path, or its queue refuses the job.
// Memory: run is called exactly once after a true return, with a nil live value if the space ended first.
// Thread: any thread. Use: realtime.space_call wraps this proc.
ws_space_call :: proc(from: $P, path: string, run: rawptr, data: rawptr) -> bool {
	state := ws_state(from)
	if state == nil || run == nil || len(path) == 0 {
		return false
	}
	sp := ws_space_registry_lookup(state, path)
	if sp == nil {
		return false
	}
	call, cerr := new(Ws_Space_Call, sp.allocator)
	if cerr != nil || call == nil {
		ws_space_release(sp)
		return false
	}
	call^ = Ws_Space_Call{allocator = sp.allocator, space = sp, run = run, data = data}
	job := ws_job_make(sp.owner, .Space_Call, nil, false)
	if job == nil {
		ws_space_call_free(call)
		return false
	}
	job.pub = rawptr(call)
	if ws_loop_enqueue_publish_job(sp.owner, job) {
		// The lookup reference moved into the call; the job owns it now.
		return true
	}
	ws_job_free(sp.owner, job)
	ws_space_call_free(call)
	return false
}
