package staticgen

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
fixed_text_note_log :: proc(allocator: mem.Allocator) -> (topics: []types.Hash, data: []u8) {
	topics = make([]types.Hash, 2, allocator)
	topics[0] = Ev_TEXT_NOTE_TOPIC0
	sender := addr_bytes(0x31)
	topics[1], _ = encode_topic(abi.Type_Address{}, abi.Val_Address{value = sender}, allocator)
	payload := [3]u8{1, 2, 3}
	type_arr := [2]abi.Abi_Type{abi.Type_String{}, abi.Type_Bytes{}}
	vals := [2]abi.Abi_Value{
		abi.Val_String{value = "hello"},
		abi.Val_Bytes{data = payload[:]},
	}
	data, _ = abi.encode_params(type_arr[:], vals[:], allocator)
	return topics, data
}

@(private)
fixed_dynamic_error_data :: proc(allocator: mem.Allocator) -> []u8 {
	comps := [2]abi.Abi_Param{
		{name = "id", type = abi.Type_Uint{bits = 256}},
		{name = "owner", type = abi.Type_Address{}},
	}
	tuple_t := abi.Type_Tuple{components = comps[:]}
	elem_abi: abi.Abi_Type = tuple_t
	arr_t := abi.Type_Array{elem = &elem_abi}
	items := make([]abi.Abi_Value, 2, allocator)
	for i in 0 ..< 2 {
		fields := make([]abi.Abi_Value, 2, allocator)
		fields[0] = abi.Val_Uint{value = types.u256_from_u64(u64(i + 1))}
		fields[1] = abi.Val_Address{value = addr_bytes(u8(0x40 + i))}
		items[i] = abi.Val_Tuple{fields = fields}
	}
	payload := [3]u8{4, 5, 6}
	type_arr := [3]abi.Abi_Type{abi.Type_String{}, abi.Type_Bytes{}, arr_t}
	vals := [3]abi.Abi_Value{
		abi.Val_String{value = "hello"},
		abi.Val_Bytes{data = payload[:]},
		abi.Val_Array{items = items},
	}
	body, _ := abi.encode_params(type_arr[:], vals[:], allocator)
	full := make([]u8, 4 + len(body), allocator)
	sel := Ev_DYNAMIC_ERROR_SELECTOR
	copy(full[:4], sel[:])
	copy(full[4:], body)
	return full
}

@(private)
fixed_dynamic_error_fail_data :: proc(allocator: mem.Allocator) -> []u8 {
	comps := [2]abi.Abi_Param{
		{name = "id", type = abi.Type_Uint{bits = 256}},
		{name = "owner", type = abi.Type_Address{}},
	}
	tuple_t := abi.Type_Tuple{components = comps[:]}
	elem_abi: abi.Abi_Type = tuple_t
	arr_t := abi.Type_Array{elem = &elem_abi}
	payload := [3]u8{4, 5, 6}
	type_arr := [3]abi.Abi_Type{abi.Type_String{}, abi.Type_Bytes{}, arr_t}
	vals := [3]abi.Abi_Value{
		abi.Val_String{value = "hi"},
		abi.Val_Bytes{data = payload[:]},
		abi.Val_Array{items = nil},
	}
	body, _ := abi.encode_params(type_arr[:], vals[:], allocator)
	full := make([]u8, 4 + len(body), allocator)
	sel := Ev_DYNAMIC_ERROR_SELECTOR
	copy(full[:4], sel[:])
	copy(full[4:], body)
	return full
}

@(test)
test_event_error_static_no_alloc :: proc(t: ^testing.T) {
	setup_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(setup_buf)
	setup: mem.Arena
	mem.arena_init(&setup, setup_buf)
	setup_alloc := mem.arena_allocator(&setup)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	seed: u64 = 0x11
	transfer_topics, transfer_data, terr := make_valid_event_log(.Transfer, &seed, setup_alloc)
	testing.expect_value(t, terr, abi.Error.None)
	_, terr2 := Ev_Transfer_decode(transfer_topics, transfer_data, tracked)
	testing.expect_value(t, terr2, abi.Error.None)

	ping_seed: u64 = 0x22
	ping_topics, ping_data, perr := make_valid_event_log(.Ping, &ping_seed, setup_alloc)
	testing.expect_value(t, perr, abi.Error.None)
	_, perr2 := Ev_Ping_decode(ping_topics, ping_data, tracked)
	testing.expect_value(t, perr2, abi.Error.None)

	err_seed: u64 = 0x33
	static_data, serr := make_valid_error_data(.Static, &err_seed, setup_alloc)
	testing.expect_value(t, serr, abi.Error.None)
	_, serr2 := Ev_Static_Error_decode(static_data, tracked)
	testing.expect_value(t, serr2, abi.Error.None)

	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, track.peak_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_event_dynamic_allocation_and_destroy :: proc(t: ^testing.T) {
	setup_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(setup_buf)
	setup: mem.Arena
	mem.arena_init(&setup, setup_buf)
	setup_alloc := mem.arena_allocator(&setup)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	topics, data := fixed_text_note_log(setup_alloc)
	got, gerr := Ev_Text_Note_decode(topics, data, tracked)
	testing.expect_value(t, gerr, abi.Error.None)
	testing.expect_value(t, got.text, "hello")
	testing.expect_value(t, len(got.data), 3)
	testing.expect_value(t, track.total_allocation_count, i64(2))
	testing.expect_value(t, track.total_memory_allocated, i64(8))
	testing.expect_value(t, track.current_memory_allocated, i64(8))
	ev_abigen_destroy_5(&got, tracked)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	etrack: mem.Tracking_Allocator
	mem.tracking_allocator_init(&etrack, context.allocator)
	defer mem.tracking_allocator_destroy(&etrack)
	etracked := mem.tracking_allocator(&etrack)
	error_data := fixed_dynamic_error_data(setup_alloc)
	er, eerr := Ev_Dynamic_Error_decode(error_data, etracked)
	testing.expect_value(t, eerr, abi.Error.None)
	testing.expect_value(t, er.message, "hello")
	testing.expect_value(t, len(er.payload), 3)
	testing.expect_value(t, len(er.items), 2)
	testing.expect_value(t, etrack.total_allocation_count, i64(3))
	expected_bytes := i64(5 + 3 + 2 * size_of(Ev_Dynamic_Error_Items_Tuple))
	testing.expect_value(t, etrack.total_memory_allocated, expected_bytes)
	testing.expect_value(t, etrack.current_memory_allocated, expected_bytes)
	ev_abigen_destroy_19(&er, etracked)
	testing.expect_value(t, etrack.current_memory_allocated, i64(0))
	testing.expect_value(t, len(etrack.allocation_map), 0)
	testing.expect_value(t, len(etrack.bad_free_array), 0)
}

@(test)
test_event_error_validation_failure_cleanup :: proc(t: ^testing.T) {
	setup_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(setup_buf)
	setup: mem.Arena
	mem.arena_init(&setup, setup_buf)
	setup_alloc := mem.arena_allocator(&setup)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	topics, data := fixed_text_note_log(setup_alloc)
	bad := make([]u8, len(data), setup_alloc)
	copy(bad, data)
	bad[len(bad) - 1] = 0xff
	_, gerr := Ev_Text_Note_decode(topics, bad, tracked)
	testing.expect_value(t, gerr, abi.Error.Invalid_Padding)
	testing.expect_value(t, track.total_allocation_count, i64(1))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	etrack: mem.Tracking_Allocator
	mem.tracking_allocator_init(&etrack, context.allocator)
	defer mem.tracking_allocator_destroy(&etrack)
	etracked := mem.tracking_allocator(&etrack)
	error_data := fixed_dynamic_error_fail_data(setup_alloc)
	bad_error := make([]u8, len(error_data), setup_alloc)
	copy(bad_error, error_data)
	bad_error[len(bad_error) - 1] = 1
	_, eerr := Ev_Dynamic_Error_decode(bad_error, etracked)
	testing.expect_value(t, eerr, abi.Error.Input_Too_Short)
	testing.expect_value(t, etrack.total_allocation_count, i64(2))
	testing.expect_value(t, etrack.current_memory_allocated, i64(0))
	testing.expect_value(t, len(etrack.allocation_map), 0)
	testing.expect_value(t, len(etrack.bad_free_array), 0)
}

@(test)
test_event_error_allocation_failure_steps :: proc(t: ^testing.T) {
	setup_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(setup_buf)
	setup: mem.Arena
	mem.arena_init(&setup, setup_buf)
	setup_alloc := mem.arena_allocator(&setup)

	topics, text_data := fixed_text_note_log(setup_alloc)
	for step in 1 ..= 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Dec_Fail_State{backing = mem.tracking_allocator(&track), fail_at = step}
		fail_alloc := runtime.Allocator{procedure = dec_fail_alloc_proc, data = &state}
		_, err := Ev_Text_Note_decode(topics, text_data, fail_alloc)
		testing.expect_value(t, err, abi.Error.Alloc_Failed)
		testing.expect_value(t, state.calls, step)
		testing.expect_value(t, track.total_allocation_count, i64(step - 1))
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}

	error_data := fixed_dynamic_error_data(setup_alloc)
	for step in 1 ..= 3 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		state := Dec_Fail_State{backing = mem.tracking_allocator(&track), fail_at = step}
		fail_alloc := runtime.Allocator{procedure = dec_fail_alloc_proc, data = &state}
		_, err := Ev_Dynamic_Error_decode(error_data, fail_alloc)
		testing.expect_value(t, err, abi.Error.Alloc_Failed)
		testing.expect_value(t, state.calls, step)
		testing.expect_value(t, track.total_allocation_count, i64(step - 1))
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
}
