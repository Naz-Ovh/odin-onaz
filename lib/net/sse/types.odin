package sse

// Types and constants for the pure-Odin WHATWG Server-Sent Events package.
// The parser and encoder are sans-I/O; client.odin adds a thin blocking
// driver over onaz:net/http.

import "base:runtime"
import "core:strings"

// CONTENT_TYPE is the SSE media type.
CONTENT_TYPE :: "text/event-stream"

// DEFAULT_MAX_LINE_BYTES caps one input line (excluding its terminator) when
// Limits.max_line_bytes is zero.
DEFAULT_MAX_LINE_BYTES :: 256 * 1024

// DEFAULT_MAX_EVENT_BYTES caps the accumulated data payload of one event when
// Limits.max_event_bytes is zero.
DEFAULT_MAX_EVENT_BYTES :: 4 * 1024 * 1024

// Error is the result code of every fallible SSE operation. None is success.
Error :: enum {
	None,
	Invalid_Argument,
	Line_Too_Long,
	Event_Too_Large,
	Out_Of_Memory,
	Invalid_Content_Type,
	Bad_Status,
	Http_Error,
	Closed,
	Eof,
}

// Limits bounds parser input. A zero field uses the matching DEFAULT_* value.
Limits :: struct {
	max_line_bytes:  int,
	max_event_bytes: int,
}

// Event is one parsed or encoded Server-Sent Event. Strings in a parsed event
// borrow parser storage until the next parser_next/parser_feed/parser_reset/
// parser_destroy call (or stream_next/stream_close for a client Stream).
Event :: struct {
	event:     string,
	data:      string,
	id:        string,
	has_id:    bool,
	retry_ms:  i64,
	has_retry: bool,
}

// event_clone deep-copies ev using allocator. An empty event or data string
// stays empty, and has_id/has_retry are preserved.
@(require_results)
event_clone :: proc(ev: Event, allocator := context.allocator) -> (Event, Error) {
	out := ev
	out.event = ""
	out.data = ""
	out.id = ""
	if len(ev.event) > 0 {
		cloned, cerr := strings.clone(ev.event, allocator)
		if cerr != nil {
			return {}, .Out_Of_Memory
		}
		out.event = cloned
	}
	if len(ev.data) > 0 {
		cloned, cerr := strings.clone(ev.data, allocator)
		if cerr != nil {
			if len(out.event) > 0 {
				runtime.delete(out.event, allocator)
			}
			return {}, .Out_Of_Memory
		}
		out.data = cloned
	}
	if len(ev.id) > 0 {
		cloned, cerr := strings.clone(ev.id, allocator)
		if cerr != nil {
			if len(out.event) > 0 {
				runtime.delete(out.event, allocator)
			}
			if len(out.data) > 0 {
				runtime.delete(out.data, allocator)
			}
			return {}, .Out_Of_Memory
		}
		out.id = cloned
	}
	return out, .None
}

// event_destroy frees the strings owned by a cloned event and zeroes it.
// It is safe on nil and on an already destroyed or zero Event.
event_destroy :: proc(ev: ^Event, allocator := context.allocator) {
	if ev == nil {
		return
	}
	if len(ev.event) > 0 {
		runtime.delete(ev.event, allocator)
	}
	if len(ev.data) > 0 {
		runtime.delete(ev.data, allocator)
	}
	if len(ev.id) > 0 {
		runtime.delete(ev.id, allocator)
	}
	ev^ = {}
}
