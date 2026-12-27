package main

import "core:fmt"
import "core:strings"
import wc "onaz:net/ws/codec"

// SLOTS is the number of distinct requests per case; one pipelined batch holds all of them.
SLOTS :: 64
PIPELINE_DEPTH :: SLOTS
FIRST_ID :: 1000
LARGE_ITEMS :: 40
RENDER_ITEMS :: 104

HEALTH_BODY :: "ok\n"
TEXT_CONTENT_TYPE :: "text/plain; charset=utf-8"
JSON_CONTENT_TYPE :: "application/json"
HTML_CONTENT_TYPE :: "text/html; charset=utf-8"

// Server_Kind selects the application that the server process builds.
Server_Kind :: enum {
	Text,
	Param_Ready,
	Param_Mounted,
	Mw_Basic,
	Mw_Bearer,
	Mw_Jwt,
	Mw_Session,
	Mw_Session_Memory,
	Json_Encode,
	Json_Decode,
	Json_Valid,
	Cors,
	Csrf,
	Ip_Filter,
	Rate,
	Body_Limit,
	Timing,
	Cors_Timing,
	Ready_Large,
	Zstd,
	Raw_Text,
	Raw_Param_Ready,
	Static_Headers,
	Three_Mw,
	Render_3kb,
	Mw_Language,
	Mw_Request_Id,
	Mw_Access_Log,
	Mw_Metrics,
	Mw_Etag,
	Mw_Secure_Headers,
	Mw_Compress,
	Mw_Cache,
	Mw_Idempotency,
	Late_Inline,
	Blocking,
	Mw_Timeout,
	Ws_Echo,
	Proxy,
	Upload_10mb,
}

// Check names a response header that a case requires beyond the framing.
Check :: enum {
	Cors,
	Timing,
	Zstd,
	Static,
	Language,
	Secure,
	Cache,
}

// Case is one server configuration; every case is measured at depth 1 and PIPELINE_DEPTH.
Case :: struct {
	name:     string,
	kind:     Server_Kind,
	loops:    int,
	// baseline names the raw net/http/server case that does equal work, or "".
	baseline: string,
}

CASES := [?]Case{
	{"raw-text-1loop", .Raw_Text, 1, ""},
	{"text-1loop", .Text, 1, "raw-text-1loop"},
	{"raw-text-4loops", .Raw_Text, 4, ""},
	{"text-4loops", .Text, 4, "raw-text-4loops"},
	{"raw-param-ready", .Raw_Param_Ready, 1, ""},
	{"param-ready", .Param_Ready, 1, "raw-param-ready"},
	{"param-mounted", .Param_Mounted, 1, ""},
	{"mw-basic", .Mw_Basic, 1, "param-ready"},
	{"mw-bearer", .Mw_Bearer, 1, "param-ready"},
	{"mw-jwt", .Mw_Jwt, 1, "param-ready"},
	{"mw-session", .Mw_Session, 1, "param-ready"},
	{"mw-session-memory", .Mw_Session_Memory, 1, "param-ready"},
	{"json-encode-1loop", .Json_Encode, 1, ""},
	{"json-encode-4loops", .Json_Encode, 4, ""},
	{"post-json-decode", .Json_Decode, 1, ""},
	{"post-json-valid", .Json_Valid, 1, "post-json-decode"},
	{"param-ready-cors", .Cors, 1, ""},
	{"mw-body-limit", .Body_Limit, 1, "param-ready"},
	{"mw-csrf", .Csrf, 1, "param-ready"},
	{"mw-ip-filter", .Ip_Filter, 1, "param-ready"},
	{"mw-rate", .Rate, 1, "param-ready"},
	{"param-ready-timing", .Timing, 1, ""},
	{"param-ready-cors-timing", .Cors_Timing, 1, ""},
	{"param-ready-1k", .Ready_Large, 1, ""},
	{"param-ready-1k-zstd", .Zstd, 1, ""},
	{"param-ready-static-headers", .Static_Headers, 1, ""},
	{"param-ready-3mw", .Three_Mw, 1, ""},
	{"render-3kb", .Render_3kb, 1, ""},
	{"mw-language", .Mw_Language, 1, ""},
	{"mw-request-id", .Mw_Request_Id, 1, "param-ready"},
	{"mw-access-log", .Mw_Access_Log, 1, "param-ready"},
	{"mw-metrics", .Mw_Metrics, 1, "param-ready"},
	{"mw-etag", .Mw_Etag, 1, "param-ready"},
	{"mw-secure-headers", .Mw_Secure_Headers, 1, "param-ready"},
	{"mw-compress", .Mw_Compress, 1, "param-ready-1k"},
	{"mw-cache", .Mw_Cache, 1, "param-ready"},
	{"mw-idempotency", .Mw_Idempotency, 1, "param-ready"},
	{"late-inline", .Late_Inline, 1, ""},
	{"blocking", .Blocking, 1, "param-ready"},
	{"mw-timeout", .Mw_Timeout, 1, "param-ready"},
	{"ws-echo", .Ws_Echo, 1, ""},
	{"proxy", .Proxy, 1, "param-ready"},
	{"upload-10mb", .Upload_10mb, 1, ""},
}

// Case_Data holds the exact requests of a case and the answers the client demands.
Case_Data :: struct {
	requests:     [SLOTS]string,
	bodies:       [SLOTS]string,
	batch:        string,
	content_type: string,
	checks:       bit_set[Check],
	kind:         Server_Kind,
	ws_payload:   string,
}

// find_case returns the case with the exact name.
@(require_results)
find_case :: proc(name: string) -> (Case, bool) {
	for c in CASES {
		if c.name == name {
			return c, true
		}
	}
	return {}, false
}

// case_supported reports whether this platform can run the case; extra loops need Linux.
case_supported :: proc(c: Case) -> bool {
	return c.loops == 1 || ODIN_OS == .Linux
}

// ready_body builds the ready-made JSON answer for one slot.
ready_body :: proc(slot: int, allocator := context.allocator) -> string {
	return fmt.aprintf("{{\"id\":\"%d\"}}", FIRST_ID + slot, allocator = allocator)
}

// large_body builds the ready-made JSON answer of about 1 KiB that zstd can shrink.
large_body :: proc(slot: int, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	fmt.sbprintf(&b, "{{\"id\":\"%d\",\"items\":[", FIRST_ID + slot)
	for i in 0 ..< LARGE_ITEMS {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		fmt.sbprintf(&b, "{{\"name\":\"item%02d\",\"qty\":1}}", i)
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b)
}

// render_expected_body builds the page of render-3kb for the client to compare.
render_expected_body :: proc(allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "<!doctype html><html><head><title>Items</title></head><body><h1>Items</h1><ul>")
	for _ in 0 ..< RENDER_ITEMS {
		strings.write_string(&b, "<li>benchmark-item x 12</li>")
	}
	strings.write_string(&b, "</ul></body></html>")
	return strings.to_string(b)
}

// case_data_init builds the requests and expected bodies; allocator should be an arena.
case_data_init :: proc(d: ^Case_Data, kind: Server_Kind, allocator := context.allocator) {
	d^ = {}
	d.kind = kind
	if kind == .Upload_10mb {
		head := "POST /upload HTTP/1.1\r\nHost: bench\r\nContent-Length: 10485760\r\n\r\n"
		request := make([]u8, len(head) + 10 * 1024 * 1024, allocator)
		copy(request, transmute([]u8)head)
		for &b in request[len(head):] {
			b = 'x'
		}
		for i in 0 ..< SLOTS {
			d.requests[i] = string(request)
			d.bodies[i] = HEALTH_BODY
		}
		d.content_type = TEXT_CONTENT_TYPE
		return
	}
	d.content_type = JSON_CONTENT_TYPE
	if kind == .Ws_Echo {
		case_data_ws(d, allocator)
		return
	}
	expected_render := ""
	if kind == .Render_3kb {
		expected_render = render_expected_body(allocator)
	}
	switch kind {
	case .Text, .Raw_Text, .Json_Decode, .Json_Valid:
		d.content_type = TEXT_CONTENT_TYPE
	case .Render_3kb:
		d.content_type = HTML_CONTENT_TYPE
	case .Cors:
		d.checks = {.Cors}
	case .Timing:
		d.checks = {.Timing}
	case .Cors_Timing:
		d.checks = {.Cors, .Timing}
	case .Zstd, .Mw_Compress:
		d.checks = {.Zstd}
	case .Static_Headers:
		d.checks = {.Static}
	case .Mw_Language:
		d.checks = {.Language}
	case .Mw_Secure_Headers:
		d.checks = {.Static, .Secure}
	case .Mw_Cache:
		d.checks = {.Cache}
	case .Param_Ready, .Param_Mounted, .Raw_Param_Ready, .Mw_Basic, .Mw_Bearer, .Mw_Jwt, .Mw_Session, .Mw_Session_Memory, .Json_Encode, .Csrf, .Ip_Filter, .Rate, .Body_Limit, .Ready_Large, .Three_Mw, .Mw_Request_Id, .Mw_Access_Log, .Mw_Metrics, .Mw_Etag, .Mw_Idempotency, .Late_Inline, .Blocking, .Mw_Timeout, .Proxy, .Upload_10mb:
	case .Ws_Echo:
	}
	batch := strings.builder_make(allocator)
	for i in 0 ..< SLOTS {
		id := FIRST_ID + i
		switch kind {
		case .Text, .Raw_Text:
			d.requests[i] = "GET /health HTTP/1.1\r\nHost: bench\r\n\r\n"
			d.bodies[i] = HEALTH_BODY
		case .Param_Ready, .Raw_Param_Ready, .Json_Encode, .Cors, .Body_Limit, .Csrf, .Ip_Filter, .Rate, .Timing, .Cors_Timing, .Static_Headers, .Three_Mw, .Mw_Session, .Mw_Session_Memory, .Mw_Request_Id, .Mw_Access_Log, .Mw_Metrics, .Mw_Etag, .Mw_Secure_Headers, .Mw_Cache, .Late_Inline, .Blocking, .Mw_Timeout, .Proxy:
			d.requests[i] = fmt.aprintf("GET /users/%d HTTP/1.1\r\nHost: bench\r\n\r\n", id, allocator = allocator)
			d.bodies[i] = ready_body(i, allocator)
		case .Mw_Language:
			d.requests[i] = fmt.aprintf(
				"GET /users/%d HTTP/1.1\r\nHost: bench\r\nAccept-Language: pt-BR, en;q=0.8\r\n\r\n",
				id, allocator = allocator,
			)
			d.bodies[i] = ready_body(i, allocator)
		case .Render_3kb:
			d.requests[i] = "GET /page HTTP/1.1\r\nHost: bench\r\n\r\n"
			d.bodies[i] = expected_render
		case .Param_Mounted:
			d.requests[i] = fmt.aprintf("GET /api/users/%d HTTP/1.1\r\nHost: bench\r\n\r\n", id, allocator = allocator)
			d.bodies[i] = ready_body(i, allocator)
		case .Ready_Large, .Zstd, .Mw_Compress:
			d.requests[i] = fmt.aprintf(
				"GET /users/%d HTTP/1.1\r\nHost: bench\r\nAccept-Encoding: zstd\r\n\r\n",
				id, allocator = allocator,
			)
			d.bodies[i] = large_body(i, allocator)
		case .Mw_Basic, .Mw_Bearer:
			auth := "Basic YmVuY2g6YmVuY2g=" if kind == .Mw_Basic else "Bearer bench"
			d.requests[i] = fmt.aprintf("GET /users/%d HTTP/1.1\r\nHost: bench\r\nAuthorization: %s\r\n\r\n", id, auth, allocator = allocator)
			d.bodies[i] = ready_body(i, allocator)
		case .Mw_Jwt:
			d.requests[i] = fmt.aprintf("GET /users/%d HTTP/1.1\r\nHost: bench\r\nAuthorization: Bearer eyJhbGciOiJIUzI1NiJ9.e30.1Q6nZLKSksKZJyTssGWS7ZwhKkMsRM_U0u650VMTl4o\r\n\r\n", id, allocator = allocator)
			d.bodies[i] = ready_body(i, allocator)
		case .Mw_Idempotency:
			d.requests[i] = fmt.aprintf(
				"GET /users/%d HTTP/1.1\r\nHost: bench\r\nIdempotency-Key: key-%d\r\n\r\n",
				id, id, allocator = allocator,
			)
			d.bodies[i] = ready_body(i, allocator)
		case .Upload_10mb:
			// Built before the switch to share one body among all client slots.
		case .Json_Decode, .Json_Valid:
			body := fmt.aprintf("{{\"name\":\"user%d\",\"age\":36}}", id, allocator = allocator)
			d.requests[i] = fmt.aprintf(
				"POST /users HTTP/1.1\r\nHost: bench\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s",
				len(body), body, allocator = allocator,
			)
			d.bodies[i] = fmt.aprintf("user%d", id, allocator = allocator)
		case .Ws_Echo:
		}
		strings.write_string(&batch, d.requests[i])
	}
	d.batch = strings.to_string(batch)
}

// case_data_ws builds the masked text frame that the client sends and its expected echo.
case_data_ws :: proc(d: ^Case_Data, allocator := context.allocator) {
	payload := make([]u8, 64, allocator)
	for i in 0 ..< len(payload) {
		payload[i] = u8('a' + i % 26)
	}
	d.ws_payload = string(payload)
	d.content_type = TEXT_CONTENT_TYPE
	frame_buf: [256]u8
	mask := [4]u8{0x11, 0x22, 0x33, 0x44}
	batch := strings.builder_make(allocator)
	for i in 0 ..< SLOTS {
		n, _ := wc.encode_frame_ex(frame_buf[:], .Text, payload, true, false, mask, true)
		frame := strings.clone(transmute(string)frame_buf[:n], allocator)
		d.requests[i] = frame
		strings.write_string(&batch, frame)
	}
	d.batch = strings.to_string(batch)
}
