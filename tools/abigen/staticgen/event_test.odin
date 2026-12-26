package staticgen

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
run_event_kind :: proc(t: ^testing.T, kind: Event_Kind, rng: ^u64) -> bool {
	type_arr := parse_types(t, event_names(kind))
	defer destroy_types(type_arr)
	ref := make_event_ref(kind, type_arr, context.allocator)
	defer delete(ref.inputs, context.allocator)

	arena_buf := make([]u8, 8 * mem.Megabyte)
	defer delete(arena_buf)
	base_buf := make([]u8, 8 * mem.Megabyte)
	defer delete(base_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)
	base_arena: mem.Arena
	mem.arena_init(&base_arena, base_buf)
	base_alloc := mem.arena_allocator(&base_arena)

	for _ in 0 ..< 1000 {
		topics, data, derr := make_valid_event_log(kind, rng, arena_alloc)
		if derr != .None {
			testing.expect_value(t, derr, abi.Error.None)
			return false
		}
		same, gerr, werr := event_check(kind, ref, topics, data, arena_alloc)
		if !testing.expect(t, same && gerr == .None && werr == .None, "valid event mismatch") {
			mem.arena_free_all(&arena)
			return false
		}
		mem.arena_free_all(&arena)
	}
	base_topics: [8][]types.Hash
	base_data: [8][]u8
	for i in 0 ..< len(base_data) {
		topics, data, derr := make_valid_event_log(kind, rng, base_alloc)
		if derr != .None {
			testing.expect_value(t, derr, abi.Error.None)
			mem.arena_free_all(&base_arena)
			return false
		}
		base_topics[i] = topics
		base_data[i] = data
	}
	for _ in 0 ..< 2000 {
		idx := int(next_u64(rng) % u64(len(base_data)))
		topics, data := mutate_event_log(base_topics[idx], base_data[idx], rng, arena_alloc)
		same, gerr, werr := event_check(kind, ref, topics, data, arena_alloc)
		if !testing.expect(t, same && gerr == werr, "event mutation mismatch") {
			mem.arena_free_all(&arena)
			mem.arena_free_all(&base_arena)
			return false
		}
		mem.arena_free_all(&arena)
	}
	mem.arena_free_all(&base_arena)
	return true
}

@(private)
run_error_kind :: proc(t: ^testing.T, kind: Error_Kind, rng: ^u64) -> bool {
	type_arr := parse_types(t, error_names(kind))
	defer destroy_types(type_arr)

	arena_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(arena_buf)
	base_buf := make([]u8, 4 * mem.Megabyte)
	defer delete(base_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)
	base_arena: mem.Arena
	mem.arena_init(&base_arena, base_buf)
	base_alloc := mem.arena_allocator(&base_arena)

	for _ in 0 ..< 1000 {
		data, derr := make_valid_error_data(kind, rng, arena_alloc)
		if derr != .None {
			testing.expect_value(t, derr, abi.Error.None)
			return false
		}
		same, gerr, werr := error_check(kind, type_arr, data, arena_alloc)
		if !testing.expect(t, same && gerr == .None && werr == .None, "valid error mismatch") {
			mem.arena_free_all(&arena)
			return false
		}
		mem.arena_free_all(&arena)
	}
	bases: [8][]u8
	for i in 0 ..< len(bases) {
		data, derr := make_valid_error_data(kind, rng, base_alloc)
		if derr != .None {
			testing.expect_value(t, derr, abi.Error.None)
			mem.arena_free_all(&base_arena)
			return false
		}
		bases[i] = data
	}
	for _ in 0 ..< 2000 {
		base := bases[int(next_u64(rng) % u64(len(bases)))]
		data := mutate_data(base, rng, arena_alloc)
		same, gerr, werr := error_check(kind, type_arr, data, arena_alloc)
		if !testing.expect(t, same && gerr == werr, "error mutation mismatch") {
			mem.arena_free_all(&arena)
			mem.arena_free_all(&base_arena)
			return false
		}
		mem.arena_free_all(&arena)
	}
	mem.arena_free_all(&base_arena)
	return true
}

@(test)
test_events_and_errors_random_and_mutations :: proc(t: ^testing.T) {
	rng: u64 = 0x2468_ace0_1357_9bdf
	events := [6]Event_Kind{.Transfer, .TextNote, .DynamicIndexed, .AnonSale, .IndexedOnly, .Ping}
	for kind in events {
		if !run_event_kind(t, kind, &rng) {
			return
		}
	}
	errors := [4]Error_Kind{.Empty, .Static, .Dynamic, .Nested}
	for kind in errors {
		if !run_error_kind(t, kind, &rng) {
			return
		}
	}
}

@(test)
test_event_explicit_edges :: proc(t: ^testing.T) {
	setup_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(setup_buf)
	setup: mem.Arena
	mem.arena_init(&setup, setup_buf)
	setup_alloc := mem.arena_allocator(&setup)

	// Transfer: topic count, topic0 and indexed padding.
	type_arr := parse_types(t, event_names(.Transfer))
	defer destroy_types(type_arr)
	ref := make_event_ref(.Transfer, type_arr, context.allocator)
	defer delete(ref.inputs, context.allocator)
	seed: u64 = 0x11
	topics, data, terr := make_valid_event_log(.Transfer, &seed, setup_alloc)
	testing.expect_value(t, terr, abi.Error.None)
	_, count_err := Ev_Transfer_decode(topics[:2], data, setup_alloc)
	testing.expect_value(t, count_err, abi.Error.Topic_Count_Mismatch)
	bad := [3]types.Hash{}
	copy(bad[:], topics)
	bad[0][31] ~= 1
	ev, berr := Ev_Transfer_decode(bad[:], data, setup_alloc)
	testing.expect_value(t, berr, abi.Error.Selector_Mismatch)
	testing.expect(t, ev == Ev_Transfer_Event{})
	bad[0] = topics[0]
	bad[1][0] = 1
	_, perr := Ev_Transfer_decode(bad[:], data, setup_alloc)
	testing.expect_value(t, perr, abi.Error.Invalid_Padding)

	// Anonymous event: no topic0, wrong topic count rejected.
	anon_seed: u64 = 0x22
	anon_topics, anon_data, aerr := make_valid_event_log(.AnonSale, &anon_seed, setup_alloc)
	testing.expect_value(t, aerr, abi.Error.None)
	anon_types := parse_types(t, event_names(.AnonSale))
	defer destroy_types(anon_types)
	ref_anon := make_event_ref(.AnonSale, anon_types, context.allocator)
	defer delete(ref_anon.inputs, context.allocator)
	same, gerr, werr := event_check(.AnonSale, ref_anon, anon_topics, anon_data, setup_alloc)
	testing.expect(t, same && gerr == .None && werr == .None)
	_, anon_count_err := Ev_Anon_Sale_decode(anon_topics[:1], anon_data, setup_alloc)
	testing.expect_value(t, anon_count_err, abi.Error.Topic_Count_Mismatch)

	// Indexed dynamic values stay hashes; trailing data is accepted.
	dyn_seed: u64 = 0x33
	dyn_topics, dyn_data, derr := make_valid_event_log(.DynamicIndexed, &dyn_seed, setup_alloc)
	testing.expect_value(t, derr, abi.Error.None)
	got_dyn, gerr2 := Ev_Dynamic_Indexed_decode(dyn_topics, dyn_data, setup_alloc)
	testing.expect_value(t, gerr2, abi.Error.None)
	testing.expect(t, got_dyn.note == dyn_topics[1])
	testing.expect(t, got_dyn.pair == dyn_topics[2])
	testing.expect(t, got_dyn.meta == dyn_topics[3])
	trailing := make([]u8, len(dyn_data) + 5, setup_alloc)
	copy(trailing, dyn_data)
	_, trail_err := Ev_Dynamic_Indexed_decode(dyn_topics, trailing, setup_alloc)
	testing.expect_value(t, trail_err, abi.Error.None)

	// Error selector, length and trailing data edges.
	_, short_err := Ev_Static_Error_decode([]u8{1, 2, 3}, setup_alloc)
	testing.expect_value(t, short_err, abi.Error.Input_Too_Short)
	sel_bad := Ev_STATIC_ERROR_SELECTOR
	sel_bad[0] ~= 1
	_, sel_err := Ev_Static_Error_decode(sel_bad[:], setup_alloc)
	testing.expect_value(t, sel_err, abi.Error.Selector_Mismatch)
	empty_bad := Ev_EMPTY_ERROR_SELECTOR
	full := [6]u8{0, 0, 0, 0, 1, 2}
	copy(full[:4], empty_bad[:])
	_, empty_err := Ev_Empty_Error_decode(full[:], setup_alloc)
	testing.expect_value(t, empty_err, abi.Error.None)
}
