package ono

import "onaz:ono/middleware"
import "onaz:ono/middleware/session"
import "onaz:ono/request"
import "base:runtime"
import "core:strconv"
import jwt "onaz:crypto/jwt"
import "onaz:net/http/parse"
import ws_server "onaz:net/ws/server"

// Ws_Kind is the kind of one complete WebSocket message.
Ws_Kind :: ws_server.Message_Kind

// Ws_Result is the result of a WebSocket send.
Ws_Result :: enum u8 {
	Sent, // The frame was accepted.
	Full, // Backpressure dropped it.
	Closed, // The connection is closed.
	Invalid, // The data is not valid for the send (for example bad UTF-8 or JSON).
}

// Ws_Handlers are the callbacks of one ws route. All are optional. open runs once when the
// handshake finished; message gets whole messages and data is valid only during the call; close
// runs once for each open; drain runs when backpressure drains. user_data is an opaque value of
// the route layer, returned by ws_route_data in the callbacks.
Ws_Handlers :: struct($S: typeid) {
	open:      proc(ws: ^Ws(S)),
	message:   proc(ws: ^Ws(S), kind: Ws_Kind, data: []u8),
	close:     proc(ws: ^Ws(S), code: u16, reason: string),
	drain:     proc(ws: ^Ws(S)),
	user_data: rawptr,
}

// Ws_Options are the settings of one ws route. The zero value is safe. origins lists the allowed
// origins besides the same origin: "*" allows every origin. protocols are tried in order against
// the client offer. max_message is the largest message in bytes (0 uses 16 MiB). max_waiting is
// the send buffer limit in bytes (0 uses 64 KiB, -1 is no limit). idle_seconds closes an idle
// connection (0 is off). max_connections caps the open connections of this route on one loop.
Ws_Options :: struct {
	origins:         []string,
	protocols:       []string,
	max_message:     int,
	max_waiting:     int,
	idle_seconds:      int,
	compress:          bool,
	max_connections:   int,
	max_rooms:         int,
	keep_seconds:      int,
	max_history_bytes: int,
}

// Ws_Handle is a value for other threads: ws_post and ws_post_close use it. A handle stays safe
// while its app lives; after close or stop it returns false.
Ws_Handle :: struct($S: typeid) {
	_loop:       ^Ws_Loop,
	_slot:       i32,
	_generation: u32,
}

// Ws_Auth keeps what a login middleware left on the request. It is made only when there is one.
@(private)
Ws_Auth :: struct {
	claims:   jwt.Claims,
	header:   jwt.Header,
	payload:  []u8,
	verified: bool,
}

// Ws_Dead_Link heads the deferred-free list of a closed Ws: next links the list and free releases the state without the loop knowing S.
@(private)
Ws_Dead_Link :: struct {
	next: rawptr,
	free: proc(data: rawptr),
}

// Ws is one open WebSocket connection. It keeps what the middleware left and lives until close.
Ws :: struct($S: typeid) {
	_dead:          Ws_Dead_Link,
	_dead_queued:   bool,
	app:            ^S,
	data:           rawptr,
	path:           string,
	full_path:      string,
	pattern:        string,
	request_id:     string,
	language:       string,
	language_index: int,
	_params:        []Param,
	_values:        ^Value_Node,
	_auth:          ^Ws_Auth,
	_headers:       []parse.Header, // For session_get; points into the taken request arena.
	_box:           ^Arena_Box, // The taken request arena, when a login or a value needed it.
	_arena:         ^Req_Arena, // ws_arena, made at its first use.
	_msg_arena:     ^Req_Arena, // Memory of ws_read_json, reset for each parse.
	_route:         rawptr,
	_conn:          ^ws_server.Conn,
	_loop:          ^Ws_Loop,
	_batch_outer:   ^ws_server.Conn,
	_slot:          i32,
	_generation:    u32,
	_aux:           rawptr, // Private state of the easy layer (ws_room).
	_topic_head:    ^Ws_Topic_Member, // Ruled topic memberships of this connection; loop thread only.
	_opened:        bool,
	_closed:        bool,
	_batch_depth:   u32,
	_deflated:      bool,
	_clone:         []u8, // Keeps path, full_path, request_id and decoded path values.
}

// ws_route_data returns the user_data of the route layer that serves ws, or nil.
ws_route_data :: proc(ws: ^Ws($S)) -> rawptr {
	if ws == nil || ws._route == nil {
		return nil
	}
	route := cast(^Ws_Route(S))ws._route
	if route == nil {
		return nil
	}
	return route.handlers.user_data
}

// ws_is_space tells whether the route that serves ws is a realtime space route.
ws_is_space :: proc(ws: ^Ws($S)) -> bool {
	if ws == nil || ws._route == nil {
		return false
	}
	return (cast(^Ws_Route(S))ws._route).is_space
}

// ws_aux returns the private state slot of the route layer of ws (for example ws_room or realtime).
ws_aux :: proc(ws: ^Ws($S)) -> rawptr {
	if ws == nil {
		return nil
	}
	return ws._aux
}

// ws_set_aux sets the private state slot of the route layer of ws.
ws_set_aux :: proc(ws: ^Ws($S), data: rawptr) {
	if ws != nil {
		ws._aux = data
	}
}

// ws_send sends a text message.
ws_send :: #force_inline proc(ws: ^Ws($S), data: string) -> Ws_Result {
	if ws == nil || ws._closed || ws._conn == nil || !ws_topics_before_send(ws) {
		return .Closed
	}
	result, err := ws_server.send_text(ws._conn, data)
	return ws_map_send(result, err)
}

// ws_send_binary sends a binary message.
ws_send_binary :: #force_inline proc(ws: ^Ws($S), data: []u8) -> Ws_Result {
	if ws == nil || ws._closed || ws._conn == nil || !ws_topics_before_send(ws) {
		return .Closed
	}
	result, err := ws_server.send_binary(ws._conn, data)
	return ws_map_send(result, err)
}

// ws_close starts the close handshake with code and reason.
ws_close :: proc(ws: ^Ws($S), code: u16 = 1000, reason := "") {
	if ws == nil || ws._closed || ws._conn == nil {
		return
	}
	_ = ws_server.end(ws._conn, code, reason)
}

// ws_join adds the connection to a topic on its loop.
ws_join :: proc(ws: ^Ws($S), topic: string) -> bool {
	if ws == nil || ws._closed || ws._conn == nil {
		return false
	}
	return ws_server.subscribe(ws._conn, topic) == .None
}

// ws_leave removes the connection from a topic.
ws_leave :: proc(ws: ^Ws($S), topic: string) -> bool {
	if ws == nil || ws._closed || ws._conn == nil {
		return false
	}
	return ws_server.unsubscribe(ws._conn, topic) == .None
}

// ws_handle returns the handle of the connection for another thread.
ws_handle :: proc(ws: ^Ws($S)) -> Ws_Handle(S) {
	if ws == nil || ws._closed || ws._loop == nil || ws._slot < 0 {
		return {}
	}
	return Ws_Handle(S){_loop = ws._loop, _slot = ws._slot, _generation = ws._generation}
}

// ws_post sends a text message from another thread. It returns false when the connection is gone
// or the loop's job queue is over its byte limit.
ws_post :: proc(handle: Ws_Handle($S), data: string) -> bool {
	return ws_post_job(handle, .Send_Text, transmute([]u8)data, 0, "")
}

// ws_post_binary sends a binary message from another thread.
ws_post_binary :: proc(handle: Ws_Handle($S), data: []u8) -> bool {
	return ws_post_job(handle, .Send_Binary, data, 0, "")
}

// ws_post_close starts the close handshake from another thread.
ws_post_close :: proc(handle: Ws_Handle($S), code: u16 = 1000, reason := "") -> bool {
	return ws_post_job(handle, .Close, nil, code, reason)
}

// ws_param returns the decoded value of a named path parameter. Values are decoded once, at open.
ws_param :: proc(ws: ^Ws($S), name: string) -> (string, bool) {
	if ws == nil {
		return "", false
	}
	for param in ws._params {
		if param.key == name {
			return param.value, true
		}
	}
	return "", false
}

// ws_param_i64 returns a named path parameter as a signed integer.
ws_param_i64 :: proc(ws: ^Ws($S), name: string) -> (i64, bool) {
	text, ok := ws_param(ws, name)
	if !ok {
		return 0, false
	}
	return strconv.parse_i64_of_base(text, 10)
}

// ws_param_u64 returns a named path parameter as an unsigned integer.
ws_param_u64 :: proc(ws: ^Ws($S), name: string) -> (u64, bool) {
	text, ok := ws_param(ws, name)
	if !ok {
		return 0, false
	}
	return strconv.parse_u64_of_base(text, 10)
}

// ws_value returns the value of type T that a middleware stored with set_value.
ws_value :: proc(ws: ^Ws($S), $T: typeid) -> (result: T, ok: bool) {
	if ws == nil {
		return {}, false
	}
	r := Request{_values = ws._values}
	return request.value(&r, T)
}

// ws_claims returns the claims that the JWT middleware left for this request.
ws_claims :: proc(ws: ^Ws($S)) -> (claims: jwt.Claims, ok: bool) {
	if ws == nil || ws._auth == nil {
		return {}, false
	}
	return ws._auth.claims, true
}

// ws_jwt_header returns the JOSE header that the JWT middleware left for this request.
ws_jwt_header :: proc(ws: ^Ws($S)) -> (header: jwt.Header, ok: bool) {
	if ws == nil || ws._auth == nil {
		return {}, false
	}
	return ws._auth.header, true
}

// ws_jwt_payload returns the JSON payload that the JWT middleware left for this request.
ws_jwt_payload :: proc(ws: ^Ws($S)) -> []u8 {
	if ws == nil || ws._auth == nil {
		return nil
	}
	return ws._auth.payload
}

// ws_jwt_verified tells whether the JWT middleware verified this connection.
ws_jwt_verified :: proc(ws: ^Ws($S)) -> bool {
	return ws != nil && ws._auth != nil && ws._auth.verified
}

// ws_session_get returns a session value for this connection, loading the session on first use.
// Call it on the loop thread, for example from open or message.
ws_session_get :: proc(ws: ^Ws($S), key: string) -> (string, bool) {
	if ws == nil || ws._closed || ws._box == nil {
		return "", false
	}
	r := Request{
		_values     = ws._values,
		req_headers = ws._headers,
		arena       = req_arena_allocator(&ws._box.arena),
	}
	return session.get(&r, key)
}

// ws_basic_user returns the Basic auth user accepted for this request, or an empty string.
ws_basic_user :: proc(ws: ^Ws($S)) -> string {
	if ws == nil {
		return ""
	}
	r := Request{_values = ws._values}
	return middleware.basic_user(&r)
}

// ws_arena returns the arena allocator of the connection. The arena is made at its first use and
// freed when the connection closes.
ws_arena :: proc(ws: ^Ws($S)) -> runtime.Allocator {
	if ws == nil || ws._closed || ws._loop == nil {
		return {}
	}
	if ws._arena == nil {
		a, err := new(Req_Arena, ws._loop.allocator)
		if err != nil || a == nil {
			return {}
		}
		if !req_arena_init(a, ws._loop.allocator) {
			free(a, ws._loop.allocator)
			return {}
		}
		ws._arena = a
	}
	return req_arena_allocator(ws._arena)
}

// ws_language returns the language tag that the language middleware picked for this request.
ws_language :: proc(ws: ^Ws($S)) -> string {
	if ws == nil {
		return ""
	}
	return ws.language
}

@(private)
ws_map_send :: #force_inline proc(result: ws_server.Send_Result, err: ws_server.Error) -> Ws_Result {
	if err != .None {
		switch err {
		case .UTF8, .Protocol, .Invalid:
			return .Invalid
		case .None, .Closed, .Handshake, .Too_Large, .Out_Of_Memory, .Buffer_Too_Small, .Unsupported, .Capacity, .System:
			return .Closed
		}
		return .Closed
	}
	switch result {
	case .Sent:
		return .Sent
	case .Dropped:
		return .Full
	case .Closed:
		return .Closed
	}
	return .Closed
}
