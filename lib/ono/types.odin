package ono

import "base:runtime"
import "core:mem"
import vmem "core:mem/virtual"
import "core:thread"
import jwt "onaz:crypto/jwt"
import server "onaz:net/http/server"
import "onaz:net/http/parse"
import "onaz:net/loop"

Empty :: struct {}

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

// Res is the single return type for handlers and middleware. A nil Res means
// success/no error, which allows native Odin or_return with fallible helpers.
Res :: union {
	Body,
	Streamed,
	Http_Error,
}

Param :: struct {
	key:   string,
	value: string,
}

Header_Pair :: struct {
	name:  string,
	value: string,
}

Cookie :: struct {
	name:      string,
	value:     string,
	path:      string,
	domain:    string,
	max_age:   int,
	http_only: bool,
	secure:    bool,
	same_site: string,
}

MAX_PARAMS :: 8

// INLINE_RESP_HEADERS is how many response headers a request holds in its own context. More go to the arena.
@(private)
INLINE_RESP_HEADERS :: 8

// Resp_Header is one response header of a request. A header made by header_static also keeps its
// prepared line, which name and value point into; line is empty for the other headers.
@(private)
Resp_Header :: struct {
	name:  string,
	value: string,
	line:  string,
}

// Skip decides for a request whether a middleware does nothing: true means it passes the request on.
Skip :: #type proc(r: ^Request) -> bool

// Answer_Hook runs with the final answer of a request, just before it goes to the engine.
Answer_Hook :: #type proc(r: ^Request, res: ^Res, data: rawptr)

// Finish_Hook runs after the answer went to the engine, with its status and the body bytes.
Finish_Hook :: #type proc(r: ^Request, status: u16, body_bytes: int, data: rawptr)

// Hook_Node is one on_answer or on_finish hook of a request; it lives in the request arena.
@(private)
Hook_Node :: struct {
	next:   ^Hook_Node,
	answer: Answer_Hook,
	finish: Finish_Hook,
	data:   rawptr,
}

// Value_Node is one request value of set_value: the type, a copy of the value, and the next node.
@(private)
Value_Node :: struct {
	next: ^Value_Node,
	id:   typeid,
	data: rawptr,
}

// Request is the part of a request that does not depend on the state type of the app. Built-in
// middleware and skip rules use it; a ^Ctx(State) converts to ^Request by itself.
// Nothing here points into the request itself, so a copy of it is as good as the original. The arrays
// are not cleared per request: only the first param_count params and resp_hdr_len headers are read.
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
	_pattern:      ^string, // The pattern of the matched route, or nil.
	_language:     ^Language_Data, // The language middleware selection, or nil when it did not run.
	_language_index: int, // The selected index in _language.supported.
	_full_path:    string, // The path as the client sent it; set inside a mounted app.
	_allow:        string,
	_stream_open:  bool,
	_stream_state: Stream_State,
}

// Stream_State is what on_finish reports for an answer that was streamed.
@(private)
Stream_State :: struct {
	status: u16,
	bytes:  int,
}

// Chain_Entry is one step of a compiled chain: a plain procedure, or a run procedure with its prepared data.
@(private)
Chain_Entry :: struct($State: typeid) {
	plain: proc(c: ^Ctx(State)) -> Res,
	run:   proc(c: ^Ctx(State), data: rawptr) -> Res,
	data:  rawptr,
}

// Some_Frame remembers the outer chain while one alternative of some() runs. It lives in the arena.
@(private)
Some_Frame :: struct($State: typeid) {
	prev:   ^Some_Frame(State),
	chain:  []Chain_Entry(State),
	cursor: int,
	passed: bool,
}

// Ctx is made on the stack once per dispatched request. Its arena is the owning loop's reusable arena
// and is reset after the response is flushed. dispatch_request sets every field that is read before
// it is written; the big arrays of Request are left as they are.
Ctx :: struct($State: typeid) {
	using request: Request,
	app:           ^State,
	_root:         ^App(State),
	_chain:        []Chain_Entry(State),
	_cursor:       int,
	_frame:        ^Some_Frame(State),
	_url_prefix:   string, // The prefix of the mount that entered this app, or empty.
	_sse_buf:      [dynamic]u8,
	jwt_claims:    jwt.Claims,
	jwt_header:    jwt.Header,
	jwt_payload:   []u8,
	jwt_verified:  bool,
}

// Mw_Item is one registered middleware, prepared once by app_compile. Groups and routes refer to it
// by index, so a middleware shared by several routes is one instance.
@(private)
Mw_Item :: struct($State: typeid) {
	mw:      Middleware(State),
	entries: []Chain_Entry(State),
}

Route_Record :: struct($State: typeid) {
	handler:        proc(c: ^Ctx(State)) -> Res,
	run:            proc(c: ^Ctx(State), data: rawptr) -> Res, // A mounted route runs this instead of handler.
	run_data:       rawptr,
	group_id:       int,
	group_mw_count: int,
	mw_ids:         [dynamic]int,
	chain:          []Chain_Entry(State),
	pattern:        string, // The full pattern, with the prefix of its groups.
	_mount:         bool, // Made by app_compile for a mount; removed before the next compile.
}

Group_Record :: struct($State: typeid) {
	prefix: string,
	mw_ids: [dynamic]int,
	host:   int, // 1 + the index of the host view that made the group, or 0.
}

// Host_Record holds the routes of one host pattern. Its router and its routes are separate from
// the app's own, and the route index of a match is an index into routes.
Host_Record :: struct($State: typeid) {
	labels:  []Host_Label,
	router:  Router,
	routes:  [dynamic]Route_Record(State),
}

// Fallback_Group is a group with middleware, as the 404 and 405 answers see it: where it starts
// in a path, and the chains that run under it. See fallback.odin.
Fallback_Group :: struct($State: typeid) {
	segs:                     []Prefix_Seg,
	host:                     int, // 0, or the host view that the request must have matched.
	not_found_chain:          []Chain_Entry(State),
	method_not_allowed_chain: []Chain_Entry(State),
}

// Named_Route is the pattern behind a route name, for url_for.
@(private)
Named_Route :: struct {
	name:    string,
	pattern: string,
}

// Static_Mount records one static_dir() prefix, root and send-file options.
Static_Mount :: struct {
	prefix:   string,
	root_dir: string,
	opts:     server.Send_File_Options,
}

// Trailing_Slash tells how the router treats a trailing slash. Strict (the zero value) keeps
// `/users` and `/users/` apart. Ignore makes a route also answer the path with the slash toggled.
Trailing_Slash :: enum u8 {
	Strict,
	Ignore,
}

// App_Options configures the embedded HTTP server and built-in middlewares.
// Zero values select the package defaults.
// trusted_proxies lists the peers whose proxy_header is believed: addresses and ranges such as
// `10.0.0.0/8` or `::1`, and `unix` for a Unix socket peer. proxy_header is X-Forwarded-For by default.
App_Options :: struct {
	capacity:               int,
	max_backpressure:       int,
	max_head_bytes:         int,
	max_body_bytes:         u64,
	max_pending_bytes:      int,
	idle_timeout_seconds:   int,
	header_timeout_seconds: int,
	cors:                   Cors_Config,
	zstd:                   Zstd_Config,
	trailing_slash:         Trailing_Slash,
	trusted_proxies:        []string,
	proxy_header:           string,
}

// App owns routes, middleware and the typed user state. group() returns an
// App view whose _root field points at the owning App; Odin does not support
// generic type aliases, so the group view shares the App type.
App :: struct($State: typeid) {
	allocator:                  mem.Allocator,
	options:                    App_Options,
	state:                      State,
	router:                     Router,
	routes:                     [dynamic]Route_Record(State),
	groups:                     [dynamic]Group_Record(State),
	static_mounts:              [dynamic]Static_Mount,
	mw_items:                   [dynamic]Mw_Item(State),
	mw_parts:                   [dynamic][]Middleware(State), // The parts of every, except and some.
	global_ids:                 [dynamic]int,
	error_handler:              proc(c: ^Ctx(State), err: Http_Error) -> Res,
	not_found_handler:          proc(c: ^Ctx(State)) -> Res,
	not_found_chain:            []Chain_Entry(State),
	method_not_allowed_chain:   []Chain_Entry(State),
	hosts:                      [dynamic]Host_Record(State),
	fallbacks:                  []Fallback_Group(State),
	mounts:                     [dynamic]Mount_Record(State),
	named:                      [dynamic]Named_Route,
	_docs:                      ^Openapi_Docs, // The OpenAPI text of describe and openapi, see openapi_store.odin.
	_error_buf:                 [192]u8, // The first registration problem, see app_error.
	_error_len:                 int,
	compiled:                   bool,
	_started:                   bool, // start was called: registration is refused and noted for app_error.
	compile_failed:             bool, // A chain of app_compile could not be allocated.
	_prep:                      vmem.Arena, // Everything that the prepare procedures made.
	_prep_ready:                bool,
	_env:                       Request_Env,
	_root:                      ^App(State),
	prefix:                     string,
	_group_id:                  int,
	_host:                      int, // On a view: 1 + the index of its host, or 0.
	_bad:                       bool, // A view of a host pattern that was refused: its routes are not added.
}

// Group documents the route-group shape. Odin has no generic type aliases, so
// group() returns an App(State) view whose _root and prefix fields carry this
// information; route functions accept that view through ^App(State).
Group :: struct($State: typeid) {
	app:       ^App(State),
	prefix:    string,
	_group_id: int,
}

// Running_Server owns the worker threads and loop-local resources created by
// start(). stop() joins every thread and releases them.
Running_Server :: struct($State: typeid) {
	app:        ^App(State),
	workers:    []Loop_Worker(State),
	threads:    []^thread.Thread,
	port:       int,
	loop_count: int,
	allocator:  mem.Allocator,
	started:    bool,
	path:       string, // Unix socket path, valid until stop; empty for TCP, where port is set.
	unix:       ^loop.Unix_Listener,
}
