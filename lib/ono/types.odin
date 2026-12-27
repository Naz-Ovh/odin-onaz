package ono

import "base:runtime"
import "core:mem"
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
MAX_RESP_HEADERS :: 16

// Cors_Config configures CORS middleware. Zero value allows all origins ("*")
// with default methods, headers, and 24h preflight Max-Age.
Cors_Config :: struct {
	allow_origins:     []string,
	allow_methods:     string,
	allow_headers:     string,
	expose_headers:    string,
	allow_credentials: bool,
	max_age:           int,
}

// Zstd_Config configures Zstd response compression. Zero value uses
// ZSTD_MIN_BYTES and compress.DEFAULT_LEVEL.
Zstd_Config :: struct {
	min_bytes: int,
	level:     int,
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
}

// Value_Node is one request value of set_value: the type, a copy of the value, and the next node.
@(private)
Value_Node :: struct {
	next: ^Value_Node,
	id:   typeid,
	data: rawptr,
}

// Ctx is allocated on the stack once per dispatched request. Its arena is the
// owning loop's reusable arena and is reset after the response is flushed.
Ctx :: struct($State: typeid) {
	app:           ^State,
	arena:         runtime.Allocator,
	method:        string,
	path:          string,
	query:         string,
	body:          []u8,
	req_headers:   []parse.Header,
	params:        [MAX_PARAMS]Param,
	param_count:   int,
	resp_headers:  [MAX_RESP_HEADERS]Header_Pair,
	resp_hdr_len:  int,
	raw_resp:      server.Response_Handle,
	raw_server:    ^server.Server,
	stream_active: bool,
	_root:         ^App(State),
	_chain:        []proc(c: ^Ctx(State)) -> Res,
	_cursor:       int,
	_allow:        string,
	_values:       ^Value_Node, // set_value; nil until a value is set.
	_stream_open:  bool,
	_timing_buf:   [32]u8,
	_max_age_buf:  [24]u8,
	_rate_rem_buf: [24]u8,
	_rate_rty_buf: [24]u8,
	_jwt_buf:      [1024]u8,
	_sse_buf:      [dynamic]u8,
	jwt_claims:    jwt.Claims,
	jwt_header:    jwt.Header,
	jwt_payload:   []u8,
	jwt_verified:  bool,
}

Route_Record :: struct($State: typeid) {
	handler:        proc(c: ^Ctx(State)) -> Res,
	group_id:       int,
	group_mw_count: int,
	mws:            [dynamic]proc(c: ^Ctx(State)) -> Res,
	chain:          []proc(c: ^Ctx(State)) -> Res,
}

Group_Record :: struct($State: typeid) {
	prefix: string,
	mws:    [dynamic]proc(c: ^Ctx(State)) -> Res,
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
	not_found_chain:          []proc(c: ^Ctx(State)) -> Res,
	method_not_allowed_chain: []proc(c: ^Ctx(State)) -> Res,
}

// Named_Route is the pattern behind a route name, for url_for.
@(private)
Named_Route :: struct {
	name:    string,
	pattern: string,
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
	global_mws:                 [dynamic]proc(c: ^Ctx(State)) -> Res,
	error_handler:              proc(c: ^Ctx(State), err: Http_Error) -> Res,
	not_found_handler:          proc(c: ^Ctx(State)) -> Res,
	not_found_chain:            []proc(c: ^Ctx(State)) -> Res,
	method_not_allowed_chain:   []proc(c: ^Ctx(State)) -> Res,
	hosts:                      [dynamic]Host_Record(State),
	fallbacks:                  []Fallback_Group(State),
	named:                      [dynamic]Named_Route,
	_docs:                      ^Openapi_Docs, // The OpenAPI text of describe and openapi, see openapi_store.odin.
	_error_buf:                 [192]u8, // The first registration problem, see app_error.
	_error_len:                 int,
	compiled:                   bool,
	compile_failed:             bool, // A chain of app_compile could not be allocated.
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
