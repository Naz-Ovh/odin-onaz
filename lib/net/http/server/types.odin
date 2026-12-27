package server

import "core:mem"
import "core:net"
import "onaz:net/http/parse"
import "onaz:net/loop"

DEFAULT_CAPACITY :: 4096
DEFAULT_MAX_BACKPRESSURE :: 32 * 1024
DEFAULT_MAX_HEAD_BYTES :: 16 * 1024
DEFAULT_MAX_BODY_BYTES :: 16 * 1024 * 1024
DEFAULT_MAX_CARRY_BYTES :: 64 * 1024
DEFAULT_MAX_PENDING_BYTES :: 64 * 1024
DEFAULT_IDLE_TIMEOUT_SECONDS :: 30
DEFAULT_HEADER_TIMEOUT_SECONDS :: 10
DEFAULT_BODY_TIMEOUT_SECONDS :: 60

// Request_Proc is called once when a complete request head has been parsed.
// The Request view is zero-copy: method, target, path, query, headers and
// their values alias the loop receive buffer (or the bounded split-head
// buffer) and are only valid until the callback returns. Copy anything
// that must outlive the callback. Scalars and resp stay valid while the
// request is active. Request.headers is cleared after on_request returns.
Request_Proc :: proc(server: ^Server, req: ^Request)
// Body_Proc receives request body bytes in order. data aliases the loop
// receive buffer and is only valid until the callback returns; last is
// true on the final piece. For a framed empty body data is empty and
// last is true once.
Body_Proc :: proc(server: ^Server, req: ^Request, data: []u8, last: bool)
// Writable_Proc resumes a handler after response_write returned
// .Backpressure and the socket drained.
Writable_Proc :: proc(server: ^Server, req: ^Request)
// Aborted_Proc is called once when the engine ends a request its handler has not finished: a
// rejected body (400 or 413), a client that left, or a closed connection. No other callback of
// the request follows and the handler must not answer. It may run inside a callback of the same
// request, for example when a send fails. server_destroy does not call it.
Aborted_Proc :: proc(server: ^Server, req: ^Request)

Handler :: struct {
	user_data:   rawptr,
	on_request:  Request_Proc,
	on_body:     Body_Proc,
	on_writable: Writable_Proc,
	on_aborted:  Aborted_Proc,
}

// Upgrade_Hooks takes over a connection when a request carries an
// Upgrade header and on_upgrade returns true. The callback receives the
// loop socket and the parsed request (valid during the callback). Later
// socket events go to on_data/on_writable/on_end/on_close; the HTTP
// parser is not run again.
Upgrade_Proc :: proc(server: ^Server, sock: loop.Socket, req: ^Request, user_data: rawptr) -> bool
Upgrade_Data_Proc :: proc(server: ^Server, sock: loop.Socket, data: []u8, user_data: rawptr)
Upgrade_Socket_Proc :: proc(server: ^Server, sock: loop.Socket, user_data: rawptr)

Upgrade_Hooks :: struct {
	user_data:   rawptr,
	on_upgrade:  Upgrade_Proc,
	on_data:     Upgrade_Data_Proc,
	on_writable: Upgrade_Socket_Proc,
	on_end:      Upgrade_Socket_Proc,
	on_close:    Upgrade_Socket_Proc,
}

// Server_Options zero fields take defaults. Negative idle/header/body timeouts
// disable that timeout. Zero max_body_bytes uses DEFAULT_MAX_BODY_BYTES.
// body_timeout_seconds is the longest gap between two reads of a body, not a limit on the upload.
Server_Options :: struct {
	capacity:               int,
	max_backpressure:       int,
	max_head_bytes:         int,
	max_body_bytes:         u64,
	max_carry_bytes:        int,
	max_pending_bytes:      int,
	idle_timeout_seconds:   int,
	header_timeout_seconds: int,
	body_timeout_seconds:   int,
	reuse_port:             bool,
	handler:                Handler,
	router:                 ^Router,
	upgrade:                Upgrade_Hooks,
}

Response_Error :: enum {
	None,
	Invalid,
	Closed,
	Backpressure,
	Out_Of_Memory,
}

// Response_Handle is the async-safe writer token for one request. It is
// valid on the loop thread until response_end or the abort/close callback.
Response_Handle :: struct {
	server: ^Server,
	sock:   loop.Socket,
	seq:    u64,
}

Request :: struct {
	server:          ^Server,
	sock:            loop.Socket,
	method:          string,
	target:          string,
	path:            string,
	query:           string,
	minor_version:   int,
	headers:         []parse.Header,
	content_length:  Maybe(u64),
	chunked:         bool,
	keep_alive:      bool,
	expect_continue: bool,
	upgrade:         bool,
	is_head:         bool,
	user_data:       rawptr,
	resp:            Response_Handle,
}

// Server is one single-threaded HTTP/1.1 server owning its own loop.
// Initialize, listen and run it on the loop's owner thread. Use
// server_stop from any thread to end server_run. Run one Server per
// loop thread; pass reuse_port when several threads share an endpoint.
// lp must stay the first field: the callbacks find the Server from the Loop
// without a load (see server_of), so Loop.user_data is free for the application.
Server :: struct {
	lp:          loop.Loop,
	ctx:         loop.Context,
	options:     Server_Options,
	router:      ^Router,
	handler:     Handler,
	upgrade:     Upgrade_Hooks,
	conns:       [dynamic]^Conn_State,
	extras:      [dynamic]^Conn_Extra,
	extra_free:  ^Conn_Extra,
	limbo:       ^Conn_Extra, // Extra of the last take-over whose buffers are still read; see take_over.odin.
	listener:    loop.Socket,
	headers_scratch: [parse.MAX_HEADERS]parse.Header,
	date_sec:    i64,
	date_buf:    [32]u8,
	date_len:    int,
	date_fresh:  bool, // Set for one receive batch: the cached date needs no clock read.
	allocator:   mem.Allocator,
	live:        map[loop.Socket]Live_State, // Live answers by socket; nil while there is none.
	initialized: bool,
	listening:   bool,
	local_listener: bool, // Listens on a Unix socket, which has no port.
	draining:    bool, // server_drain ran on the loop thread; see drain.odin.
	drain_error: loop.Error, // First error of the drain; server_run reports it.
}

// Endpoint is re-exported for callers that only import this package.
Endpoint :: net.Endpoint

#assert(offset_of(Server, lp) == 0)

// server_of is the Server that owns l. Every loop of this package is the lp of a Server.
@(private)
server_of :: #force_inline proc "contextless" (l: ^loop.Loop) -> ^Server {
	return cast(^Server)l
}
