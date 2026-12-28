package realtime

import njson "onaz:encoding/njson"
import "onaz:ono"

// space_send_all sends one typed event to every member except except_id (0 = everybody), encoded once.
// skippable: a slow member misses this message whatever the route slow rule says; false follows the route.
// Fails: false for a nil sp, an empty event, a failed encode, off the owner loop, or a refused loop queue.
// Memory: value is encoded in this call; nothing of it is kept.
// Thread: owner loop only, in a callback. Other threads use space_call. Use: realtime.space_send_all(sp, "moved", v, m.id)
space_send_all :: proc(sp: ^Live_Space($S, $G), event: string, value: $T, except_id: u64 = 0, skippable := false) -> bool {
	if sp == nil || len(event) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, sp.core.allocator)
	if err != .None {
		return false
	}
	defer delete(data, sp.core.allocator)
	return ono.ws_space_send_all_data(sp.core, .Text, data, except_id, skippable)
}

// space_send sends one typed event to one member, encoded once.
// skippable: a slow member misses this message whatever the route slow rule says; false follows the route.
// Fails: false for a nil sp or member, a member of another space, an empty event, a failed encode, off the owner loop, or a refused loop queue.
// Memory: value is encoded in this call; nothing of it is kept.
// Thread: owner loop only. Use: if !realtime.space_send(sp, m, "moved", v) { ... }
space_send :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), event: string, value: $T, skippable := false) -> bool {
	if sp == nil || m == nil || m.space != sp.core || len(event) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, sp.core.allocator)
	if err != .None {
		return false
	}
	defer delete(data, sp.core.allocator)
	return ono.ws_space_send_one_data(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), .Text, data, skippable)
}

// space_send_all_bytes sends one binary message to every member except except_id (0 = everybody).
// skippable: a slow member misses this message whatever the route slow rule says; false follows the route.
// Fails: false for a nil sp, off the owner loop, or a refused loop queue.
// Memory: data is copied into the shared frame in this call.
// Thread: owner loop only. Use: realtime.space_send_all_bytes(sp, data, m.id)
space_send_all_bytes :: proc(sp: ^Live_Space($S, $G), data: []u8, except_id: u64 = 0, skippable := false) -> bool {
	if sp == nil {
		return false
	}
	return ono.ws_space_send_all_data(sp.core, .Binary, data, except_id, skippable)
}

// space_send_bytes sends one binary message to one member.
// skippable: a slow member misses this message whatever the route slow rule says; false follows the route.
// Fails: false for a nil sp or member, a member of another space, off the owner loop, or a refused loop queue.
// Memory: data is copied into the frame in this call.
// Thread: owner loop only. Use: realtime.space_send_bytes(sp, m, data)
space_send_bytes :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), data: []u8, skippable := false) -> bool {
	if sp == nil || m == nil || m.space != sp.core {
		return false
	}
	return ono.ws_space_send_one_data(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), .Binary, data, skippable)
}

// space_kick closes one member with code and reason, behind every earlier record for its loop.
// Fails: false for a nil sp or member, a member of another space, off the owner loop, or a refused close.
// Thread: owner loop only. Its later messages are dropped; its close callback runs after the running callback.
// Use: if !realtime.space_kick(sp, m, 1008, "moved out") { ... }
space_kick :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), code: u16, reason: string) -> bool {
	if sp == nil || m == nil || m.space != sp.core {
		return false
	}
	return ono.ws_space_kick_member(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), code, reason)
}

// space_end ends the space after the running callback: every member closes, then stop runs.
// Fails: false for a nil sp, off the owner loop, or a space already ending.
// Thread: owner loop only. Use: if !realtime.space_end(sp) { ... }
space_end :: proc(sp: ^Live_Space($S, $G)) -> bool {
	if sp == nil {
		return false
	}
	return ono.ws_space_end_space(sp.core)
}
