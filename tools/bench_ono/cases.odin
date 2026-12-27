package main

import "core:fmt"
import "core:strings"

// SLOTS is the number of distinct requests per case; one pipelined batch holds all of them.
SLOTS :: 64
PIPELINE_DEPTH :: SLOTS
FIRST_ID :: 1000
LARGE_ITEMS :: 40

HEALTH_BODY :: "ok\n"
TEXT_CONTENT_TYPE :: "text/plain; charset=utf-8"
JSON_CONTENT_TYPE :: "application/json"

// Server_Kind selects the application that the server process builds.
Server_Kind :: enum {
	Text,
	Param_Ready,
	Json_Encode,
	Json_Decode,
	Cors,
	Timing,
	Cors_Timing,
	Ready_Large,
	Zstd,
	Raw_Text,
	Raw_Param_Ready,
	Static_Headers,
	Three_Mw,
}

// Check names a response header that a case requires beyond the framing.
Check :: enum {
	Cors,
	Timing,
	Zstd,
	Static,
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
	{"json-encode-1loop", .Json_Encode, 1, ""},
	{"json-encode-4loops", .Json_Encode, 4, ""},
	{"post-json-decode", .Json_Decode, 1, ""},
	{"param-ready-cors", .Cors, 1, ""},
	{"param-ready-timing", .Timing, 1, ""},
	{"param-ready-cors-timing", .Cors_Timing, 1, ""},
	{"param-ready-1k", .Ready_Large, 1, ""},
	{"param-ready-1k-zstd", .Zstd, 1, ""},
	{"param-ready-static-headers", .Static_Headers, 1, ""},
	{"param-ready-3mw", .Three_Mw, 1, ""},
}

// Case_Data holds the exact requests of a case and the answers the client demands.
Case_Data :: struct {
	requests:     [SLOTS]string,
	bodies:       [SLOTS]string,
	batch:        string,
	content_type: string,
	checks:       bit_set[Check],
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

// case_data_init builds the requests and expected bodies; allocator should be an arena.
case_data_init :: proc(d: ^Case_Data, kind: Server_Kind, allocator := context.allocator) {
	d^ = {}
	d.content_type = JSON_CONTENT_TYPE
	switch kind {
	case .Text, .Raw_Text, .Json_Decode:
		d.content_type = TEXT_CONTENT_TYPE
	case .Cors:
		d.checks = {.Cors}
	case .Timing:
		d.checks = {.Timing}
	case .Cors_Timing:
		d.checks = {.Cors, .Timing}
	case .Zstd:
		d.checks = {.Zstd}
	case .Static_Headers:
		d.checks = {.Static}
	case .Param_Ready, .Raw_Param_Ready, .Json_Encode, .Ready_Large, .Three_Mw:
	}
	batch := strings.builder_make(allocator)
	for i in 0 ..< SLOTS {
		id := FIRST_ID + i
		switch kind {
		case .Text, .Raw_Text:
			d.requests[i] = "GET /health HTTP/1.1\r\nHost: bench\r\n\r\n"
			d.bodies[i] = HEALTH_BODY
		case .Param_Ready, .Raw_Param_Ready, .Json_Encode, .Cors, .Timing, .Cors_Timing, .Static_Headers, .Three_Mw:
			d.requests[i] = fmt.aprintf("GET /users/%d HTTP/1.1\r\nHost: bench\r\n\r\n", id, allocator = allocator)
			d.bodies[i] = ready_body(i, allocator)
		case .Ready_Large, .Zstd:
			d.requests[i] = fmt.aprintf(
				"GET /users/%d HTTP/1.1\r\nHost: bench\r\nAccept-Encoding: zstd\r\n\r\n",
				id, allocator = allocator,
			)
			d.bodies[i] = large_body(i, allocator)
		case .Json_Decode:
			body := fmt.aprintf("{{\"name\":\"user%d\",\"age\":36}}", id, allocator = allocator)
			d.requests[i] = fmt.aprintf(
				"POST /users HTTP/1.1\r\nHost: bench\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s",
				len(body), body, allocator = allocator,
			)
			d.bodies[i] = fmt.aprintf("user%d", id, allocator = allocator)
		}
		strings.write_string(&batch, d.requests[i])
	}
	d.batch = strings.to_string(batch)
}
