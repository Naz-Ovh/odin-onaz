package ws

// High-level WebSocket connection: transport setup through onaz:net/http
// (which reuses onaz:net/dial for TCP and onaz:crypto/tls12 for wss),
// opening handshake via onaz:net/ws/codec, masked client frames,
// fragmented message assembly handled by the codec feed state machine,
// automatic pong replies and the close handshake.

import "base:runtime"
import "core:crypto"
import "core:encoding/base64"
import "core:strings"
import "onaz:net/http"
import wc "onaz:net/ws/codec"

// Conn is one open WebSocket client connection. The zero value is closed.
// A Conn owns its transport and codec buffers; call conn_destroy when
// done. Do not copy a live Conn.
Conn :: struct {
	transport:    http.Conn,
	allocator:    runtime.Allocator,
	open:         bool,
	close_sent:   bool,
	close_received: bool,
	codec_ready:  bool,
	deflate_negotiated: bool,
	max_message_size: u64,
	subprotocol:  string,
	rbuf:         [READ_BUFFER_SIZE]u8,
	wbuf:         [WRITE_CHUNK_SIZE]u8,
	frame_hdr_buf: [14]u8,
	rpos:         int,
	rend:         int,
	enc_scratch:  []u8,
	codec:        wc.Codec,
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
	offer := wc.Permessage_Deflate{
		server_no_context_takeover = true,
		client_no_context_takeover = true,
	}
	extensions: []u8
	extensions_owned: string
	if opts.permessage_deflate {
		formatted, ferr := wc.deflate_params_format(offer, c.allocator)
		if ferr != .None {
			return .Out_Of_Memory
		}
		extensions_owned = formatted
		extensions = transmute([]u8)formatted
	}
	defer if len(extensions_owned) > 0 {
		delete(extensions_owned, c.allocator)
	}
	request_builder := strings.builder_make(c.allocator)
	defer strings.builder_destroy(&request_builder)
	req := Handshake_Request{
		host         = host,
		path         = target,
		key          = key_b64,
		subprotocols = opts.subprotocols,
		headers      = opts.headers,
		extensions   = extensions,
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
	cres, perr := parse_response_head(response_buf[:n], key_b64)
	if perr != .None {
		return perr
	}
	negotiated := false
	params: wc.Permessage_Deflate
	if cres.has_extensions {
		if !opts.permessage_deflate {
			return .Handshake
		}
		resp_params, found, derr := wc.deflate_params_parse(cres.extensions)
		if derr != .None || !found {
			return .Handshake
		}
		if cerr := wc.deflate_response_check(offer, resp_params); cerr != .None {
			return .Handshake
		}
		negotiated = true
		params = resp_params
	}
	if cres.has_subprotocol {
		selected := transmute(string)cres.subprotocol
		offered := false
		for sp in opts.subprotocols {
			if sp == selected {
				offered = true
				break
			}
		}
		if !offered {
			return .Handshake
		}
		clone, cerr := strings.clone(selected, c.allocator)
		if cerr != nil {
			return .Out_Of_Memory
		}
		c.subprotocol = clone
	}
	max_msg := DEFAULT_MAX_MESSAGE_SIZE
	if opts.max_message_size != 0 {
		max_msg = opts.max_message_size
	}
	if max_msg > u64(max(int)) {
		max_msg = u64(max(int))
	}
	copts := wc.Options{
		max_message        = int(max_msg),
		permessage_deflate = negotiated,
		deflate            = params,
	}
	if cerr := wc.codec_init(&c.codec, .Client, copts, c.allocator); cerr != .None {
		return map_codec_error(cerr)
	}
	c.codec_ready = true
	c.deflate_negotiated = negotiated
	return .None
}

// connect opens a WebSocket client connection to a ws:// or wss:// URL,
// performs the opening handshake, and returns a ready Conn. opts supplies
// optional subprotocols, extra headers, max_message_size, the
// permessage-deflate offer and transport timeouts/trust roots (see
// Connect_Options). On failure Conn is zero and the error is one of the
// package's Error values.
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
	mask_key := wc.generate_mask_key()
	hlen, herr := wc.encode_message_header(c.frame_hdr_buf[:], opcode, len(payload), fin, false, mask_key, true)
	if herr != .None {
		return map_codec_error(herr)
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
		wc.mask_apply(c.wbuf[:take], mask_key, offset)
		if werr := transport_write(c, c.wbuf[:take]); werr != .None {
			mark_transport_failed(c)
			return werr
		}
		offset += take
		sent += take
	}
	return .None
}

write_message_frame :: proc(c: ^Conn, kind: wc.Message_Kind, data: []u8) -> Error {
	if !c.codec_ready || !c.deflate_negotiated || len(data) == 0 {
		opcode := Opcode.Text if kind == .Text else Opcode.Binary
		return write_frame(c, opcode, data, true)
	}
	need := len(data) + len(data) / 8 + 1024
	for _ in 0 ..< 8 {
		if len(c.enc_scratch) < need {
			grown, aerr := make([]u8, need, c.allocator)
			if aerr != nil {
				return .Out_Of_Memory
			}
			delete(c.enc_scratch, c.allocator)
			c.enc_scratch = grown
		}
		n, cerr := wc.encode_message(&c.codec, c.enc_scratch[:need], kind, data, wc.generate_mask_key(), true)
		if cerr == .None {
			return transport_write(c, c.enc_scratch[:n])
		}
		if cerr != .Buffer_Too_Small {
			return map_codec_error(cerr)
		}
		need *= 2
	}
	return .Buffer_Too_Small
}

// send_text sends s as one complete masked Text frame. Invalid UTF-8 is
// rejected with Error.UTF8 before anything is written.
@(require_results)
send_text :: proc(c: ^Conn, s: string) -> Error {
	if c == nil || !c.open || c.close_sent {
		return .Closed
	}
	data := transmute([]u8)s
	if !wc.utf8_validate(data) {
		return .UTF8
	}
	return write_message_frame(c, .Text, data)
}

// send_binary sends b as one complete masked Binary frame.
@(require_results)
send_binary :: proc(c: ^Conn, b: []u8) -> Error {
	if c == nil || !c.open || c.close_sent {
		return .Closed
	}
	return write_message_frame(c, .Binary, b)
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

feed_error_to_ws :: proc(err: wc.Error) -> Error {
	switch err {
	case .None, .Need_More:
		return .None
	case .Too_Large:
		return .Too_Large
	case .UTF8:
		return .UTF8
	case .Protocol, .Handshake, .Deflate, .Invalid_Argument, .Buffer_Too_Small:
		return .Protocol
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Protocol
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
	return err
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

// fill_leftover compacts unread bytes to the front of rbuf and reads
// more from the transport. EOF and transport errors map as in recv.
fill_leftover :: proc(c: ^Conn) -> Error {
	if c.rpos > 0 {
		remaining := c.rend - c.rpos
		copy(c.rbuf[:remaining], c.rbuf[c.rpos:c.rend])
		c.rend = remaining
		c.rpos = 0
	}
	if c.rend >= len(c.rbuf) {
		return .Buffer_Too_Small
	}
	n, eof, herr := http.read_some(&c.transport, c.rbuf[c.rend:])
	if herr != nil {
		return map_stream_error(herr)
	}
	if eof || n <= 0 {
		return .Closed
	}
	c.rend += n
	return .None
}

transport_dead :: proc(c: ^Conn, err: Error) -> Error {
	if err == .Closed || err == .Transport || err == .TLS {
		if c.transport.open {
			http.close(&c.transport)
		}
		c.open = false
	}
	return err
}

// recv reads frames until one complete Text, Binary or Close message is
// assembled by the codec. Ping frames are answered automatically with
// Pong, Pong is ignored, fragmentation is reassembled, text payloads
// are UTF-8 validated, and strict server-frame checks are enforced by
// the codec. The returned Message.data is allocated with allocator
// and owned by the caller.
@(require_results)
recv :: proc(c: ^Conn, allocator := context.allocator) -> (msg: Message, err: Error) {
	if c == nil || !c.open || c.close_received || !c.codec_ready {
		return {}, .Closed
	}
	for {
		if c.rpos >= c.rend {
			if ferr := fill_leftover(c); ferr != .None {
				return {}, transport_dead(c, ferr)
			}
		}
		consumed, ev, cerr := wc.feed(&c.codec, c.rbuf[c.rpos:c.rend])
		c.rpos += consumed
		if cerr != .None && cerr != .Need_More {
			mapped := feed_error_to_ws(cerr)
			return {}, fail_connection(c, mapped, close_code_for_error(mapped))
		}
		if ev == nil {
			if cerr == .Need_More && consumed == 0 {
				if ferr := fill_leftover(c); ferr != .None {
					return {}, transport_dead(c, ferr)
				}
			}
			continue
		}
		switch e in ev {
		case wc.Message:
			data, clerr := clone_bytes(e.data, allocator)
			if clerr != .None {
				return {}, fail_connection(c, clerr, 0)
			}
			kind: Message_Kind = .Text if e.kind == .Text else .Binary
			return Message{kind = kind, data = data}, .None
		case wc.Ping:
			if werr := write_frame(c, .Pong, e.data, true); werr != .None {
				return {}, fail_connection(c, werr, 0)
			}
		case wc.Pong:
		case wc.Close:
			data, clerr := clone_bytes(e.reason, allocator)
			if clerr != .None {
				return {}, fail_connection(c, clerr, 0)
			}
			c.close_received = true
			if !c.close_sent {
				if werr := send_close_reply(c, e.code); werr != .None {
					delete(data, allocator)
					return {}, fail_connection(c, werr, 0)
				}
			}
			return Message{kind = .Close, data = data, close_code = e.code}, .None
		}
	}
}

build_close_payload :: proc(buf: []u8, code: u16, reason: string) -> (n: int, err: Error) {
	if code == 1005 {
		if len(reason) > 0 {
			return 0, .Protocol
		}
		return 0, .None
	}
	nw, cerr := wc.encode_close_payload(buf, code, transmute([]u8)reason)
	if cerr != .None {
		if cerr == .Too_Large {
			return 0, .Protocol
		}
		return 0, map_codec_error(cerr)
	}
	return nw, .None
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
	wc.codec_destroy(&c.codec)
	delete(c.enc_scratch, c.allocator)
	c^ = Conn{}
}