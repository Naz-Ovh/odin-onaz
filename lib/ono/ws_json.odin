package ono

import "core:mem"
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
	opts := njson.MARSHAL_DEFAULT
	opts.cache = json_loop_cache(l.json_cache, typeid_of(T))
	data, err := njson.marshal(value, opts, req_arena_allocator(&l.scratch))
	if err != .None {
		return .Invalid
	}
	return ws_send(ws, string(data))
}

// ws_msg_arena_ensure returns the reusable parse arena of ws, making it on first use.
@(private)
ws_msg_arena_ensure :: #force_inline proc(ws: ^Ws($S)) -> ^Req_Arena {
	if ws == nil || ws._closed || ws._loop == nil {
		return nil
	}
	if ws._msg_arena == nil {
		a, err := new(Req_Arena, ws._loop.allocator)
		if err != nil || a == nil {
			return nil
		}
		if !req_arena_init(a, ws._loop.allocator) {
			free(a, ws._loop.allocator)
			return nil
		}
		ws._msg_arena = a
	}
	return ws._msg_arena
}

// ws_parse_begin resets the parse arena of ws and returns its allocator for the current message.
// Memory made from it is reused by the next call; strings stay valid until then. Loop thread only.
ws_parse_begin :: proc(ws: ^Ws($S)) -> mem.Allocator {
	a := ws_msg_arena_ensure(ws)
	if a == nil {
		return {}
	}
	req_arena_free_all(a)
	return req_arena_allocator(a)
}

// ws_read_json unmarshals data into out with njson. Its memory comes from an arena of the
// connection that is reset before each parse, so strings stay valid until the next parse.
ws_read_json :: proc(ws: ^Ws($S), data: []u8, out: ^$T) -> bool {
	if ws == nil || out == nil {
		return false
	}
	a := ws_msg_arena_ensure(ws)
	if a == nil {
		return false
	}
	req_arena_free_all(a)
	uopts := njson.UNMARSHAL_DEFAULT
	uopts.cache = json_loop_cache(ws._loop.json_cache, typeid_of(T))
	uerr := njson.unmarshal(data, out, uopts, req_arena_allocator(a))
	return uerr.kind == .None
}
