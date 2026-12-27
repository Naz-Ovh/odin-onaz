package request

import "base:runtime"
import "onaz:net/http/parse"
import server "onaz:net/http/server"
import route_core "onaz:ono/router"
import "onaz:valo"

// Internal: response headers a request holds inline. More go to the request arena.
INLINE_RESP_HEADERS :: 16

// Internal: the most parameters one route may capture.
MAX_PARAMS :: route_core.MAX_PARAMS

// Internal: one captured route parameter, with its raw (still encoded) value.
Param :: route_core.Param

// Http_Error is an answer with a status and a message. A handler returns it, or or_return
// gives it back. Without an error handler the framework sends it as plain text.
// Use: return ono.err(400, "bad id") or id := ono.param(c, "id") or_return
Http_Error :: struct {
	status:  u16, // HTTP status of the answer. 0 becomes 500 when no error handler takes it.
	message: string, // Answer text. Empty becomes "Error" on that path.
}

// Body is a complete answer: status, content type, bytes and an optional Location.
Body :: struct {
	status:       u16, // HTTP status. 0 becomes 200 when the answer is sent.
	content_type: string, // Content-Type header. Empty leaves it out.
	data:         []u8, // Body bytes. Not copied; must live until the answer is sent.
	location:     string, // Location header. Empty leaves it out.
}

// Streamed marks an answer that stream_begin, sse_begin or live_open keeps sending.
Streamed :: struct {}

// Later marks an answer that defer_reply or a blocking handler sends later.
Later :: struct {}

// Res is the one return type of a handler or middleware. nil means success (go on, or a
// 204 when nothing answered). or_return works because the other values are the failures.
// Use: id := ono.param(c, "id") or_return
// See: Body, Http_Error, Streamed, Later
Res :: union {
	Body,
	Streamed,
	Later,
	Http_Error,
}

// Internal: one response header set on a request. line is set only for header_static.
Resp_Header :: struct {
	name:  string,
	value: string,
	line:  string,
}

// Skip decides for one request whether a middleware does nothing. True passes the request on.
Skip :: #type proc(r: ^Request) -> bool

// Answer_Hook runs with the final answer, just before it goes to the engine. It may change
// the answer. It does not run for a stream that has already started.
// See: Finish_Hook, on_answer, answer_hold
Answer_Hook :: #type proc(r: ^Request, res: ^Res, data: rawptr)

// Finish_Hook runs after the answer went to the engine, with its status and body byte count.
// See: Answer_Hook, on_finish
Finish_Hook :: #type proc(r: ^Request, status: u16, body_bytes: int, data: rawptr)

// Internal: moves hook texts that point into a moved request head.
Hook_Move :: #type proc(node: ^Hook_Node, old_lo, old_hi: uintptr, new_base: uintptr)

// Answer_Hold names one held answer. It may be copied and used on the loop thread while the app lives.
Answer_Hold :: struct {
	loop:       rawptr,
	slot:       u32,
	generation: u64,
}

// Hold_Iface is the release bridge every server loop installs as the first field of its control block.
Hold_Iface :: struct {
	release:      proc(iface: rawptr, hold: Answer_Hold, res: ^Res) -> bool,
	set_cancel:   proc(iface: rawptr, hold: Answer_Hold, cancel: proc(data: rawptr), data: rawptr) -> bool,
	held_request: proc(iface: rawptr, hold: Answer_Hold) -> ^Request,
}

// Late_Bridge lets a middleware package answer later. Every app has its own, because the
// procedures read the app through its State type.
Late_Bridge :: struct {
	reserve: proc(r: ^Request, timeout_seconds: int) -> (hold: Answer_Hold, ok: bool), // Like defer_reply.
	run:     proc(hold: Answer_Hold, run: proc(r: ^Request, data: rawptr) -> Res, data: rawptr) -> bool, // Like late_run.
	next:    proc(r: ^Request) -> Res, // Like next.
}

// Answer_Run is the state of one run of answer hooks; it lives on the stack of the sender.
// Only pending is set before a hook asks for a hold; the other fields are valid once it is true.
Answer_Run :: struct {
	slot:    rawptr,
	next:    ^Hook_Node,
	asked:   bool,
	pending: bool,
}

// Internal: one answer or finish hook of a request. Lives in the request arena.
Hook_Node :: struct {
	next:   ^Hook_Node,
	answer: Answer_Hook,
	finish: Finish_Hook,
	move:   Hook_Move,
	data:   rawptr,
}

// Internal: one set_value value of a request, linked by type.
Value_Node :: struct {
	next: ^Value_Node,
	id:   typeid,
	data: rawptr,
}

// Request is the state-free part of a request. Built-in middleware and skip rules use it;
// a ^Ctx(State) converts to ^Request. Nothing in it points into itself, so a copy is as good.
// Memory: valid while the handler runs. After defer_reply, read it again from the moved Ctx.
Request :: struct {
	method:        string,
	path:          string,
	query:         string,
	body:          []u8,
	req_headers:   []parse.Header,
	params:        [MAX_PARAMS]Param,
	param_count:   int,
	arena:         runtime.Allocator,
	raw_resp:      server.Response_Handle,
	raw_server:    ^server.Server,
	stream_active: bool,
	resp_hdr_len:  int,
	resp_headers:  [INLINE_RESP_HEADERS]Resp_Header,
	_more_headers: []Resp_Header, // Empty until the inline headers are full; then it holds every header.
	_hooks:        ^Hook_Node, // on_answer and on_finish; nil until one is set.
	_values:       ^Value_Node, // set_value; nil until a value is set.
	_env:          ^Request_Env,
	_language:     rawptr, // The language middleware selection, or nil when it did not run.
	_language_index: int, // The selected index in _language.supported.
	_full_path:    string, // The path as the client sent it, before a rewrite and with the prefix of a mount.
	_pattern:      ^Route_Pattern, // The matched route, or nil.
	_allow:        string,
	_stream_open:  bool,
	_stream_state: Stream_State,
	_loops:        ^Loop_Run, // The per-loop state of middleware; nil outside a server.
	_request_id:   string,
	_form:         ^Form_State, // The parsed form in the request arena; nil until used.
	_timeout:      ^Timeout_Data, // The timeout middleware limit of this request, or nil.
	_block:        ^Block_Guard, // The blocking handler guard of this request, or nil.
	_answer_run:   ^Answer_Run, // The running answer hooks, or nil outside a hook.
	_late_slot:    rawptr, // The late slot this request landed in, or nil.
}

// Internal: what a stream reported at its end. Set by stream_begin and sse_begin.
Stream_State :: struct {
	status:       u16,
	event_stream: bool, // Set by sse_begin, for live_open.
	bytes:        int,
}

// Internal: the matched route pattern and its series, for route_pattern.
Route_Pattern :: struct {
	pattern: string,
	series:  int,
}

// Form_File is one file part of a parsed form body.
// Memory: data points into the request body and lives until the request ends.
Form_File :: struct {
	name:          string, // File name the client sent. Untrusted: never use it as a path.
	content_type:  string, // Part Content-Type. Empty when the part had none.
	data:          []u8, // File bytes. Empty when the part had none.
}

// Internal: a Form_File with the form field it arrived under.
Form_File_Entry :: struct {
	field: string,
	file:  Form_File,
}

// Internal: the parsed form of one request, in the request arena.
Form_State :: struct {
	pairs:  []valo.Pair,
	files:  []Form_File_Entry,
	status: u16,
	issue:  valo.Issue,
}

// Internal: one trusted proxy address or network, for client_address.
Trusted_Range :: struct {
	bytes: [16]u8,
	bits:  u8,
	v6:    bool,
}

// Internal: the per-app request environment: late bridge, trusted proxies, proxy header.
Request_Env :: struct {
	late:         Late_Bridge,
	trusted:      []Trusted_Range,
	unix_trusted: bool, // A Unix socket peer is a trusted proxy.
	proxy_header: string,
}
