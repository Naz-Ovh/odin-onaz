package realtime

import "core:mem"
import "core:time"
import njson "onaz:encoding/njson"
import "onaz:ono"

// Live_Space is one running space as its callbacks see it. state is zero before start fills it.
// Memory: sp and the members in it are valid only inside a callback; keep neither after it returns.
// Thread: owner loop. Use: sp.state and sp.members in a callback, never after it.
Live_Space :: struct($S: typeid, $G: typeid) {
	core:    ^ono.Ws_Space,
	app:     ^S, // The state of the app this space belongs to.
	state:   G,
	members: []^Space_Member(S, G), // Synced before every callback; never changes during one.
}

// Space_Member is one member of a space as its callbacks see it, in one block with its core.
// Memory: valid only inside the callback that got it. Copy m.id, a value, to keep it.
// Thread: owner loop. Use: for m in sp.members { realtime.space_send(sp, m, "moved", v) }
Space_Member :: struct($S: typeid, $G: typeid) {
	using core: ono.Ws_Space_Member,
	id:        u64,
	bucket:    ^Bucket,
	user_data: rawptr,
	user_type: typeid,
}

// Space_Member_Prefix lays out Space_Member without its type parameters, for data().
@(private)
Space_Member_Prefix :: struct {
	using core: ono.Ws_Space_Member,
	id:        u64,
	bucket:    ^Bucket,
	user_data: rawptr,
	user_type: typeid,
}

// Space configures one space route. A zero field takes the default in its trailing comment.
// Fails: a wrong setting is noted in ono.app_error; the server then does not start.
// One of on, bytes or tick is needed.
// Thread: call before start, like every route registration.
Space :: struct($S: typeid, $G: typeid) {
	enter:                proc(ws: ^ono.Ws(S)) -> bool, // Member loop, before the join. nil = everybody. false closes with 1008.
	start:                proc(sp: ^Live_Space(S, G)) -> bool, // First member, zero state. nil = true. false closes with 1013.
	open:                 proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G)) -> bool, // One joining member. nil = true. false closes with 1008.
	on:                   []Space_Handler(S, G), // Typed handlers from space_on.
	bytes:                proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G), data: []u8), // Binary messages. nil = a bad_json error event.
	close:                proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G)), // Once for a member that joined and leaves.
	tick:                 proc(sp: ^Live_Space(S, G), dt: time.Duration), // Every tick_ms while the space has members.
	stop:                 proc(sp: ^Live_Space(S, G)), // Last call of a started space.
	tick_ms:              int, // Tick rate in milliseconds. 0 = 50.
	idle_seconds:         int, // Seconds an empty space keeps its state. 0 = 30.
	max_spaces:           int, // Spaces alive at once for this route. 0 = 10,000.
	max_members:          int, // Members of one space. 0 = 1000.
	slow:                 Slow, // .Close (0) by default. .Newest is a startup error. A send with skippable = true ignores this.
	limit:                Limit, // Incoming token bucket per connection. Zero = no limit.
	max_user_connections: int, // Open connections of one user. 0 is no limit.
}

// Space_Handler is one typed event handler of a space route, made by space_on.
// Memory: space copies its name at registration. Use: on = {realtime.space_on("move", on_move)}
Space_Handler :: struct($S: typeid, $G: typeid) {
	name: string,
	fn:   rawptr,
	call: proc(c: ^Space_Call_Ctx),
}

// Space_Call_Ctx carries one message to a space handler trampoline. It is internal.
@(private)
Space_Call_Ctx :: struct {
	live:   rawptr,
	member: rawptr,
	fn:     rawptr,
	raw:    []u8,
	alloc:  mem.Allocator,
	fail:   Call_Fail,
}

// space_on makes one fire-and-forget event handler of a space.
// Fails: data of the wrong shape is not passed to the handler; the member gets a bad_data error event.
// Memory: name is copied at space(). The decoded value lives only in the handler call. Thread: make it in Space.on, before start.
// Use: on = {realtime.space_on("move", on_move)}
space_on :: proc(name: string, handler: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), v: $T)) -> Space_Handler(S, G) {
	h: Space_Handler(S, G)
	h.name = name
	h.fn = rawptr(handler)
	h.call = proc(c: ^Space_Call_Ctx) {
		v: T
		if njson.unmarshal_any(c.raw, any{&v, typeid_of(T)}, njson.UNMARSHAL_DEFAULT, c.alloc).kind != .None {
			c.fail = .Decode
			return
		}
		fn := cast(proc(sp: ^Live_Space(S, G), m: ^Space_Member(S, G), v: T))c.fn
		fn(cast(^Live_Space(S, G))c.live, cast(^Space_Member(S, G))c.member, v)
	}
	return h
}

// space registers one space route on app at pattern, like events with space state.
// Fails: a wrong pattern or setting is noted in ono.app_error; the server then does not start.
// Thread: call before start. Use: realtime.space(&app, "/game/:id", cfg, ono.Ws_Options{max_waiting = 4 * 1024 * 1024})
space :: proc(
	a: ^ono.App($S),
	pattern: string,
	cfg: Space(S, $G),
	opts := ono.Ws_Options{},
	mws: ..ono.Middleware(S),
) {
	route, problem := space_route_prepare(a, pattern, cfg)
	if len(problem) > 0 {
		ono.app_error_note(a, "realtime space", pattern, problem)
		return
	}
	if route == nil {
		ono.app_error_note(a, "realtime space", pattern, "out of memory")
		return
	}
	rule := ono.Ws_Space_Rule{
		data           = rawptr(route),
		enter          = proc(ws: rawptr, data: rawptr) -> bool {
			return space_hook_enter(S, G, ws, data)
		},
		make_live      = proc(data: rawptr, alloc: mem.Allocator) -> rawptr {
			return space_hook_make_live(S, G, data, alloc)
		},
		free_live      = proc(live: rawptr, alloc: mem.Allocator) {
			space_hook_free_live(S, G, live, alloc)
		},
		start          = proc(live: rawptr) -> bool {
			return space_hook_start(S, G, live)
		},
		open           = proc(live: rawptr, member: rawptr) -> bool {
			return space_hook_open(S, G, live, member)
		},
		close          = proc(live: rawptr, member: rawptr) {
			space_hook_close(S, G, live, member)
		},
		tick           = proc(live: rawptr, dt: time.Duration) {
			space_hook_tick(S, G, live, dt)
		},
		stop           = proc(live: rawptr) {
			space_hook_stop(S, G, live)
		},
		make_member    = proc(data: rawptr, alloc: mem.Allocator) -> rawptr {
			return space_hook_make_member(S, G, data, alloc)
		},
		destroy_member = proc(data: rawptr, member: rawptr, alloc: mem.Allocator) {
			space_hook_destroy_member(S, G, data, member, alloc)
		},
		admit          = proc(data: rawptr, member: rawptr, nbytes: int) -> ono.Ws_Space_Admit {
			return space_hook_admit(S, G, data, member, nbytes)
		},
		message        = proc(live: rawptr, member: rawptr, kind: ono.Ws_Kind, data: []u8, alloc: mem.Allocator) {
			space_hook_message(S, G, live, member, kind, data, alloc)
		},
		call_run       = proc(live: rawptr, run: rawptr, data: rawptr) {
			space_hook_call(S, G, live, run, data)
		},
		tick_ms        = cfg.tick_ms,
		idle_seconds   = cfg.idle_seconds,
		max_spaces     = cfg.max_spaces,
		max_members    = cfg.max_members,
		slow           = ono.Ws_Space_Slow(cfg.slow),
		max_user_conns = cfg.max_user_connections,
	}
	problem2 := ono.ws_space_register(a, pattern, rule, opts, mws)
	if len(problem2) > 0 {
		ono.app_error_note(a, "realtime space", pattern, problem2)
	}
}

// space_param returns the decoded path parameter of the space that made sp.
// Fails: ("", false) when the space has no such parameter.
// Memory: owned by the space; valid while it lives. Copy it in a callback to keep it.
// Thread: owner loop, in a callback. Use: id, ok := realtime.space_param(sp, "id")
space_param :: proc(sp: ^Live_Space($S, $G), name: string) -> (string, bool) {
	return ono.ws_space_param(sp.core, name)
}

// member_data returns the own data of one member, zero at first use.
// Fails: nil for a second type on the same member, or out of memory.
// Memory: owned by the member; freed with the member.
// Thread: owner loop, in a callback. Use: conn := realtime.member_data(m, Conn)
member_data :: proc(m: ^Space_Member($S, $G), $T: typeid) -> ^T {
	if m.user_data != nil {
		if m.user_type != typeid_of(T) {
			return nil
		}
		return cast(^T)m.user_data
	}
	p, err := new(T, m.allocator)
	if err != nil || p == nil {
		return nil
	}
	m.user_data = rawptr(p)
	m.user_type = typeid_of(T)
	return p
}

// space_call queues run for the space at path, on its owner loop. The first argument may
// be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: false without calling run when no such space lives at path, or its queue refuses the job.
// Memory: run is called exactly once after a true return, with sp nil if the space ended first.
// Thread: any thread. Use: if !realtime.space_call(&app, "/game/7", loaded, rawptr(job)) { ... }
space_call :: proc(from: $P, path: string, run: proc(sp: ^Live_Space($S, $G), data: rawptr), data: rawptr) -> bool {
	if from == nil || run == nil {
		return false
	}
	return ono.ws_space_call(from, path, rawptr(run), data)
}
