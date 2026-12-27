package ono

import "core:mem"
import "core:net"
import "core:os"
import "core:time"
import log_core "onaz:ono/middleware/access_log"

// ACCESS_LOG_DEFAULT_FIELDS is what an empty fields bit set means: the common request facts.
ACCESS_LOG_DEFAULT_FIELDS :: Log_Fields{.Time, .Method, .Path, .Status, .Bytes, .Duration, .Address}

// ACCESS_LOG_BUFFER_BYTES is the fixed line buffer of one loop.
@(private)
ACCESS_LOG_BUFFER_BYTES :: 16 * 1024

// Access_Log_Config configures the access log middleware. The zero value logs the default fields
// as text to standard output. only_slow_ms and only_failed keep only matching requests when set;
// when both are set a request is kept when it is slow or failed.
Access_Log_Config :: struct {
	format:       Log_Format,
	fields:       Log_Fields,
	only_slow_ms: int,
	only_failed:  bool,
	output:       proc(lines: []u8),
	skip:         Skip,
}

@(private)
Access_Log_Data :: struct {
	format:       Log_Format,
	fields:       Log_Fields,
	only_slow_ms: int,
	only_failed:  bool,
	output:       proc(lines: []u8),
	skip:         Skip,
	loop_slot:    int,
}

@(private)
Access_Log_State :: struct {
	buffer: log_core.Log_Buffer,
}

@(private)
Access_Log_Req :: struct {
	hook:        Hook_Node,
	start:       time.Tick,
	data:        ^Access_Log_Data,
	address:     net.Address,
	has_address: bool,
}

@(private)
access_log_stdout :: proc(lines: []u8) {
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
access_log_has_fields :: proc(fields: Log_Fields) -> bool {
	for field in Log_Field {
		if field in fields {
			return true
		}
	}
	return false
}

@(private)
access_log_prepare :: proc(cfg: Access_Log_Config, env: ^Prepare_Env) -> Prepared {
	if cfg.format != .Text && cfg.format != .Json {
		return Prepared{problem = "the format must be Text or Json"}
	}
	if cfg.only_slow_ms < 0 {
		return Prepared{problem = "only_slow_ms must not be negative"}
	}
	d, p := prepared_new(env, Access_Log_Data)
	if d == nil {
		return p
	}
	d.format = cfg.format
	d.fields = cfg.fields if access_log_has_fields(cfg.fields) else ACCESS_LOG_DEFAULT_FIELDS
	d.only_slow_ms = cfg.only_slow_ms
	d.only_failed = cfg.only_failed
	d.output = cfg.output if cfg.output != nil else access_log_stdout
	d.skip = cfg.skip
	d.loop_slot = -1
	slot, ok := loop_part_add(env, d, Loop_Part{
		make = access_log_make,
		sweep = access_log_sweep,
		destroy = access_log_destroy,
	})
	if !ok {
		return Prepared{problem = "out of memory"}
	}
	d.loop_slot = slot
	return Prepared{data = d}
}

@(private)
access_log_make :: proc(data: rawptr, allocator: mem.Allocator) -> rawptr {
	d := (^Access_Log_Data)(data)
	state, err := new(Access_Log_State, allocator)
	if err != nil {
		return nil
	}
	if !log_core.log_buffer_init(&state.buffer, ACCESS_LOG_BUFFER_BYTES, d.format, d.fields, d.output, allocator) {
		free(state, allocator)
		return nil
	}
	return state
}

@(private)
access_log_sweep :: proc(data, state: rawptr) {
	_ = data
	s := (^Access_Log_State)(state)
	log_core.log_buffer_flush(&s.buffer)
}

@(private)
access_log_destroy :: proc(data, state: rawptr, allocator: mem.Allocator) {
	_ = data
	s := (^Access_Log_State)(state)
	log_core.log_buffer_destroy(&s.buffer)
	free(s, allocator)
}

@(private)
access_log_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Access_Log_Data)(data)
	if d.skip != nil && d.skip(c) {
		return next(c)
	}
	req, err := new(Access_Log_Req, c.arena)
	if err != nil {
		return next(c)
	}
	req.data = d
	if .Address in d.fields {
		// Asked before the answer is sent: after that the client may be gone, and its address with it.
		req.address, req.has_address = client_address(c)
	}
	req.start = time.tick_now()
	req.hook.finish = access_log_finish
	req.hook.data = req
	hook_link(c, &req.hook)
	return next(c)
}

@(private)
access_log_finish :: proc(r: ^Request, status: u16, body_bytes: int, data: rawptr) {
	req := (^Access_Log_Req)(data)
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
	rec: log_core.Log_Record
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
		rec.request_id = request_id(r)
	}
	if .Route in d.fields {
		rec.route = route_pattern(r)
	}
	state := (^Access_Log_State)(loop_state(r, d.loop_slot))
	if state == nil {
		return
	}
	log_core.log_buffer_add(&state.buffer, &rec)
}
