package realtime

import njson "onaz:encoding/njson"
import "onaz:ono"

// USER_ID_MAX_BYTES bounds one user id of identify: 1 to this many bytes.
@(private)
USER_ID_MAX_BYTES :: ono.WS_USER_ID_MAX_BYTES

// identify marks ws as one connection of user_id, replacing any earlier id of this connection. It
// returns false for an empty or over-long id, a closed connection, a user already at the
// max_user_connections of its route, or a memory failure; a failed identify keeps the old id.
// Call it on the loop thread, in open, in a handler or in drain.
identify :: proc(ws: ^ono.Ws($S), user_id: string) -> bool {
	if ws == nil || len(user_id) == 0 || len(user_id) > USER_ID_MAX_BYTES {
		return false
	}
	limit := 0
	if conn := cast(^Conn(S))ono.ws_aux(ws); conn != nil && conn.route != nil {
		limit = conn.route.max_user_conns
	}
	return ono.ws_user_identify(ws, user_id, limit)
}

// user returns the id ws identified as, or "" when it never identified. The text stays valid
// until the connection closes or identifies again. Call it on the loop thread.
user :: proc(ws: ^ono.Ws($S)) -> string {
	return ono.ws_user_current(ws)
}

// publish_user sends one event with data to every connection of user_id on all loops, from any
// thread. The envelope is encoded once and shared by all receiving connections. It returns false
// when nobody is connected as user_id or a loop refused the job, and never waits.
publish_user :: proc(app: ^ono.App($S), user_id, event: string, value: $T) -> bool {
	if app == nil || len(user_id) == 0 || len(user_id) > USER_ID_MAX_BYTES || len(event) == 0 {
		return false
	}
	if ono.ws_user_count(app, user_id) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return false
	}
	defer delete(data, context.allocator)
	return ono.ws_user_publish(app, user_id, .Text, data)
}

// online returns how many connections of user_id are open now, from any thread. It allocates
// nothing and reads zero for a user nobody holds.
online :: proc(app: ^ono.App($S), user_id: string) -> int {
	return ono.ws_user_count(app, user_id)
}
