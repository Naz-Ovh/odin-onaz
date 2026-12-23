package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
BC_V07_ENTRY_HEX :: "0x0000000071727de22e5e9d8baf0edac6f37da032"
@(private)
BC_V08_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
@(private)
BC_SENDER_HEX :: "0x1111111111111111111111111111111111111111"
@(private)
BC_PAYMASTER_HEX :: "0x2222222222222222222222222222222222222222"
@(private)
BC_V07_HASH_HEX :: "0xe595fd46b5d04360325cc38a750aa10f32a3a745f04a31c7950c180e478276c5"

@(private)
bc_call_data := [4]u8{0xde, 0xad, 0xbe, 0xef}
@(private)
bc_pm_data := [2]u8{0xca, 0xfe}
@(private)
bc_signature := [5]u8{0x01, 0x02, 0x03, 0x04, 0x05}
@(private)
bc_estimate_result :: `{"preVerificationGas":"0x6000","verificationGasLimit":"0x20000","callGasLimit":"0x40000","paymasterVerificationGasLimit":"0x8000","paymasterPostOpGasLimit":"0x777","unknown":true}`

@(private, require_results)
bc_addr :: proc(hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	assert(err == .None)
	return addr
}

@(private, require_results)
bc_target_v07 :: proc(verified := true) -> Bundler_Entry_Point {
	return Bundler_Entry_Point{
		version     = .V07,
		entry_point = bc_addr(BC_V07_ENTRY_HEX),
		chain_id    = types.u256_from_u64(1),
		verified    = verified,
	}
}

@(private, require_results)
bc_target_v08 :: proc(verified := true) -> Bundler_Entry_Point {
	return Bundler_Entry_Point{
		version     = .V08,
		entry_point = bc_addr(BC_V08_ENTRY_HEX),
		chain_id    = types.u256_from_u64(31337),
		verified    = verified,
	}
}

@(private, require_results)
bc_v07_op :: proc() -> User_Operation {
	return User_Operation{
		version                  = .V07,
		entry_point              = bc_addr(BC_V07_ENTRY_HEX),
		chain_id                 = types.u256_from_u64(1),
		sender                   = bc_addr(BC_SENDER_HEX),
		nonce                    = types.u256_from_u64(42),
		call_data                = bc_call_data[:],
		verification_gas_limit   = types.u256_from_u64(100000),
		call_gas_limit           = types.u256_from_u64(200000),
		pre_verification_gas     = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas          = types.u256_from_u64(2_000_000_000),
	}
}

@(private, require_results)
bc_v08_op :: proc() -> User_Operation {
	return User_Operation{
		version                             = .V08,
		entry_point                         = bc_addr(BC_V08_ENTRY_HEX),
		chain_id                            = types.u256_from_u64(31337),
		sender                              = bc_addr(BC_SENDER_HEX),
		nonce                               = types.u256_from_u64(42),
		call_data                           = bc_call_data[:],
		verification_gas_limit              = types.u256_from_u64(100000),
		call_gas_limit                      = types.u256_from_u64(200000),
		pre_verification_gas                = types.u256_from_u64(21000),
		max_priority_fee_per_gas            = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas                     = types.u256_from_u64(2_000_000_000),
		paymaster                           = bc_addr(BC_PAYMASTER_HEX),
		paymaster_verification_gas_limit    = types.u256_from_u64(30000),
		paymaster_post_op_gas_limit         = types.u256_from_u64(40000),
		paymaster_data                      = bc_pm_data[:],
	}
}

@(private)
BC_Transport_State :: struct {
	response:     string,
	transport_error: rpc.Error,
	requests:     int,
	captured_buf: [4096]u8,
	captured_len: int,
}

@(private)
bc_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	state := cast(^BC_Transport_State)user
	state.requests += 1
	n := len(request)
	if n > len(state.captured_buf) {
		n = len(state.captured_buf)
	}
	copy(state.captured_buf[:n], request[:n])
	state.captured_len = n
	if state.transport_error != nil {
		return nil, state.transport_error
	}
	if len(state.response) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(state.response), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)state.response)
	return out, nil
}

@(private, require_results)
bc_captured :: proc(state: ^BC_Transport_State) -> string {
	return string(state.captured_buf[:state.captured_len])
}

@(private, require_results)
bc_result_response :: proc(result_json: string, id: u64) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result_json)
	strings.write_byte(&b, '}')
	out, err := strings.clone(strings.to_string(b), context.allocator)
	assert(err == nil)
	return out
}

@(private, require_results)
bc_error_response :: proc(code: i64, message, data: string, id: u64) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"error":{"code":`)
	strings.write_int(&b, int(code))
	strings.write_string(&b, `,"message":"`)
	strings.write_string(&b, message)
	strings.write_string(&b, `","data":"`)
	strings.write_string(&b, data)
	strings.write_string(&b, `"}}`)
	out, err := strings.clone(strings.to_string(b), context.allocator)
	assert(err == nil)
	return out
}

@(private, require_results)
bc_expected_request :: proc(method, params_json: string, id: u64 = 1) -> string {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"method":"`)
	strings.write_string(&b, method)
	strings.write_string(&b, `","params":`)
	strings.write_string(&b, params_json)
	strings.write_byte(&b, '}')
	out, err := strings.clone(strings.to_string(b), context.allocator)
	assert(err == nil)
	return out
}

@(private)
bc_expect_client_error :: proc(t: ^testing.T, err: Bundler_Error, want: Bundler_Client_Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(Bundler_Client_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
bc_expect_rpc_error :: proc(t: ^testing.T, err: Bundler_Error, code: i64) -> rpc.Rpc_Error {
	testing.expect(t, err != nil)
	if err == nil {
		return {}
	}
	got, ok := err.(rpc.Rpc_Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got.code, code)
	}
	return got
}

@(private)
bc_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_bundler_client_native_estimate_aa94_postop_and_rpc_error :: proc(t: ^testing.T) {
	op := bc_v08_op()
	q := Bundler_Estimate_Query{target = bc_target_v08(), op = &op, signature = bc_signature[:]}
	resp := bc_result_response(bc_estimate_result, 1)
	defer delete(resp, context.allocator)
	state := BC_Transport_State{response = resp}
	c := client_init(rpc.client_init(rpc.Transport(rpc.Custom_Transport{user = &state, send = bc_send})))
	defer client_destroy(&c)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := bundler_estimate_user_operation_gas(&c, &q, ta)
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect(t, types.u256_eq(got.operation.pre_verification_gas, types.u256_from_u64(0x6000)))
		testing.expect(t, types.u256_eq(got.operation.verification_gas_limit, types.u256_from_u64(0x20000)))
		testing.expect(t, types.u256_eq(got.operation.call_gas_limit, types.u256_from_u64(0x40000)))
		testing.expect(t, types.u256_eq(got.operation.paymaster_verification_gas_limit, types.u256_from_u64(0x8000)))
		testing.expect(t, types.u256_eq(got.operation.paymaster_post_op_gas_limit, types.u256_from_u64(40000)))
		pm, has_pm := got.estimate.paymaster_verification_gas_limit.?
		testing.expect(t, has_pm && types.u256_eq(pm, types.u256_from_u64(0x8000)))
	}
	testing.expect_value(t, state.requests, 1)
	size, serr := bundler_request_estimate_params_size(&op, bc_signature[:])
	testing.expect(t, serr == nil)
	params, aerr := bundler_estimate_alloc_params(&q, size, ta)
	testing.expect(t, aerr == nil)
	if aerr == nil {
		defer delete(params, ta)
		expected := bc_expected_request(BUNDLER_ESTIMATE_USER_OPERATION_GAS_METHOD, string(params))
		testing.expect_value(t, bc_captured(&state), expected)
		delete(expected, context.allocator)
	}
	bc_track_clean(t, &track)

	err_resp := bc_error_response(-32500, "AA21 didn't pay prefund", "0xdeadbeef", 2)
	defer delete(err_resp, context.allocator)
	state.response = err_resp
	_, rerr := bundler_estimate_user_operation_gas(&c, &q, ta)
	rpce := bc_expect_rpc_error(t, rerr, -32500)
	testing.expect_value(t, rpce.message, "AA21 didn't pay prefund")
	testing.expect_value(t, rpce.data, "0xdeadbeef")
	bundler_error_destroy(&rerr, ta)
	bc_track_clean(t, &track)

	// Unverified or mismatched trust fails before touching the transport.
	state.response = resp
	state.requests = 0
	bad_q := q
	bad_q.target.verified = false
	_, uerr := bundler_estimate_user_operation_gas(&c, &bad_q, ta)
	bc_expect_client_error(t, uerr, .Unverified_Target)
	bad_q = q
	bad_q.target.chain_id = types.u256_from_u64(2)
	_, merr := bundler_estimate_user_operation_gas(&c, &bad_q, ta)
	bc_expect_client_error(t, merr, .Target_Mismatch)
	testing.expect_value(t, state.requests, 0)
	bc_track_clean(t, &track)
}

@(test)
test_bundler_client_estimate_result_aa94_and_paymaster_rules :: proc(t: ^testing.T) {
	op := bc_v08_op()
	q := Bundler_Estimate_Query{target = bc_target_v08(), op = &op, signature = bc_signature[:]}
	got, err := bundler_estimate_user_operation_gas_checked_result(bc_estimate_result, &q)
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect(t, types.u256_eq(got.operation.paymaster_post_op_gas_limit, types.u256_from_u64(40000)))
	}
	over := `{"preVerificationGas":"0x6000","verificationGasLimit":"0x1000000000000000000000000000000","callGasLimit":"0x40000","paymasterVerificationGasLimit":"0x8000"}`
	_, oerr := bundler_estimate_user_operation_gas_checked_result(over, &q)
	if uerr, ok := oerr.(User_Operation_Error); ok {
		testing.expect_value(t, uerr, .EntryPoint_AA94_Overflow)
	} else {
		testing.expect(t, false, "expected AA94 overflow")
	}
	missing := `{"preVerificationGas":"0x6000","verificationGasLimit":"0x20000","callGasLimit":"0x40000"}`
	_, merr := bundler_estimate_user_operation_gas_checked_result(missing, &q)
	gasm, gok := merr.(Bundler_Gas_Error)
	testing.expect(t, gok)
	if gok {
		testing.expect_value(t, gasm, Bundler_Gas_Error.Missing_Field)
	}
	_, nil_err := bundler_estimate_user_operation_gas_checked_result(bc_estimate_result, nil)
	bc_expect_client_error(t, nil_err, .Invalid_Query)
}

@(test)
test_bundler_client_native_send_outcomes_and_binding :: proc(t: ^testing.T) {
	op := bc_v07_op()
	q := Bundler_Send_Query{target = bc_target_v07(), op = &op, signature = bc_signature[:]}
	hash_json := `"` + BC_V07_HASH_HEX + `"`
	ok_resp := bc_result_response(hash_json, 1)
	defer delete(ok_resp, context.allocator)
	state := BC_Transport_State{response = ok_resp}
	c := client_init(rpc.client_init(rpc.Transport(rpc.Custom_Transport{user = &state, send = bc_send})))
	defer client_destroy(&c)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := bundler_send_user_operation(&c, &q, ta)
	testing.expect(t, err == nil)
	testing.expect_value(t, got.outcome, Bundler_Send_Outcome.Submitted)
	testing.expect(t, got.user_op_hash == types.Hash{0xe5, 0x95, 0xfd, 0x46, 0xb5, 0xd0, 0x43, 0x60, 0x32, 0x5c, 0xc3, 0x8a, 0x75, 0x0a, 0xa1, 0x0f, 0x32, 0xa3, 0xa7, 0x45, 0xf0, 0x4a, 0x31, 0xc7, 0x95, 0x0c, 0x18, 0x0e, 0x47, 0x82, 0x76, 0xc5})
	testing.expect(t, got.returned_hash == got.user_op_hash)
	testing.expect_value(t, state.requests, 1)
	testing.expect(t, strings.contains(bc_captured(&state), `"method":"eth_sendUserOperation"`))
	bc_track_clean(t, &track)

	wrong_json := `"0x2222222222222222222222222222222222222222222222222222222222222222"`
	wrong_resp := bc_result_response(wrong_json, 2)
	defer delete(wrong_resp, context.allocator)
	state.response = wrong_resp
	mis, merid := bundler_send_user_operation(&c, &q, ta)
	testing.expect_value(t, mis.outcome, Bundler_Send_Outcome.Unknown)
	testing.expect(t, mis.user_op_hash == got.user_op_hash)
	bc_expect_client_error(t, merid, .Hash_Mismatch)
	testing.expect_value(t, state.requests, 2)
	bc_track_clean(t, &track)

	rej_resp := bc_error_response(-32507, "AA25 invalid account nonce", "0x1234", 3)
	defer delete(rej_resp, context.allocator)
	state.response = rej_resp
	rej, rerr := bundler_send_user_operation(&c, &q, ta)
	testing.expect_value(t, rej.outcome, Bundler_Send_Outcome.Rejected)
	rpce := bc_expect_rpc_error(t, rerr, -32507)
	testing.expect_value(t, rpce.message, "AA25 invalid account nonce")
	testing.expect_value(t, rpce.data, "0x1234")
	bundler_error_destroy(&rerr, ta)
	testing.expect_value(t, state.requests, 3)
	bc_track_clean(t, &track)

	state.transport_error = rpc.Transport_Error.Custom_Failed
	unk, terr := bundler_send_user_operation(&c, &q, ta)
	testing.expect_value(t, unk.outcome, Bundler_Send_Outcome.Unknown)
	te, tok := terr.(rpc.Transport_Error)
	testing.expect(t, tok && te == .Custom_Failed)
	testing.expect_value(t, state.requests, 4)
	bc_track_clean(t, &track)
}

@(test)
test_bundler_client_send_rejects_untrusted_validated_and_7702_before_send :: proc(t: ^testing.T) {
	op := bc_v07_op()
	state := BC_Transport_State{}
	c := client_init(rpc.client_init(rpc.Transport(rpc.Custom_Transport{user = &state, send = bc_send})))
	defer client_destroy(&c)

	q := Bundler_Send_Query{target = bc_target_v07(verified = false), op = &op, signature = bc_signature[:]}
	r, err := bundler_send_user_operation(&c, &q)
	testing.expect_value(t, r.outcome, Bundler_Send_Outcome.Unknown)
	bc_expect_client_error(t, err, .Unverified_Target)

	q = Bundler_Send_Query{target = bc_target_v07(), op = &op, signature = nil}
	_, err = bundler_send_user_operation(&c, &q)
	bc_expect_client_error(t, err, .Empty_Signature)

	bad_chain := bc_target_v07()
	bad_chain.chain_id = types.u256_from_u64(5)
	q = Bundler_Send_Query{target = bad_chain, op = &op, signature = bc_signature[:]}
	_, err = bundler_send_user_operation(&c, &q)
	bc_expect_client_error(t, err, .Target_Mismatch)

	_, nil_err := bundler_send_user_operation(nil, &q)
	bc_expect_client_error(t, nil_err, .Null_Client)

	// EIP-7702 is explicitly unsupported by bundler_request.
	op7702 := bc_v08_op()
	marker := [2]u8{0x77, 0x02}
	op7702.init_code = marker[:]
	delegate := bc_addr("0x4444444444444444444444444444444444444444")
	op7702.eip7702 = User_Operation_7702{delegate = delegate, verified = true}
	q7702 := Bundler_Send_Query{target = bc_target_v08(), op = &op7702, signature = bc_signature[:]}
	res7702, err7702 := bundler_send_user_operation(&c, &q7702)
	testing.expect_value(t, res7702.outcome, Bundler_Send_Outcome.Unknown)
	if ce, ok := err7702.(Bundler_Codec_Error); ok {
		testing.expect_value(t, ce, Bundler_Codec_Error.Unsupported_7702_Authorization)
	} else {
		testing.expect(t, false, "expected unsupported 7702")
	}
	testing.expect_value(t, state.requests, 0)
}

@(test)
test_bundler_client_async_estimate_parity_result_and_stale :: proc(t: ^testing.T) {
	op := bc_v08_op()
	q := Bundler_Estimate_Query{target = bc_target_v08(), op = &op, signature = bc_signature[:]}
	s1, e1 := rpc.async_session_init(4)
	testing.expect(t, e1 == nil)
	defer rpc.async_session_destroy(&s1)
	s2, e2 := rpc.async_session_init(4)
	testing.expect(t, e2 == nil)
	defer rpc.async_session_destroy(&s2)

	id, body, berr := async_bundler_estimate_user_operation_gas_begin(&s1, &q)
	testing.expect(t, berr == nil && id == 1)
	req, rerr := async_bundler_estimate_user_operation_gas_request(&q)
	testing.expect(t, rerr == nil)
	bid, bbody, bberr := rpc.async_begin_builder(&s2, req.method, req.user, req.build)
	testing.expect(t, bberr == nil && bid == id)
	testing.expect_value(t, string(body), string(bbody))
	async_bundler_request_destroy(&req)
	async_bundler_request_destroy(&req)
	async_read_test_delete_bytes(body)
	async_read_test_delete_bytes(bbody)

	resp := bc_result_response(bc_estimate_result, id)
	defer delete(resp, context.allocator)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, cerr := async_bundler_estimate_user_operation_gas_complete(&s1, &q, id, resp, ta)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		testing.expect(t, types.u256_eq(got.operation.paymaster_post_op_gas_limit, types.u256_from_u64(40000)))
		testing.expect(t, types.u256_eq(got.operation.call_gas_limit, types.u256_from_u64(0x40000)))
	}
	testing.expect_value(t, rpc.async_session_len(&s1), 0)
	stale, serr := async_bundler_estimate_user_operation_gas_complete(&s1, &q, id, resp, ta)
	testing.expect_value(t, len(stale.operation.call_data), 0)
	if te, ok := serr.(rpc.Transport_Error); ok {
		testing.expect_value(t, te, rpc.Transport_Error.Not_Found)
	} else {
		testing.expect(t, false, "expected stale Not_Found")
	}
	bc_track_clean(t, &track)

	id2, body2, berr2 := async_bundler_estimate_user_operation_gas_begin(&s1, &q)
	testing.expect(t, berr2 == nil && id2 == 2)
	async_read_test_delete_bytes(body2)
	err_resp := bc_error_response(-32501, "max operations reached", "", id2)
	defer delete(err_resp, context.allocator)
	_, rpc_err := async_bundler_estimate_user_operation_gas_complete(&s1, &q, id2, err_resp, ta)
	rpce := bc_expect_rpc_error(t, rpc_err, -32501)
	testing.expect_value(t, rpce.message, "max operations reached")
	bundler_error_destroy(&rpc_err, ta)
	testing.expect_value(t, rpc.async_session_len(&s1), 0)
	bc_track_clean(t, &track)
}

@(test)
test_bundler_client_async_send_parity_outcomes_and_clone :: proc(t: ^testing.T) {
	op := bc_v07_op()
	q := Bundler_Send_Query{target = bc_target_v07(), op = &op, signature = bc_signature[:]}
	s1, e1 := rpc.async_session_init(4)
	testing.expect(t, e1 == nil)
	defer rpc.async_session_destroy(&s1)
	s2, e2 := rpc.async_session_init(4)
	testing.expect(t, e2 == nil)
	defer rpc.async_session_destroy(&s2)

	id, body, berr := async_bundler_send_user_operation_begin(&s1, &q)
	testing.expect(t, berr == nil && id == 1)
	req, rerr := async_bundler_send_user_operation_request(&q)
	testing.expect(t, rerr == nil)
	bid, bbody, bberr := rpc.async_begin_builder(&s2, req.method, req.user, req.build)
	testing.expect(t, bberr == nil && bid == id)
	testing.expect_value(t, string(body), string(bbody))
	async_bundler_request_destroy(&req)
	async_read_test_delete_bytes(body)
	async_read_test_delete_bytes(bbody)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	ok_resp := bc_result_response(`"` + BC_V07_HASH_HEX + `"`, id)
	defer delete(ok_resp, context.allocator)
	got, cerr := async_bundler_send_user_operation_complete(&s1, &q, id, ok_resp, ta)
	testing.expect(t, cerr == nil)
	testing.expect_value(t, got.outcome, Bundler_Send_Outcome.Submitted)
	bc_track_clean(t, &track)

	id2, body2, berr2 := async_bundler_send_user_operation_begin(&s1, &q)
	testing.expect(t, berr2 == nil && id2 == 2)
	async_read_test_delete_bytes(body2)
	err_resp := bc_error_response(-32521, "replacement underpriced", "0xabcd", id2)
	defer delete(err_resp, context.allocator)
	rej, rpc_err := async_bundler_send_user_operation_complete(&s1, &q, id2, err_resp, ta)
	testing.expect_value(t, rej.outcome, Bundler_Send_Outcome.Rejected)
	testing.expect(t, rej.user_op_hash == got.user_op_hash)
	rpce := bc_expect_rpc_error(t, rpc_err, -32521)
	testing.expect_value(t, rpce.message, "replacement underpriced")
	testing.expect_value(t, rpce.data, "0xabcd")
	bundler_error_destroy(&rpc_err, ta)
	bc_track_clean(t, &track)

	// Decode error consumes the id; duplicate completion is stale/Unknown.
	id3, body3, berr3 := async_bundler_send_user_operation_begin(&s1, &q)
	testing.expect(t, berr3 == nil && id3 == 3)
	async_read_test_delete_bytes(body3)
	bad := bc_result_response(`"0x1234"`, id3)
	defer delete(bad, context.allocator)
	unk, derr := async_bundler_send_user_operation_complete(&s1, &q, id3, bad, ta)
	testing.expect_value(t, unk.outcome, Bundler_Send_Outcome.Unknown)
	// Decode error consumes the id; duplicate completion is stale/Unknown.
	if de, ok := derr.(rpc.Decode_Error); ok {
		testing.expect_value(t, de, rpc.Decode_Error.Invalid_Hash)
	} else {
		testing.expect(t, false, "expected Invalid_Hash")
	}
	stale, stale_err := async_bundler_send_user_operation_complete(&s1, &q, id3, ok_resp, ta)
	testing.expect_value(t, stale.outcome, Bundler_Send_Outcome.Unknown)
	if te, ok := stale_err.(rpc.Transport_Error); ok {
		testing.expect_value(t, te, rpc.Transport_Error.Not_Found)
	} else {
		testing.expect(t, false, "expected stale Not_Found")
	}
	testing.expect_value(t, rpc.async_session_len(&s1), 0)
	bc_track_clean(t, &track)

	// Browser error clone preserves structured Rpc_Error strings and classify-
	// ing it reports Rejected.
	msg, _ := strings.clone("bundler rejected", context.allocator)
	data, _ := strings.clone("0xfeed", context.allocator)
	borrowed: rpc.Error = rpc.Rpc_Error{code = -32500, message = msg, data = data}
	testing.expect_value(t, bundler_send_user_operation_outcome_for_error(borrowed), Bundler_Send_Outcome.Rejected)
	cloned := bundler_send_user_operation_error_clone(borrowed, ta)
	source := borrowed
	rpc.error_destroy(&source, context.allocator)
	clone_rpc, cok := cloned.(rpc.Rpc_Error)
	testing.expect(t, cok)
	if cok {
		testing.expect_value(t, clone_rpc.code, i64(-32500))
		testing.expect_value(t, clone_rpc.message, "bundler rejected")
		testing.expect_value(t, clone_rpc.data, "0xfeed")
	}
	bundler_error_destroy(&cloned, ta)
	testing.expect(t, bundler_client_error_clone(nil) == nil)
	bc_track_clean(t, &track)
}

@(test)
test_bundler_client_oom_and_stale_cleanup :: proc(t: ^testing.T) {
	op := bc_v08_op()
	eq := Bundler_Estimate_Query{target = bc_target_v08(), op = &op, signature = bc_signature[:]}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)

	// Browser request OOM frees encoded params before state allocation.
	for fail_at in 0 ..< 3 {
		mem.tracking_allocator_reset(&track)
		st := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		req, err := async_bundler_estimate_user_operation_gas_request(&eq, make_counting_allocator(&st))
		if err == nil {
			async_bundler_request_destroy(&req)
		} else if de, ok := err.(rpc.Decode_Error); ok {
			testing.expect_value(t, de, rpc.Decode_Error.Allocation_Failed)
		} else {
			testing.expect(t, false, "expected allocation failure")
		}
		bc_track_clean(t, &track)
	}

	// Async begin OOM registers no pending id and leaks nothing.
	for fail_at in 0 ..< 6 {
		s, ierr := rpc.async_session_init(4)
		testing.expect(t, ierr == nil)
		mem.tracking_allocator_reset(&track)
		st := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&st)
		id, body, err := async_bundler_estimate_user_operation_gas_begin(&s, &eq, alloc)
		if err == nil {
			testing.expect(t, id == 1)
			delete(body, alloc)
			testing.expect(t, rpc.async_cancel(&s, id))
		} else {
			testing.expect(t, id == 0 && len(body) == 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
			if de, ok := err.(rpc.Decode_Error); ok {
				testing.expect_value(t, de, rpc.Decode_Error.Allocation_Failed)
			}
		}
		bc_track_clean(t, &track)
		rpc.async_session_destroy(&s)
		testing.expect_value(t, rpc.async_session_len(&s), 0)
	}

	// Async send begin OOM likewise leaves no pending id or allocations.
	op7 := bc_v07_op()
	sq := Bundler_Send_Query{target = bc_target_v07(), op = &op7, signature = bc_signature[:]}
	for fail_at in 0 ..< 4 {
		s, ierr := rpc.async_session_init(4)
		testing.expect(t, ierr == nil)
		mem.tracking_allocator_reset(&track)
		st := Async_Read_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := make_counting_allocator(&st)
		id, body, err := async_bundler_send_user_operation_begin(&s, &sq, alloc)
		if err == nil {
			testing.expect(t, id == 1)
			delete(body, alloc)
			testing.expect(t, rpc.async_cancel(&s, id))
		} else {
			testing.expect(t, id == 0 && len(body) == 0)
			testing.expect_value(t, rpc.async_session_len(&s), 0)
		}
		bc_track_clean(t, &track)
		rpc.async_session_destroy(&s)
	}
}