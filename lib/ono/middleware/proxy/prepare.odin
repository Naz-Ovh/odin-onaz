package proxy

import "core:mem"
import "onaz:net/http/upstream"
import "onaz:net/loop"

// Loop_State is the state one loop owns: the upstream client and its allocator.
Loop_State :: struct {
	client:    upstream.Client,
	allocator: mem.Allocator,
}

// prepare checks the settings, copies them into app memory and registers the loop state.
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	if len(cfg.targets) == 0 {
		return Prepared{problem = "it needs at least one target"}
	}
	if !prefix_valid(cfg.strip_prefix) {
		return Prepared{problem = "strip_prefix must be an absolute path without a query or dot segments"}
	}
	if !prefix_valid(cfg.add_prefix) {
		return Prepared{problem = "add_prefix must be an absolute path without a query or dot segments"}
	}
	targets, tok := clone_texts(cfg.targets, env.allocator)
	if !tok {
		return Prepared{problem = "out of memory"}
	}
	if problem := target_problem(upstream.validate_targets(targets, env.app_allocator)); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	strip, sok := clone_text(cfg.strip_prefix, env.allocator)
	add, aok := clone_text(cfg.add_prefix, env.allocator)
	if !sok || !aok {
		return Prepared{problem = "out of memory"}
	}
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	d.targets, d.strip_prefix, d.add_prefix = targets, strip, add
	d.strip_len, d.add_len = len(strip), len(add)
	d.strip_ends_slash = d.strip_len > 0 && strip[d.strip_len - 1] == '/'
	d.add_ends_slash = d.add_len > 0 && add[d.add_len - 1] == '/'
	d.add_depth = prefix_depth(add)
	switch cfg.host {
	case "":
		d.host_mode = .Target
	case "keep":
		d.host_mode = .Keep
	case:
		if !host_works(cfg.host) {
			return Prepared{problem = "the host setting has a character that is not allowed"}
		}
		host, hok := clone_text(cfg.host, env.allocator)
		if !hok {
			return Prepared{problem = "out of memory"}
		}
		d.host_mode, d.host = .Fixed, host
	}
	d.connect_timeout_ms = cfg.connect_timeout_ms
	d.answer_timeout_ms = answer_ms(cfg.answer_timeout_seconds)
	d.max_idle = cfg.max_idle
	d.max_connections = cfg.max_connections
	d.on_request = cfg.on_request
	d.on_response = cfg.on_response
	d.skip = cfg.skip
	d.loop_slot = -1
	slot, lok := loop_part_add(env, d, Loop_Part{
		make = loop_make,
		start = loop_start,
		drain = loop_drain,
		destroy = loop_destroy,
	})
	if !lok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

// target_problem turns an upstream target error into a clear startup message.
target_problem :: proc(err: upstream.Error) -> string {
	switch err {
	case .None:
		return ""
	case .Unsupported_Scheme:
		return "https targets are not supported yet: the loop has no TLS client"
	case .Resolve_Failed:
		return "a target name has no address"
	case .Out_Of_Memory:
		return "out of memory"
	case .Invalid:
		return "it needs one to 65535 targets"
	case .Bad_Target:
		return "a target looks like http://127.0.0.1:3000, http://[::1]:80 or unix:/path"
	case .Connect_Failed, .Connect_Timeout, .Answer_Timeout, .Closed, .Bad_Answer,
	     .Too_Many_Connections, .Aborted, .Too_Large:
	}
	return "a target is not valid"
}

// host_works checks the fixed Host header value from the settings.
host_works :: proc(host: string) -> bool {
	if len(host) == 0 {
		return false
	}
	for ch in transmute([]u8)host {
		if ch <= 0x20 || ch == 0x7f {
			return false
		}
	}
	return true
}

// answer_ms turns answer_timeout_seconds into upstream milliseconds; negative turns it off.
answer_ms :: proc(seconds: int) -> int {
	if seconds < 0 {
		return -1
	}
	if seconds == 0 {
		return 0
	}
	if seconds > max(int) / 1000 {
		return max(int)
	}
	return seconds * 1000
}

// loop_make makes the proxy state of one loop.
loop_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	_ = data
	state, err := new(Loop_State, allocator)
	if err != nil {
		return nil
	}
	state.allocator = allocator
	return rawptr(state)
}

// loop_start opens the upstream client of one loop at startup, once for all requests.
loop_start :: proc(data: rawptr, state: rawptr, lp: ^loop.Loop) -> loop.Error {
	d := (^Data)(data)
	pl := (^Loop_State)(state)
	opts := upstream.Options{
		connect_timeout_ms = d.connect_timeout_ms,
		answer_timeout_ms  = d.answer_timeout_ms,
		max_idle           = d.max_idle,
		max_connections    = d.max_connections,
	}
	err := upstream.client_init(&pl.client, lp, d.targets, opts, pl.allocator)
	switch err {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Allocation
	case .Invalid, .Bad_Target, .Unsupported_Scheme, .Resolve_Failed, .Connect_Failed,
	     .Connect_Timeout, .Answer_Timeout, .Closed, .Bad_Answer, .Too_Many_Connections,
	     .Aborted, .Too_Large:
		return .Invalid
	}
	return .Invalid
}

// loop_destroy ends the client and its connections while the loop is still alive.
loop_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	pl := (^Loop_State)(state)
	if pl == nil {
		return
	}
	upstream.client_destroy(&pl.client)
	free(pl, allocator)
}

// loop_drain closes idle target connections so a shutdown can end the loop.
loop_drain :: proc(data, state: rawptr) {
	_ = data
	pl := (^Loop_State)(state)
	if pl != nil {
		upstream.client_close_idle(&pl.client)
	}
}
