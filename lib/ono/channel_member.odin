package ono

import "core:slice"
import "core:sync"
import "onaz:net/loop"

// Membership: everything here runs on the loop of the part, with ll.busy set.

// Live_Join is one channel of a stream and the place of the stream in the member list.
@(private)
Live_Join :: struct {
	part: ^Channel_Part,
	at:   int,
}

// live_join_of returns the entry of a stream for part, or nil.
@(private)
live_join_of :: proc(slot: ^Live_Slot, part: ^Channel_Part) -> ^Live_Join {
	if slot.join.part == part {
		return &slot.join
	}
	if slot.more_joins != nil {
		for &join in slot.more_joins {
			if join.part == part {
				return &join
			}
		}
	}
	return nil
}

// channel_attach makes the stream a member. It refuses a stream that is gone or already in.
@(private, require_results)
channel_attach :: proc(ll: ^Live_Loop, part: ^Channel_Part, slot: ^Live_Slot) -> bool {
	if slot != nil && !slot.ending && live_join_of(slot, part) == nil {
		entry := Live_Join{part = part, at = len(part.members)}
		if _, err := append(&part.members, slot); err == nil {
			if slot.join.part == nil {
				slot.join = entry
				return true
			}
			if slot.more_joins == nil {
				if list, lerr := new([dynamic]Live_Join, ll.allocator); lerr == nil {
					list^ = make([dynamic]Live_Join, 0, 0, ll.allocator)
					slot.more_joins = list
					ll.multi_joined += 1
				}
			}
			if slot.more_joins != nil {
				if _, aerr := append(slot.more_joins, entry); aerr == nil {
					return true
				}
			}
			_ = pop(&part.members)
		}
	}
	channel_count_down(part)
	return false
}

// channel_count_down forgets one member in the count that senders read.
@(private)
channel_count_down :: proc(part: ^Channel_Part) {
	sync.mutex_lock(&part.ch.mu)
	part.count -= 1
	sync.mutex_unlock(&part.ch.mu)
}

// channel_remove takes the member at index at out of the list. During a delivery the place only
// becomes empty, so that the walk over the list stays right.
@(private)
channel_remove :: proc(part: ^Channel_Part, at: int) {
	if part.delivering {
		part.members[at] = nil
		part.gaps += 1
		return
	}
	last := pop(&part.members)
	if at < len(part.members) {
		part.members[at] = last
		if last != nil {
			live_join_of(last, part).at = at
		}
	}
	// An empty list keeps no memory.
	if len(part.members) == 0 {
		delete(part.members)
		part.members = make([dynamic]^Live_Slot, 0, 0, part.ch.allocator)
	}
}

// channel_leave_all takes a stream that ends out of all its channels.
@(private)
channel_leave_all :: proc(slot: ^Live_Slot) {
	if part := slot.join.part; part != nil {
		channel_remove(part, slot.join.at)
		channel_count_down(part)
		slot.join = {}
	}
	if list := slot.more_joins; list != nil {
		for join in list {
			channel_remove(join.part, join.at)
			channel_count_down(join.part)
		}
		delete(list^)
		free(list, slot.ll.allocator)
		slot.more_joins = nil
		slot.ll.multi_joined -= 1
	}
}

// channel_deliver_run delivers sends that follow each other in the queue and releases them.
// While no stream of the loop is in two channels, the sends of each channel are put together, so
// that a stream gets all of its events in one system call. The order within a channel stays.
@(private)
channel_deliver_run :: proc(ll: ^Live_Loop, sends: []Live_Item) {
	if ll.multi_joined == 0 {
		for send in sends {
			if send.part != sends[0].part {
				slice.stable_sort_by(sends, proc(a, b: Live_Item) -> bool {
					return uintptr(a.part) < uintptr(b.part)
				})
				break
			}
		}
	}
	for i := 0; i < len(sends); {
		end := i + 1
		for end < len(sends) && sends[end].part == sends[i].part {
			end += 1
		}
		channel_deliver(ll, sends[i].part, sends[i:end])
		i = end
	}
	for send in sends {
		live_msg_release(send.msg)
	}
}

// channel_deliver sends the events in sends to every member of part. Several events for one
// stream leave in one system call.
@(private)
channel_deliver :: proc(ll: ^Live_Loop, part: ^Channel_Part, sends: []Live_Item) {
	part.delivering = true
	lp := ll.lp
	for k := 0; k < len(part.members); k += 1 {
		slot := part.members[k]
		if slot == nil {
			continue
		}
		sock := slot.handle.sock
		corked := len(sends) > 1 && loop.cork(lp, sock) == .None
		for send in sends {
			// A refused event is skipped for this stream; a closed stream has left its place.
			_ = live_push(ll, slot, live_wire(send.msg, slot.chunked), send.msg, false)
			if part.members[k] != slot {
				break
			}
		}
		// A failed flush closes the connection, and that takes the member out.
		if corked && loop.uncork(lp, sock) != .None && part.members[k] == slot {
			live_drop(ll, slot)
		}
	}
	part.delivering = false
	channel_compact(part)
}

// channel_compact closes the empty places that a delivery left.
@(private)
channel_compact :: proc(part: ^Channel_Part) {
	if part.gaps == 0 {
		return
	}
	kept := 0
	for slot in part.members {
		if slot != nil {
			part.members[kept] = slot
			live_join_of(slot, part).at = kept
			kept += 1
		}
	}
	// Shrinking cannot fail.
	_ = resize(&part.members, kept)
	part.gaps = 0
}

// channel_part_drop removes the part of a destroyed channel from its members and frees it.
@(private)
channel_part_drop :: proc(part: ^Channel_Part) {
	for slot in part.members {
		if slot == nil {
			continue
		}
		if slot.join.part == part {
			slot.join = {}
			if list := slot.more_joins; list != nil && len(list) > 0 {
				slot.join = pop(list)
			}
		} else if list := slot.more_joins; list != nil {
			for join, i in list {
				if join.part == part {
					unordered_remove(list, i)
					break
				}
			}
		}
	}
	channel_part_free(part)
}

// channel_part_free releases the memory of a part.
@(private)
channel_part_free :: proc(part: ^Channel_Part) {
	allocator := part.ch.allocator
	delete(part.members)
	free(part, allocator)
}
