package ono

import "core:mem"
import "core:strconv"
import "onaz:net/loop"

// TIMING_METRIC_BYTES is the longest name that Server-Timing may carry here.
@(private)
TIMING_METRIC_BYTES :: 32

// Timing_Config configures the timing middleware. The zero value sends both headers:
// `X-Response-Time-Us` (microseconds) and `Server-Timing: total;dur=<milliseconds>`.
// The time covers the rest of the chain, the handler, and the error handler.
Timing_Config :: struct {
	skip:             Skip,
	no_response_time: bool, // Do not send X-Response-Time-Us.
	no_server_timing: bool, // Do not send Server-Timing.
	metric:           string, // The name in Server-Timing; "total" when empty.
}

// timing is the timing middleware with both headers on, as it was before Timing_Config.
timing :: Timing_Config{}

// Timing_Data is the prepared state of the timing middleware.
@(private)
Timing_Data :: struct {
	skip:        Skip,
	response:    bool,
	server:      bool,
	metric_head: string, // "total;dur="
}

// Timing_Req is what one request keeps: the hook, the start and the room for the two header values.
// One arena block holds all of it.
@(private)
Timing_Req :: struct {
	hook:  Hook_Node,
	start: i64, // loop.now_ns at the start.
	data:  ^Timing_Data,
	lines: [TIMING_LINES_BYTES]u8, // Both header lines, as they go out.
}

// TIMING_LINES_BYTES holds "X-Response-Time-Us: <20 digits>\r\n" and "Server-Timing: <metric>;dur=<digits>.ddd\r\n".
@(private)
TIMING_LINES_BYTES :: 160

// timing_prepare checks the settings and builds the start of the Server-Timing value.
@(private)
timing_prepare :: proc(cfg: Timing_Config, env: ^Prepare_Env) -> Prepared {
	d, p := prepared_new(env, Timing_Data)
	if d == nil {
		return p
	}
	metric := cfg.metric if len(cfg.metric) > 0 else "total"
	if len(metric) > TIMING_METRIC_BYTES {
		return Prepared{problem = "the Server-Timing name is too long"}
	}
	for ch in transmute([]u8)metric {
		if !header_token_char(ch) {
			return Prepared{problem = "the Server-Timing name has a character that is not allowed"}
		}
	}
	head, err := make([]u8, len(metric) + len(";dur="), env.allocator)
	if err != nil {
		return Prepared{problem = "out of memory"}
	}
	copy(head, metric)
	copy(head[len(metric):], ";dur=")
	d.skip, d.response, d.server = cfg.skip, !cfg.no_response_time, !cfg.no_server_timing
	d.metric_head = string(head)
	return Prepared{data = d}
}

// timing_run takes the start time and leaves the rest to timing_answer, which sees the final answer.
@(private)
timing_run :: proc(c: ^Ctx($S), data: rawptr) -> Res {
	d := (^Timing_Data)(data)
	if (d.skip != nil && d.skip(c)) || (!d.response && !d.server) {
		return next(c)
	}
	// Not zeroed: only the fields set here are read. The two buffers are written before they are read.
	raw, err := mem.alloc_bytes_non_zeroed(size_of(Timing_Req), align_of(Timing_Req), c.arena)
	if err != nil {
		return next(c)
	}
	t := (^Timing_Req)(raw_data(raw))
	t.data = d
	t.hook.answer, t.hook.finish, t.hook.data = timing_answer, nil, t
	t.start = loop.now_ns()
	hook_link(c, &t.hook)
	return next(c)
}

// timing_answer sets the timing headers with the time since the start.
@(private)
timing_answer :: proc(r: ^Request, res: ^Res, data: rawptr) {
	_ = res
	t := (^Timing_Req)(data)
	micros := max((loop.now_ns() - t.start) / 1000, 0)
	d := t.data
	// Both lines are built in one buffer. Their bytes are fixed text and digits, so nothing needs a check.
	buf := t.lines[:]
	n := 0
	resp_value, timed_value: string
	if d.response {
		n += copy(buf[n:], "X-Response-Time-Us: ")
		start := n
		n += len(strconv.write_int(buf[n:], micros, 10))
		resp_value = string(buf[start:n])
		n += copy(buf[n:], "\r\n")
	}
	if d.server {
		n += copy(buf[n:], "Server-Timing: ")
		start := n
		n += copy(buf[n:], d.metric_head)
		n += len(strconv.write_int(buf[n:], micros / 1000, 10))
		frac := micros % 1000
		buf[n], buf[n + 1], buf[n + 2], buf[n + 3] = '.', u8('0' + frac / 100), u8('0' + frac / 10 % 10), u8('0' + frac % 10)
		n += 4
		timed_value = string(buf[start:n])
		n += copy(buf[n:], "\r\n")
	}
	if has_resp_header(r, "X-Response-Time-Us") || has_resp_header(r, "Server-Timing") {
		// A handler set one of them: each goes in by name and replaces it.
		if d.response {
			_ = header(r, "X-Response-Time-Us", resp_value)
		}
		if d.server {
			_ = header(r, "Server-Timing", timed_value)
		}
		return
	}
	// Usual case: one entry that holds both lines, copied to the engine as one piece.
	if d.response {
		_ = resp_header_append(r, Resp_Header{name = "X-Response-Time-Us", value = resp_value, line = string(buf[:n])})
	} else {
		_ = resp_header_append(r, Resp_Header{name = "Server-Timing", value = timed_value, line = string(buf[:n])})
	}
}

// timing_with applies explicit timing settings. It prepares them for this one request.
timing_with :: proc(c: ^Ctx($S), cfg: Timing_Config) -> Res {
	if c == nil {
		return nil
	}
	options: App_Options
	env := Prepare_Env{allocator = c.arena, options = &options}
	p := timing_prepare(cfg, &env)
	if len(p.problem) > 0 {
		return Http_Error{status = 500, message = "invalid timing settings"}
	}
	return timing_run(c, p.data)
}
