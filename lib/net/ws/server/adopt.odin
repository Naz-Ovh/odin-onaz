package ws_server

// Take a connection that another server already read the request head of.
// The HTTP server hands over the socket (response_take_over), request_check
// decides before that whether the request is a WebSocket upgrade, and adopt
// makes the connection. No listener of this server is involved. See README.md.

import "core:strings"
import hp "onaz:net/http/parse"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// Upgrade_Check is the verdict of request_check.
Upgrade_Check :: enum {
	Ok, // A valid WebSocket upgrade request.
	Not_Upgrade, // A plain request: answer it as HTTP.
	Bad, // An upgrade request that is wrong: answer 400.
	Wrong_Version, // The client does not offer version 13: answer 426 with Sec-WebSocket-Version: 13.
}

// Adopt_Options are the choices of one connection. A zero value means the server's setting.
// max_backpressure -1 turns the limit off. The strings and slices are read during adopt only.
Adopt_Options :: struct {
	handlers:          Handlers, // All zero means the server's handlers.
	user_data:         rawptr, // Stored in Conn.user_data before on_open runs.
	protocol:          string, // The only subprotocol of this route; used when the client offers it.
	extra_headers:     []Header, // Added to the 101 answer. Upgrade, Connection and Sec-WebSocket-* are refused.
	max_payload:       int,
	max_backpressure:  int,
	idle_timeout_secs: int,
	permessage_deflate: Maybe(bool), // nil uses the server's setting.
}

// request_check tells if a parsed request is a WebSocket upgrade, before anything is taken over.
// It does not change anything and does not allocate.
request_check :: proc(headers: []hp.Header, method: string, minor_version: int) -> Upgrade_Check {
	storage: [hp.MAX_HEADERS]wc.Header = ---
	hs, ok := convert_headers(headers, storage[:])
	if !ok {
		return .Bad
	}
	upgrade, _, found := wc.header_find(hs, "Upgrade")
	if !found || !wc.header_value_has_token(wc.trim_ows(upgrade), "websocket") {
		return .Not_Upgrade
	}
	if method != "GET" || minor_version < 1 {
		return .Bad
	}
	version, _, has_version := wc.header_find(hs, "Sec-WebSocket-Version")
	if has_version && !wc.header_value_has_token(wc.trim_ows(version), "13") {
		return .Wrong_Version
	}
	if _, err := wc.server_request_validate(hs); err != .None {
		return .Bad
	}
	return .Ok
}

// adopt makes a WebSocket connection out of a socket on the server's loop whose request head was
// already parsed: it checks the headers, sends the 101 and calls on_open, then feeds rest to the codec.
// The socket must run with upgrade_context(srv), which is what response_take_over was given.
// rest must be mutable: the codec unmasks it in place. headers and rest are not kept.
// .Invalid means the call was refused and the socket is untouched. Any other error means the
// connection is closed, and on_close ran if the connection existed. .Closed is the case where
// on_open, or the first frames, closed it. A returned Conn is valid until its on_close.
@(require_results)
adopt :: proc(srv: ^Server, s: loop.Socket, headers: []hp.Header, rest: []u8, opts := Adopt_Options{}) -> (^Conn, Error) {
	if srv == nil || srv.destroyed || !valid_adopt_options(opts) {
		return nil, .Invalid
	}
	l := srv.loop_ptr
	if loop.context_of(l, s) != &srv.conn_ctx || conn_from_socket(l, s) != nil {
		return nil, .Invalid
	}
	table, ok := route_handlers_for(srv, opts.handlers)
	if !ok {
		loop.close(l, s)
		return nil, .Out_Of_Memory
	}
	c := new_server_conn(srv, l, s)
	if c == nil {
		loop.close(l, s)
		return nil, .Out_Of_Memory
	}
	// Register before storing, so a failed registration never leaves
	// the socket pointing at a freed connection.
	if !append_client(srv, c) {
		free_conn(c)
		loop.close(l, s)
		return nil, .Out_Of_Memory
	}
	if !store_conn(l, s, c) {
		remove_client(srv, c)
		free_conn(c)
		loop.close(l, s)
		return nil, .Out_Of_Memory
	}
	apply_adopt_options(c, table, opts)
	storage: [hp.MAX_HEADERS]wc.Header = ---
	hs, converted := convert_headers(headers, storage[:])
	req, verr := wc.server_request_validate(hs)
	if !converted || verr != .None {
		handshake_reject(c)
		return nil, .Handshake
	}
	route := opts
	corked := loop.cork(l, s) == .None
	err := server_handshake_core(c, req, rest, &route)
	if corked {
		_ = loop.uncork(l, s)
	}
	if err != .None {
		return nil, err
	}
	if c.cleaned {
		return nil, .Closed
	}
	return c, .None
}

// close_all starts the close handshake on every connection with code and reason, for a graceful
// stop. A connection that does not answer is closed after close_timeout_secs. Connections that
// have not finished their handshake are closed at once. It does not wait: the loop ends when the
// last socket is gone.
close_all :: proc(srv: ^Server, code: u16, reason: string) {
	if srv == nil || srv.destroyed {
		return
	}
	// Backwards: a connection that closes now is swapped out of the list by the last one, which was visited.
	for i := len(srv.clients) - 1; i >= 0; i -= 1 {
		if i >= len(srv.clients) {
			continue
		}
		c := srv.clients[i]
		if c.cleaned {
			continue
		}
		if c.state == .Open {
			_ = end(c, code, reason)
		} else {
			loop.close(c.loop_ptr, c.sock)
		}
	}
}

@(private)
convert_headers :: proc(headers: []hp.Header, out: []wc.Header) -> ([]wc.Header, bool) {
	if len(headers) > len(out) {
		return nil, false
	}
	for h, i in headers {
		out[i] = wc.Header{name = transmute([]u8)h.name, value = transmute([]u8)h.value}
	}
	return out[:len(headers)], true
}

@(private)
valid_adopt_options :: proc(opts: Adopt_Options) -> bool {
	if opts.max_payload < 0 || opts.max_backpressure < -1 || opts.idle_timeout_secs < 0 ||
	   opts.idle_timeout_secs > 1020 {
		return false
	}
	if len(opts.protocol) > 0 && !wc.is_token_string(opts.protocol) {
		return false
	}
	for h in opts.extra_headers {
		if !valid_extra_header(h) {
			return false
		}
	}
	return true
}

// valid_extra_header accepts a token name that the handshake does not own and a value without control bytes.
@(private)
valid_extra_header :: proc(h: Header) -> bool {
	if len(h.name) == 0 || !wc.is_token_string(h.name) || !wc.no_controls(transmute([]u8)h.value) {
		return false
	}
	prefix := "Sec-WebSocket-"
	if len(h.name) >= len(prefix) && strings.equal_fold(h.name[:len(prefix)], prefix) {
		return false
	}
	return !strings.equal_fold(h.name, "Upgrade") && !strings.equal_fold(h.name, "Connection")
}

// apply_adopt_options sets the choices of this connection over the server's settings.
@(private)
apply_adopt_options :: proc(c: ^Conn, table: ^Handlers, opts: Adopt_Options) {
	c.handlers = table
	c.user_data = opts.user_data
	if opts.max_payload != 0 {
		c.max_payload = opts.max_payload
	}
	if opts.max_backpressure > 0 {
		c.bp_limit = opts.max_backpressure
	} else if opts.max_backpressure == -1 {
		c.bp_limit = 0
	}
	if opts.idle_timeout_secs != 0 {
		c.idle_secs = opts.idle_timeout_secs
	}
}

// route_handlers_for returns the table for h. The server's table is used for an empty h. Other
// tables are kept once per distinct value, so a connection costs one pointer.
@(private)
route_handlers_for :: proc(srv: ^Server, h: Handlers) -> (^Handlers, bool) {
	if h == (Handlers{}) {
		return &srv.opts.handlers, true
	}
	for i in 0 ..< srv.route_handlers_len {
		if srv.route_handlers[i]^ == h {
			return srv.route_handlers[i], true
		}
	}
	table, aerr := new(Handlers, srv.allocator)
	if aerr != nil {
		return nil, false
	}
	table^ = h
	grown, ok := vec_reserve(srv.route_handlers, srv.route_handlers_len, 8, srv.allocator)
	if !ok {
		free(table, srv.allocator)
		return nil, false
	}
	srv.route_handlers = grown
	srv.route_handlers[srv.route_handlers_len] = table
	srv.route_handlers_len += 1
	return table, true
}

// select_protocol picks the subprotocol of the answer: the route's one, or one of the server's.
@(private)
select_protocol :: proc(srv: ^Server, req: wc.Server_Request, route: ^Adopt_Options) -> string {
	if !req.has_protocols {
		return ""
	}
	if route != nil && len(route.protocol) > 0 {
		one := [1]string{route.protocol}
		return pick_token(req.protocols, one[:])
	}
	return pick_subprotocol(srv, req.protocols)
}

// append_extra_headers adds headers to a finished 101 head: it removes the empty line
// that ends the head and writes it again after the headers.
@(private)
append_extra_headers :: proc(b: ^strings.Builder, headers: []Header) -> wc.Error {
	if len(headers) == 0 {
		return .None
	}
	if len(b.buf) < 2 {
		return .Handshake
	}
	if rerr := resize(&b.buf, len(b.buf) - 2); rerr != nil {
		return .Handshake
	}
	for h in headers {
		strings.write_string(b, h.name)
		strings.write_string(b, ": ")
		strings.write_string(b, h.value)
		strings.write_string(b, "\r\n")
	}
	strings.write_string(b, "\r\n")
	return .None
}
