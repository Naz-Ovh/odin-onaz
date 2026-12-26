package evm_rpc

import "base:runtime"
import "core:strings"
import "core:testing"
import jsonrpc "onaz:net/jsonrpc"
import types "onaz:chain/evm/types"

@(private)
async_test_delete_bytes :: proc(b: []u8) {
	if len(b) > 0 {
		delete(b)
	}
}

@(private)
async_test_delete_string :: proc(s: string) {
	if len(s) > 0 {
		delete(s)
	}
}

@(private)
Async_Test_Balance_Params :: struct {
	addr:  types.Address,
	block: Block_Tag,
}

@(private)
async_test_balance_params :: proc(user: rawptr, b: ^strings.Builder) {
	p := (^Async_Test_Balance_Params)(user)
	param_address(b, p.addr)
	param_block_tag(b, p.block)
}

@(test)
test_async_out_of_order_and_duplicate :: proc(t: ^testing.T) {
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	testing.expect_value(t, async_session_capacity(&s), 4)

	id1, req1, e1 := async_begin(&s, "eth_chainId")
	testing.expect(t, e1 == nil)
	testing.expect_value(t, id1, u64(1))
	testing.expect_value(t, string(req1), "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_chainId\",\"params\":[]}")
	id2, req2, e2 := async_begin(&s, "eth_blockNumber", `["latest"]`)
	testing.expect(t, e2 == nil)
	testing.expect_value(t, id2, u64(2))
	testing.expect_value(t, string(req2), "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_blockNumber\",\"params\":[\"latest\"]}")
	testing.expect_value(t, async_session_len(&s), 2)
	testing.expect(t, async_session_contains(&s, id1))
	testing.expect(t, async_session_contains(&s, id2))

	// Complete the second request first: out-of-order delivery is normal.
	res2, cerr2 := async_complete(&s, id2, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x10\"}")
	testing.expect(t, cerr2 == nil)
	testing.expect_value(t, res2, "\"0x10\"")
	async_test_delete_string(res2)
	testing.expect_value(t, async_session_len(&s), 1)
	testing.expect(t, !async_session_contains(&s, id2))

	res1, cerr1 := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, cerr1 == nil)
	testing.expect_value(t, res1, "\"0x1\"")
	async_test_delete_string(res1)
	testing.expect_value(t, async_session_len(&s), 0)

	// Duplicate and never-issued completions are stale, never replays.
	dup, derr := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, derr == Transport_Error.Not_Found)
	testing.expect_value(t, len(dup), 0)
	_, uerr := async_complete(&s, 999, "{\"jsonrpc\":\"2.0\",\"id\":999,\"result\":\"0x1\"}")
	testing.expect(t, uerr == Transport_Error.Not_Found)
	testing.expect_value(t, async_session_len(&s), 0)

	async_test_delete_bytes(req1)
	async_test_delete_bytes(req2)
}

@(test)
test_async_capacity_no_burned_id :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id1, req1, e1 := async_begin(&s, "eth_chainId", "[]")
	id2, req2, e2 := async_begin(&s, "eth_blockNumber", "[]")
	testing.expect(t, e1 == nil && e2 == nil)
	testing.expect_value(t, id2, u64(2))
	testing.expect_value(t, async_session_len(&s), 2)

	id3, req3, e3 := async_begin(&s, "eth_gasPrice", "[]")
	testing.expect(t, e3 == Transport_Error.Subscription_Queue_Full)
	testing.expect_value(t, id3, u64(0))
	testing.expect_value(t, len(req3), 0)
	testing.expect_value(t, async_session_len(&s), 2)

	res1, cerr := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, cerr == nil)
	async_test_delete_string(res1)

	// The rejected begin burned no id: the next id is 3, not 4.
	id4, req4, e4 := async_begin(&s, "eth_gasPrice", "[]")
	testing.expect(t, e4 == nil)
	testing.expect_value(t, id4, u64(3))
	testing.expect_value(t, string(req4), "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"eth_gasPrice\",\"params\":[]}")

	async_test_delete_bytes(req1)
	async_test_delete_bytes(req2)
	async_test_delete_bytes(req4)
}

@(test)
test_async_cancel_rejects_late_completion :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id1, req1, _ := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, async_cancel(&s, id1))
	testing.expect_value(t, async_session_len(&s), 0)
	testing.expect(t, !async_cancel(&s, id1))
	testing.expect(t, !async_cancel(&s, 4242))

	_, err := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, err == Transport_Error.Not_Found)
	async_test_delete_bytes(req1)
}

@(test)
test_async_rpc_error_propagated_and_consumed :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id1, req1, _ := async_begin(&s, "eth_call", "[]")
	res, err := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":3,\"message\":\"execution reverted\",\"data\":\"0x08c379a0\"}}")
	testing.expect_value(t, len(res), 0)
	switched := false
	switch e in err {
	case Rpc_Error:
		switched = true
		testing.expect_value(t, e.code, i64(3))
		testing.expect_value(t, e.message, "execution reverted")
		testing.expect_value(t, e.data, "0x08c379a0")
	case Transport_Error, Decode_Error:
		testing.expect(t, false, "expected Rpc_Error")
	}
	testing.expect(t, switched)
	error_destroy(&err)
	testing.expect_value(t, async_session_len(&s), 0)

	_, derr := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":3,\"message\":\"execution reverted\"}}")
	testing.expect(t, derr == Transport_Error.Not_Found)
	async_test_delete_bytes(req1)
}

@(test)
test_async_malformed_mismatch_and_oversized :: proc(t: ^testing.T) {
	s, ierr := async_session_init(8)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	cases := []struct {
		resp: string,
		want: Error,
	}{
		{"", Decode_Error.Invalid_Json},
		{"not json", Decode_Error.Invalid_Json},
		{"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"", Decode_Error.Invalid_Json},
		{"{\"jsonrpc\":\"2.0\",\"id\":1}", Decode_Error.Invalid_Envelope},
		{"{\"jsonrpc\":\"1.0\",\"id\":1,\"result\":\"0x1\"}", Decode_Error.Invalid_Envelope},
		{"{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\",\"error\":{\"code\":1,\"message\":\"x\"}}", Decode_Error.Invalid_Envelope},
		{"{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"result\":\"0x1\"}", Decode_Error.Invalid_Id},
		{"{\"jsonrpc\":\"2.0\",\"id\":9,\"result\":\"0x1\"}", Decode_Error.Invalid_Id},
	}
	for c in cases {
		id, req, berr := async_begin(&s, "eth_chainId", "[]")
		testing.expect(t, berr == nil)
		res, err := async_complete(&s, id, c.resp)
		testing.expect(t, err == c.want)
		testing.expect_value(t, len(res), 0)
		// Terminal even on parse failure: the slot is freed, a retry is stale.
		testing.expect_value(t, async_session_len(&s), 0)
		_, derr := async_complete(&s, id, c.resp)
		testing.expect(t, derr == Transport_Error.Not_Found)
		async_test_delete_bytes(req)
	}

	// Embedded-id mismatch consumes only the addressed pending request; a
	// fresh session keeps the expected ids literal (1 and 2).
	mm, mmerr := async_session_init(4)
	testing.expect(t, mmerr == nil)
	defer async_session_destroy(&mm)
	id_a, req_a, _ := async_begin(&mm, "eth_chainId", "[]")
	id_b, req_b, _ := async_begin(&mm, "eth_blockNumber", "[]")
	testing.expect_value(t, id_a, u64(1))
	testing.expect_value(t, id_b, u64(2))
	_, merr := async_complete(&mm, id_a, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x1\"}")
	testing.expect(t, merr == Decode_Error.Invalid_Id)
	testing.expect_value(t, async_session_len(&mm), 1)
	testing.expect(t, async_session_contains(&mm, id_b))
	res_b, berr2 := async_complete(&mm, id_b, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":\"0x10\"}")
	testing.expect(t, berr2 == nil)
	testing.expect_value(t, res_b, "\"0x10\"")
	async_test_delete_string(res_b)
	async_test_delete_bytes(req_a)
	async_test_delete_bytes(req_b)

	// Oversized responses are rejected before parsing and consume the id.
	small, serr := async_session_init(2, context.allocator, 32)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&small)
	big_id, big_req, _ := async_begin(&small, "eth_chainId", "[]")
	_, berr := async_complete(&small, big_id, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x111111111111111111111111111111111111\"}")
	testing.expect(t, berr == Transport_Error.Response_Too_Large)
	testing.expect_value(t, async_session_len(&small), 0)
	async_test_delete_bytes(big_req)
}

@(test)
test_async_begin_validation_burns_no_id :: proc(t: ^testing.T) {
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	_, req, err := async_begin(&s, "", "[]")
	testing.expect(t, err == Decode_Error.Wrong_Type)
	testing.expect_value(t, len(req), 0)

	_, req, err = async_begin(&s, "eth_chainId", "{}")
	testing.expect(t, err == Decode_Error.Wrong_Type)
	testing.expect_value(t, len(req), 0)

	_, req, err = async_begin(&s, "eth_chainId", "[,")
	testing.expect(t, err == Decode_Error.Invalid_Json)
	testing.expect_value(t, len(req), 0)

	_, req, err = async_begin(&s, "eth_chainId", "[] trailing")
	testing.expect(t, err == Decode_Error.Invalid_Json)
	testing.expect_value(t, len(req), 0)

	testing.expect_value(t, async_session_len(&s), 0)
	id, ok_req, oerr := async_begin(&s, "eth_chainId", "[ ]")
	testing.expect(t, oerr == nil)
	testing.expect_value(t, id, u64(1))
	async_test_delete_bytes(ok_req)
	res, cerr := async_complete(&s, id, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, cerr == nil)
	async_test_delete_string(res)
}

@(test)
test_async_begin_builder_typed_params :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	params := Async_Test_Balance_Params{
		addr  = test_addr(ANVIL_FROM_HEX),
		block = Block_Tag_Name.Latest,
	}
	id, req, err := async_begin_builder(&s, "eth_getBalance", &params, async_test_balance_params)
	testing.expect(t, err == nil)
	testing.expect_value(t, id, u64(1))
	want := "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"eth_getBalance\",\"params\":[\"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266\",\"latest\"]}"
	testing.expect_value(t, string(req), want)
	async_test_delete_bytes(req)

	raw, cerr := async_complete(&s, id, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0xde0b6b3a7640000\"}")
	testing.expect(t, cerr == nil)
	balance, derr := decode_result_u256(raw, context.allocator)
	testing.expect(t, derr == nil)
	testing.expect(t, types.u256_eq(balance, types.u256_from_u64(1000000000000000000)))
	async_test_delete_string(raw)

	// A nil builder callback means no params.
	id2, req2, err2 := async_begin_builder(&s, "eth_chainId", nil, nil)
	testing.expect(t, err2 == nil)
	testing.expect_value(t, string(req2), "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"eth_chainId\",\"params\":[]}")
	async_test_delete_bytes(req2)
	testing.expect(t, async_cancel(&s, id2))
}

@(test)
test_async_fail_transfers_error :: proc(t: ^testing.T) {
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id1, req1, _ := async_begin(&s, "eth_chainId", "[]")
	ferr := async_fail(&s, id1, Transport_Error.Http_Failed)
	testing.expect(t, ferr == Transport_Error.Http_Failed)
	testing.expect_value(t, async_session_len(&s), 0)
	testing.expect(t, async_fail(&s, id1, Transport_Error.Http_Failed) == Transport_Error.Not_Found)

	// An owned Rpc_Error passed by the host transfers to the return value.
	msg, _ := strings.clone("host boom")
	id2, req2, _ := async_begin(&s, "eth_chainId", "[]")
	host_err: Error = Rpc_Error{code = -32000, message = msg}
	got := async_fail(&s, id2, host_err)
	switched := false
	switch e in got {
	case Rpc_Error:
		switched = true
		testing.expect_value(t, e.message, "host boom")
	case Transport_Error, Decode_Error:
		testing.expect(t, false, "expected transferred Rpc_Error")
	}
	testing.expect(t, switched)
	error_destroy(&got)

	// A stale fail does not consume the host error: caller still destroys it.
	msg2, _ := strings.clone("stale boom")
	stale_err: Error = Rpc_Error{code = -1, message = msg2}
	ret := async_fail(&s, 9999, stale_err)
	testing.expect(t, ret == Transport_Error.Not_Found)
	error_destroy(&stale_err)

	// nil failure becomes Custom_Failed and still consumes the slot.
	id3, req3, _ := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, async_fail(&s, id3, nil) == Transport_Error.Custom_Failed)
	testing.expect_value(t, async_session_len(&s), 0)

	async_test_delete_bytes(req1)
	async_test_delete_bytes(req2)
	async_test_delete_bytes(req3)
}

@(test)
test_async_borrowed_response_is_cloned :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id, req, _ := async_begin(&s, "eth_chainId", "[]")
	async_test_delete_bytes(req)
	resp_text := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x2a\"}"
	buf, _ := make([]u8, len(resp_text))
	copy(buf, resp_text)
	res, err := async_complete(&s, id, string(buf))
	testing.expect(t, err == nil)
	for i in 0 ..< len(buf) {
		buf[i] = 'x'
	}
	testing.expect_value(t, res, "\"0x2a\"")
	async_test_delete_string(res)
	async_test_delete_bytes(buf)
}

@(test)
test_async_zero_session_and_destroy_with_pending :: proc(t: ^testing.T) {
	s: Async_Session
	testing.expect_value(t, async_session_len(&s), 0)
	testing.expect_value(t, async_session_capacity(&s), 0)

	id, req, err := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, err == nil)
	testing.expect_value(t, id, u64(1))
	testing.expect_value(t, async_session_capacity(&s), DEFAULT_ASYNC_SESSION_CAPACITY)

	// Destroying with a pending id frees only session storage; the caller
	// still owns (and deletes) the request bytes it received.
	async_session_destroy(&s)
	testing.expect_value(t, async_session_len(&s), 0)
	testing.expect_value(t, async_session_capacity(&s), 0)
	async_test_delete_bytes(req)

	// Double destroy and nil destroy are safe.
	async_session_destroy(&s)
	async_session_destroy(nil)
}

@(test)
test_async_nil_session :: proc(t: ^testing.T) {
	id, req, err := async_begin(nil, "eth_chainId", "[]")
	testing.expect(t, err == Transport_Error.Not_Configured)
	testing.expect_value(t, id, u64(0))
	testing.expect_value(t, len(req), 0)

	_, cerr := async_complete(nil, 1, "{}")
	testing.expect(t, cerr == Transport_Error.Not_Configured)
	testing.expect(t, async_fail(nil, 1, Transport_Error.Http_Failed) == Transport_Error.Not_Configured)
	testing.expect(t, !async_cancel(nil, 1))
	testing.expect_value(t, async_session_len(nil), 0)
	testing.expect(t, !async_session_contains(nil, 1))
}

@(private)
Async_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
async_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Async_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_async_swap_remove_preserves_remaining_ids :: proc(t: ^testing.T) {
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	id1, req1, e1 := async_begin(&s, "eth_chainId", "[]")
	id2, req2, e2 := async_begin(&s, "eth_blockNumber", "[]")
	id3, req3, e3 := async_begin(&s, "eth_gasPrice", "[]")
	testing.expect(t, e1 == nil && e2 == nil && e3 == nil)
	testing.expect_value(t, async_session_len(&s), 3)

	// Removing the middle id swaps the last pending id into its slot.
	testing.expect(t, async_cancel(&s, id2))
	testing.expect_value(t, async_session_len(&s), 2)
	testing.expect(t, async_session_contains(&s, id1))
	testing.expect(t, async_session_contains(&s, id3))
	testing.expect(t, !async_session_contains(&s, id2))

	res3, cerr3 := async_complete(&s, id3, "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":\"0x3\"}")
	testing.expect(t, cerr3 == nil)
	testing.expect_value(t, res3, "\"0x3\"")
	async_test_delete_string(res3)
	res1, cerr1 := async_complete(&s, id1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"0x1\"}")
	testing.expect(t, cerr1 == nil)
	testing.expect_value(t, res1, "\"0x1\"")
	async_test_delete_string(res1)
	testing.expect_value(t, async_session_len(&s), 0)

	async_test_delete_bytes(req1)
	async_test_delete_bytes(req2)
	async_test_delete_bytes(req3)
}

@(test)
test_async_id_exhaustion_refuses_instead_of_recycling :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	s.next_id = ASYNC_SESSION_MAX_ID

	id, req, err := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, err == nil)
	testing.expect_value(t, id, ASYNC_SESSION_MAX_ID)
	want := "{\"jsonrpc\":\"2.0\",\"id\":9007199254740991,\"method\":\"eth_chainId\",\"params\":[]}"
	testing.expect_value(t, string(req), want)
	async_test_delete_bytes(req)
	testing.expect(t, async_session_contains(&s, id))

	_, req2, err2 := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, err2 == Decode_Error.Overflow)
	testing.expect_value(t, len(req2), 0)
	testing.expect_value(t, async_session_len(&s), 1)
	_, req3, err3 := async_begin_builder(&s, "eth_chainId", nil, nil)
	testing.expect(t, err3 == Decode_Error.Overflow)
	testing.expect_value(t, len(req3), 0)

	// Cancel frees capacity but never recycles the expired id range.
	testing.expect(t, async_cancel(&s, id))
	_, req4, err4 := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, err4 == Decode_Error.Overflow)
	testing.expect_value(t, len(req4), 0)
	testing.expect_value(t, async_session_len(&s), 0)
}

@(test)
test_async_capacity_arithmetic_rejects_overflow :: proc(t: ^testing.T) {
	_, err := async_session_init(max(int))
	testing.expect(t, err == Decode_Error.Overflow)

	s, ierr := async_session_init(-4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	testing.expect_value(t, async_session_capacity(&s), DEFAULT_ASYNC_SESSION_CAPACITY)
}

@(test)
test_async_begin_raw_single_alloc_and_escape :: proc(t: ^testing.T) {
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	method := "a\"b\\c\n\x01"
	params := "  [ \"x\" , 1 ]  "
	state := Async_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := runtime.Allocator{procedure = async_test_alloc_proc, data = &state}
	id, req, err := async_begin(&s, method, params, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, id, u64(1))
	testing.expect_value(t, state.alloc_count, 1)
	want := "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"a\\\"b\\\\c\\n\\u0001\",\"params\":[ \"x\" , 1 ]}"
	testing.expect_value(t, string(req), want)

	// The request bytes are owned by the caller's allocator.
	failing := Async_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	fail_alloc := runtime.Allocator{procedure = async_test_alloc_proc, data = &failing}
	id2, req2, err2 := async_begin(&s, "eth_chainId", "[]", fail_alloc)
	testing.expect(t, err2 == Decode_Error.Allocation_Failed)
	testing.expect_value(t, id2, u64(0))
	testing.expect_value(t, len(req2), 0)
	testing.expect_value(t, async_session_len(&s), 1)
	testing.expect_value(t, failing.alloc_count, 1)

	// The failed allocation burned no id: the next begin issues 2.
	id3, req3, err3 := async_begin(&s, "eth_chainId", "[]")
	testing.expect(t, err3 == nil)
	testing.expect_value(t, id3, u64(2))
	delete(req, alloc)
	async_test_delete_bytes(req2)
	async_test_delete_bytes(req3)
}

@(test)
test_async_begin_builder_allocation_failure_propagates :: proc(t: ^testing.T) {
	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	params := Async_Test_Balance_Params{
		addr  = test_addr(ANVIL_FROM_HEX),
		block = Block_Tag_Name.Latest,
	}
	count_state := Async_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	count_alloc := runtime.Allocator{procedure = async_test_alloc_proc, data = &count_state}
	id, req, err := async_begin_builder(&s, "eth_getBalance", &params, async_test_balance_params, count_alloc)
	testing.expect(t, err == nil)
	testing.expect(t, id == 1)
	delete(req, count_alloc)
	testing.expect(t, async_cancel(&s, id))
	total := count_state.alloc_count
	testing.expect(t, total >= 2)

	// Fail every allocation point in turn, including builder growth and
	// the final request clone. Every failure is Allocation_Failed, never a
	// truncated-but-valid request and never a pending id left behind.
	for fail_idx in 0 ..< total {
		fail_state := Async_Test_Alloc_State{backing = context.allocator, fail_at = fail_idx}
		fail_alloc := runtime.Allocator{procedure = async_test_alloc_proc, data = &fail_state}
		bad_id, bad_req, bad_err := async_begin_builder(&s, "eth_getBalance", &params, async_test_balance_params, fail_alloc)
		testing.expectf(t, bad_err == Decode_Error.Allocation_Failed, "fail_at=%d got %v", fail_idx, bad_err)
		testing.expect_value(t, bad_id, u64(0))
		testing.expect_value(t, len(bad_req), 0)
		testing.expect_value(t, async_session_len(&s), 0)
	}
}

@(test)
test_async_checked_size_helpers_reject_overflow :: proc(t: ^testing.T) {
	parts_overflow := [?]int{max(int), 1}
	_, ok := async_checked_total(parts_overflow[:])
	testing.expect(t, !ok)
	parts_negative := [?]int{-1}
	_, ok = async_checked_total(parts_negative[:])
	testing.expect(t, !ok)
	parts_max := [?]int{max(int) - 1, 1}
	total, ok_max := async_checked_total(parts_max[:])
	testing.expect(t, ok_max)
	testing.expect_value(t, total, max(int))

	escaped, eok := jsonrpc.json_string_escaped_len("a\"\x01")
	testing.expect(t, eok)
	testing.expect_value(t, escaped, 1 + 2 + 6)
}
