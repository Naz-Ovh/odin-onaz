package evm_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
UORPC_OP_HASH_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
@(private)
UORPC_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
@(private)
UORPC_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
UORPC_TX_HEX :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
@(private)
UORPC_BLOCK_HEX :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"

@(private)
UORPC_USER_OP_JSON :: `{"sender":"` + UORPC_SENDER_HEX +
	`","nonce":"0x2a","callData":"0xdead","signature":"0x1234"}`

@(private)
UORPC_BY_HASH_JSON :: `{"userOperation":` + UORPC_USER_OP_JSON +
	`,"entryPoint":"` + UORPC_ENTRY_HEX +
	`","blockNumber":"0x10","blockHash":"` + UORPC_BLOCK_HEX +
	`","transactionHash":"` + UORPC_TX_HEX + `"}`

@(private)
UORPC_RECEIPT_JSON :: `{"userOpHash":"` + UORPC_OP_HASH_HEX +
	`","entryPoint":"` + UORPC_ENTRY_HEX +
	`","sender":"` + UORPC_SENDER_HEX +
	`","nonce":"0x2a","actualGasCost":"0x1","actualGasUsed":"0x1"` +
	`,"success":true,"logs":[],"receipt":{"transactionHash":"` + UORPC_TX_HEX +
	`","transactionIndex":"0x0","from":"` + UORPC_SENDER_HEX +
	`","cumulativeGasUsed":"0x1","gasUsed":"0x1","status":"0x1","logs":[]}}`

@(private, require_results)
uorpc_addr :: proc(hex: string) -> types.Address {
	a, err := parse_data_address(hex)
	if err != nil {
		panic("bad test address")
	}
	return a
}

@(private, require_results)
uorpc_hash :: proc(hex: string) -> types.Hash {
	h, err := parse_data_hash(hex)
	if err != nil {
		panic("bad test hash")
	}
	return h
}

@(private)
uorpc_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
UORPC_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
uorpc_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^UORPC_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.alloc_count
		st.alloc_count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(
			st.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
uorpc_alloc :: proc(st: ^UORPC_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = uorpc_alloc_proc, data = st}
}

@(test)
test_user_operation_rpc_params_and_receipt_async :: proc(t: ^testing.T) {
	h := uorpc_hash(UORPC_OP_HASH_HEX)
	params, perr := user_operation_hash_params_json(h)
	testing.expect(t, perr == nil)
	if perr != nil {
		error_destroy(&perr)
		return
	}
	defer delete(params)
	want_params := `["` + UORPC_OP_HASH_HEX + `"]`
	testing.expect_value(t, params, want_params)
	rparams, rerr := get_user_operation_receipt_params_json(h)
	testing.expect(t, rerr == nil && rparams == want_params)
	if rerr == nil {
		delete(rparams)
	}
	bparams, berr := get_user_operation_by_hash_params_json(h)
	testing.expect(t, berr == nil && bparams == want_params)
	if berr == nil {
		delete(bparams)
	}

	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	id, req, aerr := async_get_user_operation_receipt_begin(&s, h)
	testing.expect(t, aerr == nil)
	testing.expect_value(t, id, u64(1))
	want_req := `{"jsonrpc":"2.0","id":1,"method":"eth_getUserOperationReceipt","params":[` +
		`"` + UORPC_OP_HASH_HEX + `"]}`
	testing.expect_value(t, string(req), want_req)
	defer delete(req)

	null_env := `{"jsonrpc":"2.0","id":1,"result":null}`
	maybe, cerr := async_get_user_operation_receipt_complete(
		&s, id, null_env, h, uorpc_addr(UORPC_ENTRY_HEX),
	)
	testing.expect(t, cerr == nil)
	_, has_receipt := maybe.?
	testing.expect(t, !has_receipt)
	_, stale := async_get_user_operation_receipt_complete(
		&s, id, null_env, h, uorpc_addr(UORPC_ENTRY_HEX),
	)
	testing.expect(t, stale == Transport_Error.Not_Found)
	testing.expect_value(t, async_session_len(&s), 0)
}

@(test)
test_user_operation_rpc_native_wrappers :: proc(t: ^testing.T) {
	op_hash := uorpc_hash(UORPC_OP_HASH_HEX)
	entry_point := uorpc_addr(UORPC_ENTRY_HEX)
	sender := uorpc_addr(UORPC_SENDER_HEX)
	nonce := types.u256_from_u64(0x2a)
	params, perr := get_user_operation_receipt_params_json(op_hash)
	testing.expect(t, perr == nil)
	if perr != nil {
		error_destroy(&perr)
		return
	}
	defer delete(params)
	mock := Mock_Transport{entries = []Mock_Entry{
		{
			method   = USER_OPERATION_RECEIPT_METHOD,
			params   = params,
			response = `{"jsonrpc":"2.0","id":1,"result":` + UORPC_RECEIPT_JSON + `}`,
		},
		{
			method   = USER_OPERATION_BY_HASH_METHOD,
			params   = params,
			response = `{"jsonrpc":"2.0","id":2,"result":` + UORPC_BY_HASH_JSON + `}`,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)

	maybe_receipt, rerr := get_user_operation_receipt(
		&c, op_hash, entry_point, sender, nonce,
	)
	testing.expect(t, rerr == nil)
	if rerr != nil {
		error_destroy(&rerr)
	} else {
		rec, has_rec := maybe_receipt.?
		testing.expect(t, has_rec && rec.success && rec.user_op_hash == op_hash)
		if has_rec {
			user_operation_receipt_destroy(&rec)
		}
	}
	maybe_op, oerr := get_user_operation_by_hash(&c, op_hash, entry_point)
	testing.expect(t, oerr == nil)
	if oerr != nil {
		error_destroy(&oerr)
	} else {
		op, has_op := maybe_op.?
		testing.expect(t, has_op)
		if has_op {
			testing.expect_value(t, op.user_operation, UORPC_USER_OP_JSON)
			testing.expect_value(t, op.entry_point, entry_point)
			testing.expect_value(t, op.block_number.(u64), u64(0x10))
			testing.expect_value(t, op.block_hash.(types.Hash), uorpc_hash(UORPC_BLOCK_HEX))
			testing.expect_value(t, op.transaction_hash.(types.Hash), uorpc_hash(UORPC_TX_HEX))
			user_operation_by_hash_destroy(&op)
		}
	}

	_, nil_rec := get_user_operation_receipt(nil, op_hash, entry_point)
	testing.expect(t, nil_rec == Transport_Error.Not_Configured)
	_, nil_op := get_user_operation_by_hash(nil, op_hash)
	testing.expect(t, nil_op == Transport_Error.Not_Configured)
}

@(test)
test_user_operation_by_hash_decode_and_ownership :: proc(t: ^testing.T) {
	entry_point := uorpc_addr(UORPC_ENTRY_HEX)
	raw, aerr := make([]u8, len(UORPC_BY_HASH_JSON), context.allocator)
	testing.expect(t, aerr == nil)
	if aerr != nil {
		return
	}
	defer delete(raw)
	copy(raw, transmute([]u8)string(UORPC_BY_HASH_JSON))

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	maybe_op, derr := decode_result_user_operation_by_hash(
		string(raw), entry_point, ta,
	)
	testing.expect(t, derr == nil)
	if derr != nil {
		error_destroy(&derr, ta)
		uorpc_track_clean(t, &track)
		return
	}
	for i in 0 ..< len(raw) {
		raw[i] = 'x'
	}
	op, has_op := maybe_op.?
	testing.expect(t, has_op)
	if has_op {
		testing.expect_value(t, op.user_operation, UORPC_USER_OP_JSON)
		testing.expect_value(t, op.entry_point, entry_point)
		testing.expect_value(t, op.block_number.(u64), u64(0x10))
		testing.expect_value(t, op.block_hash.(types.Hash), uorpc_hash(UORPC_BLOCK_HEX))
		testing.expect_value(t, op.transaction_hash.(types.Hash), uorpc_hash(UORPC_TX_HEX))
		user_operation_by_hash_destroy(&op, ta)
		testing.expect_value(t, len(op.user_operation), 0)
		user_operation_by_hash_destroy(&op, ta)
	}
	user_operation_by_hash_destroy(nil, ta)
	uorpc_track_clean(t, &track)

	null_op, null_err := decode_result_user_operation_by_hash("null", entry_point)
	testing.expect(t, null_err == nil)
	_, has_null := null_op.?
	testing.expect(t, !has_null)
	if null_err != nil {
		error_destroy(&null_err)
	}

	minimal := `{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
		`","blockNumber":null,"blockHash":null,"transactionHash":null}`
	min_op, min_err := decode_result_user_operation_by_hash(minimal)
	testing.expect(t, min_err == nil)
	if min_err != nil {
		error_destroy(&min_err)
	} else if got, ok := min_op.?; ok {
		testing.expect_value(t, got.user_operation, "{}")
		testing.expect(t, got.block_number == nil && got.block_hash == nil)
		testing.expect(t, got.transaction_hash == nil)
		user_operation_by_hash_destroy(&got)
	}
}

@(private)
uorpc_expect_by_hash_error :: proc(
	t: ^testing.T,
	raw: string,
	expected: Maybe(types.Address),
	want: Decode_Error,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	out, err := decode_result_user_operation_by_hash(raw, expected, ta)
	testing.expect(t, err == want)
	_, has_out := out.?
	testing.expect(t, !has_out)
	free_err := err
	error_destroy(&free_err, ta)
	uorpc_track_clean(t, &track)
}

@(test)
test_user_operation_by_hash_validation_errors :: proc(t: ^testing.T) {
	ep := uorpc_addr(UORPC_ENTRY_HEX)
	other := ep
	other[19] = other[19] ~ 1

	uorpc_expect_by_hash_error(t, UORPC_BY_HASH_JSON, other, .Wrong_Type)
	uorpc_expect_by_hash_error(t, `{}`, ep, .Missing_Field)
	uorpc_expect_by_hash_error(
		t, `{"entryPoint":"` + UORPC_ENTRY_HEX + `"}`, ep, .Missing_Field,
	)
	uorpc_expect_by_hash_error(t, "", ep, .Invalid_Json)
	uorpc_expect_by_hash_error(t, UORPC_BY_HASH_JSON + " trailing", ep, .Invalid_Json)
	uorpc_expect_by_hash_error(
		t, `{"userOperation":[],"entryPoint":"` + UORPC_ENTRY_HEX + `"}`,
		ep, .Wrong_Type,
	)
	uorpc_expect_by_hash_error(
		t, `{"userOperation":{},"entryPoint":"0x12"}`, ep, .Invalid_Address,
	)
	uorpc_expect_by_hash_error(
		t,
		`{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
			`","blockNumber":"0x"}`,
		ep, .Invalid_Quantity,
	)
	uorpc_expect_by_hash_error(
		t,
		`{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
			`","blockNumber":-1}`,
		ep, .Invalid_Quantity,
	)
	uorpc_expect_by_hash_error(
		t,
		`{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
			`","blockHash":"0x12"}`,
		ep, .Invalid_Hash,
	)
	uorpc_expect_by_hash_error(
		t,
		`{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
			`","transactionHash":{}}`,
		ep, .Wrong_Type,
	)

	success := `{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX + `"}`
	maybe, err := decode_result_user_operation_by_hash(success, ep)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err)
	} else if op, ok := maybe.?; ok {
		testing.expect_value(t, op.entry_point, ep)
		user_operation_by_hash_destroy(&op)
	}
}

@(test)
test_user_operation_by_hash_duplicates_and_bounds :: proc(t: ^testing.T) {
	ep := uorpc_addr(UORPC_ENTRY_HEX)
	dup_escaped := `{"userOperation":{},"entryPoint":"` + UORPC_ENTRY_HEX +
		`","entryP\u006fint":"` + UORPC_ENTRY_HEX + `"}`
	uorpc_expect_by_hash_error(t, dup_escaped, ep, .Invalid_Json)

	dup_nested, _ := strings.replace_all(
		UORPC_BY_HASH_JSON, `"nonce":"0x2a"`, `"nonce":"0x2a","nonce":"0x2b"`,
	)
	defer delete(dup_nested)
	uorpc_expect_by_hash_error(t, dup_nested, ep, .Invalid_Json)

	dup_deep := `{"userOperation":{"x":{"a":1,"a":2}},"entryPoint":"` +
		UORPC_ENTRY_HEX + `"}`
	uorpc_expect_by_hash_error(t, dup_deep, ep, .Invalid_Json)

	dup_array := `{"userOperation":{"x":[{"b":1,"b":2}]},"entryPoint":"` +
		UORPC_ENTRY_HEX + `"}`
	uorpc_expect_by_hash_error(t, dup_array, ep, .Invalid_Json)

	oversized, oerr := make(
		[]u8, USER_OPERATION_BY_HASH_MAX_JSON_BYTES + 1, context.allocator,
	)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		for i in 0 ..< len(oversized) {
			oversized[i] = ' '
		}
		uorpc_expect_by_hash_error(t, string(oversized), ep, .Overflow)
		delete(oversized, context.allocator)
	}

	deep := strings.builder_make()
	defer strings.builder_destroy(&deep)
	for _ in 0 ..< USER_OPERATION_BY_HASH_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&deep, '[')
	}
	strings.write_byte(&deep, '0')
	for _ in 0 ..< USER_OPERATION_BY_HASH_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&deep, ']')
	}
	uorpc_expect_by_hash_error(t, strings.to_string(deep), ep, .Invalid_Json)
}

@(test)
test_user_operation_rpc_async_complete_errors_and_ownership :: proc(t: ^testing.T) {
	op_hash := uorpc_hash(UORPC_OP_HASH_HEX)
	entry_point := uorpc_addr(UORPC_ENTRY_HEX)
	s, ierr := async_session_init(4)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	id, req, berr := async_get_user_operation_receipt_begin(&s, op_hash, ta)
	testing.expect(t, berr == nil)
	delete(req, ta)
	err_env := `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"boom","data":"0xdead"}}`
	_, rerr := async_get_user_operation_receipt_complete(
		&s, id, err_env, op_hash, entry_point, nil, nil, ta,
	)
	testing.expect(t, rerr != nil)
	if rpc_err, ok := rerr.(Rpc_Error); ok {
		testing.expect_value(t, rpc_err.code, i64(-32000))
		testing.expect_value(t, rpc_err.message, "boom")
		testing.expect_value(t, rpc_err.data, "0xdead")
	} else {
		testing.expect(t, false)
	}
	free_err := rerr
	error_destroy(&free_err, ta)
	_, stale := async_get_user_operation_receipt_complete(
		&s, id, err_env, op_hash, entry_point, nil, nil, ta,
	)
	testing.expect(t, stale == Transport_Error.Not_Found)

	id2, req2, berr2 := async_get_user_operation_by_hash_begin(&s, op_hash, ta)
	testing.expect(t, berr2 == nil)
	delete(req2, ta)
	by_env := `{"jsonrpc":"2.0","id":2,"result":` + UORPC_BY_HASH_JSON + `}`
	maybe_op, oerr := async_get_user_operation_by_hash_complete(
		&s, id2, by_env, entry_point, ta,
	)
	testing.expect(t, oerr == nil)
	if oerr != nil {
		error_destroy(&oerr, ta)
	} else if op, ok := maybe_op.?; ok {
		testing.expect_value(t, op.user_operation, UORPC_USER_OP_JSON)
		user_operation_by_hash_destroy(&op, ta)
	}
	uorpc_track_clean(t, &track)
}

@(test)
test_user_operation_by_hash_oom_cleanup :: proc(t: ^testing.T) {
	ep := uorpc_addr(UORPC_ENTRY_HEX)
	track_count: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_count, context.allocator)
	count_state := UORPC_Alloc_State{
		backing = mem.tracking_allocator(&track_count),
		fail_at = -1,
	}
	out, err := decode_result_user_operation_by_hash(
		UORPC_BY_HASH_JSON, ep, uorpc_alloc(&count_state),
	)
	testing.expect(t, err == nil)
	total := count_state.alloc_count
	if err != nil {
		error_destroy(&err, uorpc_alloc(&count_state))
	} else if op, ok := out.?; ok {
		user_operation_by_hash_destroy(&op, uorpc_alloc(&count_state))
	}
	uorpc_track_clean(t, &track_count)
	mem.tracking_allocator_destroy(&track_count)
	testing.expect(t, total >= 1)

	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := UORPC_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := uorpc_alloc(&fail_state)
		fail_out, fail_err := decode_result_user_operation_by_hash(
			UORPC_BY_HASH_JSON, ep, fail_alloc,
		)
		testing.expect(t, fail_err != nil)
		_, has_out := fail_out.?
		testing.expect(t, !has_out)
		free_err := fail_err
		error_destroy(&free_err, fail_alloc)
		uorpc_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_user_operation_rpc_async_oom_cleanup :: proc(t: ^testing.T) {
	op_hash := uorpc_hash(UORPC_OP_HASH_HEX)
	entry_point := uorpc_addr(UORPC_ENTRY_HEX)
	for fail_idx in 0 ..< 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := UORPC_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := uorpc_alloc(&fail_state)
		s: Async_Session
		id, req, berr := async_get_user_operation_receipt_begin(
			&s, op_hash, fail_alloc,
		)
		testing.expect(t, berr == Decode_Error.Allocation_Failed)
		testing.expect_value(t, id, u64(0))
		testing.expect_value(t, len(req), 0)
		testing.expect_value(t, async_session_len(&s), 0)
		async_session_destroy(&s)
		uorpc_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}

	s, ierr := async_session_init(2)
	testing.expect(t, ierr == nil)
	defer async_session_destroy(&s)
	track_count: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_count, context.allocator)
	count_state := UORPC_Alloc_State{
		backing = mem.tracking_allocator(&track_count),
		fail_at = -1,
	}
	id0, req0, b0 := async_get_user_operation_receipt_begin(&s, op_hash)
	testing.expect(t, b0 == nil)
	delete(req0)
	envelope := `{"jsonrpc":"2.0","id":1,"result":` + UORPC_RECEIPT_JSON + `}`
	out, cerr := async_get_user_operation_receipt_complete(
		&s, id0, envelope, op_hash, entry_point,
		uorpc_addr(UORPC_SENDER_HEX), types.u256_from_u64(0x2a),
		uorpc_alloc(&count_state),
	)
	testing.expect(t, cerr == nil)
	total := count_state.alloc_count
	if cerr != nil {
		error_destroy(&cerr, uorpc_alloc(&count_state))
	} else if rec, ok := out.?; ok {
		user_operation_receipt_destroy(&rec, uorpc_alloc(&count_state))
	}
	uorpc_track_clean(t, &track_count)
	mem.tracking_allocator_destroy(&track_count)
	testing.expect(t, total >= 1)

	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := UORPC_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := uorpc_alloc(&fail_state)
		id, req, berr := async_get_user_operation_receipt_begin(&s, op_hash)
		testing.expect(t, berr == nil)
		delete(req)
		fail_out, fail_err := async_get_user_operation_receipt_complete(
			&s, id, envelope, op_hash, entry_point,
			uorpc_addr(UORPC_SENDER_HEX), types.u256_from_u64(0x2a), fail_alloc,
		)
		testing.expect(t, fail_err != nil)
		_, has_out := fail_out.?
		testing.expect(t, !has_out)
		free_err := fail_err
		error_destroy(&free_err, fail_alloc)
		testing.expect_value(t, async_session_len(&s), 0)
		uorpc_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}
