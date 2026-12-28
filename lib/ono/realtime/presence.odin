package realtime

import "core:mem"
import njson "onaz:encoding/njson"
import "onaz:ono"

// Member is one member of a presence topic as members returns it. me is the JSON text of the
// value the member joined or set last, or "null" without one. user is its identified id, or "".
Member :: struct {
	id:   u64,
	user: string,
	me:   string,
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

// join_as adds ws to a presence topic with me as its presence value, encoded as JSON once. It
// behaves like join on a topic without presence, ignoring me there. since works like in join. A
// value over max_me_bytes of the topic refuses the join with Invalid and keeps any membership.
join_as :: proc(ws: ^ono.Ws($S), name: string, me: $T, since: Maybe(u64) = nil) -> Join_Result {
	data, err := njson.marshal(me, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return .Unavailable
	}
	defer delete(data, context.allocator)
	return join_map(ono.ws_topic_join_as(ws, name, data, since))
}

// set_me replaces the presence value of this member of a presence topic, encoded as JSON once. It
// returns false when ws is not a member, the topic has no presence, the value is over
// max_me_bytes, or it cannot be encoded or stored; the old value then stays. Call it on the loop
// thread of ws, in open, a handler or drain.
set_me :: proc(ws: ^ono.Ws($S), name: string, me: $T) -> bool {
	data, err := njson.marshal(me, njson.MARSHAL_DEFAULT, context.allocator)
	if err != .None {
		return false
	}
	defer delete(data, context.allocator)
	return ono.ws_topic_set_me(ws, name, data)
}

// members returns the members of a presence topic over all loops, in id order. Call it from any
// thread. It returns nil for a topic without presence, an unknown topic or a memory failure. The
// slice and its texts belong to allocator; members_destroy frees them.
members :: proc(app: ^ono.App($S), name: string, allocator: mem.Allocator) -> []Member {
	if app == nil || allocator.procedure == nil {
		return nil
	}
	list := ono.ws_presence_members(app, name, allocator)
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
