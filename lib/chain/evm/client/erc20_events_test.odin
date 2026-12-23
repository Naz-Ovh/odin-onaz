package client

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
E20E_TEST_ADDR_C_HEX :: "0x3c44cdddb6a900fa2b585dd299e03d12fa4293bc"

@(private)
E20E_TEST_TRANSFER_TOPIC_HEX :: "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"

@(private)
E20E_TEST_APPROVAL_TOPIC_HEX :: "0x8c5be1e5ebec7d5bd14f71427d1e84f3dd0314c0f7b2291e5b200ac8c7c3b925"

@(private)
e20e_test_topic_addr :: proc(addr: types.Address) -> types.Hash {
	topic: types.Hash
	a := addr
	copy(topic[12:], a[:])
	return topic
}

@(private)
e20e_test_hash :: proc(byte: u8) -> types.Hash {
	hash: types.Hash
	for i in 0 ..< len(hash) {
		hash[i] = byte
	}
	return hash
}

@(private)
e20e_test_value :: proc() -> types.U256 {
	word: [32]u8
	for i in 0 ..< len(word) {
		word[i] = u8(0x10 + i)
	}
	return types.u256_from_be_bytes(word)
}

@(private)
e20e_test_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	e, ok := err.(abi.Error)
	testing.expect(t, ok && e == want)
}

@(private)
e20e_test_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	e, ok := err.(Client_Error)
	testing.expect(t, ok && e == want)
}

E20E_Test_Fail_Alloc :: struct {
	backing: runtime.Allocator,
	fail:    bool,
	allocs:  int,
}

@(private)
e20e_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^E20E_Test_Fail_Alloc)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.allocs += 1
		if state.fail {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
e20e_test_fail_allocator :: proc(state: ^E20E_Test_Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = e20e_test_alloc_proc, data = state}
}

@(test)
test_erc20_event_topics_and_transfer_filter :: proc(t: ^testing.T) {
	transfer_topic := must_hash(E20E_TEST_TRANSFER_TOPIC_HEX)
	testing.expect_value(t, erc20_transfer_topic(), transfer_topic)
	testing.expect_value(t, erc20_approval_topic(), must_hash(E20E_TEST_APPROVAL_TOPIC_HEX))
	token := must_addr(ANVIL0_HEX)
	from := must_addr(ANVIL1_HEX)
	to := must_addr(E20E_TEST_ADDR_C_HEX)
	from_topic := e20e_test_topic_addr(from)
	to_topic := e20e_test_topic_addr(to)

	f0, e0 := erc20_transfer_filter()
	testing.expect(t, e0 == nil)
	testing.expect_value(t, len(f0.topics), 1)
	testing.expect_value(t, f0.topics[0].?, transfer_topic)
	_, has_addr := f0.address.?
	testing.expect(t, !has_addr)
	log_filter_destroy(&f0)
	testing.expect(t, f0.topics == nil)

	f_token, e1 := erc20_transfer_filter(token = token)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, f_token.address.?, token)
	testing.expect_value(t, len(f_token.topics), 1)
	log_filter_destroy(&f_token)

	f_from, e2 := erc20_transfer_filter(from = from)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, len(f_from.topics), 2)
	testing.expect_value(t, f_from.topics[0].?, transfer_topic)
	testing.expect_value(t, f_from.topics[1].?, from_topic)
	log_filter_destroy(&f_from)

	f_both, e3 := erc20_transfer_filter(token = token, from = from, to = to)
	testing.expect(t, e3 == nil)
	testing.expect_value(t, len(f_both.topics), 3)
	testing.expect_value(t, f_both.topics[1].?, from_topic)
	testing.expect_value(t, f_both.topics[2].?, to_topic)
	log_filter_destroy(&f_both)

	f_to, e4 := erc20_transfer_filter(to = to)
	testing.expect(t, e4 == nil)
	testing.expect_value(t, len(f_to.topics), 3)
	_, has_from_slot := f_to.topics[1].?
	testing.expect(t, !has_from_slot)
	testing.expect_value(t, f_to.topics[2].?, to_topic)
	log_filter_destroy(&f_to)
	log_filter_destroy(&f_to)
	log_filter_destroy(nil)
}

@(test)
test_erc20_event_approval_filter :: proc(t: ^testing.T) {
	approval_topic := must_hash(E20E_TEST_APPROVAL_TOPIC_HEX)
	token := must_addr(ANVIL0_HEX)
	owner := must_addr(ANVIL1_HEX)
	spender := must_addr(E20E_TEST_ADDR_C_HEX)
	owner_topic := e20e_test_topic_addr(owner)
	spender_topic := e20e_test_topic_addr(spender)

	f0, e0 := erc20_approval_filter()
	testing.expect(t, e0 == nil)
	testing.expect_value(t, len(f0.topics), 1)
	testing.expect_value(t, f0.topics[0].?, approval_topic)
	log_filter_destroy(&f0)

	f_owner, e1 := erc20_approval_filter(token = token, owner = owner)
	testing.expect(t, e1 == nil)
	testing.expect_value(t, f_owner.address.?, token)
	testing.expect_value(t, len(f_owner.topics), 2)
	testing.expect_value(t, f_owner.topics[1].?, owner_topic)
	log_filter_destroy(&f_owner)

	f_both, e2 := erc20_approval_filter(token = token, owner = owner, spender = spender)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, len(f_both.topics), 3)
	testing.expect_value(t, f_both.topics[1].?, owner_topic)
	testing.expect_value(t, f_both.topics[2].?, spender_topic)
	log_filter_destroy(&f_both)

	f_spender, e3 := erc20_approval_filter(spender = spender)
	testing.expect(t, e3 == nil)
	testing.expect_value(t, len(f_spender.topics), 3)
	_, has_owner_slot := f_spender.topics[1].?
	testing.expect(t, !has_owner_slot)
	testing.expect_value(t, f_spender.topics[2].?, spender_topic)
	log_filter_destroy(&f_spender)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := E20E_Test_Fail_Alloc{
		backing = mem.tracking_allocator(&track),
		fail    = true,
	}
	oom_alloc := e20e_test_fail_allocator(&state)
	f_oom, oom_err := erc20_transfer_filter(token = token, allocator = oom_alloc)
	testing.expect(t, f_oom.topics == nil)
	e20e_test_expect_client_error(t, oom_err, .Alloc_Failed)
	a_oom, aerr := erc20_approval_filter(owner = owner, allocator = oom_alloc)
	testing.expect(t, a_oom.topics == nil)
	e20e_test_expect_client_error(t, aerr, .Alloc_Failed)
	testing.expect_value(t, state.allocs, 2)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
test_erc20_event_decoders_valid_zero_alloc :: proc(t: ^testing.T) {
	from := must_addr(ANVIL1_HEX)
	to := must_addr(E20E_TEST_ADDR_C_HEX)
	value := e20e_test_value()
	value_word := types.u256_to_be_bytes(value)
	transfer_topics := [3]types.Hash{
		erc20_transfer_topic(),
		e20e_test_topic_addr(from),
		e20e_test_topic_addr(to),
	}
	approval_topics := [3]types.Hash{
		erc20_approval_topic(),
		e20e_test_topic_addr(from),
		e20e_test_topic_addr(to),
	}
	transfer_log := rpc.Log{topics = transfer_topics[:], data = value_word[:]}
	approval_log := rpc.Log{topics = approval_topics[:], data = value_word[:]}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	transfer, terr := erc20_decode_transfer_log(transfer_log)
	approval, aerr := erc20_decode_approval_log(approval_log)
	transfer2, terr2 := erc20_decode_transfer_log(transfer_log, mem.tracking_allocator(&track))
	approval2, aerr2 := erc20_decode_approval_log(approval_log, mem.tracking_allocator(&track))
	context.allocator = old
	testing.expect(t, terr == nil && aerr == nil && terr2 == nil && aerr2 == nil)
	testing.expect_value(t, transfer, transfer2)
	testing.expect_value(t, approval, approval2)
	testing.expect_value(t, transfer.from, from)
	testing.expect_value(t, transfer.to, to)
	testing.expect(t, types.u256_eq(transfer.value, value))
	testing.expect_value(t, approval.owner, from)
	testing.expect_value(t, approval.spender, to)
	testing.expect(t, types.u256_eq(approval.value, value))
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	mem.tracking_allocator_destroy(&track)

	zero_word: [32]u8
	zero_log := rpc.Log{topics = transfer_topics[:], data = zero_word[:]}
	zero_transfer, zerr := erc20_decode_transfer_log(zero_log)
	testing.expect(t, zerr == nil && types.u256_is_zero(zero_transfer.value))
}

@(test)
test_erc20_transfer_log_malformed :: proc(t: ^testing.T) {
	from := must_addr(ANVIL1_HEX)
	to := must_addr(E20E_TEST_ADDR_C_HEX)
	value_word := types.u256_to_be_bytes(e20e_test_value())
	good_topics := [3]types.Hash{
		erc20_transfer_topic(),
		e20e_test_topic_addr(from),
		e20e_test_topic_addr(to),
	}

	bad_topic0 := good_topics
	bad_topic0[0] = erc20_approval_topic()
	_, e0 := erc20_decode_transfer_log(rpc.Log{topics = bad_topic0[:], data = value_word[:]})
	e20e_test_expect_abi_error(t, e0, .Selector_Mismatch)

	empty_topics: [3]types.Hash
	_, e_empty := erc20_decode_transfer_log(rpc.Log{topics = nil, data = value_word[:]})
	e20e_test_expect_abi_error(t, e_empty, .Topic_Count_Mismatch)
	_, e_short_topics := erc20_decode_transfer_log(rpc.Log{topics = good_topics[:2], data = value_word[:]})
	e20e_test_expect_abi_error(t, e_short_topics, .Topic_Count_Mismatch)
	_, e_long_topics := erc20_decode_transfer_log(rpc.Log{topics = empty_topics[:], data = value_word[:]})
	e20e_test_expect_abi_error(t, e_long_topics, .Selector_Mismatch)
	four_topics := [4]types.Hash{
		erc20_transfer_topic(),
		e20e_test_topic_addr(from),
		e20e_test_topic_addr(to),
		e20e_test_topic_addr(from),
	}
	_, e_four := erc20_decode_transfer_log(rpc.Log{topics = four_topics[:], data = value_word[:]})
	e20e_test_expect_abi_error(t, e_four, .Topic_Count_Mismatch)

	for idx in 0 ..< 2 {
		dirty_df := good_topics
		if idx == 0 {
			dirty_df[1][0] = 1
		} else {
			dirty_df[2][11] = 1
		}
		_, derr := erc20_decode_transfer_log(rpc.Log{topics = dirty_df[:], data = value_word[:]})
		e20e_test_expect_abi_error(t, derr, .Invalid_Padding)
	}

	short_data: [31]u8
	copy(short_data[:], value_word[:31])
	_, e_short := erc20_decode_transfer_log(rpc.Log{topics = good_topics[:], data = short_data[:]})
	e20e_test_expect_abi_error(t, e_short, .Input_Too_Short)
	_, e_empty_data := erc20_decode_transfer_log(rpc.Log{topics = good_topics[:], data = nil})
	e20e_test_expect_abi_error(t, e_empty_data, .Input_Too_Short)
	long_data: [33]u8
	copy(long_data[:32], value_word[:])
	_, e_long := erc20_decode_transfer_log(rpc.Log{topics = good_topics[:], data = long_data[:]})
	e20e_test_expect_abi_error(t, e_long, .Invalid_Length)
}

@(test)
test_erc20_approval_log_malformed :: proc(t: ^testing.T) {
	owner := must_addr(ANVIL1_HEX)
	spender := must_addr(E20E_TEST_ADDR_C_HEX)
	value_word := types.u256_to_be_bytes(e20e_test_value())
	good_topics := [3]types.Hash{
		erc20_approval_topic(),
		e20e_test_topic_addr(owner),
		e20e_test_topic_addr(spender),
	}

	bad_topic0 := good_topics
	bad_topic0[0] = erc20_transfer_topic()
	_, e0 := erc20_decode_approval_log(rpc.Log{topics = bad_topic0[:], data = value_word[:]})
	e20e_test_expect_abi_error(t, e0, .Selector_Mismatch)

	_, e_empty := erc20_decode_approval_log(rpc.Log{topics = nil, data = value_word[:]})
	e20e_test_expect_abi_error(t, e_empty, .Topic_Count_Mismatch)
	_, e_short_topics := erc20_decode_approval_log(rpc.Log{topics = good_topics[:2], data = value_word[:]})
	e20e_test_expect_abi_error(t, e_short_topics, .Topic_Count_Mismatch)
	four_topics := [4]types.Hash{
		erc20_approval_topic(),
		e20e_test_topic_addr(owner),
		e20e_test_topic_addr(spender),
		e20e_test_topic_addr(owner),
	}
	_, e_four := erc20_decode_approval_log(rpc.Log{topics = four_topics[:], data = value_word[:]})
	e20e_test_expect_abi_error(t, e_four, .Topic_Count_Mismatch)

	for idx in 0 ..< 2 {
		dirty := good_topics
		if idx == 0 {
			dirty[1][11] = 0x80
		} else {
			dirty[2][0] = 0x01
		}
		_, derr := erc20_decode_approval_log(rpc.Log{topics = dirty[:], data = value_word[:]})
		e20e_test_expect_abi_error(t, derr, .Invalid_Padding)
	}

	short_data: [31]u8
	copy(short_data[:], value_word[:31])
	_, e_short := erc20_decode_approval_log(rpc.Log{topics = good_topics[:], data = short_data[:]})
	e20e_test_expect_abi_error(t, e_short, .Input_Too_Short)
	long_data: [33]u8
	copy(long_data[:32], value_word[:])
	long_data[32] = 1
	_, e_long := erc20_decode_approval_log(rpc.Log{topics = good_topics[:], data = long_data[:]})
	e20e_test_expect_abi_error(t, e_long, .Invalid_Length)
}

@(test)
test_erc20_permit_request_parity_and_cleanup :: proc(t: ^testing.T) {
	token := must_addr(ANVIL0_HEX)
	owner := must_addr(ANVIL1_HEX)
	spender := must_addr(E20E_TEST_ADDR_C_HEX)
	value := types.u256_from_u64(1_000_000)
	deadline := types.u256_from_u64(2_000_000_000)
	r := e20e_test_hash(0x11)
	s := e20e_test_hash(0x22)
	expected_buf: [ERC20_PERMIT_CALLDATA_BYTES]u8
	expected, berr := erc20_permit_calldata_buf(
		owner, spender, value, deadline, 27, r, s, expected_buf[:],
	)
	testing.expect(t, berr == nil)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	req, rerr := erc20_permit_request(token, owner, spender, value, deadline, 27, r, s, alloc)
	testing.expect(t, rerr == nil)
	data, dok := req.data.?
	testing.expect(t, dok)
	testing.expect_value(t, len(data), ERC20_PERMIT_CALLDATA_BYTES)
	testing.expect_value(t, string(data), string(expected))
	testing.expect_value(t, req.to.?, token)
	_, from_ok := req.from.?
	_, value_ok := req.value.?
	testing.expect(t, !from_ok && !value_ok)
	tx_request_destroy(&req, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_erc20_permit_request_rejects_and_oom :: proc(t: ^testing.T) {
	token := must_addr(ANVIL0_HEX)
	owner := must_addr(ANVIL1_HEX)
	spender := must_addr(E20E_TEST_ADDR_C_HEX)
	value := types.u256_from_u64(7)
	deadline := types.u256_from_u64(9)
	r := e20e_test_hash(0x33)
	s := e20e_test_hash(0x44)

	cases := [3]struct {
		token_addr:   types.Address,
		owner_addr:   types.Address,
		spender_addr: types.Address,
	}{
		{token_addr = types.ADDRESS_ZERO, owner_addr = owner, spender_addr = spender},
		{token_addr = token, owner_addr = types.ADDRESS_ZERO, spender_addr = spender},
		{token_addr = token, owner_addr = owner, spender_addr = types.ADDRESS_ZERO},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := E20E_Test_Fail_Alloc{backing = mem.tracking_allocator(&track)}
	alloc := e20e_test_fail_allocator(&state)

	for c in cases {
		req, err := erc20_permit_request(
			c.token_addr, c.owner_addr, c.spender_addr, value, deadline, 27, r, s, alloc,
		)
		testing.expect(t, req.data == nil)
		e20e_test_expect_client_error(t, err, .Invalid_Params)
	}
	testing.expect_value(t, state.allocs, 0)

	state.fail = true
	req, oom_err := erc20_permit_request(
		token, owner, spender, value, deadline, 27, r, s, alloc,
	)
	testing.expect(t, req.data == nil)
	e20e_test_expect_client_error(t, oom_err, .Alloc_Failed)
	testing.expect_value(t, state.allocs, 1)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, track.total_allocation_count, 0)
}
