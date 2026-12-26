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
	compiled:                   bool,
	_root:                      ^App(State),
	prefix:                     string,
	_group_id:                  int,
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
