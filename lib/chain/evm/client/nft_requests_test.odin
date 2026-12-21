package client

import "base:runtime"
import "core:mem"
import "core:testing"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private)
NR_TOKEN_HEX :: "0x5FbDB2315678afecb367f032d93F642f64180aa3"
@(private)
NR_FROM_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
NR_TO_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"

@(private, require_results)
nr_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	assert(err == .None)
	return a
}

@(private)
nr_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(Client_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
nr_expect_options_preserved :: proc(t: ^testing.T, got, want: Tx_Request, token: types.Address) {
	testing.expect(t, got.to.? == token)
	testing.expect(t, got.from.? == want.from.?)
	testing.expect(t, types.u256_eq(got.value.?, want.value.?))
	testing.expect_value(t, got.nonce.?, want.nonce.?)
	testing.expect_value(t, got.gas_limit.?, want.gas_limit.?)
	testing.expect(t, types.u256_eq(got.max_fee_per_gas.?, want.max_fee_per_gas.?))
	testing.expect(t, types.u256_eq(got.max_priority_fee_per_gas.?, want.max_priority_fee_per_gas.?))
	testing.expect_value(t, got.chain_id.?, want.chain_id.?)
	testing.expect_value(t, got.kind.?, want.kind.?)
	testing.expect(t, raw_data(got.access_list.?) == raw_data(want.access_list.?))
	testing.expect(t, len(got.access_list.?) == len(want.access_list.?))
	testing.expect(t, raw_data(got.authorization_list.?) == raw_data(want.authorization_list.?))
	testing.expect(t, len(got.authorization_list.?) == len(want.authorization_list.?))
}

@(private, require_results)
nr_request_zero :: proc(r: Nft_Request) -> bool {
	return r.calldata == nil &&
		r.allocator.procedure == nil &&
		r.request.data == nil &&
		r.request.to == nil &&
		r.request.from == nil
}

@(private)
nr_expect_calldata :: proc(t: ^testing.T, got: []u8, want: []u8) {
	testing.expect_value(t, len(got), len(want))
	testing.expect_value(t, string(got), string(want))
}

@(test)
test_nft_requests_exact_calldata_and_options_preserved :: proc(t: ^testing.T) {
	token := nr_addr(NR_TOKEN_HEX)
	from := nr_addr(NR_FROM_HEX)
	to := nr_addr(NR_TO_HEX)
	operator := nr_addr(NR_TO_HEX)
	token_id := types.u256_from_u64(42)
	keys := [1]types.Hash{}
	slots := [1]tx.Access_List_Item{{address = to, storage_keys = keys[:]}}
	auths := [1]tx.Signed_Authorization{{
		auth = tx.Authorization{chain_id = types.u256_from_u64(1), address = to, nonce = 7},
		signature = types.Signature{r = types.u256_from_u64(2), s = types.u256_from_u64(3), y_parity = 1},
	}}
	options := Tx_Request{
		from                     = from,
		value                    = types.u256_from_u64(99),
		nonce                    = u64(5),
		gas_limit                = u64(21000),
		max_fee_per_gas          = types.u256_from_u64(200),
		max_priority_fee_per_gas = types.u256_from_u64(3),
		access_list              = slots[:],
		chain_id                 = u64(1),
		authorization_list       = auths[:],
		kind                     = tx.Tx_Type.Eip_7702,
	}
	ids := [2]types.U256{types.u256_from_u64(7), types.u256_from_u64(8)}
	amounts := [2]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}
	payload := []u8{0xde, 0xad, 0xbe, 0xef}
	ref: [512]u8

	want, werr := erc721_approve_calldata_buf(operator, token_id, ref[:])
	testing.expect(t, werr == nil)
	req_approve, aerr := erc721_approve_request(token, operator, token_id, options)
	testing.expect(t, aerr == nil)
	if aerr == nil {
		nr_expect_options_preserved(t, req_approve.request, options, token)
		nr_expect_calldata(t, req_approve.request.data.?, want)
		nr_expect_calldata(t, req_approve.calldata, want)
		testing.expect(t, req_approve.allocator.procedure != nil)
		nft_request_destroy(&req_approve)
		testing.expect(t, req_approve.calldata == nil && req_approve.request.data == nil)
	}

	want, werr = erc721_set_approval_for_all_calldata_buf(operator, true, ref[:])
	testing.expect(t, werr == nil)
	req_set, serr := erc721_set_approval_for_all_request(token, operator, true, options)
	testing.expect(t, serr == nil)
	if serr == nil {
		nr_expect_options_preserved(t, req_set.request, options, token)
		nr_expect_calldata(t, req_set.request.data.?, want)
		nft_request_destroy(&req_set)
	}

	need, rerr := erc721_safe_transfer_from_data_required_bytes(payload)
	testing.expect(t, rerr == nil)
	want, werr = erc721_safe_transfer_from_data_calldata_buf(from, to, token_id, payload, ref[:])
	testing.expect(t, werr == nil && need == len(want))
	req_data, derr := erc721_safe_transfer_from_data_request(
		token, from, to, token_id, payload, options,
	)
	testing.expect(t, derr == nil)
	if derr == nil {
		nr_expect_options_preserved(t, req_data.request, options, token)
		nr_expect_calldata(t, req_data.request.data.?, want)
		testing.expect(t, rawptr(raw_data(req_data.calldata)) != rawptr(raw_data(payload)))
		nft_request_destroy(&req_data)
	}

	need, rerr = erc1155_safe_batch_transfer_from_required_bytes(ids[:], amounts[:], payload)
	testing.expect(t, rerr == nil)
	want, werr = erc1155_safe_batch_transfer_from_calldata_buf(
		from, to, ids[:], amounts[:], payload, ref[:],
	)
	testing.expect(t, werr == nil && need == len(want))
	req_batch, berr := erc1155_safe_batch_transfer_from_request(
		token, from, to, ids[:], amounts[:], payload, options,
	)
	testing.expect(t, berr == nil)
	if berr == nil {
		nr_expect_options_preserved(t, req_batch.request, options, token)
		nr_expect_calldata(t, req_batch.request.data.?, want)
		testing.expect(t, rawptr(raw_data(req_batch.calldata)) != rawptr(raw_data(payload)))
		nft_request_destroy(&req_batch)
	}

	want, werr = erc1155_set_approval_for_all_calldata_buf(operator, false, ref[:])
	testing.expect(t, werr == nil)
	req_op, oerr := erc1155_set_approval_for_all_request(token, operator, false, options)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		nr_expect_options_preserved(t, req_op.request, options, token)
		nr_expect_calldata(t, req_op.request.data.?, want)
		nft_request_destroy(&req_op)
	}
}

@(private)
NR_Alloc_State :: struct {
	backing: runtime.Allocator,
	fail:    bool,
}

@(private)
nr_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^NR_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if st.fail {
			return nil, .Out_Of_Memory
		}
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return st.backing.procedure(
		st.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(private, require_results)
nr_allocator :: proc(st: ^NR_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = nr_alloc_proc, data = st}
}

@(test)
test_nft_requests_single_allocation_ownership_and_cleanup :: proc(t: ^testing.T) {
	token := nr_addr(NR_TOKEN_HEX)
	from := nr_addr(NR_FROM_HEX)
	to := nr_addr(NR_TO_HEX)
	token_id := types.u256_from_u64(42)
	payload := []u8{1, 2, 3, 4}
	ids := [1]types.U256{types.u256_from_u64(9)}
	amounts := [1]types.U256{types.u256_from_u64(3)}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	reqs: [5]Nft_Request
	errs: [5]Error
	reqs[0], errs[0] = erc721_approve_request(token, to, token_id, {}, alloc)
	reqs[1], errs[1] = erc721_set_approval_for_all_request(token, to, true, {}, alloc)
	reqs[2], errs[2] = erc721_safe_transfer_from_data_request(token, from, to, token_id, payload, {}, alloc)
	reqs[3], errs[3] = erc1155_safe_batch_transfer_from_request(
		token, from, to, ids[:], amounts[:], payload, {}, alloc,
	)
	reqs[4], errs[4] = erc1155_set_approval_for_all_request(token, to, false, {}, alloc)
	for i in 0 ..< len(reqs) {
		testing.expect(t, errs[i] == nil)
		testing.expect(t, reqs[i].calldata != nil && len(reqs[i].request.data.?) == len(reqs[i].calldata))
	}
	testing.expect_value(t, track.total_allocation_count, i64(5))
	for i in 0 ..< len(reqs) {
		nft_request_destroy(&reqs[i])
		testing.expect(t, nr_request_zero(reqs[i]))
	}
	testing.expect_value(t, track.total_allocation_count, i64(5))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	// Repeated destroy and nil destroy stay inert.
	nft_request_destroy(&reqs[0], alloc)
	nft_request_destroy(nil, alloc)
}

@(test)
test_nft_requests_borrowed_inputs_do_not_alias :: proc(t: ^testing.T) {
	token := nr_addr(NR_TOKEN_HEX)
	from := nr_addr(NR_FROM_HEX)
	to := nr_addr(NR_TO_HEX)
	token_id := types.u256_from_u64(42)
	payload := []u8{0xde, 0xad, 0xbe, 0xef}
	ids := [1]types.U256{types.u256_from_u64(7)}
	amounts := [1]types.U256{types.u256_from_u64(9)}

	ref_dst: [512]u8
	want_data, derr := erc721_safe_transfer_from_data_calldata_buf(
		from, to, token_id, payload, ref_dst[:],
	)
	testing.expect(t, derr == nil)
	req_data, derr2 := erc721_safe_transfer_from_data_request(token, from, to, token_id, payload)
	testing.expect(t, derr2 == nil)
	if derr2 == nil {
		defer nft_request_destroy(&req_data)
		payload[0] = 0
		nr_expect_calldata(t, req_data.request.data.?, want_data)
		testing.expect_value(t, req_data.request.data.?[4 + 128 + 32], u8(0xde))
	}

	want_batch, berr := erc1155_safe_batch_transfer_from_calldata_buf(
		from, to, ids[:], amounts[:], []u8{0xaa}, ref_dst[:],
	)
	testing.expect(t, berr == nil)
	extra := []u8{0xaa}
	req_batch, berr2 := erc1155_safe_batch_transfer_from_request(
		token, from, to, ids[:], amounts[:], extra,
	)
	testing.expect(t, berr2 == nil)
	if berr2 == nil {
		defer nft_request_destroy(&req_batch)
		ids[0] = types.u256_from_u64(99)
		amounts[0] = types.u256_from_u64(88)
		extra[0] = 0xbb
		nr_expect_calldata(t, req_batch.request.data.?, want_batch)
	}
}

@(test)
test_nft_requests_conflicts_errors_and_oom :: proc(t: ^testing.T) {
	token := nr_addr(NR_TOKEN_HEX)
	from := nr_addr(NR_FROM_HEX)
	to := nr_addr(NR_TO_HEX)
	token_id := types.u256_from_u64(42)
	payload := []u8{1, 2, 3}

	to_conflict := Tx_Request{to = Maybe(types.Address)(token)}
	data_empty_conflict := Tx_Request{data = Maybe([]u8)([]u8{})}
	data_conflict := Tx_Request{data = Maybe([]u8)([]u8{1, 2})}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	for conflict in ([3]Tx_Request{to_conflict, data_empty_conflict, data_conflict}) {
		req, err := erc721_approve_request(token, to, token_id, conflict, alloc)
		testing.expect(t, nr_request_zero(req))
		nr_expect_client_error(t, err, .Invalid_Params)
		req, err = erc721_set_approval_for_all_request(token, to, true, conflict, alloc)
		testing.expect(t, nr_request_zero(req))
		nr_expect_client_error(t, err, .Invalid_Params)
		req, err = erc721_safe_transfer_from_data_request(
			token, from, to, token_id, payload, conflict, alloc,
		)
		testing.expect(t, nr_request_zero(req))
		nr_expect_client_error(t, err, .Invalid_Params)
		req, err = erc1155_safe_batch_transfer_from_request(
			token, from, to, []types.U256{types.u256_from_u64(1)},
			[]types.U256{types.u256_from_u64(1)}, payload, conflict, alloc,
		)
		testing.expect(t, nr_request_zero(req))
		nr_expect_client_error(t, err, .Invalid_Params)
		req, err = erc1155_set_approval_for_all_request(token, to, true, conflict, alloc)
		testing.expect(t, nr_request_zero(req))
		nr_expect_client_error(t, err, .Invalid_Params)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))

	req_mismatch, merr := erc1155_safe_batch_transfer_from_request(
		token, from, to, []types.U256{types.u256_from_u64(1)},
		[]types.U256{types.u256_from_u64(1), types.u256_from_u64(2)}, payload, {}, alloc,
	)
	testing.expect(t, nr_request_zero(req_mismatch))
	nr_expect_client_error(t, merr, .Invalid_Params)
	testing.expect_value(t, track.total_allocation_count, i64(0))

	fail_state := NR_Alloc_State{backing = context.allocator, fail = true}
	fail_alloc := nr_allocator(&fail_state)
	req_oom, oom_err := erc721_approve_request(token, to, token_id, {}, fail_alloc)
	testing.expect(t, nr_request_zero(req_oom))
	nr_expect_client_error(t, oom_err, .Alloc_Failed)
	req_oom, oom_err = erc721_safe_transfer_from_data_request(
		token, from, to, token_id, payload, {}, fail_alloc,
	)
	testing.expect(t, nr_request_zero(req_oom))
	nr_expect_client_error(t, oom_err, .Alloc_Failed)
	ids := [1]types.U256{types.u256_from_u64(1)}
	amounts := [1]types.U256{types.u256_from_u64(2)}
	req_oom, oom_err = erc1155_safe_batch_transfer_from_request(
		token, from, to, ids[:], amounts[:], payload, {}, fail_alloc,
	)
	testing.expect(t, nr_request_zero(req_oom))
	nr_expect_client_error(t, oom_err, .Alloc_Failed)
}
