package access_log


import "core:mem"
import "core:net"
import "core:os"
import "core:time"

// DEFAULT_FIELDS is what an empty fields bit set means: the common request facts.
DEFAULT_FIELDS :: Fields{.Time, .Method, .Path, .Status, .Bytes, .Duration, .Address}

// BUFFER_BYTES is the fixed line buffer of one loop.
@(private)
BUFFER_BYTES :: 16 * 1024

// Config configures the access log middleware. The zero value logs the default fields
// as text to standard output. only_slow_ms and only_failed keep only matching requests when set;
// when both are set a request is kept when it is slow or failed.

@(private)
Data :: struct {
	format:       Format,
	fields:       Fields,
	only_slow_ms: int,
	only_failed:  bool,
	output:       proc(lines: []u8),
	skip:         Skip,
	loop_slot:    int,
}

@(private)
State :: struct {
	buffer: Buffer,
}

@(private)
Req :: struct {
	hook:        Hook_Node,
	start:       time.Tick,
	data:        ^Data,
	address:     net.Address,
	has_address: bool,
}

@(private)
stdout :: proc(lines: []u8) {
	rest := lines
	for len(rest) > 0 {
		n, err := os.write(os.stdout, rest)
		if err != nil || n <= 0 {
			return
		}
		rest = rest[n:]
	}
}

@(private)
has_fields :: proc(fields: Fields) -> bool {
	for field in Field {
		if field in fields {
			return true
		}
	}
	return false
}

// Internal: prepares Access_Log: checks format and limits, fills defaults, registers the per-loop buffer.
prepare :: proc(cfg: Config, env: ^Prepare_Env) -> Prepared {
	if cfg.format != .Text && cfg.format != .Json {
		return Prepared{problem = "the format must be Text or Json"}
	}
	if cfg.only_slow_ms < 0 {
		return Prepared{problem = "only_slow_ms must not be negative"}
	}
	d, p := prepared_new(env, Data)
	if d == nil {
		return p
	}
	d.format = cfg.format
	d.fields = cfg.fields if has_fields(cfg.fields) else DEFAULT_FIELDS
	d.only_slow_ms = cfg.only_slow_ms
	d.only_failed = cfg.only_failed
	d.output = cfg.output if cfg.output != nil else stdout
	d.skip = cfg.skip
	d.loop_slot = -1
	slot, ok := loop_part_add(env, d, Loop_Part{
		make = make_loop,
		sweep = sweep,
		destroy = destroy,
	})
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

@(private)
make_loop :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	d := (^Data)(data)
	state, err := new(State, allocator)
	if err != nil {
		return nil
	}
	if !buffer_init(&state.buffer, BUFFER_BYTES, d.format, d.fields, d.output, allocator) {
		free(state, allocator)
		return nil
	}
	return state
}

@(private)
sweep :: proc(data, state: rawptr) {
	_ = data
	s := (^State)(state)
	buffer_flush(&s.buffer)
}

@(private)
destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	s := (^State)(state)
	buffer_destroy(&s.buffer)
	free(s, allocator)
}

// Internal: the chain step of Access_Log. It times the request and logs it in a finish hook.
run :: #force_inline proc(c: ^$C, data: rawptr, $next: proc(c: ^C) -> Res) -> Res {
	d := (^Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	req, err := new(Req, c.arena)
	if err != nil {
		return next(c)
	}
	req.data = d
	if .Address in d.fields {
		// Asked before the answer is sent: after that the client may be gone, and its address with it.
		req.address, req.has_address = client_address(c)
	}
	req.start = time.tick_now()
	req.hook.finish = finish
	req.hook.data = req
	hook_link(c, &req.hook)
	return next(c)
}

@(private)
finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	req := (^Req)(data)
	d := req.data
	duration := time.duration_nanoseconds(time.tick_since(req.start))
	if duration < 0 {
		duration = 0
	}
	failed := status >= 400
	slow := d.only_slow_ms > 0 && duration >= i64(d.only_slow_ms) * 1_000_000
	if d.only_failed || d.only_slow_ms > 0 {
		if !((d.only_failed && failed) || slow) {
			return
		}
	}
	rec: Record
	rec.status = status
	rec.body_bytes = i64(body_bytes)
	rec.duration_ns = duration
	rec.method = r.method
	rec.path = full_path(r)
	rec.query = r.query
	if .Time in d.fields {
		rec.time_unix_ns = time.time_to_unix_nano(time.now())
	}
	if req.has_address {
		rec.address = net.address_to_string(req.address, r.arena)
	}
	if .User_Agent in d.fields {
		rec.user_agent = req_header(r, "User-Agent")
	}
	if .Referer in d.fields {
		rec.referer = req_header(r, "Referer")
	}
	if .Request_Id in d.fields {
		rec.request_id = r._request_id
	}
	if .Route in d.fields {
		rec.route = route_pattern(r)
	}
	state := (^State)(loop_state(r, d.loop_slot))
	if state == nil {
		return
	}
	buffer_add(&state.buffer, &rec)
}
