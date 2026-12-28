package realtime

import njson "onaz:encoding/njson"
import "onaz:ono"

// space_send_all sends one event with data to every member except the member with id except_id
// (0 sends to everybody). It encodes once and shares the frame. Owner loop only: call it in a
// callback, or return false at once on any other thread; other threads use space_call.
space_send_all :: proc(sp: ^Live_Space($S, $G), event: string, value: $T, except_id: u64 = 0) -> bool {
	if sp == nil || len(event) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, sp.core.allocator)
	if err != .None {
		return false
	}
	defer delete(data, sp.core.allocator)
	return ono.ws_space_send_all_data(sp.core, .Text, data, except_id)
}

// space_send sends one event with data to one member, encoded once. Owner loop only.
space_send :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), event: string, value: $T) -> bool {
	if sp == nil || m == nil || m.space != sp.core || len(event) == 0 {
		return false
	}
	env := Event_Data(T){event = event, data = value}
	data, err := njson.marshal(env, njson.MARSHAL_DEFAULT, sp.core.allocator)
	if err != .None {
		return false
	}
	defer delete(data, sp.core.allocator)
	return ono.ws_space_send_one_data(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), .Text, data)
}

// space_send_all_bytes sends one binary message to every member except except_id. Owner loop only.
space_send_all_bytes :: proc(sp: ^Live_Space($S, $G), data: []u8, except_id: u64 = 0) -> bool {
	if sp == nil {
		return false
	}
	return ono.ws_space_send_all_data(sp.core, .Binary, data, except_id)
}

// space_send_bytes sends one binary message to one member. Owner loop only.
space_send_bytes :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), data: []u8) -> bool {
	if sp == nil || m == nil || m.space != sp.core {
		return false
	}
	return ono.ws_space_send_one_data(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), .Binary, data)
}

// space_kick closes one member with code and reason, behind every earlier record for its loop.
// Owner loop only; its close callback runs on the owner loop after the running callback.
space_kick :: proc(sp: ^Live_Space($S, $G), m: ^Space_Member(S, G), code: u16, reason: string) -> bool {
	if sp == nil || m == nil || m.space != sp.core {
		return false
	}
	return ono.ws_space_kick_member(sp.core, cast(^ono.Ws_Space_Member)rawptr(m), code, reason)
}

// space_end ends the space: every member is closed, then stop runs. Owner loop only.
space_end :: proc(sp: ^Live_Space($S, $G)) -> bool {
	if sp == nil {
		return false
	}
	return ono.ws_space_end_space(sp.core)
}
