package ws_server

// Server: listener, HTTP upgrade handshake (onaz:net/http/parse +
// codec server helpers), flat pub/sub batched through the loop post
// hook, and the decoupled upgrade_socket entry points for a future
// HTTP server. One Server per Loop is assumed: the first
// ws_server user on a loop installs a hub (see hub.odin) that owns
// the loop post hook and user_data, chaining the previous values;
// accepted sockets find their server through it.

import "core:net"
import "core:strings"
import hp "onaz:net/http/parse"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// server_for_loop returns the Server owning l, or nil.
server_for_loop :: proc(l: ^loop.Loop) -> ^Server {
	hub := find_hub(l)
	if hub == nil || hub.server == nil || hub.server.destroyed {
		return nil
	}
	return hub.server
}

// server_init creates a Server without listening [low level]. The
// loop post hook is installed immediately. Pair with server_listen
// or server_destroy.
@(require_results)
server_init :: proc(l: ^loop.Loop, opts := SERVER_DEFAULT, allocator := context.allocator) -> (^Server, Error) {
	if l == nil {
		return nil, .Invalid
	}
	norm, ok := normalize_server_options(opts)
	if !ok {
		return nil, .Invalid
	}
	hub, herr := ensure_hub(l, allocator)
	if herr != .None {
		return nil, herr
	}
	if hub.server != nil {
		return nil, .Invalid
	}
	srv, aerr := new(Server, allocator)
	if aerr != nil || srv == nil {
		return nil, .Out_Of_Memory
	}
	srv^ = Server{loop_ptr = l, allocator = allocator, opts = norm}
	srv.clients.allocator = allocator
	srv.topics.allocator = allocator
	srv.conn_ctx = loop.Context{
		ext_size = size_of(rawptr),
		max_backpressure = norm.max_backpressure,
		on_open = hook_open_server,
		on_data = hook_data,
		on_writable = hook_writable,
		on_close = hook_close,
		on_end = hook_end,
		on_timeout = hook_timeout,
	}
	srv.hub = hub
	hub.server = srv
	return srv, .None
}

// server_listen starts listening on ep (port zero = ephemeral) [low].
@(require_results)
server_listen :: proc(srv: ^Server, ep: net.Endpoint) -> Error {
	if srv == nil || srv.destroyed || srv.listener != 0 {
		return .Invalid
	}
	// Accepted sockets inherit the listener's Context in net/loop,
	// so the listener runs on the connection context itself.
	sock, lerr := loop.listen(srv.loop_ptr, &srv.conn_ctx, ep)
	if lerr != .None {
		return map_loop_error(lerr)
	}
	srv.listener = sock
	return .None
}

// listen is the high-level server constructor: server_init plus
// server_listen in one call.
@(require_results)
listen :: proc(l: ^loop.Loop, ep: net.Endpoint, opts := SERVER_DEFAULT, allocator := context.allocator) -> (^Server, Error) {
	srv, serr := server_init(l, opts, allocator)
	if serr != .None {
		return nil, serr
	}
	if lerr := server_listen(srv, ep); lerr != .None {
		server_destroy(srv)
		return nil, lerr
	}
	return srv, .None
}

// server_socket returns the listener handle (0 when not listening).
server_socket :: proc(srv: ^Server) -> loop.Socket {
	if srv == nil {
		return 0
	}
	return srv.listener
}

// server_local_port returns the bound port, including for port zero.
@(require_results)
server_local_port :: proc(srv: ^Server) -> (int, Error) {
	if srv == nil || srv.listener == 0 {
		return 0, .Invalid
	}
	port, lerr := loop.local_port(srv.loop_ptr, srv.listener)
	if lerr != .None {
		return 0, map_loop_error(lerr)
	}
	return port, .None
}

// server_destroy closes the listener and every connection, restores
// the previous loop post hook, and frees the Server. Call it before
// loop_destroy; connections closed here fire their on_close (1006)
// unless already notified.
server_destroy :: proc(srv: ^Server) {
	if srv == nil || srv.destroyed {
		return
	}
	srv.destroyed = true
	l := srv.loop_ptr
	// Backwards over the live list: closing a socket cleans its
	// connection up synchronously, which swaps the last one into
	// its place, and that one was already visited in this direction.
	for i := len(srv.clients) - 1; i >= 0; i -= 1 {
		if i >= len(srv.clients) {
			continue
		}
		c := srv.clients[i]
		if !c.cleaned {
			loop.close(l, c.sock)
		}
	}
	// Any connection whose socket did not close synchronously is
	// cleaned up here, so no subscription outlives its topic below.
	for len(srv.clients) > 0 {
		c := srv.clients[len(srv.clients) - 1]
		if c.cleaned {
			remove_client(srv, c)
		} else {
			cleanup_conn(c, 1006, nil)
		}
	}
	if srv.listener != 0 {
		loop.close(l, srv.listener)
		srv.listener = 0
	}
	for topic in srv.topics {
		free_string(topic.name, srv.allocator)
		delete(topic.members, srv.allocator)
		delete(topic.subs, srv.allocator)
		free(topic, srv.allocator)
	}
	delete(srv.topics)
	delete(srv.topic_slots, srv.allocator)
	delete(srv.pub_snapshot, srv.allocator)
	delete(srv.pub_dirty, srv.allocator)
	delete(srv.spare_dirty, srv.allocator)
	delete(srv.spare_frames, srv.allocator)
	for i in 0 ..< srv.route_handlers_len {
		free(srv.route_handlers[i], srv.allocator)
	}
	delete(srv.route_handlers, srv.allocator)
	if srv.pending_frames != nil {
		for i in 0 ..< srv.pending_frames_len {
			pending_frame_drop(srv, &srv.pending_frames[i])
		}
		delete(srv.pending_frames, srv.allocator)
	}
	delete(srv.clients)
	if srv.hub != nil {
		srv.hub.server = nil
		destroy_hub(l)
	}
	free(srv, srv.allocator)
}

// upgrade_context returns the connection context a hosting HTTP
// server should adopt upgrade sockets with. Sockets adopted with it
// buffer their head (bounded) and upgrade automatically; the HTTP
// server may instead call upgrade_socket with a head it parsed
// itself before any data arrives.
upgrade_context :: proc(srv: ^Server) -> ^loop.Context {
	if srv == nil {
		return nil
	}
	return &srv.conn_ctx
}

// handshake_reject writes a minimal 400 and shuts the write side.
// It must not touch c after notify_close returns (a handler may
// have terminated the connection, freeing it).
handshake_reject :: proc(c: ^Conn) {
	l := c.loop_ptr
	s := c.sock
	if c.cleaned {
		return
	}
	c.dead = true
	resp := transmute([]u8)string("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
	_ = raw_write(c, resp)
	notify_close(c, 1002, nil)
	_ = loop.shutdown(l, s)
}

// pick_subprotocol returns the first offered token present in the
// server's configured list, or "".
pick_subprotocol :: proc(srv: ^Server, offered: []u8) -> string {
	return pick_token(offered, srv.opts.subprotocols)
}

// pick_token returns the first offered token that is in list, or "".
pick_token :: proc(offered: []u8, list: []string) -> string {
	if len(list) == 0 || len(offered) == 0 {
		return ""
	}
	start := 0
	for start <= len(offered) {
		end := len(offered)
		for i in start ..< len(offered) {
			if offered[i] == ',' {
				end = i
				break
			}
		}
		token := offered[start:end]
		for len(token) > 0 && (token[0] == ' ' || token[0] == '\t') {
			token = token[1:]
		}
		for len(token) > 0 && (token[len(token) - 1] == ' ' || token[len(token) - 1] == '\t') {
			token = token[:len(token) - 1]
		}
		for sp in list {
			if len(sp) == len(token) && string(token) == sp {
				return sp
			}
		}
		if end == len(offered) {
			break
		}
		start = end + 1
	}
	return ""
}

// negotiate_deflate agrees on permessage-deflate with the client. ext_owned is the
// response value (allocated with the connection allocator); negotiated is false when
// the extension is off. The caller frees ext_owned. route may turn the extension on or
// off for one connection.
negotiate_deflate :: proc(c: ^Conn, req: wc.Server_Request, route: ^Adopt_Options = nil) -> (params: wc.Permessage_Deflate, ext_owned: string, negotiated: bool) {
	srv := c.server
	enabled := srv.opts.permessage_deflate
	if route != nil {
		if use, ok := route.permessage_deflate.?; ok {
			enabled = use
		}
	}
	if !enabled || !req.has_extensions {
		return
	}
	offer, found, perr := wc.deflate_params_parse(req.extensions)
	if perr != .None || !found {
		return
	}
	caps := srv.opts.deflate_caps
	if srv.opts.shared_compressor {
		caps.server_no_context_takeover = true
	}
	resp, nerr := wc.deflate_negotiate_server(offer, caps)
	if nerr != .None {
		return
	}
	if srv.opts.shared_compressor {
		resp.server_no_context_takeover = true
	}
	formatted, ferr := wc.deflate_params_format(resp, conn_allocator(c))
	if ferr != .None {
		return
	}
	return resp, formatted, true
}

// server_handshake_core completes an upgrade from a validated
// request: negotiation, codec init, corked-by-caller 101 write,
// Open transition, on_open, then feeds leftover bytes (mutable;
// may alias c.hs_buf). route holds the per-route choices of adopt.
// Returns None on success.
server_handshake_core :: proc(c: ^Conn, req: wc.Server_Request, leftover: []u8, route: ^Adopt_Options = nil) -> Error {
	a := conn_allocator(c)
	if !ensure_ext(c) {
		handshake_reject(c)
		return .Out_Of_Memory
	}
	e := c.ext
	selected := select_protocol(c.server, req, route)
	params, ext_owned, negotiated := negotiate_deflate(c, req, route)
	// No connection gets a codec here: it is made for the first message that needs one.
	e.deflate = {
		server_no_context_takeover = params.server_no_context_takeover,
		client_no_context_takeover = params.client_no_context_takeover,
		server_max_window_bits = i8(params.server_max_window_bits),
		client_max_window_bits = i8(params.client_max_window_bits),
	}
	accept_buf: [wc.ACCEPT_KEY_LEN]u8
	an, aerr := wc.accept_key(transmute(string)req.key, accept_buf[:])
	if aerr != .None || an != wc.ACCEPT_KEY_LEN {
		free_string(ext_owned, a)
		handshake_reject(c)
		return .Handshake
	}
	b := strings.builder_make(a)
	defer {
		strings.builder_destroy(&b)
		free_string(ext_owned, a)
	}
	ext_bytes := transmute([]u8)ext_owned
	werr := wc.server_response_write(&b, transmute(string)accept_buf[:an], selected, ext_bytes)
	if werr == .None && route != nil {
		werr = append_extra_headers(&b, route.extra_headers)
	}
	if werr != .None {
		handshake_reject(c)
		return .Handshake
	}
	if len(selected) > 0 {
		if cloned, ok := clone_string(selected, a); ok {
			e.selected_sp = cloned
		}
	}
	c.codec_ready = true
	c.deflate_on = negotiated
	head := strings.to_string(b)
	if werr := raw_write(c, transmute([]u8)head); werr != .None {
		handshake_reject(c)
		return .Handshake
	}
	c.state = .Open
	arm_idle(c)
	h := conn_handlers(c)
	if h.on_open != nil {
		h.on_open(h.user_data, c)
	}
	if c.cleaned {
		return .Closed
	}
	// leftover may point into hs_buf, so the buffer goes after it.
	if len(leftover) > 0 {
		process_feed(c, leftover)
	}
	if !c.cleaned {
		delete(e.hs_buf, a)
		e.hs_buf = nil
		maybe_release_idle_ext(c)
	}
	return .None
}

// try_server_handshake parses c.hs_buf (prev_len bytes arrived in
// earlier chunks) and completes the upgrade when the head is whole.
try_server_handshake :: proc(c: ^Conn, prev_len: int) -> Error {
	if c.ext == nil {
		return .Buffer_Too_Small
	}
	e := c.ext
	hdrs: [32]hp.Header
	line: hp.Request_Line
	consumed, status := hp.parse_request(e.hs_buf, &line, hdrs[:], prev_len, conn_handshake_max(c))
	if status == .Incomplete {
		if len(e.hs_buf) > conn_handshake_max(c) {
			handshake_reject(c)
			return .Handshake
		}
		return .Buffer_Too_Small
	}
	if status != .Complete || line.method != "GET" {
		handshake_reject(c)
		return .Handshake
	}
	converted: [32]wc.Header
	count := line.header_count
	if count < 0 || count > len(converted) {
		handshake_reject(c)
		return .Handshake
	}
	for i in 0 ..< count {
		converted[i] = wc.Header{name = transmute([]u8)hdrs[i].name, value = transmute([]u8)hdrs[i].value}
	}
	req, verr := wc.server_request_validate(converted[:count])
	if verr != .None {
		handshake_reject(c)
		return .Handshake
	}
	leftover := e.hs_buf[consumed:]
	return server_handshake_core(c, req, leftover)
}

// upgrade_socket upgrades a socket adopted with upgrade_context
// (still in handshake state) from raw received head bytes [low].
// head_bytes is the complete byte stream the HTTP server already
// consumed for this socket: the HTTP head plus any frame bytes that
// followed it in the same reads. It is copied into the bounded
// handshake buffer, parsed, validated and answered with a corked
// 101; bytes after the head are fed to the codec. Returns
// Buffer_Too_Small when head_bytes holds only a partial head (call
// again with the full stream), Handshake when it is invalid (a 400
// has been queued), or Invalid when the socket is not a pending
// upgrade socket of this server.
@(require_results)
upgrade_socket :: proc(l: ^loop.Loop, s: loop.Socket, head_bytes: []u8) -> Error {
	c := conn_from_socket(l, s)
	if c == nil || c.server == nil || c.state != .Handshake || c.cleaned {
		return .Invalid
	}
	a := conn_allocator(c)
	if !ensure_ext(c) {
		return .Out_Of_Memory
	}
	e := c.ext
	delete(e.hs_buf, a)
	e.hs_buf = nil
	grown, ok := buf_append(e.hs_buf, head_bytes, a)
	e.hs_buf = grown
	if !ok {
		return .Out_Of_Memory
	}
	corked := loop.cork(l, s) == .None
	err := try_server_handshake(c, 0)
	if corked {
		_ = loop.uncork(l, s)
	}
	return err
}

// upgrade_socket_headers upgrades a pending socket from headers an
// HTTP server already parsed (plus the leftover bytes after the
// head, which must be mutable: the codec unmasks them in place)
// [low]. Unlike upgrade_socket it writes no HTTP error itself; a
// validation failure returns Handshake and leaves the socket in
// handshake state for the caller to answer or close.
@(require_results)
upgrade_socket_headers :: proc(l: ^loop.Loop, s: loop.Socket, headers: []hp.Header, leftover: []u8) -> Error {
	c := conn_from_socket(l, s)
	if c == nil || c.server == nil || c.state != .Handshake || c.cleaned {
		return .Invalid
	}
	a := conn_allocator(c)
	converted, aerr := make([]wc.Header, len(headers), a)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(converted, a)
	for h, i in headers {
		converted[i] = wc.Header{name = transmute([]u8)h.name, value = transmute([]u8)h.value}
	}
	req, verr := wc.server_request_validate(converted)
	if verr != .None {
		return .Handshake
	}
	corked := loop.cork(l, s) == .None
	err := server_handshake_core(c, req, leftover)
	if corked {
		_ = loop.uncork(l, s)
	}
	return err
}

