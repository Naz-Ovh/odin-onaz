package realtime

import "core:mem"
import "core:sync"
import "core:time"
import "onaz:ono"

// Space_Route is the prepared typed data of one space route, in the prepare arena of its app.
@(private)
Space_Route :: struct($S: typeid, $G: typeid) {
	heap_alloc: mem.Allocator,
	state_ptr:  ^S,
	enter:      proc(ws: ^ono.Ws(S)) -> bool,
	start:      proc(sp: ^Live_Space(S, G)) -> bool,
	open:       proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G)) -> bool,
	bytes:      proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G), data: []u8),
	close:      proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G)),
	tick:       proc(sp: ^Live_Space(S, G), dt: time.Duration),
	stop:       proc(sp: ^Live_Space(S, G)),
	limit:      Limit,
	entries:    []Space_Handler(S, G),
	table:      []Hash_Entry,
	max_name_len: int,
}

// space_route_prepare checks cfg and builds the route table in the prepare arena of the app.
@(private)
space_route_prepare :: proc(a: ^ono.App($S), pattern: string, cfg: Space(S, $G)) -> (route: ^Space_Route(S, G), problem: string) {
	alloc, ok := ono.app_prep_allocator(a, "realtime space", pattern)
	if !ok {
		return nil, "registration closed"
	}
	if cfg.slow == .Newest {
		return nil, "slow Newest is not supported for spaces"
	}
	if int(cfg.slow) < int(Slow.Close) || int(cfg.slow) > int(Slow.Newest) {
		return nil, "slow is out of range"
	}
	if cfg.limit.messages_per_second < 0 || cfg.limit.bytes_per_second < 0 {
		return nil, "limit values cannot be negative"
	}
	if cfg.tick_ms < 0 || cfg.idle_seconds < 0 || cfg.max_spaces < 0 || cfg.max_members < 0 {
		return nil, "a space setting is negative"
	}
	if cfg.max_user_connections < 0 {
		return nil, "max_user_connections cannot be negative"
	}
	if len(cfg.on) == 0 && cfg.bytes == nil && cfg.tick == nil {
		return nil, "at least one handler, bytes or tick is needed"
	}
	for h in cfg.on {
		if len(h.name) == 0 {
			return nil, "an event name is empty"
		}
		if len(h.name) > MAX_EVENT_NAME_BYTES {
			return nil, "an event name is too long"
		}
		if h.call == nil || h.fn == nil {
			return nil, "an event handler is nil"
		}
	}
	r, err := new(Space_Route(S, G), alloc)
	if err != nil || r == nil {
		return nil, "out of memory"
	}
	r^ = Space_Route(S, G){
		state_ptr = &a.state,
		enter     = cfg.enter,
		start     = cfg.start,
		open      = cfg.open,
		bytes     = cfg.bytes,
		close     = cfg.close,
		tick      = cfg.tick,
		stop      = cfg.stop,
		limit     = cfg.limit,
	}
	r.heap_alloc = a.allocator
	if r.heap_alloc.procedure == nil {
		r.heap_alloc = context.allocator
	}
	entries, eerr := make([]Space_Handler(S, G), len(cfg.on), alloc)
	if eerr != nil {
		return nil, "out of memory"
	}
	names, nerr := make([]string, len(cfg.on), alloc)
	if nerr != nil {
		return nil, "out of memory"
	}
	for h, i in cfg.on {
		cloned, cok := clone_name(h.name, alloc)
		if !cok {
			return nil, "out of memory"
		}
		entries[i] = h
		entries[i].name = cloned
		names[i] = cloned
	}
	r.entries = entries
	table, max_name_len, problem2 := hash_table_build(names, alloc)
	if len(problem2) > 0 {
		return nil, problem2
	}
	r.table = table
	r.max_name_len = max_name_len
	return r, ""
}

// space_sync_member refreshes the id a callback reads from one member.
@(private)
space_sync_member :: #force_inline proc(mw: ^Space_Member($S, $G)) {
	core_m := cast(^ono.Ws_Space_Member)rawptr(mw)
	mw.id = sync.atomic_load_explicit(&core_m.mid, .Relaxed)
}

// space_sync_live refreshes the member slice a callback reads from sp.
@(private)
space_sync_live :: #force_inline proc(live: ^Live_Space($S, $G)) {
	live.members = transmute([]^Space_Member(S, G))ono.ws_space_members_slice(live.core)
}

// space_send_text_to_member sends one text frame to one member through the space output.
@(private)
space_send_text_to_member :: proc(m: ^Space_Member($S, $G), text: []u8) {
	_ = ono.ws_space_send_member_data(cast(^ono.Ws_Space_Member)rawptr(m), .Text, text)
}

// space_send_error_to_member sends one fixed error event to one member.
@(private)
space_send_error_to_member :: proc(m: ^Space_Member($S, $G), alloc: mem.Allocator, code, message: string) {
	text, ok := encode_error_event(alloc, code, message)
	if !ok {
		fixed := `{"event":"error","error":{"code":"internal","message":"out of memory"}}`
		space_send_text_to_member(m, transmute([]u8)fixed)
		return
	}
	space_send_text_to_member(m, text)
}

// space_send_error_answer_to_member sends one fixed error answer for a valid question id.
@(private)
space_send_error_answer_to_member :: proc(m: ^Space_Member($S, $G), alloc: mem.Allocator, id: Id, code, message: string) {
	text, ok := encode_error_answer(alloc, id, Error{code = code, message = message})
	if !ok {
		fixed := `{"event":"error","error":{"code":"internal","message":"out of memory"}}`
		space_send_text_to_member(m, transmute([]u8)fixed)
		return
	}
	space_send_text_to_member(m, text)
}

// space_hook_enter runs the enter callback of a space route on the member loop.
@(private)
space_hook_enter :: proc($S: typeid, $G: typeid, ws: rawptr, data: rawptr) -> bool {
	route := cast(^Space_Route(S, G))data
	if route.enter == nil {
		return true
	}
	return route.enter(cast(^ono.Ws(S))ws)
}

// space_hook_make_live makes the zero typed live value of a new space.
@(private)
space_hook_make_live :: proc($S: typeid, $G: typeid, data: rawptr, alloc: mem.Allocator) -> rawptr {
	route := cast(^Space_Route(S, G))data
	live, err := new(Live_Space(S, G), alloc)
	if err != nil || live == nil {
		return nil
	}
	live.app = route.state_ptr
	return rawptr(live)
}

// space_hook_free_live frees the typed live value of a dead space.
@(private)
space_hook_free_live :: proc($S: typeid, $G: typeid, live: rawptr, alloc: mem.Allocator) {
	free(cast(^Live_Space(S, G))live, alloc)
}

// space_hook_start runs the start callback, nil meaning everybody is welcome.
@(private)
space_hook_start :: proc($S: typeid, $G: typeid, live: rawptr) -> bool {
	lv := cast(^Live_Space(S, G))live
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	if route.start == nil {
		return true
	}
	return route.start(lv)
}

// space_hook_open runs the open callback of one joining member.
@(private)
space_hook_open :: proc($S: typeid, $G: typeid, live: rawptr, member: rawptr) -> bool {
	lv := cast(^Live_Space(S, G))live
	mw := cast(^Space_Member(S, G))member
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	space_sync_member(mw)
	if route.open == nil {
		return true
	}
	return route.open(lv, mw)
}

// space_hook_close runs the close callback of one leaving member.
@(private)
space_hook_close :: proc($S: typeid, $G: typeid, live: rawptr, member: rawptr) {
	lv := cast(^Live_Space(S, G))live
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	mw := cast(^Space_Member(S, G))member
	space_sync_member(mw)
	if route.close != nil {
		route.close(lv, mw)
	}
}

// space_hook_tick runs the tick callback of one space.
@(private)
space_hook_tick :: proc($S: typeid, $G: typeid, live: rawptr, dt: time.Duration) {
	lv := cast(^Live_Space(S, G))live
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	if route.tick != nil {
		route.tick(lv, dt)
	}
}

// space_hook_stop runs the stop callback, the last call of a space.
@(private)
space_hook_stop :: proc($S: typeid, $G: typeid, live: rawptr) {
	lv := cast(^Live_Space(S, G))live
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	if route.stop != nil {
		route.stop(lv)
	}
}

// space_hook_make_member makes the one-block member record with its typed extras.
@(private)
space_hook_make_member :: proc($S: typeid, $G: typeid, data: rawptr, alloc: mem.Allocator) -> rawptr {
	_ = data
	block, berr := mem.alloc_bytes(size_of(Space_Member(S, G)), align_of(Space_Member(S, G)), alloc)
	if berr != nil || len(block) == 0 {
		return nil
	}
	return raw_data(block)
}

// space_hook_destroy_member frees the typed extras of a member; the core frees the block.
@(private)
space_hook_destroy_member :: proc($S: typeid, $G: typeid, data: rawptr, member: rawptr, alloc: mem.Allocator) {
	_ = data
	mw := cast(^Space_Member(S, G))member
	if mw.bucket != nil {
		free(mw.bucket, alloc)
	}
	if mw.user_data != nil {
		free(mw.user_data, alloc)
	}
}

// space_hook_admit applies the incoming limit of the route to one message.
@(private)
space_hook_admit :: proc($S: typeid, $G: typeid, data: rawptr, member: rawptr, nbytes: int) -> ono.Ws_Space_Admit {
	route := cast(^Space_Route(S, G))data
	mw := cast(^Space_Member(S, G))member
	if route.limit.messages_per_second <= 0 && route.limit.bytes_per_second <= 0 {
		return .Ok
	}
	if mw.bucket == nil {
		bucket, berr := new(Bucket, mw.allocator)
		if berr != nil || bucket == nil {
			return .Drop
		}
		bucket_init(bucket, route.limit)
		mw.bucket = bucket
	}
	if bucket_allow(mw.bucket, route.limit, nbytes) {
		return .Ok
	}
	switch route.limit.action {
	case .Close:
		return .Close
	case .Drop:
		return .Drop
	}
	return .Drop
}

// space_hook_message dispatches one message of a member to its typed handlers.
@(private)
space_hook_message :: proc($S: typeid, $G: typeid, live: rawptr, member: rawptr, kind: ono.Ws_Kind, data: []u8, alloc: mem.Allocator) {
	lv := cast(^Live_Space(S, G))live
	mw := cast(^Space_Member(S, G))member
	route := cast(^Space_Route(S, G))lv.core.route.data
	space_sync_live(lv)
	space_sync_member(mw)
	if kind != .Text {
		if route.bytes != nil {
			route.bytes(lv, mw, data)
		} else {
			space_send_error_to_member(mw, alloc, "bad_json", "text messages must be JSON")
		}
		return
	}
	space_message_text(route, lv, mw, data, alloc)
}

// space_hook_call runs one space_call callback with its live value or nil.
@(private)
space_hook_call :: proc($S: typeid, $G: typeid, live: rawptr, run: rawptr, data: rawptr) {
	lv := cast(^Live_Space(S, G))live
	if lv != nil {
		space_sync_live(lv)
	}
	fn := cast(proc(sp: ^Live_Space(S, G), data: rawptr))run
	fn(lv, data)
}

// space_message_text parses one envelope and calls one on handler, or reports the failure.
@(private)
space_message_text :: proc(route: ^Space_Route($S, $G), lv: ^Live_Space(S, G), mw: ^Space_Member(S, G), data: []u8, alloc: mem.Allocator) {
	key_scratch: [dynamic]u8
	value_scratch: [dynamic]u8
	key_scratch.allocator = alloc
	value_scratch.allocator = alloc
	env := parse_envelope(route.table, route.max_name_len, data, &key_scratch, &value_scratch)
	if env.problem == .Bad_Json {
		if env.id_present && env.id_valid {
			space_send_error_answer_to_member(mw, alloc, env.id, "bad_json", "invalid JSON")
		} else {
			space_send_error_to_member(mw, alloc, "bad_json", "invalid JSON")
		}
		return
	}
	if env.problem == .Bad_Envelope {
		if env.id_present && env.id_valid {
			space_send_error_answer_to_member(mw, alloc, env.id, "bad_envelope", "message must be one object with id, event and data")
		} else {
			space_send_error_to_member(mw, alloc, "bad_envelope", "message must be one object with id, event and data")
		}
		return
	}
	if env.id_present && !env.id_valid {
		space_send_error_to_member(mw, alloc, "invalid_id", "id must be an integer up to 2^53 or a string up to 64 bytes")
		return
	}
	if !env.event_ok {
		if env.id_present && env.id_valid {
			space_send_error_answer_to_member(mw, alloc, env.id, "bad_envelope", "event must be a non-empty string")
		} else {
			space_send_error_to_member(mw, alloc, "bad_envelope", "event must be a non-empty string")
		}
		return
	}
	if env.event_index < 0 {
		if env.id_present && env.id_valid {
			space_send_error_answer_to_member(mw, alloc, env.id, "unknown_event", "unknown event")
		} else {
			space_send_error_to_member(mw, alloc, "unknown_event", "unknown event")
		}
		return
	}
	if env.id_present {
		space_send_error_answer_to_member(mw, alloc, env.id, "not_a_question", "space events do not answer questions")
		return
	}
	if !env.data_present {
		space_send_error_to_member(mw, alloc, "bad_data", "data is required")
		return
	}
	entry := &route.entries[env.event_index]
	ctx := Space_Call_Ctx{live = rawptr(lv), member = rawptr(mw), fn = entry.fn, raw = env.data_raw, alloc = alloc}
	entry.call(&ctx)
	if ctx.fail == .Decode {
		space_send_error_to_member(mw, alloc, "bad_data", "data has the wrong type or shape")
	}
}
