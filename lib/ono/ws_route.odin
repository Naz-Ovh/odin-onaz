package ono

import "onaz:ono/request"
import "core:strings"
import "onaz:net/http/server"
import "onaz:net/loop"
import wc "onaz:net/ws/codec"
import ws_server "onaz:net/ws/server"

@(private)
Ws_Origin_Kind :: enum u8 {
	Origin,
	Null,
}

@(private)
Ws_Origin :: struct {
	kind:      Ws_Origin_Kind,
	scheme:    string,
	authority: string,
}

// Ws_Route is the prepared data of one ws route. It lives in the prepare arena of its app.
@(private)
Ws_Route :: struct($S: typeid) {
	handlers:         Ws_Handlers(S),
	server_handlers:  ws_server.Handlers,
	origins:          []Ws_Origin,
	allow_any_origin: bool,
	protocols:        []string,
	room:             ^Ws_Room_Route(S),
	app_ws:           ^Ws_App,
	max_message:      int,
	max_waiting:      int,
	idle_seconds:     int,
	max_connections:  int,
	compress:         bool,
	is_space:         bool, // A realtime space route; set at registration.
}

// ws_with_opts registers a ws route with its settings.
ws_with_opts :: proc(
	a: ^App($S),
	pattern: string,
	handlers: Ws_Handlers(S),
	opts: Ws_Options,
	mws: ..Middleware(S),
) {
	ws_register(a, pattern, handlers, opts, mws)
}

// ws_plain registers a ws route with the default settings.
ws_plain :: proc(a: ^App($S), pattern: string, handlers: Ws_Handlers(S), mws: ..Middleware(S)) {
	ws_register(a, pattern, handlers, Ws_Options{}, mws)
}

// ws registers a WebSocket route. The route's middleware chain runs first; only a request that it
// lets through is upgraded.
ws :: proc{
	ws_with_opts,
	ws_plain,
}

@(private)
ws_register :: proc(a: ^App($S), pattern: string, handlers: Ws_Handlers(S), opts: Ws_Options, mws: []Middleware(S)) {
	ws_register_room(a, pattern, handlers, opts, nil, mws, false)
}

// ws_register_room prepares one ws route and registers it on a, with an optional room config.
@(private)
ws_register_room :: proc(
	a: ^App($S),
	pattern: string,
	handlers: Ws_Handlers(S),
	opts: Ws_Options,
	room: ^Ws_Room_Route(S),
	mws: []Middleware(S),
	is_space: bool,
) {
	root := app_root(a)
	if root == nil || a._bad {
		return
	}
	if !app_writable(root, "websocket", pattern) {
		return
	}
	env, ok := prepare_env(root)
	if !ok {
		return
	}
	p := ws_route_prepare(handlers, opts, room, &env, is_space)
	if len(p.problem) > 0 {
		app_note(root, "websocket", pattern, p.problem)
		return
	}
	run := proc(c: ^Ctx(S), data: rawptr) -> Res {
		return ws_route_run(c, cast(^Ws_Route(S))data)
	}
	if !route_add(a, "", true, pattern, nil, mws, "", run = run, run_data = p.data) {
		return
	}
	state := ws_app_mark_own(root, opts.compress)
	if state == nil {
		return
	}
	d := cast(^Ws_Route(S))p.data
	d.app_ws = state
}

// ws_protocol_valid tells if a protocol name is a token.
@(private)
ws_protocol_valid :: proc(name: string) -> bool {
	return wc.is_token_string(name)
}

// ws_scheme_equal compares two origin schemes without regard to case.
@(private)
ws_scheme_equal :: proc(a, b: string) -> bool {
	return strings.equal_fold(a, b)
}

// ws_take_over hands the request's socket to the WebSocket server of the loop.
@(private)
ws_take_over :: proc(c: ^Request, ws_srv: ^ws_server.Server) -> (sock: loop.Socket, rest: []u8, ok: bool) {
	return server.response_take_over(c.raw_resp, ws_server.upgrade_context(ws_srv))
}

// ws_route_prepare checks and copies the settings of one ws route into the prepare arena.
@(private)
ws_route_prepare :: proc(
	handlers: Ws_Handlers($S),
	opts: Ws_Options,
	room: ^Ws_Room_Route(S),
	env: ^Prepare_Env,
	is_space: bool,
) -> Prepared {
	d, p := prepared_new(env, Ws_Route(S))
	if d == nil {
		return p
	}
	switch {
	case opts.max_message < 0:
		return Prepared{problem = "max_message cannot be negative"}
	case opts.max_waiting < -1:
		return Prepared{problem = "max_waiting cannot be below -1"}
	case opts.idle_seconds < 0 || opts.idle_seconds > 1020:
		return Prepared{problem = "idle_seconds must be between 0 and 1020"}
	case opts.max_connections < 0:
		return Prepared{problem = "max_connections cannot be negative"}
	}
	origins, ok_origins := ws_origins_prepare(opts.origins, d, env)
	if !ok_origins {
		return Prepared{problem = "an origin is not `http(s)://host[:port]`, \"null\" or \"*\""}
	}
	protocols, ok_protocols := clone_texts(opts.protocols, env.allocator)
	if !ok_protocols {
		return Prepared{problem = "out of memory"}
	}
	for protocol in protocols {
		if !ws_protocol_valid(protocol) {
			return Prepared{problem = "a protocol is not a token"}
		}
	}
	d.handlers = handlers
	d.server_handlers = ws_server.Handlers{
		on_open = proc(ud: rawptr, c: ^ws_server.Conn) {
			_ = ud
			ws_conn_on_open((^Ws(S))(c.user_data), c)
		},
		on_close = proc(ud: rawptr, c: ^ws_server.Conn, code: u16, reason: []u8) {
			_ = ud
			ws_conn_on_close((^Ws(S))(c.user_data), c, code, reason)
		},
		on_drain = proc(ud: rawptr, c: ^ws_server.Conn) {
			_ = ud
			ws_conn_on_drain((^Ws(S))(c.user_data))
		},
	}
	if handlers.message != nil {
		// The callback receives (c.user_data, kind, data): the first argument is the
		// connection pointer instead of ^Ws(S), and kind and data are the same types,
		// so the calling convention matches with Ws_Kind equal to ws_server.Message_Kind.
		#assert(size_of(Ws_Kind) == size_of(ws_server.Message_Kind))
		#assert(Ws_Kind.Text == ws_server.Message_Kind.Text)
		#assert(Ws_Kind.Binary == ws_server.Message_Kind.Binary)
		d.server_handlers.on_message_direct = transmute(ws_server.Message_Direct_Handler)handlers.message
	}
	d.origins = origins
	d.protocols = protocols
	d.room = room
	d.max_message = opts.max_message
	d.max_waiting = opts.max_waiting
	d.idle_seconds = opts.idle_seconds
	d.max_connections = opts.max_connections
	d.compress = opts.compress
	d.is_space = is_space
	return p
}

// ws_origins_prepare parses and copies the origin list. A "*" sets allow_any_origin.
@(private)
ws_origins_prepare :: proc(list: []string, d: ^Ws_Route($S), env: ^Prepare_Env) -> ([]Ws_Origin, bool) {
	if len(list) == 0 {
		return nil, true
	}
	entries, err := make([]Ws_Origin, len(list), env.allocator)
	if err != nil {
		return nil, false
	}
	filled := 0
	for text in list {
		cloned, cerr := strings.clone(text, env.allocator)
		if cerr != nil {
			return nil, false
		}
		if cloned == "*" {
			d.allow_any_origin = true
			continue
		}
		if cloned == "null" {
			entries[filled] = Ws_Origin{kind = .Null}
			filled += 1
			continue
		}
		scheme, authority, ok := request.origin_parse(cloned)
		if !ok {
			return nil, false
		}
		entries[filled] = Ws_Origin{kind = .Origin, scheme = scheme, authority = authority}
		filled += 1
	}
	return entries[:filled], true
}

// ws_route_run is the last chain entry of a ws route: it checks the upgrade, the origin and the
// limits, takes the connection over and adopts it. Refusals are Http_Error values, so the app's
// error handler and hooks see them like every other refusal.
@(private)
ws_route_run :: proc(c: ^Ctx($S), d: ^Ws_Route(S)) -> Res {
	if c == nil || d == nil {
		return Http_Error{status = 500, message = "websocket is not available"}
	}
	switch ws_server.request_check(c.req_headers, c.method, server.response_minor_version(c.raw_resp)) {
	case .Not_Upgrade:
		_ = header(c, "Upgrade", "websocket")
		return Http_Error{status = 426, message = "Upgrade Required"}
	case .Bad:
		return Http_Error{status = 400, message = "Bad Request"}
	case .Wrong_Version:
		_ = header(c, "Sec-WebSocket-Version", "13")
		return Http_Error{status = 426, message = "Upgrade Required"}
	case .Ok:
	}
	if !ws_origin_allowed(d, c) {
		return Http_Error{status = 403, message = "Forbidden"}
	}
	l: ^Ws_Loop
	if c._loops != nil {
		l = cast(^Ws_Loop)c._loops.ws_loop
	}
	if l == nil || !l.active || l.ws == nil {
		return Http_Error{status = 500, message = "websocket is not available"}
	}
	if d.max_connections > 0 && ws_route_count(l, rawptr(d)) >= d.max_connections {
		return Http_Error{status = 503, message = "Service Unavailable"}
	}
	ws := ws_conn_make(c, d, l)
	if ws == nil {
		return Http_Error{status = 500, message = "out of memory"}
	}
	protocol := ws_pick_protocol(c, d.protocols)
	sock, rest, taken := ws_take_over(c, l.ws)
	if !taken {
		ws_conn_discard(ws)
		return Http_Error{status = 500, message = "cannot upgrade"}
	}
	ws_mark_taken(c)
	if !ws_conn_adopt_request(c, ws, l) {
		ws_conn_discard(ws)
		ws_conn_loop_close(l, sock)
		return nil
	}
	l.pending_ws = rawptr(ws)
	adopt_opts := ws_server.Adopt_Options{
		handlers              = d.server_handlers,
		user_data             = rawptr(ws),
		protocol              = protocol,
		max_payload           = d.max_message,
		max_backpressure      = d.max_waiting,
		idle_timeout_secs     = d.idle_seconds,
		permessage_deflate    = d.compress,
	}
	_, aerr := ws_server.adopt(l.ws, sock, c.req_headers, rest, adopt_opts)
	if aerr != .None && l.pending_ws == rawptr(ws) {
		l.pending_ws = nil
		ws_conn_discard(ws)
		ws_conn_loop_close(l, sock)
	}
	return nil
}

// ws_mark_taken keeps the answer writer silent: the socket belongs to the WebSocket server now.
@(private)
ws_mark_taken :: proc(c: ^Request) {
	c._stream_open = true
	c._stream_state = Stream_State{status = 101}
}

// ws_origin_allowed checks the Origin header against Host and the route's origins list.
@(private)
ws_origin_allowed :: proc(d: ^Ws_Route($S), c: ^Request) -> bool {
	origin := req_header(c, "Origin")
	if len(origin) == 0 || d.allow_any_origin {
		return true
	}
	scheme, authority, ok := request.origin_parse(origin)
	host := req_header(c, "Host")
	if ok && request.authority_valid(host) && request.authority_equal(authority, host, scheme) {
		return true
	}
	for entry in d.origins {
		switch entry.kind {
		case .Null:
			if origin == "null" {
				return true
			}
		case .Origin:
			if ok && ws_scheme_equal(scheme, entry.scheme) && request.authority_equal(authority, entry.authority, scheme) {
				return true
			}
		}
	}
	return false
}

// ws_pick_protocol returns the first protocol of the route that the client offers.
@(private)
ws_pick_protocol :: proc(c: ^Request, protocols: []string) -> string {
	if len(protocols) == 0 {
		return ""
	}
	offered := req_header(c, "Sec-WebSocket-Protocol")
	if len(offered) == 0 {
		return ""
	}
	for wanted in protocols {
		if ws_offer_has_token(offered, wanted) {
			return wanted
		}
	}
	return ""
}

// ws_offer_has_token tells whether a comma separated header list has token.
@(private)
ws_offer_has_token :: proc(list, token: string) -> bool {
	start := 0
	for start <= len(list) {
		end := len(list)
		for i in start ..< len(list) {
			if list[i] == ',' {
				end = i
				break
			}
		}
		part := trim_ows(list[start:end])
		if part == token {
			return true
		}
		if end == len(list) {
			break
		}
		start = end + 1
	}
	return false
}
