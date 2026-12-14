package ws

// High-level WebSocket connection: transport setup through onaz:net/http
// (which reuses onaz:net/dial for TCP and onaz:crypto/tls12 for wss),
// opening handshake, masked client frames, fragmented message assembly,
// automatic pong replies and the close handshake.

import "base:runtime"
import "core:crypto"
import "core:encoding/base64"
import "core:strings"
import "onaz:net/http"

// Conn is one open WebSocket client connection. The zero value is closed.
// A Conn owns its transport and reusable message assembly buffer; call
// conn_destroy when done. Do not copy a live Conn.
Conn :: struct {
	transport:        http.Conn,
	allocator:        runtime.Allocator,
	open:             bool,
	close_sent:       bool,
	close_received:   bool,
	max_message_size: u64,
	subprotocol:      string,
	rbuf:             [READ_BUFFER_SIZE]u8,
	wbuf:             [WRITE_CHUNK_SIZE]u8,
	ctrl:             [MAX_CONTROL_PAYLOAD]u8,
	frame_hdr_buf:    [14]u8,
	rpos:             int,
	rend:             int,
	msg_opcode:       Opcode,
	msg_active:       bool,
	msg_size:         u64,
	msg_buf:          [dynamic]u8,
	utf8:             UTF8_State,
}


perform_handshake :: proc(c: ^Conn, parsed: http.Parsed_Url, opts: Connect_Options) -> Error {
	nonce: [16]u8
	crypto.rand_bytes(nonce[:])
	key_buf: [24]u8
	key_encoded, kerr := base64.encode_into_buf(key_buf[:], nonce[:])
	if kerr != nil {
		return .Out_Of_Memory
	}
	key_b64 := transmute(string)key_encoded
	host, herr := format_host_header(parsed, c.allocator)
	if herr != .None {
		return herr
	}
	defer delete(host, c.allocator)
	target, terr := format_request_target(parsed, c.allocator)
	if terr != .None {
		return terr
	}
	defer delete(target, c.allocator)
	request_builder := strings.builder_make(c.allocator)
	defer strings.builder_destroy(&request_builder)
	req := Handshake_Request{
		host         = host,
		path         = target,
		key          = key_b64,
		subprotocols = opts.subprotocols,
		headers      = opts.headers,
	}
	if rerr := handshake_request_write(&request_builder, req); rerr != .None {
		return rerr
	}
	head := strings.to_string(request_builder)
	if werr := transport_write(c, transmute([]u8)head); werr != .None {
		return werr
	}
	response_buf, aerr := make([]u8, MAX_HANDSHAKE_RESPONSE_BYTES, c.allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(response_buf, c.allocator)
	n, read_err := read_handshake_head(c, response_buf)
	if read_err != .None {
		return read_err
	}
	res, check_err := handshake_response_check(response_buf[:n], key_b64)
	if check_err != .None {
		return check_err
	}
	if res.has_subprotocol {
		offered := false
		for sp in opts.subprotocols {
			if sp == res.subprotocol {
				offered = true
				break
			}
		}
		if !offered {
			return .Handshake
		}
		clone, cerr := strings.clone(res.subprotocol, c.allocator)
		if cerr != nil {
			return .Out_Of_Memory
		}
		c.subprotocol = clone
	}
	return .None
}

// connect opens a WebSocket client connection to a ws:// or wss:// URL,
// performs the opening handshake, and returns a ready Conn. opts supplies
// optional subprotocols, extra headers, max_message_size and transport
// timeouts/trust roots (see Connect_Options). On failure Conn is zero and
// the error is one of the package's Error values.
@(require_results)
connect :: proc(url: string, opts := CONNECT_DEFAULT, allocator := context.allocator) -> (conn: Conn, err: Error) {
	c: Conn
	c.allocator = allocator
	c.max_message_size = opts.max_message_size
	if c.max_message_size == 0 {
		c.max_message_size = DEFAULT_MAX_MESSAGE_SIZE
	}
	parsed, normalized, is_tls, uerr := parse_ws_url(url, allocator)
	if uerr != .None {
		return {}, uerr
	}
	defer delete(normalized, allocator)
	dial_opts := http.Dial_Options{
		connect_timeout = opts.connect_timeout,
		read_timeout    = opts.read_timeout,
		write_timeout   = opts.write_timeout,
		tls_root_store  = opts.tls_root_store,
	}
	if herr := http.dial_with_options(&c.transport, normalized, dial_opts, allocator); herr != nil {
		map_err := map_connect_error(herr, is_tls)
		conn_destroy(&c)
		return {}, map_err
	}
	// The handshake borrows c only for the duration of the call; the
	// explicit conversion satisfies the escape checker for http.read_some
	// whose cross-package body it cannot see.
	if herr := perform_handshake((^Conn)(rawptr(&c)), parsed, opts); herr != .None {
		conn_destroy(&c)
		return {}, herr
	}
	c.open = true
	return c, .None
}

mark_transport_failed :: proc(c: ^Conn) {
	c.open = false
}

write_frame :: proc(c: ^Conn, opcode: Opcode, payload: []u8, fin: bool) -> Error {
	if c == nil || !c.open {
		return .Closed
	}
	mask_key: [4]u8
	crypto.rand_bytes(mask_key[:])
	hlen, herr := encode_frame_header(c.frame_hdr_buf[:], opcode, len(payload), mask_key, fin, true)
	if herr != .None {
		return herr
	}
	if werr := transport_write(c, c.frame_hdr_buf[:hlen]); werr != .None {
		mark_transport_failed(c)
		return werr
	}
	if len(payload) == 0 {
		return .None
	}
	offset := 0
	sent := 0
	for sent < len(payload) {
		take := min(WRITE_CHUNK_SIZE, len(payload) - sent)
		copy(c.wbuf[:take], payload[sent:sent + take])
		mask_apply(c.wbuf[:take], mask_key, offset)
		if werr := transport_write(c, c.wbuf[:take]); werr != .None {
			mark_transport_failed(c)
			return werr
		}
		offset += take
		sent += take
	}
	return .None
}

// send_text sends s as one complete masked Text frame. Invalid UTF-8 is
// rejected with Error.UTF8 before anything is written.
@(require_results)
send_text :: proc(c: ^Conn, s: string) -> Error {
	if c == nil || !c.open || c.close_sent {
		return .Closed
	}
	data := transmute([]u8)s
	if !utf8_validate(data) {
		return .UTF8
	}
	return write_frame(c, .Text, data, true)
}

// send_binary sends b as one complete masked Binary frame.
@(require_results)
send_binary :: proc(c: ^Conn, b: []u8) -> Error {
	if c == nil || !c.open || c.close_sent {
		return .Closed
	}
	return write_frame(c, .Binary, b, true)
}

// send_ping sends a masked Ping control frame (payload at most 125 bytes).
@(require_results)
send_ping :: proc(c: ^Conn, payload: []u8 = nil) -> Error {
	if c == nil || !c.open || c.close_sent {
		return .Closed
	}
	if len(payload) > MAX_CONTROL_PAYLOAD {
		return .Protocol
	}
	return write_frame(c, .Ping, payload, true)
}

// selected_subprotocol returns the subprotocol chosen by the server, or
// the empty string when the server selected none.
selected_subprotocol :: proc(c: ^Conn) -> string {
	if c == nil {
		return ""
	}
	return c.subprotocol
}

read_frame_header :: proc(c: ^Conn) -> (hdr: Frame_Header, err: Error) {
	if rerr := read_exact(c, c.frame_hdr_buf[:2]); rerr != .None {
		return {}, rerr
	}
	len7 := c.frame_hdr_buf[1] & 0x7f
	extra := 0
	if len7 == 126 {
		extra = 2
	} else if len7 == 127 {
		extra = 8
	}
	if (c.frame_hdr_buf[1] & 0x80) != 0 {
		extra += 4
	}
	if extra > 0 {
		if rerr := read_exact(c, c.frame_hdr_buf[2:2 + extra]); rerr != .None {
			return {}, rerr
		}
	}
	decoded, _, derr := frame_header_decode(c.frame_hdr_buf[:2 + extra])
	if derr == .Need_More {
		return {}, .Protocol
	}
	if derr != .None {
		return {}, derr
	}
	return decoded, .None
}

close_code_for_error :: proc(err: Error) -> u16 {
	switch err {
	case .Too_Large:
		return 1009
	case .UTF8:
		return 1007
	case .Protocol:
		return 1002
	case .None, .Transport, .TLS, .Handshake, .Closed, .Out_Of_Memory, .Bad_Url,
	     .Unsupported_Scheme, .Need_More, .Buffer_Too_Small:
		return 0
	}
	return 0
}

fail_connection :: proc(c: ^Conn, err: Error, code: u16) -> Error {
	if c == nil {
		return err
	}
	if c.open && code >= 1000 && !c.close_sent {
		payload: [2]u8
		payload[0] = u8(code >> 8)
		payload[1] = u8(code)
		_ = write_frame(c, .Close, payload[:], true)
		c.close_sent = true
	}
	if c.transport.open {
		http.close(&c.transport)
	}
	c.open = false
	c.msg_active = false
	return err
}

parse_close_payload :: proc(payload: []u8) -> (code: u16, reason: []u8, err: Error) {
	if len(payload) == 0 {
		return 1005, nil, .None
	}
	if len(payload) == 1 {
		return 0, nil, .Protocol
	}
	code = (u16(payload[0]) << 8) | u16(payload[1])
	if !close_code_valid(code) {
		return 0, nil, .Protocol
	}
	reason = payload[2:]
	if !utf8_validate(reason) {
		return 0, nil, .UTF8
	}
	return code, reason, .None
}

send_close_reply :: proc(c: ^Conn, code: u16) -> Error {
	payload: [2]u8
	plen := 0
	if code != 1005 {
		payload[0] = u8(code >> 8)
		payload[1] = u8(code)
		plen = 2
	}
	if werr := write_frame(c, .Close, payload[:plen], true); werr != .None {
		return werr
	}
	c.close_sent = true
	return .None
}

clone_bytes :: proc(data: []u8, allocator: runtime.Allocator) -> (out: []u8, err: Error) {
	if len(data) == 0 {
		return nil, .None
	}
	cloned, aerr := make([]u8, len(data), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(cloned, data)
	return cloned, .None
}

handle_close_frame :: proc(c: ^Conn, hdr: Frame_Header, allocator: runtime.Allocator) -> (Message, Error) {
	plen := int(hdr.payload_len)
	if rerr := read_exact(c, c.ctrl[:plen]); rerr != .None {
		return {}, fail_connection(c, rerr, 0)
	}
	code, reason, perr := parse_close_payload(c.ctrl[:plen])
	if perr != .None {
		return {}, fail_connection(c, perr, close_code_for_error(perr))
	}
	c.close_received = true
	if !c.close_sent {
		if werr := send_close_reply(c, code); werr != .None {
			return {}, fail_connection(c, werr, 0)
		}
	}
	data, cerr := clone_bytes(reason, allocator)
	if cerr != .None {
		return {}, fail_connection(c, cerr, 0)
	}
	return Message{kind = .Close, data = data, close_code = code}, .None
}

check_message_size :: proc(c: ^Conn, payload_len: u64) -> Error {
	limit := c.max_message_size
	if limit > u64(max(int)) {
		limit = u64(max(int))
	}
	if payload_len > limit {
		return .Too_Large
	}
	if c.msg_size > limit - payload_len {
		return .Too_Large
	}
	return .None
}

append_fragment_payload :: proc(c: ^Conn, payload_len: u64, validate_text: bool) -> Error {
	if serr := check_message_size(c, payload_len); serr != .None {
		return serr
	}
	old_len := len(c.msg_buf)
	add := int(payload_len)
	if rerr := resize(&c.msg_buf, old_len + add); rerr != nil {
		return .Out_Of_Memory
	}
	if rerr := read_exact(c, c.msg_buf[old_len:old_len + add]); rerr != .None {
		return rerr
	}
	if validate_text && !utf8_validate_stream(&c.utf8, c.msg_buf[old_len:old_len + add]) {
		return .UTF8
	}
	c.msg_size += payload_len
	return .None
}

recv_data_frame :: proc(c: ^Conn, hdr: Frame_Header, allocator: runtime.Allocator) -> (msg: Message, done: bool, err: Error) {
	switch hdr.opcode {
	case .Text, .Binary:
		if c.msg_active {
			return {}, false, .Protocol
		}
		kind: Message_Kind = .Text if hdr.opcode == .Text else .Binary
		if hdr.fin {
			if serr := check_message_size(c, hdr.payload_len); serr != .None {
				return {}, false, serr
			}
			data, aerr := make([]u8, int(hdr.payload_len), allocator)
			if aerr != nil {
				return {}, false, .Out_Of_Memory
			}
			if rerr := read_exact(c, data); rerr != .None {
				delete(data, allocator)
				return {}, false, rerr
			}
			if kind == .Text && !utf8_validate(data) {
				delete(data, allocator)
				return {}, false, .UTF8
			}
			return Message{kind = kind, data = data}, true, .None
		}
		c.msg_active = true
		c.msg_opcode = hdr.opcode
		c.msg_size = 0
		c.utf8 = {}
		clear(&c.msg_buf)
		if aerr := append_fragment_payload(c, hdr.payload_len, kind == .Text); aerr != .None {
			return {}, false, aerr
		}
		return {}, false, .None
	case .Continuation:
		if !c.msg_active {
			return {}, false, .Protocol
		}
		if aerr := append_fragment_payload(c, hdr.payload_len, c.msg_opcode == .Text); aerr != .None {
			return {}, false, aerr
		}
		if !hdr.fin {
			return {}, false, .None
		}
		kind: Message_Kind = .Text if c.msg_opcode == .Text else .Binary
		if kind == .Text && !utf8_validate_finish(&c.utf8) {
			return {}, false, .UTF8
		}
		data, cerr := clone_bytes(c.msg_buf[:], allocator)
		if cerr != .None {
			return {}, false, cerr
		}
		clear(&c.msg_buf)
		c.msg_active = false
		c.msg_size = 0
		return Message{kind = kind, data = data}, true, .None
	case .Close, .Ping, .Pong:
		return {}, false, .Protocol
	}
	return {}, false, .Protocol
}

// recv reads frames until one complete Text, Binary or Close message is
// assembled. Ping frames are answered automatically with Pong, Pong is
// ignored, fragmentation is reassembled, text payloads are UTF-8
// validated, and strict server-frame checks are enforced. The returned
// Message.data is allocated with allocator and owned by the caller.
@(require_results)
recv :: proc(c: ^Conn, allocator := context.allocator) -> (msg: Message, err: Error) {
	if c == nil || !c.open || c.close_received {
		return {}, .Closed
	}
	for {
		hdr, herr := read_frame_header(c)
		if herr != .None {
			if herr == .Closed || herr == .Transport || herr == .TLS {
				if c.transport.open {
					http.close(&c.transport)
				}
				c.open = false
				return {}, herr
			}
			return {}, fail_connection(c, herr, close_code_for_error(herr))
		}
		if hdr.masked {
			return {}, fail_connection(c, .Protocol, 1002)
		}
		switch hdr.opcode {
		case .Ping:
			plen := int(hdr.payload_len)
			if rerr := read_exact(c, c.ctrl[:plen]); rerr != .None {
				return {}, fail_connection(c, rerr, 0)
			}
			if werr := write_frame(c, .Pong, c.ctrl[:plen], true); werr != .None {
				return {}, fail_connection(c, werr, 0)
			}
		case .Pong:
			plen := int(hdr.payload_len)
			if rerr := read_exact(c, c.ctrl[:plen]); rerr != .None {
				return {}, fail_connection(c, rerr, 0)
			}
		case .Close:
			return handle_close_frame(c, hdr, allocator)
		case .Text, .Binary, .Continuation:
			frame_msg, done, derr := recv_data_frame(c, hdr, allocator)
			if derr != .None {
				return {}, fail_connection(c, derr, close_code_for_error(derr))
			}
			if done {
				return frame_msg, .None
			}
		}
	}
}

build_close_payload :: proc(buf: []u8, code: u16, reason: string) -> (n: int, err: Error) {
	if len(buf) < MAX_CONTROL_PAYLOAD {
		return 0, .Buffer_Too_Small
	}
	if code == 1005 {
		if len(reason) > 0 {
			return 0, .Protocol
		}
		return 0, .None
	}
	if !close_code_valid(code) {
		return 0, .Protocol
	}
	if len(reason) > MAX_CONTROL_PAYLOAD - 2 {
		return 0, .Protocol
	}
	reason_bytes := transmute([]u8)reason
	if !utf8_validate(reason_bytes) {
		return 0, .UTF8
	}
	buf[0] = u8(code >> 8)
	buf[1] = u8(code)
	copy(buf[2:2 + len(reason_bytes)], reason_bytes)
	return 2 + len(reason_bytes), .None
}

close_transport :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	if c.transport.open {
		http.close(&c.transport)
	}
	c.open = false
}

// close sends a masked Close frame with code and reason (default 1000 and
// empty), waits for the peer's Close reply while answering any Ping, and
// then closes the underlying transport. It is idempotent; call
// conn_destroy afterwards to release the connection's buffers.
@(require_results)
close :: proc(c: ^Conn, code: u16 = 1000, reason: string = "") -> Error {
	if c == nil || !c.open {
		return .None
	}
	if c.close_received {
		close_transport(c)
		return .None
	}
	payload: [MAX_CONTROL_PAYLOAD]u8
	plen, perr := build_close_payload(payload[:], code, reason)
	if perr != .None {
		return perr
	}
	if !c.close_sent {
		if werr := write_frame(c, .Close, payload[:plen], true); werr != .None {
			close_transport(c)
			return werr
		}
		c.close_sent = true
	}
	for !c.close_received {
		msg, rerr := recv(c, c.allocator)
		if rerr != .None {
			close_transport(c)
			if rerr == .Closed || rerr == .Transport || rerr == .TLS {
				return .None
			}
			return rerr
		}
		if len(msg.data) > 0 {
			delete(msg.data, c.allocator)
		}
	}
	close_transport(c)
	return .None
}

// conn_destroy closes the transport if still open and frees every buffer
// owned by c; c becomes the valid zero (closed) Conn. It is idempotent.
conn_destroy :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	if c.transport.open {
		http.close(&c.transport)
	}
	if len(c.subprotocol) > 0 {
		delete(c.subprotocol, c.allocator)
	}
	delete(c.msg_buf)
	c^ = Conn{}
}
