package dht

// Persistence: a small versioned bencode blob holding the node id and
// good nodes per family. Encoding and decoding are pure (no disk IO;
// crash-safe writing is the caller's job). Decoding validates every
// field: version, lengths, counts, addresses, duplicates and
// self-references. Any corruption rejects the whole blob.

import "core:mem"
import "core:time"
import bencode "onaz:bittorrent/bencode"

PERSIST_VERSION :: 1
MAX_PERSIST_NODES :: 256
MAX_STATE_BLOB :: 65536

Persistent_State :: struct {
	id:     Node_Id,
	nodes4: []Contact,
	nodes6: []Contact6,
}

// state_destroy frees the slices a decoded or captured state owns.
state_destroy :: proc(state: ^Persistent_State, allocator := context.allocator) {
	if state == nil {
		return
	}
	if len(state.nodes4) > 0 {
		delete(state.nodes4, allocator)
	}
	if len(state.nodes6) > 0 {
		delete(state.nodes6, allocator)
	}
	state^ = Persistent_State{}
}

persist_has_dup4 :: proc(nodes: []Contact) -> bool {
	for i in 0 ..< len(nodes) {
		for j in i + 1 ..< len(nodes) {
			if nodes[i].id == nodes[j].id {
				return true
			}
		}
	}
	return false
}

persist_has_dup6 :: proc(nodes: []Contact6) -> bool {
	for i in 0 ..< len(nodes) {
		for j in i + 1 ..< len(nodes) {
			if nodes[i].id == nodes[j].id {
				return true
			}
		}
	}
	return false
}

persist_valid4 :: proc(state: Persistent_State) -> bool {
	if len(state.nodes4) > MAX_PERSIST_NODES {
		return false
	}
	for c in state.nodes4 {
		if c.id == state.id || !valid_address(c.addr) {
			return false
		}
	}
	return !persist_has_dup4(state.nodes4)
}

persist_valid6 :: proc(state: Persistent_State) -> bool {
	if len(state.nodes6) > MAX_PERSIST_NODES {
		return false
	}
	for c in state.nodes6 {
		if c.id == state.id || !valid_address6(c.addr) {
			return false
		}
	}
	return !persist_has_dup6(state.nodes6)
}

// state_encode validates state and bencodes it as
// {v: 1, id: <20 bytes>, n4: <26-byte contacts>, n6: <38-byte contacts>}.
state_encode :: proc(state: Persistent_State, allocator := context.allocator) -> ([]u8, bool) {
	if !persist_valid4(state) || !persist_valid6(state) {
		return nil, false
	}
	raw4 := make([]u8, len(state.nodes4) * 26, allocator)
	defer delete(raw4, allocator)
	for c, i in state.nodes4 {
		compact := compact_node(c)
		copy(raw4[i * 26:i * 26 + 26], compact[:])
	}
	raw6 := make([]u8, len(state.nodes6) * COMPACT6_NODE_SIZE, allocator)
	defer delete(raw6, allocator)
	for c, i in state.nodes6 {
		compact6 := compact_node6(c)
		copy(raw6[i * COMPACT6_NODE_SIZE:i * COMPACT6_NODE_SIZE + COMPACT6_NODE_SIZE], compact6[:])
	}
	id_bytes := state.id
	entries := []bencode.Dict_Entry{
		{key = bytes_of("v"), value = i64(PERSIST_VERSION)},
		{key = bytes_of("id"), value = id_bytes[:]},
		{key = bytes_of("n4"), value = raw4},
		{key = bytes_of("n6"), value = raw6},
	}
	out, err := bencode.encode(bencode.Dict{entries = entries}, allocator)
	if err.kind != .None {
		return nil, false
	}
	return out, true
}

parse_persist_nodes4 :: proc(raw: []u8, own: Node_Id, allocator: mem.Allocator) -> ([]Contact, bool) {
	if len(raw) % 26 != 0 || len(raw) / 26 > MAX_PERSIST_NODES {
		return nil, false
	}
	nodes := make([]Contact, len(raw) / 26, allocator)
	for i in 0 ..< len(nodes) {
		contact, ok := parse_compact_node(raw[i * 26:i * 26 + 26])
		if !ok || contact.id == own {
			delete(nodes, allocator)
			return nil, false
		}
		nodes[i] = contact
	}
	if persist_has_dup4(nodes) {
		delete(nodes, allocator)
		return nil, false
	}
	return nodes, true
}

parse_persist_nodes6 :: proc(raw: []u8, own: Node_Id, allocator: mem.Allocator) -> ([]Contact6, bool) {
	if len(raw) % COMPACT6_NODE_SIZE != 0 || len(raw) / COMPACT6_NODE_SIZE > MAX_PERSIST_NODES {
		return nil, false
	}
	nodes := make([]Contact6, len(raw) / COMPACT6_NODE_SIZE, allocator)
	for i in 0 ..< len(nodes) {
		start := i * COMPACT6_NODE_SIZE
		contact, ok := parse_compact_node6(raw[start:start + COMPACT6_NODE_SIZE])
		if !ok || contact.id == own {
			delete(nodes, allocator)
			return nil, false
		}
		nodes[i] = contact
	}
	if persist_has_dup6(nodes) {
		delete(nodes, allocator)
		return nil, false
	}
	return nodes, true
}

// state_decode parses and fully validates one state blob. Corrupt
// input returns ok=false and allocates nothing durable.
state_decode :: proc(data: []u8, allocator := context.allocator) -> (state: Persistent_State, ok: bool) {
	if len(data) == 0 || len(data) > MAX_STATE_BLOB {
		return Persistent_State{}, false
	}
	value, derr := bencode.decode(data, allocator)
	if derr.kind != .None {
		return Persistent_State{}, false
	}
	defer bencode.value_destroy(value, allocator)
	dict, is_dict := bencode.value_as_dict(value)
	if !is_dict {
		return Persistent_State{}, false
	}
	for entry in dict.entries {
		key := transmute(string)entry.key
		if key != "v" && key != "id" && key != "n4" && key != "n6" {
			return Persistent_State{}, false
		}
	}
	version, has_version := bencode.dict_get_int(&dict, "v")
	if !has_version || version != i64(PERSIST_VERSION) {
		return Persistent_State{}, false
	}
	id, id_ok := dict_id(&dict, "id")
	if !id_ok {
		return Persistent_State{}, false
	}
	raw4, present4, strict4 := dict_bytes_strict(&dict, "n4")
	raw6, present6, strict6 := dict_bytes_strict(&dict, "n6")
	if !strict4 || !strict6 {
		return Persistent_State{}, false
	}
	state.id = id
	if present4 && len(raw4) > 0 {
		nodes4, nodes4_ok := parse_persist_nodes4(raw4, id, allocator)
		if !nodes4_ok {
			return Persistent_State{}, false
		}
		state.nodes4 = nodes4
	}
	if present6 && len(raw6) > 0 {
		nodes6, nodes6_ok := parse_persist_nodes6(raw6, id, allocator)
		if !nodes6_ok {
			state_destroy(&state, allocator)
			return Persistent_State{}, false
		}
		state.nodes6 = nodes6
	}
	return state, true
}

collect_persist4 :: proc(table: ^Table, now: time.Tick, max: int, allocator: mem.Allocator) -> []Contact {
	if max <= 0 || table == nil || !table.ready {
		return nil
	}
	out := make([]Contact, max, allocator)
	count := 0
	for pass in 0 ..< 2 {
		want := Health.Good if pass == 0 else Health.Questionable
		for i in 0 ..< len(table.buckets) {
			bucket := &table.buckets[i]
			for j in 0 ..< bucket.len {
				if count >= max { break }
				if entry_health(&bucket.entries[j], now) == want {
					out[count] = bucket.entries[j].contact
					count += 1
				}
			}
		}
	}
	if count == 0 {
		delete(out, allocator)
		return nil
	}
	return out[:count]
}

collect_persist6 :: proc(table: ^Table6, now: time.Tick, max: int, allocator: mem.Allocator) -> []Contact6 {
	if max <= 0 || table == nil || !table.ready {
		return nil
	}
	out := make([]Contact6, max, allocator)
	count := 0
	for pass in 0 ..< 2 {
		want := Health.Good if pass == 0 else Health.Questionable
		for i in 0 ..< len(table.buckets) {
			bucket := &table.buckets[i]
			for j in 0 ..< bucket.len {
				if count >= max { break }
				if entry6_health(&bucket.entries[j], now) == want {
					out[count] = bucket.entries[j].contact
					count += 1
				}
			}
		}
	}
	if count == 0 {
		delete(out, allocator)
		return nil
	}
	return out[:count]
}

// node_capture_state collects up to max4/max6 non-Bad contacts (Good
// first, then Questionable) plus the node id. Counts above
// MAX_PERSIST_NODES are clamped. Free with state_destroy.
node_capture_state :: proc(node: ^Node, max4: int, max6: int, allocator := context.allocator) -> (state: Persistent_State, ok: bool) {
	if node == nil || !node.ready {
		return Persistent_State{}, false
	}
	now := time.tick_now()
	state.id = node.id
	state.nodes4 = collect_persist4(&node.table, now, min(max4, MAX_PERSIST_NODES), allocator)
	if node.has_table6 {
		state.nodes6 = collect_persist6(&node.table6, now, min(max6, MAX_PERSIST_NODES), allocator)
	}
	return state, true
}

// node_restore_state inserts decoded contacts without marking them
// verified: they enter Questionable (zero-tick stamp) so the caller
// confirms them with ping or bootstrap. IPv6 contacts are skipped
// when the node has no IPv6 table. Already-stored ids are kept.
node_restore_state :: proc(node: ^Node, state: Persistent_State) -> bool {
	if node == nil || !node.ready {
		return false
	}
	for contact in state.nodes4 {
		table_insert_at(&node.table, contact, time.Tick{})
	}
	if node.has_table6 {
		for contact in state.nodes6 {
			table6_insert_at(&node.table6, contact, time.Tick{})
		}
	}
	return true
}
