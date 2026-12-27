package ws_server

// Async client (client role, masking) on net/loop, ws:// only.
// Addresses are resolved by the caller: connect takes a resolved
// net.Endpoint. That keeps the loop thread free of DNS I/O;
// onaz:net/dns provides dns.resolve (blocking, run it off the loop
// thread) and its Query state machine for callers who drive
// resolution themselves. connect_url parses a ws:// URL for the
// Host header and request target and pairs it with the caller's
// resolved endpoint.

import "core:crypto"
import "core:encoding/base64"
import "core:net"
import "core:strings"
import hp "onaz:net/http/parse"
import loop "onaz:net/loop"
import wc "onaz:net/ws/codec"

// fail_client notifies and closes at once. It must not touch c
// after notify_close (a handler may terminate, freeing c via the
// nested cleanup that the outer cleanup already scheduled) — the
// captured loop/socket locals keep the close safe regardless.
fail_client :: proc(c: ^Conn, code: u16) {
	l := c.loop_ptr
	s := c.sock
	if c.cleaned {
		return
	}
	c.dead = true
	notify_close(c, code, nil)
	loop.close(l, s)
}

// client_write_handshake sends the upgrade request at transport
// open. Runs from the loop on_open hook.
client_write_handshake :: proc(c: ^Conn) {
	a := conn_allocator(c)
	if c.ext == nil || c.ext.client == nil {
		fail_client(c, 1011)
		return
	}
	e := c.ext.client
	nonce: [16]u8
	crypto.rand_bytes(nonce[:])
	encoded, berr := base64.encode_into_buf(e.hs_key_buf[:], nonce[:])
	if berr != nil {
		fail_client(c, 1011)
		return
	}
	e.hs_key_len = len(encoded)
	e.hs_key = transmute(string)e.hs_key_buf[:e.hs_key_len]
	extensions: []u8
	ext_owned: string
	if e.client_deflate {
		formatted, ferr := wc.deflate_params_format(e.offer, a)
		if ferr != .None {
			fail_client(c, 1011)
			return
		}
		ext_owned = formatted
		extensions = transmute([]u8)formatted
	}
	defer free_string(ext_owned, a)
	converted, aerr := make([]wc.Header, len(e.offered_hdr), a)
	if aerr != nil {
		fail_client(c, 1011)
		return
	}
	defer delete(converted, a)
	for h, i in e.offered_hdr {
		converted[i] = wc.Header{name = transmute([]u8)h.name, value = transmute([]u8)h.value}
	}
	b := strings.builder_make(a)
	defer strings.builder_destroy(&b)
	creq := wc.Client_Request{
		host = e.host,
		path = e.path,
		key = e.hs_key,
		subprotocols = e.offered_sp,
		extensions = extensions,
		headers = converted,
	}
	if werr := wc.client_request_write(&b, creq); werr != .None {
		fail_client(c, 1002)
		return
	}
	head := strings.to_string(b)
	if rwerr := raw_write(c, transmute([]u8)head); rwerr != .None {
		fail_client(c, 1006)
	}
}

// try_client_handshake parses c.hs_buf for the 101 response and, on
// success, opens the connection and feeds any leftover frame bytes.
try_client_handshake :: proc(c: ^Conn, prev_len: int) -> Error {
	if c.ext == nil {
		return .Buffer_Too_Small
	}
	e := c.ext
	cs := e.client
	hdrs: [32]hp.Header
	line: hp.Response_Line
	consumed, status := hp.parse_response(e.hs_buf, &line, hdrs[:], prev_len, conn_handshake_max(c))
	if status == .Incomplete {
		if len(e.hs_buf) > conn_handshake_max(c) {
			fail_client(c, 1002)
			return .Handshake
		}
		return .Buffer_Too_Small
	}
	if status != .Complete || line.status != 101 {
		fail_client(c, 1002)
		return .Handshake
	}
	converted: [32]wc.Header
	count := line.header_count
	if count < 0 || count > len(converted) {
		fail_client(c, 1002)
		return .Handshake
	}
	for i in 0 ..< count {
		converted[i] = wc.Header{name = transmute([]u8)hdrs[i].name, value = transmute([]u8)hdrs[i].value}
	}
	cres, verr := wc.client_response_validate(converted[:count], cs.hs_key)
	if verr != .None {
		fail_client(c, 1002)
		return .Handshake
	}
	negotiated := false
	params: wc.Permessage_Deflate
	if cres.has_extensions {
		if !cs.client_deflate {
			fail_client(c, 1002)
			return .Handshake
		}
		resp_params, found, derr := wc.deflate_params_parse(cres.extensions)
		if derr != .None || !found {
			fail_client(c, 1002)
			return .Handshake
		}
		if cerr := wc.deflate_response_check(cs.offer, resp_params); cerr != .None {
			fail_client(c, 1002)
			return .Handshake
		}
		negotiated = true
		params = resp_params
	}
	copts := wc.Options{max_message = c.max_payload, permessage_deflate = negotiated, deflate = params}
	codec, made := codec_new(.Client, copts, conn_allocator(c))
	if !made {
		fail_client(c, 1002)
		return .Handshake
	}
	e.codec = codec
	if cres.has_subprotocol {
		if cloned, ok := clone_string(transmute(string)cres.subprotocol, conn_allocator(c)); ok {
			e.selected_sp = cloned
		}
	}
	c.codec_ready = true
	c.deflate_on = negotiated
	c.state = .Open
	leftover := e.hs_buf[consumed:]
	arm_idle(c)
	h := conn_handlers(c)
	if h.on_open != nil {
		h.on_open(h.user_data, c)
	}
	if c.cleaned {
		return .Closed
	}
	// leftover points into hs_buf, so the buffer goes after it.
	if len(leftover) > 0 {
		process_feed(c, leftover)
	}
	if !c.cleaned {
		delete(e.hs_buf, conn_allocator(c))
		e.hs_buf = nil
	}
	return .None
}

host_path_valid :: proc(host: string, path: string) -> bool {
	if len(host) == 0 || len(path) == 0 || path[0] != '/' {
		return false
	}
	for i in 0 ..< len(host) {
		if host[i] <= 0x20 || host[i] == 0x7f {
			return false
		}
	}
	for i in 0 ..< len(path) {
		if path[i] <= 0x20 || path[i] == 0x7f {
			return false
		}
	}
	return true
}

// connect starts an async ws:// connection to a resolved endpoint
// [high]. host is the Host header value (authority, optionally with
// port) and path the request target. The handshake is written when
// the transport connects; handlers.on_open fires after the 101
// validates. Options slices are cloned, so the caller may free
// them on return. The Conn is freed when the loop closes its
// socket: retain nothing past the on_close handler call.
@(require_results)
connect :: proc(l: ^loop.Loop, ep: net.Endpoint, host: string, path: string, opts := CLIENT_DEFAULT, allocator := context.allocator) -> (^Conn, Error) {
	if l == nil || ep.port == 0 || !host_path_valid(host, path) {
		return nil, .Invalid
	}
	norm, ok := normalize_client_options(opts)
	if !ok {
		return nil, .Invalid
	}
	if _, herr := ensure_hub(l, allocator); herr != .None {
		return nil, herr
	}
	c, aerr := new(Conn, allocator)
	if aerr != nil || c == nil {
		return nil, .Out_Of_Memory
	}
	c^ = Conn{
		loop_ptr = l,
		role = .Client,
		state = .Handshake,
		client_pos = NO_POS,
		dirty_pos = NO_POS,
		bp_limit = norm.max_backpressure,
		close_on_bp = norm.close_on_backpressure_limit,
		idle_secs = norm.idle_timeout_secs,
		ping_on_idle = norm.ping_on_idle,
	}
	e, eaerr := new(Conn_Ext, allocator)
	if eaerr != nil || e == nil {
		free(c, allocator)
		return nil, .Out_Of_Memory
	}
	e^ = Conn_Ext{}
	e.allocator = allocator
	c.ext = e
	cs, cserr := new(Client_State, allocator)
	if cserr != nil || cs == nil {
		free_conn(c)
		return nil, .Out_Of_Memory
	}
	e.client = cs
	c.max_payload = norm.max_payload
	cs.handshake_max = norm.handshake_max_bytes
	cs.close_timeout_secs = norm.close_timeout_secs
	cs.handlers = norm.handlers
	c.handlers = &cs.handlers
	cs.client_deflate = norm.permessage_deflate
	if norm.permessage_deflate {
		cs.offer = wc.Permessage_Deflate{server_no_context_takeover = true, client_no_context_takeover = true}
	}
	clone_ok := true
	if cloned, cok := clone_string(host, allocator); cok {
		cs.host = cloned
	} else {
		clone_ok = false
	}
	if clone_ok {
		if cloned, cok := clone_string(path, allocator); cok {
			cs.path = cloned
		} else {
			clone_ok = false
		}
	}
	if clone_ok && len(norm.subprotocols) > 0 {
		sp, serr := make([]string, len(norm.subprotocols), allocator)
		if serr != nil {
			clone_ok = false
		} else {
			cs.offered_sp = sp
			for s, i in norm.subprotocols {
				if cloned, cok := clone_string(s, allocator); cok {
					cs.offered_sp[i] = cloned
				} else {
					clone_ok = false
					break
				}
			}
		}
	}
	if clone_ok && len(norm.headers) > 0 {
		hdrs, herr := make([]Header, len(norm.headers), allocator)
		if herr != nil {
			clone_ok = false
		} else {
			cs.offered_hdr = hdrs
			for h, i in norm.headers {
				nm, nok := clone_string(h.name, allocator)
				val, vok := clone_string(h.value, allocator)
				if !nok || !vok {
					free_string(nm, allocator)
					free_string(val, allocator)
					clone_ok = false
					break
				}
				cs.offered_hdr[i] = Header{name = nm, value = val}
			}
		}
	}
	if !clone_ok {
		free_conn(c)
		return nil, .Out_Of_Memory
	}
	cs.client_ctx = loop.Context{
		ext_size = size_of(rawptr),
		max_backpressure = norm.max_backpressure,
		on_open = hook_open,
		on_data = hook_data,
		on_writable = hook_writable,
		on_close = hook_close,
		on_end = hook_end,
		on_timeout = hook_timeout,
		on_connect_error = hook_connect_error,
	}
	sock, lerr := loop.connect(l, &cs.client_ctx, ep)
	if lerr != .None {
		free_conn(c)
		return nil, map_loop_error(lerr)
	}
	c.sock = sock
	if !store_conn(l, sock, c) {
		loop.close(l, sock)
		free_conn(c)
		return nil, .Invalid
	}
	return c, .None
}

// connect_url parses a ws:// URL (any other scheme, including wss,
// is Unsupported) for its authority and request target, and pairs
// them with the caller's resolved endpoint [high]. Userinfo in the
// authority is rejected. The endpoint's port should match the URL
// authority's port when one is present.
@(require_results)
connect_url :: proc(l: ^loop.Loop, url: string, ep: net.Endpoint, opts := CLIENT_DEFAULT, allocator := context.allocator) -> (^Conn, Error) {
	sep := strings.index(url, "://")
	if sep < 0 {
		return nil, .Invalid
	}
	scheme := url[:sep]
	if !eq_ascii_ignore_case(scheme, "ws") {
		return nil, .Unsupported
	}
	rest := url[sep + 3:]
	auth_end := len(rest)
	for i in 0 ..< len(rest) {
		if rest[i] == '/' || rest[i] == '?' || rest[i] == '#' {
			auth_end = i
			break
		}
	}
	authority := rest[:auth_end]
	if len(authority) == 0 || strings.contains(authority, "@") {
		return nil, .Invalid
	}
	target := rest[auth_end:]
	if hash := strings.index(target, "#"); hash >= 0 {
		target = target[:hash]
	}
	path := target
	if len(path) == 0 {
		path = "/"
	} else if path[0] == '?' {
		buf, berr := make([]u8, len(path) + 1, allocator)
		if berr != nil {
			return nil, .Out_Of_Memory
		}
		buf[0] = '/'
		copy(buf[1:], transmute([]u8)path)
		defer delete(buf, allocator)
		return connect(l, ep, authority, transmute(string)buf, opts, allocator)
	}
	if !host_path_valid(authority, path) {
		return nil, .Invalid
	}
	return connect(l, ep, authority, path, opts, allocator)
}

eq_ascii_ignore_case :: proc "contextless" (a: string, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' {
			ca += 'a' - 'A'
		}
		if cb >= 'A' && cb <= 'Z' {
			cb += 'a' - 'A'
		}
		if ca != cb {
			return false
		}
	}
	return true
}