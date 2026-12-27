package request

import "base:runtime"
import "onaz:net/http/parse"
import server "onaz:net/http/server"
import route_core "onaz:ono/router"
import "onaz:valo"

INLINE_RESP_HEADERS :: 16
MAX_PARAMS :: route_core.MAX_PARAMS
Param :: route_core.Param

Http_Error :: struct {
	status:  u16,
	message: string,
}

Body :: struct {
	status:       u16,
	content_type: string,
	data:         []u8,
	location:     string,
}

Streamed :: struct {}

Later :: struct {}

Res :: union {
	Body,
	Streamed,
	Later,
	Http_Error,
}

Resp_Header :: struct {
	name:  string,
	value: string,
	line:  string,
}

Skip :: #type proc(r: ^Request) -> bool

Answer_Hook :: #type proc(r: ^Request, res: ^Res, data: rawptr)

Finish_Hook :: #type proc(r: ^Request, status: u16, body_bytes: int, data: rawptr)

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

Hook_Node :: struct {
	next:   ^Hook_Node,
	answer: Answer_Hook,
	finish: Finish_Hook,
	move:   Hook_Move,
	data:   rawptr,
}

Value_Node :: struct {
	next: ^Value_Node,
	id:   typeid,
	data: rawptr,
}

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

Stream_State :: struct {
	status:       u16,
	event_stream: bool, // Set by sse_begin, for live_open.
	bytes:        int,
}

Route_Pattern :: struct {
	pattern: string,
	series:  int,
}

Form_File :: struct {
	name:          string,
	content_type:  string,
	data:          []u8,
}

Form_File_Entry :: struct {
	field: string,
	file:  Form_File,
}

Form_State :: struct {
	pairs:  []valo.Pair,
	files:  []Form_File_Entry,
	status: u16,
	issue:  valo.Issue,
}

Trusted_Range :: struct {
	bytes: [16]u8,
	bits:  u8,
	v6:    bool,
}

Request_Env :: struct {
	late:         Late_Bridge,
	trusted:      []Trusted_Range,
	unix_trusted: bool, // A Unix socket peer is a trusted proxy.
	proxy_header: string,
}
