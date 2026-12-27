package ono

import njson "onaz:encoding/njson"

// ws_send_json marshals value with njson and sends it as one text message. It uses a scratch
// arena of the loop, so it allocates nothing per message after warm up. Call it on the loop thread.
ws_send_json :: proc(ws: ^Ws($S), value: $T) -> Ws_Result {
	if ws == nil || ws._closed || ws._loop == nil {
		return .Closed
	}
	l := ws._loop
	if !l.scratch_ready {
		if !req_arena_init(&l.scratch, l.allocator) {
			return .Closed
		}
		l.scratch_ready = true
	} else {
		req_arena_free_all(&l.scratch)
	}
	data, err := njson.marshal(value, njson.MARSHAL_DEFAULT, req_arena_allocator(&l.scratch))
	if err != .None {
		return .Invalid
	}
	return ws_send(ws, string(data))
}

// ws_read_json unmarshals data into out with njson. Its memory comes from an arena of the
// connection that is reset before each parse, so strings stay valid until the next parse.
ws_read_json :: proc(ws: ^Ws($S), data: []u8, out: ^$T) -> bool {
	if ws == nil || ws._closed || out == nil || ws._loop == nil {
		return false
	}
	if ws._msg_arena == nil {
		a, err := new(Req_Arena, ws._loop.allocator)
		if err != nil || a == nil {
			return false
		}
		if !req_arena_init(a, ws._loop.allocator) {
			free(a, ws._loop.allocator)
			return false
		}
		ws._msg_arena = a
	} else {
		req_arena_free_all(ws._msg_arena)
	}
	uerr := njson.unmarshal(data, out, njson.UNMARSHAL_DEFAULT, req_arena_allocator(ws._msg_arena))
	return uerr.kind == .None
}
