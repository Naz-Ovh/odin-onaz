package cache

import "core:testing"
import "core:time"
import vmem "core:mem/virtual"
import prep "onaz:ono/middleware/prepare"

@(private)
live_entries :: proc(store: ^Store) -> int {
	count := 0
	for entry in store.entries {
		if entry.live {
			count += 1
		}
	}
	return count
}

@(private)
test_saved :: proc(body: string) -> Saved_Response {
	copy, _ := saved_copy_slice(transmute([]u8)body, context.allocator)
	return Saved_Response{status = 200, body = copy}
}

@(test)
test_cache_store_replaces_key_seeds_and_sweeps :: proc(t: ^testing.T) {
	arena: vmem.Arena
	if !testing.expect(t, vmem.arena_init_growing(&arena, 64 * 1024) == nil, "arena init") {
		return
	}
	defer vmem.arena_destroy(&arena)
	parts := make([dynamic]prep.Loop_Part_Entry, vmem.arena_allocator(&arena))
	env := Prepare_Env{allocator = vmem.arena_allocator(&arena), loop_parts = &parts}
	prepared := prepare(Config{max_bytes = 100 * 1024, max_entry_bytes = 100 * 1024}, &env)
	data := prepared.data
	d := (^Data)(data)
	store := (^Store)(store_make(data, context.allocator))
	if !testing.expect(t, store != nil, "store make") {
		return
	}
	defer store_destroy(data, store, context.allocator)
	other := (^Store)(store_make(data, context.allocator))
	if other != nil {
		testing.expect(t, store.hash_seed != other.hash_seed, "random seeds differ")
		store_destroy(data, other, context.allocator)
	}
	key := transmute([]u8)string("same-key")
	info := Key_Info{key = key, path_off = 0, path_len = len(key)}
	testing.expect(t, store_insert(store, d, info, test_saved("one"), 60), "insert one")
	testing.expect(t, store_insert(store, d, info, test_saved("two"), 60), "replace key")
	handle, hit := store_lookup(store, info, time.tick_now())
	testing.expect(t, hit && handle != 0, "lookup replaced key")
	if hit {
		entry := entry_at(store, handle)
		testing.expect_value(t, string(entry.saved.body), "two")
		testing.expect_value(t, store.bytes_used, entry.size)
	}
	testing.expect_value(t, live_entries(store), 1)

	for i in 0 ..< 10 {
		k := [16]u8{}
		k[0] = 'k'
		k[1] = u8('0' + i)
		ki := Key_Info{key = k[:2], path_off = 0, path_len = 2}
		testing.expect(t, store_insert(store, d, ki, test_saved(""), 0), "expired insert")
	}
	testing.expect_value(t, live_entries(store), 11)
	store_sweep(store)
	testing.expect(t, live_entries(store) >= 1, "sweep is bounded")
	testing.expect(t, live_entries(store) <= 11 - SWEEP_BUDGET + 1, "sweep keeps a bounded step")
	store_sweep(store)
	testing.expect_value(t, live_entries(store), 1)
}

