package ono

import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"
import metrics_core "onaz:ono/middleware/metrics"

// METRICS_DEFAULT_PATH is where the metrics middleware answers when path is empty.
METRICS_DEFAULT_PATH :: "/metrics"

// METRICS_DEFAULT_BUCKETS is the usual Prometheus latency ladder.
METRICS_DEFAULT_BUCKETS :: [?]f64{
	0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10,
}

// Metrics_Config configures the Prometheus metrics middleware. The zero value serves /metrics to
// loopback and Unix socket peers. allow lists addresses or networks (and `unix`); when it is empty
// only 127.0.0.0/8, ::1 and Unix sockets may read.
Metrics_Config :: struct {
	path:        string,
	name_prefix: string,
	buckets:     []f64,
	allow:       []string,
	skip:        Skip,
}

@(private)
Metrics_Data :: struct {
	path:         string,
	allow:        []Trusted_Range,
	unix_allowed: bool,
	skip:         Skip,
	loop_slot:    int,
	name_prefix:  string,
	buckets:      []f64,
	table:        metrics_core.Table, // Made by metrics_label at startup.
}

@(private)
Metrics_Loop_State :: struct {
	table: ^metrics_core.Table,
	shard: ^metrics_core.Shard,
}

@(private)
Metrics_Req :: struct {
	hook:  Hook_Node,
	start: time.Tick,
	state: ^Metrics_Loop_State,
}

@(private)
metrics_path_valid :: proc(path: string) -> bool {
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

@(private)
metrics_prepare :: proc(cfg: Metrics_Config, env: ^Prepare_Env) -> Prepared {
	path := cfg.path if len(cfg.path) > 0 else METRICS_DEFAULT_PATH
	if !metrics_path_valid(path) {
		return Prepared{problem = "the metrics path must be an absolute path"}
	}
	d, p := prepared_new(env, Metrics_Data)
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
		local_buckets := METRICS_DEFAULT_BUCKETS
		buckets = local_buckets[:]
	}
	if problem := metrics_core.validate(1, buckets, cfg.name_prefix); len(problem) > 0 {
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
		make = metrics_make,
		destroy = metrics_destroy_state,
		label = metrics_label,
	})
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

// metrics_label makes the table when the routes are known. A second server of a running app shares it;
// when the last server has stopped, the next start begins at zero.
@(private)
metrics_label :: proc(data: rawptr, patterns: []string, allocator: mem.Allocator) -> (problem: string) {
	d := (^Metrics_Data)(data)
	return metrics_core.table_init(&d.table, patterns, d.buckets, d.name_prefix, allocator)
}

@(private)
metrics_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	d := (^Metrics_Data)(data)
	state, err := new(Metrics_Loop_State, allocator)
	if err != nil {
		return nil
	}
	shard := metrics_core.open_shard(&d.table, allocator)
	if shard == nil {
		free(state, allocator)
		return nil
	}
	state.table = &d.table
	state.shard = shard
	return state
}

@(private)
metrics_destroy_state :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	s := (^Metrics_Loop_State)(state)
	metrics_core.close_shard(s.table, s.shard, allocator)
	free(s, allocator)
}

@(private)
metrics_address_allowed :: proc(d: ^Metrics_Data, r: ^Request) -> bool {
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
metrics_serve :: proc(c: ^Ctx($S), d: ^Metrics_Data) -> Res {
	if d.table.req_cap <= 0 {
		return Http_Error{status = 500, message = "metrics not ready"}
	}
	out := make([dynamic]u8, 0, 4096, c.arena)
	if !metrics_core.write(&d.table, &out) {
		return Http_Error{status = 500, message = "metrics write failed"}
	}
	return bytes(200, "text/plain; version=0.0.4; charset=utf-8", out[:])
}

@(private)
metrics_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Metrics_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	if c.method == "GET" && c.path == d.path {
		if !metrics_address_allowed(d, c) {
			return text(403, "Forbidden\n")
		}
		return metrics_serve(c, d)
	}
	state := (^Metrics_Loop_State)(loop_state(c, d.loop_slot))
	if state == nil {
		return next(c)
	}
	req, err := new(Metrics_Req, c.arena)
	if err != nil {
		return next(c)
	}
	req.state = state
	req.start = time.tick_now()
	req.hook.finish = metrics_finish
	req.hook.data = req
	hook_link(c, &req.hook)
	metrics_core.begin_shard(state.shard)
	return next(c)
}

@(private)
metrics_finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	req := (^Metrics_Req)(data)
	state := req.state
	duration := time.duration_nanoseconds(time.tick_since(req.start))
	if duration < 0 {
		duration = 0
	}
	route := -1
	if r._pattern != nil {
		route = r._pattern.series
	}
	metrics_core.end_shard(state.table, state.shard, route, r.method, status, duration, i64(body_bytes))
}
