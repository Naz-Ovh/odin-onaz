// Sans-I/O Discord Gateway v10 payload codec plus thin onaz:net/ws driver.
package discord

import "base:runtime"
import "onaz:encoding/njson"
import "onaz:net/ws"

@(private)
map_ws_error :: proc(err: ws.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Closed:
		return .Closed
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Transport, .TLS, .Handshake, .Protocol, .Too_Large, .UTF8, .Bad_Url,
	     .Unsupported_Scheme, .Need_More, .Buffer_Too_Small:
		return .Ws_Error
	}
	return .Ws_Error
}

@(private)
read_raw_clone :: proc(dec: ^Dec, allocator: runtime.Allocator) -> ([]u8, Error) {
	if dec.err != .None {
		return nil, dec.err
	}
	kind := dec_peek(dec)
	if kind == .Null {
		dec_read_null(dec)
		if dec.err != .None {
			return nil, dec.err
		}
		return nil, .None
	}
	raw, rerr := njson.cursor_read_raw(&dec.c)
	if rerr.code != .None {
		dec_fail(dec, rerr)
		return nil, dec.err
	}
	if len(raw) == 0 {
		return nil, .None
	}
	buf, aerr := make([]u8, len(raw), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(buf, raw)
	return buf, .None
}

@(private)
parse_hello_interval :: proc(data: []u8, allocator: runtime.Allocator) -> (i64, Error) {
	dec: Dec
	dec_init(&dec, data, allocator)
	defer dec_destroy(&dec)
	if !dec_enter_object(&dec) {
		return 0, dec.err
	}
	interval := i64(0)
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more {
			break
		}
		switch key {
		case "heartbeat_interval":
			interval = dec_read_i64(&dec)
		case:
			dec_skip(&dec)
		}
		if dec.err != .None {
			return 0, dec.err
		}
	}
	dec_finish(&dec)
	if dec.err != .None {
		return 0, dec.err
	}
	return interval, .None
}

@(private)
parse_bool_value :: proc(data: []u8) -> (bool, bool) {
	c := njson.cursor_init(data)
	v, err := njson.cursor_read_bool(&c)
	if err.code != .None {
		return false, false
	}
	if njson.cursor_finish_trailing(&c).code != .None {
		return false, false
	}
	return v, true
}

// gateway_parse_frame decodes one Gateway v10 JSON frame without building a
// DOM. event and data are owned by allocator and freed by gateway_frame_destroy.
@(require_results)
gateway_parse_frame :: proc(
	data: []u8,
	allocator := context.allocator,
) -> (
	Gateway_Frame,
	Error,
) {
	alloc := resolve_allocator(allocator)
	dec: Dec
	dec_init(&dec, data, alloc)
	defer dec_destroy(&dec)
	frame := Gateway_Frame{allocator = alloc}
	ok := false
	defer if !ok {
		gateway_frame_destroy(&frame)
	}
	if !dec_enter_object(&dec) {
		return {}, dec.err
	}
	has_op := false
	op_num := i64(0)
	first := true
	for {
		key, more := dec_next_field(&dec, &first)
		if !more {
			break
		}
		switch key {
		case "op":
			op_num = dec_read_i64(&dec)
			has_op = true
		case "s":
			if dec_peek(&dec) == .Null {
				dec_read_null(&dec)
				frame.has_sequence = false
			} else {
				frame.sequence = dec_read_i64(&dec)
				frame.has_sequence = true
			}
		case "t":
			replace_owned_string(&frame.event, dec_read_string_owned(&dec), alloc)
		case "d":
			raw, rerr := read_raw_clone(&dec, alloc)
			if rerr != .None {
				return {}, rerr
			}
			if len(frame.data) > 0 {
				runtime.delete(frame.data, alloc)
			}
			frame.data = raw
		case:
			dec_skip(&dec)
		}
		if dec.err != .None {
			return {}, dec.err
		}
	}
	dec_finish(&dec)
	if dec.err != .None {
		return {}, dec.err
	}
	if !has_op {
		return {}, .Invalid_Json
	}
	switch op_num {
	case 0:
		frame.opcode = .Dispatch
	case 1:
		frame.opcode = .Heartbeat
	case 2:
		frame.opcode = .Identify
	case 3:
		frame.opcode = .Presence_Update
	case 4:
		frame.opcode = .Voice_State_Update
	case 6:
		frame.opcode = .Resume
	case 7:
		frame.opcode = .Reconnect
	case 8:
		frame.opcode = .Request_Guild_Members
	case 9:
		frame.opcode = .Invalid_Session
	case 10:
		frame.opcode = .Hello
	case 11:
		frame.opcode = .Heartbeat_Ack
	case:
		return {}, .Invalid_Json
	}
	if frame.opcode == .Hello && len(frame.data) > 0 {
		interval, herr := parse_hello_interval(frame.data, alloc)
		if herr != .None {
			return {}, herr
		}
		frame.heartbeat_interval_ms = interval
	}
	if frame.opcode == .Invalid_Session && len(frame.data) > 0 {
		v, vok := parse_bool_value(frame.data)
		if !vok {
			return {}, .Invalid_Json
		}
		frame.invalid_session_resumable = v
	}
	ok = true
	return frame, .None
}

// gateway_encode_identify encodes an op 2 Identify payload.
@(require_results)
gateway_encode_identify :: proc(
	token: string,
	intents: u64,
	allocator := context.allocator,
) -> (
	[]u8,
	Error,
) {
	if len(token) == 0 {
		return nil, .Invalid_Argument
	}
	w: Jw
	jw_init(&w, allocator)
	jw_byte(&w, '{')
	first := true
	jw_key(&w, &first, "op")
	jw_i64(&w, 2)
	jw_key(&w, &first, "d")
	jw_put(&w, `{"token":`)
	jw_string(&w, token)
	jw_put(&w, `,"intents":`)
	jw_u64(&w, intents)
	jw_put(&w, `,"properties":{"os":"linux","browser":"onaz","device":"onaz"}}`)
	jw_byte(&w, '}')
	if w.err != .None {
		delete(w.buf)
		return nil, w.err
	}
	return w.buf[:], .None
}

// gateway_encode_heartbeat encodes an op 1 Heartbeat payload. A nil sequence
// writes null, meaning no dispatch sequence has been received yet.
@(require_results)
gateway_encode_heartbeat :: proc(
	sequence: Maybe(i64),
	allocator := context.allocator,
) -> (
	[]u8,
	Error,
) {
	w: Jw
	jw_init(&w, allocator)
	jw_byte(&w, '{')
	first := true
	jw_key(&w, &first, "op")
	jw_i64(&w, 1)
	jw_key(&w, &first, "d")
	if value, ok := sequence.?; ok {
		jw_i64(&w, value)
	} else {
		jw_put(&w, "null")
	}
	jw_byte(&w, '}')
	if w.err != .None {
		delete(w.buf)
		return nil, w.err
	}
	return w.buf[:], .None
}

// gateway_encode_resume encodes an op 6 Resume payload.
@(require_results)
gateway_encode_resume :: proc(
	token: string,
	session_id: string,
	sequence: i64,
	allocator := context.allocator,
) -> (
	[]u8,
	Error,
) {
	if len(token) == 0 || len(session_id) == 0 {
		return nil, .Invalid_Argument
	}
	w: Jw
	jw_init(&w, allocator)
	jw_byte(&w, '{')
	first := true
	jw_key(&w, &first, "op")
	jw_i64(&w, 6)
	jw_key(&w, &first, "d")
	jw_put(&w, `{"token":`)
	jw_string(&w, token)
	jw_put(&w, `,"session_id":`)
	jw_string(&w, session_id)
	jw_put(&w, `,"seq":`)
	jw_i64(&w, sequence)
	jw_byte(&w, '}')
	jw_byte(&w, '}')
	if w.err != .None {
		delete(w.buf)
		return nil, w.err
	}
	return w.buf[:], .None
}

// gateway_connect opens a WebSocket connection for a Gateway URL.
@(require_results)
gateway_connect :: proc(
	url: string,
	options := ws.CONNECT_DEFAULT,
	allocator := context.allocator,
) -> (
	Gateway_Client,
	Error,
) {
	if len(url) == 0 {
		return {}, .Invalid_Argument
	}
	alloc := resolve_allocator(allocator)
	conn, werr := ws.connect(url, options, alloc)
	if werr != .None {
		return {}, map_ws_error(werr)
	}
	return Gateway_Client{conn = conn, allocator = alloc, connected = true}, .None
}

// gateway_next_frame receives and decodes the next Gateway frame, updating the
// last sequence number from dispatch frames.
@(require_results)
gateway_next_frame :: proc(
	g: ^Gateway_Client,
	allocator := context.allocator,
) -> (
	Gateway_Frame,
	Error,
) {
	if g == nil || !g.connected {
		return {}, .Closed
	}
	alloc := resolve_allocator(allocator)
	msg, werr := ws.recv(&g.conn, alloc)
	if werr != .None {
		if werr == .Closed {
			g.connected = false
		}
		return {}, map_ws_error(werr)
	}
	defer if len(msg.data) > 0 {
		runtime.delete(msg.data, alloc)
	}
	if msg.kind == .Close {
		g.connected = false
		return {}, .Closed
	}
	frame, perr := gateway_parse_frame(msg.data, alloc)
	if perr != .None {
		return {}, perr
	}
	if frame.has_sequence {
		g.sequence = frame.sequence
		g.has_sequence = true
	}
	return frame, .None
}

// gateway_send_heartbeat sends an op 1 Heartbeat carrying the last sequence.
@(require_results)
gateway_send_heartbeat :: proc(
	g: ^Gateway_Client,
	allocator := context.allocator,
) -> Error {
	if g == nil || !g.connected {
		return .Closed
	}
	alloc := resolve_allocator(allocator)
	seq: Maybe(i64) = nil
	if g.has_sequence {
		seq = g.sequence
	}
	payload, perr := gateway_encode_heartbeat(seq, alloc)
	if perr != .None {
		return perr
	}
	defer runtime.delete(payload, alloc)
	werr := ws.send_text(&g.conn, string(payload))
	if werr != .None {
		if werr == .Closed {
			g.connected = false
		}
		return map_ws_error(werr)
	}
	return .None
}

// gateway_close sends a normal Close frame and releases the connection buffers.
@(require_results)
gateway_close :: proc(g: ^Gateway_Client) -> Error {
	if g == nil {
		return .None
	}
	err: Error = .None
	if g.connected {
		werr := ws.close(&g.conn, 1000, "")
		err = map_ws_error(werr)
		g.connected = false
	}
	ws.conn_destroy(&g.conn)
	g.sequence = 0
	g.has_sequence = false
	return err
}
