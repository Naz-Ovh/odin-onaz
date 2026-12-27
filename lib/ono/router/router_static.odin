package router

import "core:mem"
import "core:slice"

// Whole-path routes sit in an open-addressing hash table with at most half of its slots used.
// Compile tries several seeds and keeps the one with the shortest run of used slots, so a lookup,
// also a miss, looks at a few neighbouring slots only. A hash match is always confirmed byte by byte.

@(private)
ROUTER_SEED_TRIES :: 16

@(private)
Static_Key :: struct {
	off:  u32,
	len:  u32,
	leaf: u32,
}

@(private)
static_key_less :: proc(a, b: Build_Static) -> bool {
	if a.key != b.key {
		return a.key < b.key
	}
	if a.synthetic != b.synthetic {
		return !a.synthetic
	}
	return a.ref & int(ENTRY_MASK) < b.ref & int(ENTRY_MASK) // By definition, so by order of registration.
}

// flatten_statics groups the whole-path routes by path and fills the slots of the table.
@(private)
flatten_statics :: proc(f: ^Flat, bt: ^Build_Tree, t: ^Router_Tables, slots: ^[dynamic]Router_Slot, allocator: mem.Allocator) -> mem.Allocator_Error {
	statics := bt.statics[:]
	slice.sort_by(statics, static_key_less)
	keys := make([dynamic]Static_Key, 0, len(statics), allocator) or_return
	real := make([dynamic]int, 0, 4, allocator) or_return
	synthetic := make([dynamic]int, 0, 4, allocator) or_return
	for i := 0; i < len(statics); {
		j := i
		clear(&real)
		clear(&synthetic)
		for j < len(statics) && statics[j].key == statics[i].key {
			append(statics[j].synthetic ? &synthetic : &real, statics[j].ref) or_return
			j += 1
		}
		key := Static_Key{off = u32(len(f.text)), len = u32(len(statics[i].key))}
		key.leaf = flat_leaf(f, real[:], synthetic[:]) or_return
		append(&f.text, ..transmute([]u8)statics[i].key) or_return
		append(&keys, key) or_return
		t.static_min = len(statics[i].key) if len(keys) == 1 else min(t.static_min, len(statics[i].key))
		t.static_max = max(t.static_max, len(statics[i].key))
		i = j
	}
	t.static_n = len(keys)
	if t.static_n <= STATIC_LINEAR {
		for k in keys {
			append(slots, Router_Slot{key_off = k.off, key_len = k.len, leaf = k.leaf}) or_return
		}
		return nil
	}
	return build_slot_table(f, keys[:], t, slots, allocator)
}

// build_slot_table places the keys with the seed that gives the shortest run of used slots.
@(private)
build_slot_table :: proc(f: ^Flat, keys: []Static_Key, t: ^Router_Tables, slots: ^[dynamic]Router_Slot, allocator: mem.Allocator) -> mem.Allocator_Error {
	capacity := 8
	for capacity < 2 * len(keys) {
		capacity *= 2
	}
	trial := make([]Router_Slot, capacity, allocator) or_return
	best_run := max(int)
	for attempt in 0 ..< ROUTER_SEED_TRIES {
		seed := ROUTER_HASH_K0 * u64(attempt + 1)
		for &s in trial {
			s = Router_Slot{leaf = ROUTER_NONE}
		}
		place_keys(f, keys, trial, seed)
		run := longest_run(trial)
		if run < best_run {
			best_run = run
			t.seed = seed
			resize(slots, capacity) or_return
			copy(slots[:], trial)
		}
	}
	t.slot_mask = u64(capacity - 1)
	t.max_probe = best_run
	return nil
}

// place_keys inserts every key into slots (all free) with linear probing.
@(private)
place_keys :: proc(f: ^Flat, keys: []Static_Key, slots: []Router_Slot, seed: u64) {
	mask := u64(len(slots) - 1)
	text := raw_data(f.text)
	for k in keys {
		h := route_hash(text[k.off:], int(k.len), seed)
		i := h & mask
		for slots[i].leaf != ROUTER_NONE {
			i = (i + 1) & mask
		}
		slots[i] = Router_Slot{tag = u32(h >> 32), key_off = k.off, key_len = k.len, leaf = k.leaf}
	}
}

// longest_run returns the length of the longest run of used slots, wrapping at the end.
// There is always a free slot, as at most half of them are used.
@(private)
longest_run :: proc(slots: []Router_Slot) -> int {
	start := 0
	for slots[start].leaf != ROUTER_NONE {
		start += 1
	}
	best, run := 0, 0
	for k in 1 ..= len(slots) {
		if slots[(start + k) % len(slots)].leaf != ROUTER_NONE {
			run += 1
			best = max(best, run)
		} else {
			run = 0
		}
	}
	return best
}

// static_find returns the leaf of the whole-path route that equals path, or ROUTER_NONE.
// tables_check proved that a hash table has a power of two slots and slot_mask is one less, that
// every key lies inside text and that at least half of the slots are free, so the loop ends.
// A key of n bytes is compared only with a path of n bytes.
@(private)
static_find :: #force_inline proc(t: ^Router_Tables, path: string) -> u32 {
	n := len(path)
	if n < t.static_min || n > t.static_max {
		return ROUTER_NONE
	}
	text := raw_data(t.text)
	p := raw_data(path)
	if t.static_n <= STATIC_LINEAR {
		for s in t.slots {
			if int(s.key_len) == n && bytes_equal(p, text[s.key_off:], n) {
				return s.leaf
			}
		}
		return ROUTER_NONE
	}
	h := route_hash(p, n, t.seed)
	tag := u32(h >> 32)
	i := h & t.slot_mask
	for {
		s := &t.slots[i]
		if s.leaf == ROUTER_NONE {
			return ROUTER_NONE
		}
		if s.tag == tag && int(s.key_len) == n && bytes_equal(p, text[s.key_off:], n) {
			return s.leaf
		}
		i = (i + 1) & t.slot_mask
	}
}
