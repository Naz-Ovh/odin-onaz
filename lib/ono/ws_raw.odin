package ono

import "core:sync"
import ws_server "onaz:net/ws/server"

// Ws_Frame is one immutable encoded WebSocket frame. Encode it once with ws_frame_make and send
// or publish it many times from any thread. Free it with ws_frame_free when done.
Ws_Frame :: struct {
	_p: ^Ws_Frame_Data,
}

// ws_conn returns the engine connection of ws for the low-level API.
ws_conn :: proc(ws: ^Ws($S)) -> ^ws_server.Conn {
	if ws == nil || ws._closed {
		return nil
	}
	return ws._conn
}

// ws_frame_make encodes a message once, with the compressed form when the app shares deflate.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
// It fails for invalid UTF-8 text or when memory runs out.
@(require_results)
ws_frame_make :: proc(from: $P, kind: Ws_Kind, data: []u8) -> (frame: Ws_Frame, ok: bool) {
	if from == nil {
		return {}, false
	}
	state := ws_state(from)
	allocator := context.allocator
	if state != nil {
		allocator = state.allocator
	}
	fd, fok := ws_frame_data_new(state, allocator, kind, data)
	if !fok {
		return {}, false
	}
	return Ws_Frame{_p = fd}, true
}

// ws_frame_free drops the caller's reference to a frame. In-flight sends finish before it frees.
ws_frame_free :: proc(frame: Ws_Frame) {
	ws_frame_release(frame._p)
}

// ws_send_frame sends a frame made by ws_frame_make to one connection. On a deflated connection
// the compressed form is sent when there is one.
ws_send_frame :: proc(ws: ^Ws($S), frame: Ws_Frame) -> Ws_Result {
	if ws == nil || ws._closed || ws._conn == nil || frame._p == nil || !ws_topics_before_send(ws) {
		return .Closed
	}
	data := frame._p.plain
	if ws._conn.deflate_on && len(frame._p.compressed) > 0 {
		data = frame._p.compressed
	}
	result, err := ws_server.send_frame(ws._conn, data)
	return ws_map_send(result, err)
}

// ws_publish_frame publishes a frame made by ws_frame_make to every subscriber of topic on all loops; a loop with a full queue refuses and its subscribers miss it, counted only by ws_publish_refusals.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
ws_publish_frame :: proc(from: $P, topic: string, frame: Ws_Frame) -> bool {
	if frame._p == nil {
		return false
	}
	return ws_publish_frame_data(ws_state(from), topic, frame._p)
}

// ws_publish_frame_data publishes an already encoded frame to all active loops.
@(private)
ws_publish_frame_data :: proc(state: ^Ws_App, topic: string, frame_data: ^Ws_Frame_Data) -> bool {
	if state == nil || !state.enabled || frame_data == nil {
		return false
	}
	stack_loops: [WS_PUB_LOOP_SNAPSHOT]^Ws_Loop
	loops, loops_owned := ws_pub_loop_snapshot(state, stack_loops[:])
	if len(loops) == 0 {
		if loops_owned {
			delete(loops, state.allocator)
		}
		return false
	}
	pub := ws_pub_alloc_frame(state, topic, frame_data, loops)
	if loops_owned {
		delete(loops, state.allocator)
	}
	if pub == nil {
		return false
	}
	return ws_pub_dispatch_finish(state, pub)
}

// ws_publish_refusals returns how many loop queue refusals happened during publishes on app; a refused loop's subscribers or room members miss that message, so this counter is the only record of it.
// The first argument may be the app, a connection of a handler, or the context of an HTTP handler.
ws_publish_refusals :: proc(from: $P) -> u64 {
	state := ws_state(from)
	if state == nil {
		return 0
	}
	return sync.atomic_load(&state.publish_refusals)
}

// ws_batch_begin starts batching the output of several sends on ws. Call it and ws_batch_end on
// the loop thread, both inside one handler; the batched bytes go to the socket in one write per
// extent. Begins may nest.
ws_batch_begin :: proc(ws: ^Ws($S)) -> bool {
	if ws == nil || ws._closed || ws._conn == nil {
		return false
	}
	c := ws._conn
	if c.cleaned || c.dead || c.close_sent || c.state != .Open || !c.codec_ready {
		return false
	}
	if !ws_server.ensure_ext(c) {
		return false
	}
	if ws._batch_depth > 0 {
		ws._batch_depth += 1
		return true
	}
	outer, ok := ws_server.batch_begin(c)
	if !ok {
		return false
	}
	ws._batch_outer = outer
	ws._batch_depth = 1
	return true
}

// ws_batch_end flushes the bytes batched since ws_batch_begin to the loop in one write. A nested
// end flushes but keeps batching for the outer extent; the last end restores the outer owner.
ws_batch_end :: proc(ws: ^Ws($S)) {
	if ws == nil || ws._closed || ws._conn == nil || ws._batch_depth == 0 {
		return
	}
	c := ws._conn
	ws._batch_depth -= 1
	if ws._batch_depth > 0 {
		ws_server.batch_end(c, c)
		return
	}
	outer := ws._batch_outer
	ws._batch_outer = nil
	ws_server.batch_end(c, outer)
}
