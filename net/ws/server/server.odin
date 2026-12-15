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
	// Copy the client list: closing a socket mutates srv.clients
	// from its on_close cleanup.
	clients, aerr := make([]^Conn, len(srv.clients), srv.allocator)
	if aerr == nil {
		copy(clients, srv.clients)
		for c in clients {
			if !c.cleaned {
				loop.close(l, c.sock)
			}
		}
		delete(clients, srv.allocator)
	}
	if srv.listener != 0 {
		loop.close(l, srv.listener)
		srv.listener = 0
	}
	for topic in srv.topics {
		free_string(topic.name, srv.allocator)
		delete(topic.subs, srv.allocator)
	}
	delete(srv.topics, srv.allocator)
	delete(srv.pub_dirty, srv.allocator)
	delete(srv.clients, srv.allocator)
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
	if len(srv.opts.subprotocols) == 0 || len(offered) == 0 {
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
		for sp in srv.opts.subprotocols {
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

// server_handshake_core completes an upgrade from a validated
// request: negotiation, codec init, corked-by-caller 101 write,
// Open transition, on_open, then feeds leftover bytes (mutable;
// may alias c.hs_buf). Returns None on success.
server_handshake_core :: proc(c: ^Conn, req: wc.Server_Request, leftover: []u8) -> Error {
	srv := c.server
	a := c.allocator
	selected := ""
	if req.has_protocols {
		selected = pick_subprotocol(srv, req.protocols)
	}
	negotiated := false
	params: wc.Permessage_Deflate
	ext_owned: string
	if srv.opts.permessage_deflate && req.has_extensions {
		offer, found, perr := wc.deflate_params_parse(req.extensions)
		if perr == .None && found {
			caps := srv.opts.deflate_caps
			if srv.opts.shared_compressor {
				caps.server_no_context_takeover = true
			}
			resp, nerr := wc.deflate_negotiate_server(offer, caps)
			if nerr == .None {
				if srv.opts.shared_compressor {
					resp.server_no_context_takeover = true
				}
				formatted, ferr := wc.deflate_params_format(resp, a)
				if ferr == .None {
					ext_owned = formatted
					negotiated = true
					params = resp
				}
			}
		}
	}
	copts := wc.Options{max_message = srv.opts.max_payload, permessage_deflate = negotiated, deflate = params}
	if cerr := wc.codec_init(&c.codec, .Server, copts, a); cerr != .None {
		free_string(ext_owned, a)
		handshake_reject(c)
		return .Handshake
	}
	accept_buf: [wc.ACCEPT_KEY_LEN]u8
	an, aerr := wc.accept_key(transmute(string)req.key, accept_buf[:])
	if aerr != .None || an != wc.ACCEPT_KEY_LEN {
		wc.codec_destroy(&c.codec)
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
	if werr := wc.server_response_write(&b, transmute(string)accept_buf[:an], selected, ext_bytes); werr != .None {
		wc.codec_destroy(&c.codec)
		handshake_reject(c)
		return .Handshake
	}
	if len(selected) > 0 {
		if cloned, ok := clone_string(selected, a); ok {
			c.selected_sp = cloned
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
	if c.handlers.on_open != nil {
		c.handlers.on_open(c.handlers.user_data, c)
	}
	if c.cleaned {
		return .Closed
	}
	c.hs_buf = c.hs_buf[:0]
	if len(leftover) > 0 {
		process_feed(c, leftover)
	}
	return .None
}

// try_server_handshake parses c.hs_buf (prev_len bytes arrived in
// earlier chunks) and completes the upgrade when the head is whole.
try_server_handshake :: proc(c: ^Conn, prev_len: int) -> Error {
	hdrs: [32]hp.Header
	line: hp.Request_Line
	consumed, status := hp.parse_request(c.hs_buf, &line, hdrs[:], prev_len, c.handshake_max)
	if status == .Incomplete {
		if len(c.hs_buf) > c.handshake_max {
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
	leftover := c.hs_buf[consumed:]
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
	a := c.allocator
	delete(c.hs_buf, a)
	c.hs_buf = nil
	grown, ok := buf_append(c.hs_buf, head_bytes, a)
	c.hs_buf = grown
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
	a := c.allocator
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

// ---------------- pub/sub (flat store) ----------------

topic_index :: proc(srv: ^Server, name: string) -> int {
	for t, i in srv.topics {
		if t.name == name {
			return i
		}
	}
	return -1
}

ensure_topic :: proc(srv: ^Server, name: string) -> int {
	idx := topic_index(srv, name)
	if idx >= 0 {
		return idx
	}
	cloned, ok := clone_string(name, srv.allocator)
	if !ok {
		return -1
	}
	grown, aerr := make([]Topic, len(srv.topics) + 1, srv.allocator)
	if aerr != nil {
		free_string(cloned, srv.allocator)
		return -1
	}
	copy(grown, srv.topics)
	grown[len(srv.topics)] = Topic{name = cloned}
	delete(srv.topics, srv.allocator)
	srv.topics = grown
	return len(grown) - 1
}

topic_remove_sub :: proc(srv: ^Server, name: string, c: ^Conn) {
	idx := topic_index(srv, name)
	if idx < 0 {
		return
	}
	subs := &srv.topics[idx].subs
	for i in 0 ..< len(subs^) {
		if subs^[i] == c {
			subs^[i] = subs^[len(subs^) - 1]
			subs^ = subs^[:len(subs^) - 1]
			break
		}
	}
	if len(subs^) == 0 {
		free_string(srv.topics[idx].name, srv.allocator)
		delete(subs^, srv.allocator)
		last := len(srv.topics) - 1
		srv.topics[idx] = srv.topics[last]
		srv.topics = srv.topics[:last]
	}
}

// subscribe adds c to topic (idempotent) [high].
@(require_results)
subscribe :: proc(c: ^Conn, topic: string) -> Error {
	if c == nil || c.server == nil || c.cleaned {
		return .Closed
	}
	for existing in c.subs {
		if existing == topic {
			return .None
		}
	}
	srv := c.server
	idx := ensure_topic(srv, topic)
	if idx < 0 {
		return .Out_Of_Memory
	}
	grown_subs, ok := buf_append_conn(srv.topics[idx].subs, c, srv.allocator)
	if !ok {
		return .Out_Of_Memory
	}
	srv.topics[idx].subs = grown_subs
	cloned, cok := clone_string(topic, c.allocator)
	if !cok {
		return .Out_Of_Memory
	}
	need := len(c.subs) + 1
	grown_names, aerr := make([]string, need, c.allocator)
	if aerr != nil {
		free_string(cloned, c.allocator)
		return .Out_Of_Memory
	}
	copy(grown_names, c.subs)
	grown_names[len(c.subs)] = cloned
	delete(c.subs, c.allocator)
	c.subs = grown_names
	return .None
}

// unsubscribe removes c from topic (idempotent) [high].
@(require_results)
unsubscribe :: proc(c: ^Conn, topic: string) -> Error {
	if c == nil || c.server == nil {
		return .Invalid
	}
	found := false
	for i in 0 ..< len(c.subs) {
		if c.subs[i] == topic {
			free_string(c.subs[i], c.allocator)
			c.subs[i] = c.subs[len(c.subs) - 1]
			c.subs = c.subs[:len(c.subs) - 1]
			found = true
			break
		}
	}
	if found {
		topic_remove_sub(c.server, topic, c)
	}
	return .None
}

// subscriber_count reports how many connections subscribe to topic.
subscriber_count :: proc(srv: ^Server, topic: string) -> int {
	if srv == nil {
		return 0
	}
	idx := topic_index(srv, topic)
	if idx < 0 {
		return 0
	}
	return len(srv.topics[idx].subs)
}

// publish_from queues one delivery per subscriber into that
// subscriber's own queue (registering it dirty on first use).
// The post-hook drain then sends each subscriber's whole backlog
// as one corked batch. Returns the queued delivery count.
publish_from :: proc(srv: ^Server, topic: string, kind: Message_Kind, data: []u8) -> int {
	idx := topic_index(srv, topic)
	if idx < 0 {
		return 0
	}
	count := 0
	for sub in srv.topics[idx].subs {
		if sub.cleaned || sub.dead {
			continue
		}
		copied, aerr := make([]u8, len(data), srv.allocator)
		if aerr != nil {
			continue
		}
		copy(copied, data)
		if len(sub.pub_queue) == 0 {
			dirty, derr := buf_append_conn(srv.pub_dirty, sub, srv.allocator)
			if !derr {
				delete(copied, srv.allocator)
				continue
			}
			srv.pub_dirty = dirty
		}
		grown, gerr := make([]Pending_Publish, len(sub.pub_queue) + 1, srv.allocator)
		if gerr != nil {
			delete(copied, srv.allocator)
			continue
		}
		copy(grown, sub.pub_queue)
		grown[len(sub.pub_queue)] = Pending_Publish{kind = kind, data = copied}
		delete(sub.pub_queue, srv.allocator)
		sub.pub_queue = grown
		count += 1
	}
	return count
}

// remove_dirty unregisters c from the dirty-subscriber list.
remove_dirty :: proc(srv: ^Server, c: ^Conn) {
	for i in 0 ..< len(srv.pub_dirty) {
		if srv.pub_dirty[i] == c {
			srv.pub_dirty[i] = srv.pub_dirty[len(srv.pub_dirty) - 1]
			srv.pub_dirty = srv.pub_dirty[:len(srv.pub_dirty) - 1]
			return
		}
	}
}

// publish queues a Text delivery to every subscriber of topic
// (including c when subscribed), batched to the next loop
// iteration boundary. Returns the queued delivery count [high].
publish :: proc(c: ^Conn, topic: string, msg: string) -> int {
	if c == nil || c.server == nil {
		return 0
	}
	return publish_from(c.server, topic, .Text, transmute([]u8)msg)
}

// publish_binary is publish for Binary messages [high].
publish_binary :: proc(c: ^Conn, topic: string, msg: []u8) -> int {
	if c == nil || c.server == nil {
		return 0
	}
	return publish_from(c.server, topic, .Binary, msg)
}

// server_publish queues a Text delivery from the server itself.
server_publish :: proc(srv: ^Server, topic: string, msg: string) -> int {
	if srv == nil {
		return 0
	}
	return publish_from(srv, topic, .Text, transmute([]u8)msg)
}

// server_publish_binary queues a Binary delivery from the server.
server_publish_binary :: proc(srv: ^Server, topic: string, msg: []u8) -> int {
	if srv == nil {
		return 0
	}
	return publish_from(srv, topic, .Binary, msg)
}

// drain_pending sends every subscriber's queued publications as
// one corked batch per subscriber. Runs only from the server post
// hook, so a burst of publishes inside one iteration is delivered
// together at its boundary: cork, encode all, one flush (plus any
// cork-overflow flushes for very large backlogs) per subscriber.
drain_pending :: proc(srv: ^Server) {
	dirty := srv.pub_dirty
	srv.pub_dirty = nil
	for c in dirty {
		queue := c.pub_queue
		c.pub_queue = nil
		if len(queue) > 0 && !c.cleaned && !c.dead {
			corked := loop.cork(srv.loop_ptr, c.sock) == .None
			for job in queue {
				if !c.cleaned && !c.dead && !c.close_sent && c.state == .Open {
					_, _ = send_message(c, job.kind, job.data)
				}
				delete(job.data, srv.allocator)
			}
			if corked && !c.cleaned {
				_ = loop.uncork(srv.loop_ptr, c.sock)
			}
		} else {
			for job in queue {
				delete(job.data, srv.allocator)
			}
		}
		delete(queue, srv.allocator)
	}
	delete(dirty, srv.allocator)
}
