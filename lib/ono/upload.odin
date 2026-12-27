package ono

import "onaz:net/http/server"
import "onaz:net/http/parse"
import "core:sync"
import "core:time"
import "onaz:net/loop"

@(private)
UPLOAD_DISCARD_BYTES :: 64 * 1024

@(private)
UPLOAD_RATE_GRACE_SECONDS :: 3

// Upload holds the callbacks of one streaming upload route. Each field may be nil.
// Memory: piece data is valid only during that call; copy what you keep. end may pause (see below).
Upload :: struct($State: typeid) {
	begin: proc(c: ^Ctx(State)) -> Res, // Runs once with the head, before any body. Return a Res to refuse (no later()).
	piece: proc(c: ^Ctx(State), data: []u8) -> Res, // Runs per body piece. Return a Res to refuse; cut then runs.
	end:   proc(c: ^Ctx(State)) -> Res, // Runs once when the body is complete; supplies the answer. May pause with later().
	cut:   proc(c: ^Ctx(State)), // Runs once after begin on refusal, disconnect or a limit. Release unfinished work here.
	drain: proc(c: ^Ctx(State)) -> Res, // Runs on a resume before more reads. Return later() to stay paused without new input.
}

// Upload_Options limits the decoded bytes, duration and mean rate of one upload. Time and rate are
// checked once per second. The app body limit (App_Options.max_body_bytes, Body_Limit) also applies.
Upload_Options :: struct {
	max_bytes:            u64, // Decoded body bytes, chunked included. 0 means no upload limit. Over: 413.
	max_seconds:          int, // Whole upload time in seconds, paused time included. 0 means no limit. Over: the timeout answer.
	min_bytes_per_second: int, // Mean rate in bytes per second, paused time excluded. 0 means no limit. Under: the timeout answer.
}

// Upload_State tracks whether the callbacks still own an active upload.
@(private)
Upload_State :: struct($State: typeid) {
	base:       Upload_Base,
	route:       ^Upload_Route(State),
	active:      bool,
	ending:      bool,
	paused:      bool,
	complete:    bool,
	auto_resume: bool,
	held:        bool,
	unframed:    bool,
	callback_active: bool,
	bytes:       u64,
	limit:       u64,
	limit_set:   bool,
	limit_message: string,
	started:     time.Tick,
	pause_since: time.Tick,
	pause_total: time.Duration,
}

// upload_begin calls begin once and marks the upload active before the callback.
@(private)
upload_begin :: proc(state: ^Upload_State($S), c: ^Ctx(S)) -> Res {
	state.active = true
	if state.route.callbacks.begin != nil {
		return state.route.callbacks.begin(c)
	}
	return nil
}

// upload_piece delivers one borrowed piece to an active upload.
@(private)
upload_piece :: proc(state: ^Upload_State($S), c: ^Ctx(S), data: []u8) -> Res {
	if state.active && state.route.callbacks.piece != nil && len(data) > 0 {
		return state.route.callbacks.piece(c, data)
	}
	return nil
}

// upload_end finishes an active upload, or keeps it ending while end is paused.
@(private)
upload_end :: proc(state: ^Upload_State($S), c: ^Ctx(S)) -> Res {
	if !state.active {
		return nil
	}
	if state.route.callbacks.end != nil {
		result := state.route.callbacks.end(c)
		if _, is_later := result.(Later); is_later {
			state.ending = true
			return result
		}
		state.active = false
		state.ending = false
		return result
	}
	state.active = false
	state.ending = false
	return nil
}

// upload_cut cleans up an active upload exactly once.
@(private)
upload_cut :: proc(state: ^Upload_State($S), c: ^Ctx(S)) {
	if !state.active {
		return
	}
	state.active = false
	if state.route.callbacks.cut != nil {
		state.route.callbacks.cut(c)
	}
}

// Upload_Route holds the callbacks and settings prepared at registration.
@(private)
Upload_Route :: struct($State: typeid) {
	callbacks: Upload(State),
	options:   Upload_Options,
}

// upload_route_run starts an upload inside the ordinary middleware chain.
@(private)
upload_route_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	if c == nil || c._loops == nil || c._loops.late_loop == nil || data == nil {
		return Http_Error{status = 503, message = "upload unavailable"}
	}
	config := cast(^Upload_Route(S))data
	state, err := new(Upload_State(S), c.arena)
	if err != nil {
		return Http_Error{status = 500, message = "upload out of memory"}
	}
	state.base.owner = rawptr(state)
	state.base.cut_slot = proc(slot: ^Late_Slot) {
		when S == Empty {
			upload_cut(upload_state_of(slot, S), &slot.ctx)
		} else {
			upload_cut(upload_state_of(slot, S), cast(^Ctx(S))&slot.ctx)
		}
	}
	state.base.body_slot = proc(slot: ^Late_Slot, data: []u8, last: bool) {
		upload_on_body(slot, data, last, S)
	}
	state.base.before_answer = proc(slot: ^Late_Slot, handle: server.Response_Handle, inner: rawptr) -> bool {
		st := upload_state_of(slot, S)
		if st == nil {
			return false
		}
		if inner != nil {
			upload_cut(st, cast(^Ctx(S))inner)
		} else {
			upload_cut_slot(slot)
		}
		needs := !st.unframed && !st.complete
		if st.paused && st.complete && !st.unframed && server.response_body_paused(handle) {
			if !server.response_resume_body(handle) {
				loop.close(&handle.server.lp, handle.sock)
			}
		}
		return needs
	}
	state.route = config
	state.limit = config.options.max_bytes
	state.limit_set = state.limit > 0
	state.limit_message = "Payload Too Large"
	resolved: Body_Limit_Value
	have_resolved := false
	if stored, found := value(c, Upload_Resolved_Limit); found {
		resolved, have_resolved = stored.limit, true
	} else if c._root != nil && c._root._body_limits {
		resolved, have_resolved = upload_default_limit(c._root), true
	}
	if have_resolved && (!state.limit_set || resolved.max_bytes <= state.limit) {
		state.limit = resolved.max_bytes
		state.limit_set = true
		state.limit_message = resolved.message
	}
	ll := cast(^Late_Loop)c._loops.late_loop
	current := cast(^Late_Slot)ll.current_slot
	already_landed := current != nil && current.landed
	state.held = server.response_body_held(c.raw_resp)
	state.unframed = already_landed && !state.held && len(req_header(c, "Content-Length")) == 0 && len(req_header(c, "Transfer-Encoding")) == 0
	state.auto_resume = state.held || state.unframed
	state.paused = state.auto_resume
	state.complete = state.unframed
	late, ok := defer_reply(c, 1)
	if !ok {
		return Http_Error{status = 503, message = "upload unavailable"}
	}
	slot := cast(^Late_Slot)ll.current_slot
	slot.kind = .Upload
	slot.run_data = rawptr(&state.base)
	loop.timer_stop(&c.raw_server.lp, &slot.timer)
	state.started = time.tick_now()
	if state.paused {
		state.pause_since = state.started
	}
	result := upload_begin(state, c)
	if result != nil {
		upload_cut(state, c)
		if _, is_later := result.(Later); is_later {
			return Http_Error{status = 500, message = "upload begin cannot defer an answer"}
		}
		return result
	}
	if state.limit_set {
		length, valid := parse.parse_u64_decimal(req_header(c, "Content-Length"))
		if valid && length > state.limit {
			upload_cut(state, c)
			return Http_Error{status = 413, message = state.limit_message}
		}
	}
	if state.held && !server.response_accept_body(c.raw_resp) {
		upload_cut(state, c)
		return Http_Error{status = 500, message = "upload could not continue"}
	}
	slot.body_discard_pending = false
	slot.body_discard_handle = {}
	if state.auto_resume && !upload_resume(late) {
		upload_cut(state, c)
		return Http_Error{status = 503, message = "upload could not resume"}
	}
	if state.route.options.max_seconds > 0 || state.route.options.min_bytes_per_second > 0 {
		slot.timer.run = proc(l: ^loop.Loop, timer: ^loop.Timer) {
			upload_timer_tick(l, cast(^Late_Slot)timer.data, S)
		}
		if loop.timer_start(&c.raw_server.lp, &slot.timer, 1000) != .None {
			return Http_Error{status = 500, message = "upload timer failed"}
		}
	}
	return later()
}

// upload_active_seconds counts the unpaused seconds of an upload.
@(private)
upload_active_seconds :: proc(state: ^Upload_State($S)) -> u64 {
	active := time.tick_since(state.started) - state.pause_total
	if state.paused {
		active -= time.tick_since(state.pause_since)
	}
	if active < 0 {
		return 0
	}
	return u64(active / time.Second)
}

// upload_timer_tick applies the total duration and average byte rate once per second.
@(private)
upload_timer_tick :: proc(l: ^loop.Loop, slot: ^Late_Slot, $S: typeid) {
	if slot == nil || !slot.landed || slot.run_data == nil {
		return
	}
	ll := slot.ctrl
	sync.mutex_lock(&ll.mu)
	waiting := slot.state == .Waiting
	sync.mutex_unlock(&ll.mu)
	if !waiting {
		if loop.timer_start(l, &slot.timer, 1) != .None {
			loop.close(l, slot.ctx.raw_resp.sock)
		}
		return
	}
	state := upload_state_of(slot, S)
	if state == nil {
		if loop.timer_start(l, &slot.timer, 1000) != .None {
			loop.close(l, slot.ctx.raw_resp.sock)
		}
		return
	}
	options := state.route.options
	total_seconds := u64(time.tick_since(state.started) / time.Second)
	timeout := options.max_seconds > 0 && total_seconds >= u64(options.max_seconds)
	slow := false
	if options.min_bytes_per_second > 0 {
		active_seconds := upload_active_seconds(state)
		slow = active_seconds >= UPLOAD_RATE_GRACE_SECONDS && active_seconds > 0 &&
			state.bytes / active_seconds < u64(options.min_bytes_per_second)
	}
	if timeout || slow {
		// A concurrent resume may post after the state check; keep a timer until timeout claims the slot.
		if loop.timer_start(l, &slot.timer, 1) != .None {
			loop.close(l, slot.ctx.raw_resp.sock)
			return
		}
		late_timeout_slot(slot, S)
		return
	}
	if loop.timer_start(l, &slot.timer, 1000) != .None {
		late_timeout_slot(slot, S)
	}
}

// post_upload registers a POST route that delivers the body to u in pieces, then answers from end. Middleware runs before
// begin; Expect: 100-continue is answered after begin accepts.
// Fails: false for a nil app, bad pattern, negative limits, no memory, or after start (app_error). At request time:
// 503 when no slot is free, 413 over a byte limit, the timeout answer over time or rate limits.
// Memory: u is copied into the app. Register on the serving app, a group, a host view, or a mounted app. See: put_upload, post_files
post_upload :: proc(a: ^App($S), pattern: string, u: Upload(S), opts := Upload_Options{}, mws: ..Middleware(S)) -> bool {
	return upload_register(a, "POST", pattern, u, opts, mws)
}

// put_upload registers a PUT upload route, as post_upload does for POST.
// See: post_upload, Upload, Upload_Options
put_upload :: proc(a: ^App($S), pattern: string, u: Upload(S), opts := Upload_Options{}, mws: ..Middleware(S)) -> bool {
	return upload_register(a, "PUT", pattern, u, opts, mws)
}

// upload_register stores callbacks for the lifetime of the app.
@(private)
upload_register :: proc(a: ^App($S), method, pattern: string, u: Upload(S), opts: Upload_Options, mws: []Middleware(S)) -> bool {
	root := app_root(a)
	if root == nil {
		return false
	}
	if opts.max_seconds < 0 || opts.min_bytes_per_second < 0 {
		app_note(root, "upload", pattern, "time and rate limits must not be negative")
		return false
	}
	env, ok := prepare_env(root)
	if !ok {
		return false
	}
	config, err := new(Upload_Route(S), env.allocator)
	if err != nil {
		return false
	}
	config^ = Upload_Route(S){callbacks = u, options = opts}
	if !route_add(a, method, false, pattern, proc(c: ^Ctx(S)) -> Res {
		_ = c
		return nil
	}, mws, "") {
		return false
	}
	_, routes, _ := route_target(root, a)
	route := &routes[len(routes) - 1]
	route.run, route.run_data = upload_route_run, config
	route._upload = true
	root._uploads = true
	return true
}
