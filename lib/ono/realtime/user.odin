package realtime

import njson "onaz:encoding/njson"
import "onaz:ono"

// USER_ID_MAX_BYTES bounds one user id of identify: 1 to this many bytes.
@(private)
USER_ID_MAX_BYTES :: ono.WS_USER_ID_MAX_BYTES

// identify marks ws as one connection of user_id, replacing any earlier id of this connection.
// Fails: false for an empty or over-long id, a closed connection, a user already at the
// max_user_connections of its route, or out of memory. A failed identify keeps the old id.
// Thread: loop thread, in open, a handler or drain.
// Use: if !realtime.identify(ws, name) { ono.ws_close(ws, 1008, "log in first") }
identify :: proc(ws: ^ono.Ws($S), user_id: string) -> bool {
	if ws == nil || len(user_id) == 0 || len(user_id) > USER_ID_MAX_BYTES {
		return false
	}
	if ono.ws_is_space(ws) {
		m := cast(^ono.Ws_Space_Member)ono.ws_aux(ws)
		if m == nil {
			return false
		}
		return ono.ws_user_identify(ws, user_id, m.route.max_user_conns)
	}
	limit := 0
	if conn := cast(^Conn(S))ono.ws_aux(ws); conn != nil && conn.route != nil {
		limit = conn.route.max_user_conns
	}
	return ono.ws_user_identify(ws, user_id, limit)
}

// user returns the id ws identified as, or "" when it never identified.
// Memory: valid until the connection closes or identifies again.
// Thread: loop thread; also in close. Use: name := realtime.user(ws)
user :: proc(ws: ^ono.Ws($S)) -> string {
	return ono.ws_user_current(ws)
}

// publish_user sends one event with data to every connection of user_id on all loops.
// The envelope is encoded once and shared by all receiving connections. The first argument
// may be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: false when nobody is connected as user_id or a loop refused the job. It never waits.
// Memory: value is encoded in this call; nothing of it is kept. Thread: any thread.
// Use: if !realtime.publish_user(&app, "alice", "note", n) { ... } or realtime.publish_user(ws, ...)
publish_user :: proc(from: $P, user_id, event: string, value: $T) -> bool {
	if len(user_id) == 0 || len(user_id) > USER_ID_MAX_BYTES || len(event) == 0 {
		return false
	}
	if ono.ws_user_count(from, user_id) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return false
	}
	defer delete(data, context.allocator)
	return ono.ws_user_publish(from, user_id, .Text, data)
}

// online returns how many connections of user_id are open now. The first argument may be
// the app, a connection of a handler, or the context of an HTTP handler.
// Thread: any thread. It allocates nothing and reads zero for a user nobody holds.
// Use: n := realtime.online(&app, "alice")
online :: proc(from: $P, user_id: string) -> int {
	return ono.ws_user_count(from, user_id)
}
