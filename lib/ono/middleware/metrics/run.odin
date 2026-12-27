package metrics


import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"

// DEFAULT_PATH is where the metrics middleware answers when path is empty.
DEFAULT_PATH :: "/metrics"

// DEFAULT_BUCKETS is the usual Prometheus latency ladder.
DEFAULT_BUCKETS :: [?]f64{
	0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10,
}

// Config configures the Prometheus metrics middleware. The zero value serves /metrics to
// loopback and Unix socket peers. allow lists addresses or networks (and `unix`); when it is empty
// only 127.0.0.0/8, ::1 and Unix sockets may read.

@(private)
Data :: struct {
	path:         string,
	allow:        []Trusted_Range,
	unix_allowed: bool,
	skip:         Skip,
	loop_slot:    int,
	name_prefix:  string,
	buckets:      []f64,
	table:        Table, // Made by label at startup.
}

@(private)
Loop_State :: struct {
	table: ^Table,
	shard: ^Shard,
}

@(private)
Req :: struct {
	hook:  Hook_Node,
	start: time.Tick,
	state: ^Loop_State,
}

@(private)
path_valid :: proc(path: string) -> bool {
	if len(path) == 0 || path[0] != '/' {
		return false
	}
	for ch in transmute([]u8)path {
		if ch <= ' ' || ch == 0x7f || ch == '?' || ch == '#' {
			return false
		}
	}
	return true
}

// Internal: prepares Metrics: checks path, buckets, prefix and allow list, copies them into app memory.
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	path := cfg.path if len(cfg.path) > 0 else DEFAULT_PATH
	if !path_valid(path) {
		return Prepared{problem = "the metrics path must be an absolute path"}
	}
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	path_copy, perr := make([]u8, len(path), env.allocator)
	if perr != nil {
		return Prepared{problem = "out of memory"}
	}
	copy(path_copy, transmute([]u8)path)
	d.path = string(path_copy)
	buckets := cfg.buckets
	if len(buckets) == 0 {
		local_buckets := DEFAULT_BUCKETS
		buckets = local_buckets[:]
	}
	if problem := validate(1, buckets, cfg.name_prefix); len(problem) > 0 {
		return Prepared{problem = problem}
	}
	prefix, prefix_err := strings.clone(cfg.name_prefix, env.allocator)
	kept_buckets, buckets_err := slice.clone(buckets, env.allocator)
	if prefix_err != nil || buckets_err != nil {
		return Prepared{problem = "out of memory"}
	}
	d.name_prefix, d.buckets = prefix, kept_buckets
	if len(cfg.allow) == 0 {
		r4, _, ok4 := trusted_parse("127.0.0.0/8")
		r6, _, ok6 := trusted_parse("::1/128")
		if !ok4 || !ok6 {
			return Prepared{problem = "loopback allow range is invalid"}
		}
		allow, aerr := make([]Trusted_Range, 2, env.allocator)
		if aerr != nil {
			return Prepared{problem = "out of memory"}
		}
		allow[0] = r4
		allow[1] = r6
		d.allow = allow
		d.unix_allowed = true
	} else {
		list := make([dynamic]Trusted_Range, 0, len(cfg.allow), env.allocator)
		for entry in cfg.allow {
			r, unix, ok := trusted_parse(entry)
			if !ok {
				return Prepared{problem = "allow entries must be addresses, networks or `unix`"}
			}
			if unix {
				d.unix_allowed = true
				continue
			}
			if _, err := append(&list, r); err != nil {
				return Prepared{problem = "out of memory"}
			}
		}
		d.allow = list[:]
	}
	d.skip = cfg.skip
	d.loop_slot = -1
	slot, ok := loop_part_add(env, d, Loop_Part{
		make = make_loop,
		destroy = destroy_state,
		label = label,
	})
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

// label makes the table when the routes are known. A second server of a running app shares it;
// when the last server has stopped, the next start begins at zero.
@(private)
label :: proc(data: rawptr, patterns: []string, allocator: mem.Allocator) -> (problem: string) {
	d := (^Data)(data)
	return table_init(&d.table, patterns, d.buckets, d.name_prefix, allocator)
}

@(private)
make_loop :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	d := (^Data)(data)
	state, err := new(Loop_State, allocator)
	if err != nil {
		return nil
	}
	shard := open_shard(&d.table, allocator)
	if shard == nil {
		free(state, allocator)
		return nil
	}
	state.table = &d.table
	state.shard = shard
	return state
}

@(private)
destroy_state :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	s := (^Loop_State)(state)
	close_shard(s.table, s.shard, allocator)
	free(s, allocator)
}

@(private)
address_allowed :: proc(d: ^Data, r: ^Request) -> bool {
	addr, ok := client_address(r)
	if !ok {
		return d.unix_allowed
	}
	for range in d.allow {
		if range_has(range, addr) {
			return true
		}
	}
	return false
}

@(private)
serve :: proc(c: ^Request, d: ^Data) -> Res {
	if d.table.req_cap <= 0 {
		return Http_Error{status = 500, message = "metrics not ready"}
	}
	out := make([dynamic]u8, 0, 4096, c.arena)
	if !write(&d.table, &out) {
		return Http_Error{status = 500, message = "metrics write failed"}
	}
	return Body{status = 200, content_type = "text/plain; version=0.0.4; charset=utf-8", data = out[:]}
}

// Internal: the chain step of Metrics. It serves the scrape path itself and counts the rest.
run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if c.method == "GET" && c.path == d.path {
		if !address_allowed(d, c) {
			return Body{status = 403, content_type = "text/plain; charset=utf-8", data = transmute([]u8)string("Forbidden\n")}
		}
		return serve(c, d)
	}
	state := (^Loop_State)(loop_state(c, d.loop_slot))
	if state == nil {
		return next(c)
	}
	req, err := new(Req, c.arena)
	if err != nil {
		return next(c)
	}
	req.state = state
	req.start = time.tick_now()
	req.hook.finish = finish
	req.hook.data = req
	hook_link(c, &req.hook)
	begin_shard(state.shard)
	return next(c)
}

@(private)
finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	req := (^Req)(data)
	state := req.state
	duration := time.duration_nanoseconds(time.tick_since(req.start))
	if duration < 0 {
		duration = 0
	}
	route := -1
	if r._pattern != nil {
		route = r._pattern.series
	}
	end_shard(state.table, state.shard, route, r.method, status, duration, i64(body_bytes))
}
