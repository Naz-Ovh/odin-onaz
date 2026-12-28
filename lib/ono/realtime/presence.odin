package realtime

import "core:mem"
import njson "onaz:encoding/njson"
import "onaz:ono"

// Member is one member of a presence topic as members returns it.
Member :: struct {
	id:   u64, // Topic id of the member, from 1 up.
	user: string, // Identified id of the connection, or "".
	me:   string, // JSON text of the last value, or "null".
}

// join_map maps one ono join outcome to the realtime one.
@(private)
join_map :: #force_inline proc(result: ono.Ws_Topic_Join_Result) -> Join_Result {
	switch result {
	case .Joined:
		return .Joined
	case .Joined_Gap:
		return .Joined_Gap
	case .Full:
		return .Full
	case .Invalid:
		return .Invalid
	case .Closed:
		return .Closed
	case .Unavailable:
		return .Unavailable
	}
	return .Unavailable
}

// join_as adds ws to a presence topic with me as its presence value, encoded as JSON once.
// It behaves like join on a topic without presence, ignoring me there. since works like in join.
// Fails: a value over max_me_bytes of the topic refuses a new join with Invalid and keeps any membership.
// Thread: loop thread of ws. Use: realtime.join_as(ws, "room/7", Me{name = "ada"}, since)
join_as :: proc(ws: ^ono.Ws($S), name: string, me: $T, since: Maybe(u64) = nil) -> Join_Result {
	data, err := njson.marshal(me, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return .Unavailable
	}
	defer delete(data, context.allocator)
	return join_map(ono.ws_topic_join_as(ws, name, data, since))
}

// set_me replaces the presence value of this member of a presence topic, encoded as JSON once.
// Fails: false when ws is not a member, the topic has no presence, the value is over
// max_me_bytes, or it cannot be encoded or stored. The old value then stays.
// Thread: loop thread of ws, in open, a handler or drain.
// Use: if !realtime.set_me(ws, "room/7", Me{name = "ada2"}) { ... }
set_me :: proc(ws: ^ono.Ws($S), name: string, me: $T) -> bool {
	data, err := njson.marshal(me, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return false
	}
	defer delete(data, context.allocator)
	return ono.ws_topic_set_me(ws, name, data)
}

// members returns the members of a presence topic over all loops, in id order. The first
// argument may be the app, a connection of a handler, or the context of an HTTP handler.
// Fails: nil for a topic without presence, an unknown topic, or out of memory.
// Memory: the slice and its texts belong to allocator; members_destroy frees them.
// Thread: any thread. Use: list := realtime.members(&app, "room/7", context.allocator)
members :: proc(from: $P, name: string, allocator: mem.Allocator) -> []Member {
	if from == nil || allocator.procedure == nil {
		return nil
	}
	list := ono.ws_presence_members(from, name, allocator)
	if list == nil {
		return nil
	}
	out, oerr := make([]Member, len(list), allocator)
	if oerr != nil {
		for m in list {
			if len(m.user) > 0 {
				delete(m.user, allocator)
			}
			if len(m.me) > 0 {
				delete(m.me, allocator)
			}
		}
		delete(list, allocator)
		return nil
	}
	for m, i in list {
		out[i] = Member{id = m.id, user = m.user, me = m.me}
	}
	delete(list, allocator)
	return out
}

// members_destroy frees a slice of members and its texts, all made with allocator.
// Thread: any thread, with the same allocator as members. Use: defer realtime.members_destroy(list, alloc)
members_destroy :: proc(list: []Member, allocator: mem.Allocator) {
	if allocator.procedure == nil {
		return
	}
	for m in list {
		if len(m.user) > 0 {
			delete(m.user, allocator)
		}
		if len(m.me) > 0 {
			delete(m.me, allocator)
		}
	}
	delete(list, allocator)
}
