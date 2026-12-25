package client

import "base:runtime"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
async_read_test_delete_bytes :: proc(b: []u8) {
	if len(b) > 0 {
		delete(b)
	}
}

@(private)
async_read_test_delete_string :: proc(s: string) {
	if len(s) > 0 {
		delete(s)
	}
}

@(private, require_results)
is_transport_error :: proc(err: Error, want: rpc.Transport_Error) -> bool {
	te, ok := err.(rpc.Transport_Error)
	return ok && te == want
}

@(private, require_results)
is_decode_error :: proc(err: Error, want: rpc.Decode_Error) -> bool {
	de, ok := err.(rpc.Decode_Error)
	return ok && de == want
}

@(private, require_results)
is_types_error :: proc(err: Error, want: types.Error) -> bool {
	te, ok := err.(types.Error)
	return ok && te == want
}

// quote_json_string writes a JSON string token around inner without
// allocating, for building malformed-length result inputs in tests.
@(private, require_results)
quote_json_string :: proc(buf: []u8, inner: string) -> (string, bool) {
	if len(buf) < len(inner) + 2 {
		return "", false
	}
	buf[0] = '"'
	copy(buf[1:], inner)
	buf[len(inner) + 1] = '"'
	return string(buf[:len(inner) + 2]), true
}

Async_Read_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
async_read_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Async_Read_Test_Alloc_State)(allocator_data)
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

@(private, require_results)
make_counting_allocator :: proc(state: ^Async_Read_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = async_read_test_alloc_proc, data = state}
}

@(private, require_results)
start_counted :: proc(
	s: ^rpc.Async_Session,
	req: Async_Read_Request,
	state: ^Async_Read_Test_Alloc_State,
) -> ([]u8, Error) {
	state^ = Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	_, bytes, err := async_read_begin(s, req, make_counting_allocator(state))
	return bytes, err
}

@(test)
test_async_read_request_bytes_and_block_tags :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(8)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	addr := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)

	bal_q := Async_Balance_Query{addr = addr}
	id, body, err := async_read_begin(&s, async_balance_request(&bal_q))
	testing.expect(t, err == nil && id == 1)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":1,"method":"eth_getBalance","params":["` + ANVIL0_HEX + `","latest"]}`)
	async_read_test_delete_bytes(body)

	nonce_q := Async_Nonce_Query{addr = addr}
	id, body, err = async_read_begin(&s, async_nonce_request(&nonce_q))
	testing.expect(t, err == nil && id == 2)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":2,"method":"eth_getTransactionCount","params":["` + ANVIL0_HEX + `","pending"]}`)
	async_read_test_delete_bytes(body)

	// Explicit block zero is preserved as 0x0, not replaced by the default.
	zero_q := Async_Balance_Query{addr = addr, block = rpc.Block_Tag(u64(0))}
	id, body, err = async_read_begin(&s, async_balance_request(&zero_q))
	testing.expect(t, err == nil && id == 3)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":3,"method":"eth_getBalance","params":["` + ANVIL0_HEX + `","0x0"]}`)
	async_read_test_delete_bytes(body)

	num_q := Async_Balance_Query{addr = addr, block = rpc.Block_Tag(u64(16))}
	id, body, err = async_read_begin(&s, async_balance_request(&num_q))
	testing.expect(t, err == nil && id == 4)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":4,"method":"eth_getBalance","params":["` + ANVIL0_HEX + `","0x10"]}`)
	async_read_test_delete_bytes(body)

	named_q := Async_Nonce_Query{addr = addr, block = rpc.Block_Tag_Name.Latest}
	id, body, err = async_read_begin(&s, async_nonce_request(&named_q))
	testing.expect(t, err == nil && id == 5)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":5,"method":"eth_getTransactionCount","params":["` + ANVIL0_HEX + `","latest"]}`)
	async_read_test_delete_bytes(body)

	call_q := Async_Call_Query{to = to, calldata = []u8{0xa9, 0x05, 0x9c, 0xbb}}
	id, body, err = async_read_begin(&s, async_call_request(&call_q))
	testing.expect(t, err == nil && id == 6)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":6,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX + `","data":"0xa9059cbb"},"latest"]}`)
	async_read_test_delete_bytes(body)

	erc_bal_q := Async_ERC20_Balance_Query{token = to, owner = addr}
	id, body, err = async_read_begin(&s, async_erc20_balance_request(&erc_bal_q))
	testing.expect(t, err == nil && id == 7)
	testing.expect_value(t, string(body), `{"jsonrpc":"2.0","id":7,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX + `","data":"0x70a08231000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb92266"},"latest"]}`)
	async_read_test_delete_bytes(body)

	erc_allow_q := Async_ERC20_Allowance_Query{token = to, owner = addr, spender = to}
	id, body, err = async_read_begin(&s, async_erc20_allowance_request(&erc_allow_q))
	testing.expect(t, err == nil && id == 8)
	testing.expect_value(
		t,
		string(body),
		`{"jsonrpc":"2.0","id":8,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX + `","data":"0xdd62ed3e000000000000000000000000f39fd6e51aad88f6f4ce6ab8827279cfffb9226600000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8"},"latest"]}`,
	)
	async_read_test_delete_bytes(body)
	testing.expect_value(t, rpc.async_session_len(&s), 8)
}

@(test)
test_async_read_erc20_static_calldata_vectors :: proc(t: ^testing.T) {
	token := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	spender := must_addr("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")

	// Independent vectors from abi.encode_call_buf for the same signatures.
	bal_types := [1]abi.Abi_Type{abi.Type_Address{}}
	bal_values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Address{value = owner})}
	bal_buf: [36]u8
	bal_data, bal_err := abi.encode_call_buf("balanceOf(address)", bal_types[:], bal_values[:], bal_buf[:])
	testing.expect_value(t, bal_err, abi.Error.None)

	allow_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}}
	allow_values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = owner}),
		abi.Abi_Value(abi.Val_Address{value = spender}),
	}
	allow_buf: [68]u8
	allow_data, allow_err := abi.encode_call_buf(
		"allowance(address,address)",
		allow_types[:],
		allow_values[:],
		allow_buf[:],
	)
	testing.expect_value(t, allow_err, abi.Error.None)
	testing.expect_value(t, len(allow_data), 68)

	// Encode the ABI vectors to JSON eth_call params via the rpc builders
	// and compare against the static request bytes.
	bal_hex: [72]u8
	_, berr := types.hex_encode_buf(bal_data, bal_hex[:])
	testing.expect_value(t, berr, types.Error.None)
	allow_hex: [136]u8
	_, aerr := types.hex_encode_buf(allow_data, allow_hex[:])
	testing.expect_value(t, aerr, types.Error.None)

	s, ierr := rpc.async_session_init(2)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)

	bal_q := Async_ERC20_Balance_Query{token = token, owner = owner}
	id, body, err := async_read_begin(&s, async_erc20_balance_request(&bal_q))
	testing.expect(t, err == nil && id == 1)
	want_builder := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&want_builder)
	strings.write_string(
		&want_builder,
		`{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX + `","data":"0x`,
	)
	strings.write_string(&want_builder, string(bal_hex[:]))
	strings.write_string(&want_builder, `"},"latest"]}`)
	testing.expect_value(t, string(body), strings.to_string(want_builder))
	async_read_test_delete_bytes(body)

	allow_q := Async_ERC20_Allowance_Query{token = token, owner = owner, spender = spender}
	id, body, err = async_read_begin(&s, async_erc20_allowance_request(&allow_q))
	testing.expect(t, err == nil && id == 2)
	strings.builder_reset(&want_builder)
	strings.write_string(
		&want_builder,
		`{"jsonrpc":"2.0","id":2,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX + `","data":"0x`,
	)
	strings.write_string(&want_builder, string(allow_hex[:]))
	strings.write_string(&want_builder, `"},"latest"]}`)
	testing.expect_value(t, string(body), strings.to_string(want_builder))
	async_read_test_delete_bytes(body)
}

@(test)
test_async_read_complete_and_decode_ops :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(8)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	addr := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)

	// Balance: 1e18 wei.
	bq := Async_Balance_Query{addr = addr}
	bid, bbody, berr := async_read_begin(&s, async_balance_request(&bq))
	testing.expect(t, berr == nil)
	async_read_test_delete_bytes(bbody)
	raw, cerr := async_read_complete(
		&s,
		bid,
		`{"jsonrpc":"2.0","id":1,"result":"0xde0b6b3a7640000"}`,
	)
	testing.expect(t, cerr == nil)
	bal, bal_err := async_balance_result(raw)
	testing.expect(t, bal_err == nil)
	testing.expect_value(t, bal, types.u256_from_u64(1_000_000_000_000_000_000))
	async_read_test_delete_string(raw)

	// Nonce: 42.
	nq := Async_Nonce_Query{addr = addr}
	nid, nbody, nerr := async_read_begin(&s, async_nonce_request(&nq))
	testing.expect(t, nerr == nil)
	async_read_test_delete_bytes(nbody)
	raw, cerr = async_read_complete(&s, nid, `{"jsonrpc":"2.0","id":2,"result":"0x2a"}`)
	testing.expect(t, cerr == nil)
	nonce, nonce_err := async_nonce_result(raw)
	testing.expect(t, nonce_err == nil)
	testing.expect_value(t, nonce, u64(42))
	async_read_test_delete_string(raw)

	// eth_call returning one uint256 word 42.
	cq := Async_Call_Query{to = to, calldata = []u8{0xa9, 0x05, 0x9c, 0xbb}}
	cid, cbody, cerr_begin := async_read_begin(&s, async_call_request(&cq))
	testing.expect(t, cerr_begin == nil)
	async_read_test_delete_bytes(cbody)
	raw, cerr = async_read_complete(
		&s,
		cid,
		`{"jsonrpc":"2.0","id":3,"result":"0x000000000000000000000000000000000000000000000000000000000000002a"}`,
	)
	testing.expect(t, cerr == nil)
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	vals, call_err := async_call_result(raw, return_types[:])
	testing.expect(t, call_err == nil)
	if call_err == nil {
		testing.expect_value(t, len(vals), 1)
		v, vok := vals[0].(abi.Val_Uint)
		testing.expect(t, vok)
		if vok {
			testing.expect_value(t, v.value, types.u256_from_u64(42))
		}
		abi.values_destroy(vals, context.allocator)
	}
	async_read_test_delete_string(raw)

	// ERC20 balanceOf -> 1000.
	ebq := Async_ERC20_Balance_Query{token = to, owner = addr}
	ebid, ebbody, eberr := async_read_begin(&s, async_erc20_balance_request(&ebq))
	testing.expect(t, eberr == nil)
	async_read_test_delete_bytes(ebbody)
	raw, cerr = async_read_complete(
		&s,
		ebid,
		`{"jsonrpc":"2.0","id":4,"result":"0x00000000000000000000000000000000000000000000000000000000000003e8"}`,
	)
	testing.expect(t, cerr == nil)
	ebal, ebal_err := async_erc20_balance_result(raw)
	testing.expect(t, ebal_err == nil)
	testing.expect_value(t, ebal, types.u256_from_u64(1000))
	async_read_test_delete_string(raw)

	// ERC20 allowance -> 100.
	eaq := Async_ERC20_Allowance_Query{token = to, owner = addr, spender = to}
	eaid, eabody, eaerr := async_read_begin(&s, async_erc20_allowance_request(&eaq))
	testing.expect(t, eaerr == nil)
	async_read_test_delete_bytes(eabody)
	raw, cerr = async_read_complete(
		&s,
		eaid,
		`{"jsonrpc":"2.0","id":5,"result":"0x0000000000000000000000000000000000000000000000000000000000000064"}`,
	)
	testing.expect(t, cerr == nil)
	eallow, eallow_err := async_erc20_allowance_result(raw)
	testing.expect(t, eallow_err == nil)
	if eallow_err == nil {
		got, to_u64_err := types.u256_to_u64(eallow)
		testing.expect_value(t, to_u64_err, types.Error.None)
		testing.expect_value(t, got, u64(100))
	}
	async_read_test_delete_string(raw)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
}

@(test)
test_async_read_escaped_json_fallback_and_zero_alloc :: proc(t: ^testing.T) {
	VALID_WORD :: "000000000000000000000000000000000000000000000000000000000000002a"
	state: Async_Read_Test_Alloc_State
	alloc := make_counting_allocator(&state)

	// Plain hex results take the zero-allocation borrowed path.
	state = Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	bal, bal_err := async_balance_result(`"0x2a"`, alloc)
	testing.expect(t, bal_err == nil)
	testing.expect_value(t, bal, types.u256_from_u64(42))
	testing.expect_value(t, state.alloc_count, 0)

	nonce, nonce_err := async_nonce_result(`"0x2a"`, alloc)
	testing.expect(t, nonce_err == nil)
	testing.expect_value(t, nonce, u64(42))
	testing.expect_value(t, state.alloc_count, 0)

	erc_word, erc_err := async_erc20_balance_result(`"0x` + VALID_WORD + `"`, alloc)
	testing.expect(t, erc_err == nil)
	testing.expect_value(t, erc_word, types.u256_from_u64(42))
	testing.expect_value(t, state.alloc_count, 0)

	// Valid escaped JSON strings decode through the allocating fallback.
	escaped_bal, er1 := async_balance_result(`"0x\u0032a"`, alloc)
	testing.expect(t, er1 == nil)
	testing.expect_value(t, escaped_bal, types.u256_from_u64(42))
	escaped_nonce, er2 := async_nonce_result(`"0x\u0032a"`, alloc)
	testing.expect(t, er2 == nil)
	testing.expect_value(t, escaped_nonce, u64(42))
	escaped_word, er3 := async_erc20_balance_result(`"0x` + VALID_WORD[:62] + `\u0032a"`, alloc)
	testing.expect(t, er3 == nil)
	testing.expect_value(t, escaped_word, types.u256_from_u64(42))
	_, call_err := async_call_result(`"0x\u0061b"`, nil, alloc)
	testing.expect(t, call_err == nil)

	// Escaped input still parses strictly after decoding.
	_, er4 := async_balance_result(`"0x\u0030\u0030"`, alloc)
	testing.expect(t, is_decode_error(er4, .Invalid_Quantity))
	_, er5 := async_balance_result(`"0x\q"`, alloc)
	testing.expect(t, is_decode_error(er5, .Invalid_Json))

	// Allocation failure in the fallback is reported, not treated as bad JSON.
	oom_state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	oom_alloc := make_counting_allocator(&oom_state)
	_, oom_err := async_balance_result(`"0x\u0032a"`, oom_alloc)
	testing.expect(t, is_decode_error(oom_err, .Allocation_Failed))
}

@(test)
test_async_read_erc20_result_malformed_and_zero_alloc :: proc(t: ^testing.T) {
	VALID_WORD :: "000000000000000000000000000000000000000000000000000000000000002a"
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)

	v, err := async_erc20_balance_result(`"0x` + VALID_WORD + `"`, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, v, types.u256_from_u64(42))
	v2, err2 := async_erc20_allowance_result(`"0x` + VALID_WORD + `"`, alloc)
	testing.expect(t, err2 == nil)
	testing.expect_value(t, v2, types.u256_from_u64(42))
	testing.expect_value(t, state.alloc_count, 0)

	// Exactly one 32-byte word: short, long, trailing, odd and non-hex fail.
	buf: [128]u8
	short_raw, sok := quote_json_string(buf[:], "0x" + VALID_WORD[:62])
	testing.expect(t, sok)
	_, e1 := async_erc20_balance_result(short_raw, alloc)
	testing.expect(t, is_types_error(e1, .Invalid_Length))

	trailing_raw, tok := quote_json_string(buf[:], "0x" + VALID_WORD + "00")
	testing.expect(t, tok)
	_, e2 := async_erc20_balance_result(trailing_raw, alloc)
	testing.expect(t, is_types_error(e2, .Invalid_Length))

	odd_raw, ook := quote_json_string(buf[:], "0x" + VALID_WORD[:63])
	testing.expect(t, ook)
	_, e3 := async_erc20_balance_result(odd_raw, alloc)
	testing.expect(t, is_types_error(e3, .Invalid_Length))

	bad_hex_raw, bok := quote_json_string(buf[:], "0x" + VALID_WORD[:63] + "g")
	testing.expect(t, bok)
	_, e4 := async_erc20_balance_result(bad_hex_raw, alloc)
	testing.expect(t, is_types_error(e4, .Invalid_Hex))

	_, e5 := async_erc20_balance_result(`"0x"`, alloc)
	testing.expect(t, is_types_error(e5, .Invalid_Length))
	_, e6 := async_erc20_balance_result(`"` + VALID_WORD + `"`, alloc)
	testing.expect(t, is_decode_error(e6, .Invalid_Hex))
	_, e7 := async_erc20_balance_result(`null`, alloc)
	testing.expect(t, is_decode_error(e7, .Wrong_Type))
	testing.expect_value(t, state.alloc_count, 0)
}

@(test)
test_async_read_result_shape_errors :: proc(t: ^testing.T) {
	s, _ := rpc.async_session_init(1)
	defer rpc.async_session_destroy(&s)

	// A zero session id is rejected without consuming anything.
	_, err := async_read_complete(&s, 0, `{"jsonrpc":"2.0","id":0,"result":"0x1"}`)
	testing.expect(t, is_transport_error(err, .Not_Found))

	_, e1 := async_balance_result(`null`)
	testing.expect(t, is_decode_error(e1, .Wrong_Type))
	_, e2 := async_balance_result(`"0x01"`)
	testing.expect(t, is_decode_error(e2, .Invalid_Quantity))
	_, e3 := async_balance_result(`"0x"`)
	testing.expect(t, is_decode_error(e3, .Invalid_Quantity))
	_, e4 := async_balance_result(`"0x\q"`)
	testing.expect(t, is_decode_error(e4, .Invalid_Json))
	ws_balance, e5 := async_balance_result(` "0x1"`)
	testing.expect(t, e5 == nil && types.u256_eq(ws_balance, types.u256_from_u64(1)))
	_, e6 := async_nonce_result(`"0x10000000000000000"`)
	testing.expect(t, is_decode_error(e6, .Overflow))
	_, e7 := async_call_result(`"0xabc"`, nil)
	testing.expect(t, is_decode_error(e7, .Invalid_Hex))
	_, e8 := async_call_result(`42`, nil)
	testing.expect(t, is_decode_error(e8, .Wrong_Type))
}

@(test)
test_async_read_incomplete_descriptors_rejected_before_rpc :: proc(t: ^testing.T) {
	q := Async_Balance_Query{addr = must_addr(ANVIL0_HEX)}
	s, ierr := rpc.async_session_init(1)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)

	bad_reqs := [5]Async_Read_Request{
		{},
		{method = "eth_call", build = async_call_params},
		{method = "eth_call", user = &q},
		{user = &q, build = async_balance_params},
		async_balance_request(nil),
	}
	for bad in bad_reqs {
		id, body, err := async_read_begin(&s, bad)
		testing.expect(t, id == 0 && len(body) == 0)
		testing.expect(t, is_client_error(err, .Invalid_Params))
		testing.expect_value(t, rpc.async_session_len(&s), 0)

		// The incomplete descriptor is rejected before the rpc session
		// call, even when the session itself is nil.
		nid, nbody, nerr := async_read_begin(nil, bad)
		testing.expect(t, nid == 0 && len(nbody) == 0)
		testing.expect(t, is_client_error(nerr, .Invalid_Params))
	}

	// Nil request builders each return an empty descriptor uniformly.
	nil_reqs := [4]Async_Read_Request{
		async_nonce_request(nil),
		async_call_request(nil),
		async_erc20_balance_request(nil),
		async_erc20_allowance_request(nil),
	}
	for nil_req in nil_reqs {
		testing.expect(t, nil_req.method == "" && nil_req.user == nil && nil_req.build == nil)
	}

	// Rejections consume no id; the first valid begin gets id 1.
	id, body, err := async_read_begin(&s, async_balance_request(&q))
	testing.expect(t, err == nil && id == 1)
	async_read_test_delete_bytes(body)
}

@(test)
test_async_read_nil_and_capacity_and_stale :: proc(t: ^testing.T) {
	q := Async_Balance_Query{addr = must_addr(ANVIL0_HEX)}
	req := async_balance_request(&q)

	// Nil session fails before touching any state for a complete descriptor.
	id, body, err := async_read_begin(nil, req)
	testing.expect(t, id == 0 && len(body) == 0)
	testing.expect(t, is_transport_error(err, .Not_Configured))
	raw, cerr := async_read_complete(nil, 1, `{}`)
	testing.expect(t, len(raw) == 0)
	testing.expect(t, is_transport_error(cerr, .Not_Configured))

	s, ierr := rpc.async_session_init(1)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)

	// Capacity is bounded and a rejected begin burns no id.
	id, body, err = async_read_begin(&s, req)
	testing.expect(t, err == nil && id == 1)
	async_read_test_delete_bytes(body)
	id2, body2, err2 := async_read_begin(&s, req)
	testing.expect(t, id2 == 0 && len(body2) == 0)
	testing.expect(t, is_transport_error(err2, .Subscription_Queue_Full))
	testing.expect_value(t, rpc.async_session_len(&s), 1)

	raw, cerr = async_read_complete(&s, id, `{"jsonrpc":"2.0","id":1,"result":"0x5"}`)
	testing.expect(t, cerr == nil)
	v, verr := async_balance_result(raw)
	testing.expect(t, verr == nil)
	testing.expect_value(t, v, types.u256_from_u64(5))
	async_read_test_delete_string(raw)

	// A duplicate completion is terminal Not_Found.
	raw2, dup_err := async_read_complete(&s, id, `{"jsonrpc":"2.0","id":1,"result":"0x5"}`)
	testing.expect(t, len(raw2) == 0)
	testing.expect(t, is_transport_error(dup_err, .Not_Found))

	// The rejected full begin did not consume the next id.
	id3, body3, err3 := async_read_begin(&s, req)
	testing.expect(t, err3 == nil && id3 == 2)
	async_read_test_delete_bytes(body3)
}

@(test)
test_async_read_builder_baseline_parity :: proc(t: ^testing.T) {
	q := Async_Balance_Query{addr = must_addr(ANVIL0_HEX)}
	req := async_balance_request(&q)
	s1, ierr1 := rpc.async_session_init(4)
	testing.expect(t, ierr1 == nil)
	defer rpc.async_session_destroy(&s1)
	s2, ierr2 := rpc.async_session_init(4)
	testing.expect(t, ierr2 == nil)
	defer rpc.async_session_destroy(&s2)

	state1 := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	raw_id, raw_bytes, raw_err := rpc.async_begin_builder(&s1, req.method, req.user, req.build, make_counting_allocator(&state1))
	testing.expect(t, raw_err == nil && raw_bytes != nil)
	state2 := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	id, bytes, err := async_read_begin(&s2, req, make_counting_allocator(&state2))
	testing.expect(t, err == nil && id == raw_id)
	testing.expect_value(t, string(bytes), string(raw_bytes))
	testing.expect_value(t, state2.alloc_count, state1.alloc_count)
	testing.expect(t, state1.alloc_count > 0)
	async_read_test_delete_bytes(raw_bytes)
	async_read_test_delete_bytes(bytes)

	// ERC20 static calldata matches a plain eth_call using the ABI vector,
	// so both request bytes and allocation counts are identical.
	token := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	spender := must_addr("0x70997970C51812dc3A010C7d01b50e0d17dc79C8")
	erc_types := [1]abi.Abi_Type{abi.Type_Address{}}
	erc_values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Address{value = owner})}
	call_data: [36]u8
	call_vec, call_vec_err := abi.encode_call_buf("balanceOf(address)", erc_types[:], erc_values[:], call_data[:])
	testing.expect_value(t, call_vec_err, abi.Error.None)
	s3, ierr3 := rpc.async_session_init(4)
	testing.expect(t, ierr3 == nil)
	defer rpc.async_session_destroy(&s3)
	s4, ierr4 := rpc.async_session_init(4)
	testing.expect(t, ierr4 == nil)
	defer rpc.async_session_destroy(&s4)
	erc_q := Async_ERC20_Balance_Query{token = token, owner = owner}
	call_q := Async_Call_Query{to = token, calldata = call_vec}
	erc_state: Async_Read_Test_Alloc_State
	erc_bytes, erc_err := start_counted(&s3, async_erc20_balance_request(&erc_q), &erc_state)
	call_state: Async_Read_Test_Alloc_State
	call_bytes, call_err := start_counted(&s4, async_call_request(&call_q), &call_state)
	testing.expect(t, erc_err == nil && call_err == nil)
	testing.expect_value(t, string(erc_bytes), string(call_bytes))
	testing.expect_value(t, erc_state.alloc_count, call_state.alloc_count)
	async_read_test_delete_bytes(erc_bytes)
	async_read_test_delete_bytes(call_bytes)

	// Allowance static calldata likewise matches its ABI vector.
	allow_types := [2]abi.Abi_Type{abi.Type_Address{}, abi.Type_Address{}}
	allow_values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Address{value = owner}),
		abi.Abi_Value(abi.Val_Address{value = spender}),
	}
	allow_data: [68]u8
	allow_vec, allow_vec_err := abi.encode_call_buf("allowance(address,address)", allow_types[:], allow_values[:], allow_data[:])
	testing.expect_value(t, allow_vec_err, abi.Error.None)
	s5, ierr5 := rpc.async_session_init(4)
	testing.expect(t, ierr5 == nil)
	defer rpc.async_session_destroy(&s5)
	s6, ierr6 := rpc.async_session_init(4)
	testing.expect(t, ierr6 == nil)
	defer rpc.async_session_destroy(&s6)
	allow_q := Async_ERC20_Allowance_Query{token = token, owner = owner, spender = spender}
	plain_allow_q := Async_Call_Query{to = token, calldata = allow_vec}
	allow_state: Async_Read_Test_Alloc_State
	allow_bytes, allow_err := start_counted(&s5, async_erc20_allowance_request(&allow_q), &allow_state)
	plain_allow_state: Async_Read_Test_Alloc_State
	plain_allow_bytes, plain_allow_err := start_counted(&s6, async_call_request(&plain_allow_q), &plain_allow_state)
	testing.expect(t, allow_err == nil && plain_allow_err == nil)
	testing.expect_value(t, string(allow_bytes), string(plain_allow_bytes))
	testing.expect_value(t, allow_state.alloc_count, plain_allow_state.alloc_count)
	async_read_test_delete_bytes(allow_bytes)
	async_read_test_delete_bytes(plain_allow_bytes)
}
