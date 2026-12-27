package ws_server

// Indexed lists of the server: connections, topics, subscriptions and
// the dirty batch. Every list keeps a position in each entry it holds,
// so joining and leaving are constant time at any connection count,
// and every array grows geometrically (len == capacity, *_len live).

import "base:runtime"
import "core:crypto"

// SUB_HASH_MIN is the subscription count at which a connection builds
// its topic-to-subscription hash table; below it a short scan is used.
SUB_HASH_MIN :: 16

@(private)
sub_tombstone: Sub

// vec_reserve grows a len == capacity array geometrically until it can
// hold live+1 entries, copying the live prefix. False keeps the old array.
@(require_results)
vec_reserve :: proc(buf: []$T, live: int, min_cap: int, allocator: runtime.Allocator) -> ([]T, bool) {
	if len(buf) > live {
		return buf, true
	}
	if len(buf) > max(int) / 2 {
		return buf, false
	}
	new_cap := max(min_cap, len(buf) * 2)
	for new_cap <= live {
		new_cap *= 2
	}
	grown, aerr := make([]T, new_cap, allocator)
	if aerr != nil {
		return buf, false
	}
	copy(grown[:live], buf[:live])
	delete(buf, allocator)
	return grown, true
}

// append_client registers a server connection in the clients list.
@(require_results)
append_client :: proc(srv: ^Server, c: ^Conn) -> bool {
	pos := len(srv.clients)
	if _, aerr := append(&srv.clients, c); aerr != nil {
		return false
	}
	c.client_pos = u32(pos)
	return true
}

// remove_client swaps c out of the clients list using its stored place.
remove_client :: proc(srv: ^Server, c: ^Conn) {
	pos := c.client_pos
	if pos == NO_POS {
		return
	}
	c.client_pos = NO_POS
	i := int(pos)
	live := len(srv.clients)
	if i >= live || srv.clients[i] != c {
		return
	}
	last := srv.clients[live - 1]
	srv.clients[i] = last
	last.client_pos = pos
	srv.clients[live - 1] = nil
	_ = pop(&srv.clients)
}

// slots_cap_for returns the table size for one more than live entries at half load at most. It
// counts live entries only, so a table full of tombstones is rebuilt and does not grow for ever.
slots_cap_for :: proc(live: int, min_cap: int) -> int {
	new_cap := min_cap
	for (live + 1) * 2 > new_cap {
		new_cap *= 2
	}
	return new_cap
}

// topic_hash_of hashes a topic name with the seed of its server (FNV-1a, splitmix finalizer).
topic_hash_of :: proc(name: string, seed: u64) -> u64 {
	h := seed
	for i in 0 ..< len(name) {
		h = (h ~ u64(name[i])) * 1099511628211
	}
	h = (h ~ (h >> 30)) * 0xbf58476d1ce4e5b9
	h = (h ~ (h >> 27)) * 0x94d049bb133111eb
	h = h ~ (h >> 31)
	return h
}

// topic_find returns the topic named name, or nil (hash lookup).
topic_find :: proc(srv: ^Server, name: string) -> ^Topic {
	if srv == nil || len(srv.topic_slots) == 0 {
		return nil
	}
	hash := topic_hash_of(name, srv.topic_seed)
	mask := len(srv.topic_slots) - 1
	i := int(hash) & mask
	for _ in 0 ..< len(srv.topic_slots) {
		v := srv.topic_slots[i]
		if v == 0 {
			return nil
		}
		if v > 0 {
			t := srv.topics[v - 1]
			if t.hash == hash && t.name == name {
				return t
			}
		}
		i = (i + 1) & mask
	}
	return nil
}

// topic_slots_rehash rebuilds the topic hash table at new_cap entries.
@(require_results)
topic_slots_rehash :: proc(srv: ^Server, new_cap: int) -> bool {
	slots, aerr := make([]i32, new_cap, srv.allocator)
	if aerr != nil {
		return false
	}
	mask := new_cap - 1
	for p in 0 ..< len(srv.topics) {
		t := srv.topics[p]
		i := int(t.hash) & mask
		for slots[i] != 0 {
			i = (i + 1) & mask
		}
		slots[i] = i32(p + 1)
		t.hash_slot = i
	}
	delete(srv.topic_slots, srv.allocator)
	srv.topic_slots = slots
	srv.topic_slots_used = len(srv.topics)
	return true
}

// topic_slots_reserve grows the topic hash table ahead of one insertion.
@(require_results)
topic_slots_reserve :: proc(srv: ^Server) -> bool {
	if len(srv.topic_slots) > 0 && (srv.topic_slots_used + 1) * 10 <= len(srv.topic_slots) * 7 {
		return true
	}
	if srv.topic_seed == 0 {
		seed: [8]u8
		crypto.rand_bytes(seed[:])
		srv.topic_seed = transmute(u64)seed | 1
	}
	return topic_slots_rehash(srv, slots_cap_for(len(srv.topics), 16))
}

// ensure_topic returns the named topic, creating it when absent, or nil.
@(require_results)
ensure_topic :: proc(srv: ^Server, name: string) -> ^Topic {
	if t := topic_find(srv, name); t != nil {
		return t
	}
	if !topic_slots_reserve(srv) {
		return nil
	}
	cloned, cok := clone_string(name, srv.allocator)
	if !cok {
		return nil
	}
	t, aerr := new(Topic, srv.allocator)
	if aerr != nil || t == nil {
		free_string(cloned, srv.allocator)
		return nil
	}
	hash := topic_hash_of(name, srv.topic_seed)
	pos := len(srv.topics)
	t^ = Topic{name = cloned, pos = pos, hash = hash, hash_slot = -1}
	if _, gerr := append(&srv.topics, t); gerr != nil {
		free_string(cloned, srv.allocator)
		free(t, srv.allocator)
		return nil
	}
	// Insert into the hash table at the first tombstone or empty slot.
	slots := srv.topic_slots
	mask := len(slots) - 1
	i := int(hash) & mask
	slot := -1
	for _ in 0 ..< len(slots) {
		if slots[i] == 0 {
			if slot < 0 {
				slot = i
			}
			break
		}
		if slots[i] == -1 && slot < 0 {
			slot = i
		}
		i = (i + 1) & mask
	}
	if slot < 0 {
		_ = pop(&srv.topics)
		free_string(cloned, srv.allocator)
		free(t, srv.allocator)
		return nil
	}
	if slots[slot] == 0 {
		srv.topic_slots_used += 1
	}
	slots[slot] = i32(pos + 1)
	t.hash_slot = slot
	return t
}

// topic_unlink removes t from the hash table and the topic list and frees it.
topic_unlink :: proc(srv: ^Server, t: ^Topic) {
	if t.hash_slot >= 0 {
		srv.topic_slots[t.hash_slot] = -1
	}
	live := len(srv.topics)
	last := srv.topics[live - 1]
	if t.pos != live - 1 {
		srv.topics[t.pos] = last
		last.pos = t.pos
		if last.hash_slot >= 0 {
			srv.topic_slots[last.hash_slot] = i32(t.pos + 1)
		}
	}
	srv.topics[live - 1] = nil
	_ = pop(&srv.topics)
	free_string(t.name, srv.allocator)
	delete(t.members, srv.allocator)
	delete(t.subs, srv.allocator)
	free(t, srv.allocator)
}

// topic_sub_append adds sub at the end of t's member list.
@(require_results)
topic_sub_append :: proc(t: ^Topic, sub: ^Sub, allocator: runtime.Allocator) -> bool {
	grown, ok := vec_reserve(t.subs, t.subs_len, 1, allocator)
	if !ok {
		return false
	}
	t.subs = grown
	members, members_ok := vec_reserve(t.members, t.subs_len, 1, allocator)
	if !members_ok {
		return false
	}
	t.members = members
	t.members[t.subs_len] = sub.conn
	sub.topic_pos = u32(t.subs_len)
	t.subs[t.subs_len] = sub
	t.subs_len += 1
	return true
}

// topic_sub_remove swaps sub out of t's member list by its stored place.
topic_sub_remove :: proc(t: ^Topic, sub: ^Sub) {
	i := int(sub.topic_pos)
	if i >= t.subs_len || t.subs[i] != sub {
		return
	}
	last := t.subs[t.subs_len - 1]
	t.subs[i] = last
	t.members[i] = last.conn
	last.topic_pos = sub.topic_pos
	t.subs[t.subs_len - 1] = nil
	t.members[t.subs_len - 1] = nil
	t.subs_len -= 1
}

// conn_sub_append adds sub at the end of c's subscription list.
@(require_results)
conn_sub_append :: proc(c: ^Conn, sub: ^Sub, allocator: runtime.Allocator) -> bool {
	e := c.ext
	grown, ok := vec_reserve(e.subs, e.subs_len, 1, allocator)
	if !ok {
		return false
	}
	e.subs = grown
	sub.conn_pos = u32(e.subs_len)
	e.subs[e.subs_len] = sub
	e.subs_len += 1
	return true
}

// conn_sub_detach swaps sub out of c's list and its hash table.
conn_sub_detach :: proc(c: ^Conn, sub: ^Sub) {
	e := c.ext
	if e == nil {
		return
	}
	i := int(sub.conn_pos)
	if i < e.subs_len && e.subs[i] == sub {
		last := e.subs[e.subs_len - 1]
		e.subs[i] = last
		last.conn_pos = sub.conn_pos
		e.subs[e.subs_len - 1] = nil
		e.subs_len -= 1
	}
	if e.sub_map != nil && e.sub_map.slots != nil && sub.conn_hash_slot >= 0 {
		e.sub_map.slots[sub.conn_hash_slot] = &sub_tombstone
	}
}

// conn_sub_find returns c's subscription to t, or nil.
conn_sub_find :: proc(c: ^Conn, t: ^Topic) -> ^Sub {
	e := c.ext
	if e == nil {
		return nil
	}
	if e.sub_map == nil || e.sub_map.slots == nil {
		for i in 0 ..< e.subs_len {
			if e.subs[i].topic == t {
				return e.subs[i]
			}
		}
		return nil
	}
	slots := e.sub_map.slots
	mask := len(slots) - 1
	i := int(t.hash) & mask
	for _ in 0 ..< len(slots) {
		s := slots[i]
		if s == nil {
			return nil
		}
		if s != &sub_tombstone && s.topic == t {
			return s
		}
		i = (i + 1) & mask
	}
	return nil
}

// conn_sub_slot_place finds the first tombstone or empty slot for sub.
@(private)
conn_sub_slot_place :: proc(slots: []^Sub, sub: ^Sub) -> int {
	mask := len(slots) - 1
	i := int(sub.topic.hash) & mask
	slot := -1
	for _ in 0 ..< len(slots) {
		s := slots[i]
		if s == nil {
			if slot < 0 {
				slot = i
			}
			break
		}
		if s == &sub_tombstone && slot < 0 {
			slot = i
		}
		i = (i + 1) & mask
	}
	return slot
}

// conn_sub_slots_rebuild replaces c's hash table with one of new_cap slots.
@(require_results)
conn_sub_slots_rebuild :: proc(c: ^Conn, new_cap: int, allocator: runtime.Allocator) -> bool {
	e := c.ext
	if e.sub_map == nil {
		sub_map, merr := new(Sub_Map, allocator)
		if merr != nil || sub_map == nil {
			return false
		}
		sub_map^ = Sub_Map{}
		e.sub_map = sub_map
	}
	slots, aerr := make([]^Sub, new_cap, allocator)
	if aerr != nil {
		return false
	}
	for i in 0 ..< e.subs_len {
		sub := e.subs[i]
		at := conn_sub_slot_place(slots, sub)
		slots[at] = sub
		sub.conn_hash_slot = at
	}
	delete(e.sub_map.slots, allocator)
	e.sub_map.slots = slots
	e.sub_map.used = e.subs_len
	return true
}

// conn_sub_prepare builds or grows c's hash table ahead of one insertion.
@(require_results)
conn_sub_prepare :: proc(c: ^Conn, allocator: runtime.Allocator) -> bool {
	e := c.ext
	if e.sub_map == nil || e.sub_map.slots == nil {
		if e.subs_len < SUB_HASH_MIN {
			return true
		}
		return conn_sub_slots_rebuild(c, slots_cap_for(e.subs_len, 32), allocator)
	}
	if (e.sub_map.used + 1) * 10 <= len(e.sub_map.slots) * 7 {
		return true
	}
	return conn_sub_slots_rebuild(c, slots_cap_for(e.subs_len, 32), allocator)
}

// conn_sub_insert records sub in c's hash table (table already prepared).
conn_sub_insert :: proc(c: ^Conn, sub: ^Sub) {
	e := c.ext
	if e.sub_map == nil || e.sub_map.slots == nil {
		return
	}
	slots := e.sub_map.slots
	at := conn_sub_slot_place(slots, sub)
	if at < 0 {
		return
	}
	if slots[at] == nil {
		e.sub_map.used += 1
	}
	slots[at] = sub
	sub.conn_hash_slot = at
}

// sub_unlink removes one subscription from both lists and frees its record.
sub_unlink :: proc(srv: ^Server, sub: ^Sub) {
	t := sub.topic
	topic_sub_remove(t, sub)
	conn_sub_detach(sub.conn, sub)
	if t.subs_len == 0 {
		topic_unlink(srv, t)
	}
	free(sub, srv.allocator)
}
