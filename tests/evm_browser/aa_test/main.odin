#+build js
package main
import "core:mem"
import "core:strings"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import indexer "onaz:chain/evm/indexer"
import rpc "onaz:chain/evm/rpc"
import siwe "onaz:chain/evm/siwe"
import types "onaz:chain/evm/types"
ADDR_A_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ADDR_B_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
ADDR_C_HEX :: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
V07_ENTRY_HEX :: "0x0000000071727de22e5e9d8baf0edac6f37da032"
V08_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
A1271_MAGIC :: "0x1626ba7e00000000000000000000000000000000000000000000000000000000"
A1271_WRONG :: "0xdeadbeef00000000000000000000000000000000000000000000000000000000"
V07_HASH_HEX :: "0xe595fd46b5d04360325cc38a750aa10f32a3a745f04a31c7950c180e478276c5"
V08_HASH_HEX :: "0xc1b7007fc850dfc47be005a72f1f383176cf13a6bba9cfd0f3de73e881d9f317"
v07_call_data := [4]u8{0xde, 0xad, 0xbe, 0xef}
v08_pm_data := [2]u8{0xca, 0xfe}
BUNDLER_WIRE :: `[{"sender":"0x1111111111111111111111111111111111111111","nonce":"0x2a","factory":"0x2222222222222222222222222222222222222222","factoryData":"0xdeadbeef","callData":"0xa9059cbb","callGasLimit":"0x30d40","verificationGasLimit":"0x186a0","preVerificationGas":"0x5208","maxFeePerGas":"0x77359400","maxPriorityFeePerGas":"0x3b9aca00","paymaster":"0x3333333333333333333333333333333333333333","paymasterVerificationGasLimit":"0x7530","paymasterPostOpGasLimit":"0x9c40","paymasterData":"0xcafe","signature":"0x0102030405"},"0xcd01c8aa8995a59eb7b2627e69b40e0524b5ecf8"]`
uor_hash_str :: `0x1111111111111111111111111111111111111111111111111111111111111111`
uor_sender_str :: ADDR_A_HEX
uor_paymaster_str :: ADDR_B_HEX
uor_tx_str :: `0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060`
uor_block_str :: `0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6`
uor_topic_str :: `0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa`
uor_top_log :: `{"address":"` + uor_sender_str + `","topics":["` + uor_topic_str +
	`"],"data":"0x1234","blockNumber":"0x10","blockHash":"` + uor_block_str +
	`","transactionHash":"` + uor_tx_str + `","transactionIndex":"0x1","logIndex":"0x0","removed":false}`
uor_nested :: `{"transactionHash":"` + uor_tx_str +
	`","transactionIndex":"0x1","blockHash":"` + uor_block_str +
	`","blockNumber":"0x10","from":"` + uor_sender_str + `","to":"` + V08_ENTRY_HEX +
	`","cumulativeGasUsed":"0x5208","gasUsed":"0x5208","effectiveGasPrice":"0x3b9aca00","status":"0x1","type":"0x2","logs":[{"address":"` +
	uor_paymaster_str + `","topics":["` + uor_topic_str + `"],"data":"0x"}]}`
uor_full_json :: `{"userOpHash":"` + uor_hash_str + `","entryPoint":"` + V08_ENTRY_HEX +
	`","sender":"` + uor_sender_str + `","nonce":"0x2a","paymaster":"` + uor_paymaster_str +
	`","actualGasCost":"0xde0b6b3a7640000","actualGasUsed":"0x5208","success":false,"reason":"0xdeadbeef","logs":[` +
	uor_top_log + `],"receipt":` + uor_nested + `}`
uor_dup_json :: `{"userOpHash":"` + uor_hash_str + `","entryPoint":"` + V08_ENTRY_HEX +
	`","sender":"` + uor_sender_str + `","nonce":"0x2a","actualGasCost":"0x1","actualGasUsed":"0x1","success":false,"success":true,"logs":[],"receipt":` +
	`{"transactionHash":"` + uor_tx_str + `","transactionIndex":"0x0","from":"` + uor_sender_str +
	`","cumulativeGasUsed":"0x1","gasUsed":"0x1","status":"0x0","logs":[]}}`
uobh_json :: `{"userOperation":{"sender":"` + uor_sender_str + `","nonce":"0x2a","callData":"0xdead","signature":"0x1234"},"entryPoint":"` +
	V08_ENTRY_HEX + `","blockNumber":"0x10","blockHash":"` + uor_block_str +
	`","transactionHash":"` + uor_tx_str + `"}`
calls_status_full_json :: `{"version":"2.0.0","id":"0xabc123","chainId":"0x2105","status":200,"atomic":true,"receipts":[{"logs":[{"address":"` +
	ADDR_B_HEX + `","topics":["0x1111111111111111111111111111111111111111111111111111111111111111"],"data":"0xabcd"}],"status":"0x1","blockHash":"0x2222222222222222222222222222222222222222222222222222222222222222","blockNumber":"0x10","gasUsed":"0x5208","transactionHash":"0x3333333333333333333333333333333333333333333333333333333333333333"}],"capabilities":{"paymasterService":{"supported":true}}}`
calls_status_dup_json :: `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"atomic":false}`
Assertion_State :: struct {
	assertions: int,
	failures:   int,
	first_code: i32,
}
assertions: Assertion_State
leak_count: i32
bad_free_count: i32
check :: proc(cond: bool, code: i32) -> bool {
	assertions.assertions += 1
	if !cond {
		assertions.failures += 1
		if assertions.first_code == 0 {
			assertions.first_code = code
		}
	}
	return cond
}
addr_fixture :: proc(hex: string, code: i32) -> types.Address {
	a, err := types.address_from_hex(hex)
	check(err == types.Error.None, code)
	return a
}
hash_fixture :: proc(hex: string, code: i32) -> types.Hash {
	h, err := types.hash_from_hex(hex)
	check(err == types.Error.None, code)
	return h
}
err_is_types :: proc(err: client.Error, want: types.Error) -> bool {
	e, ok := err.(types.Error)
	return ok && e == want
}
err_is_abi :: proc(err: client.Error, want: abi.Error) -> bool {
	e, ok := err.(abi.Error)
	return ok && e == want
}
rpc_is_decode :: proc(err: rpc.Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}
rpc_response :: proc(id: u64, result_json: string, backing: []u8) -> string {
	b := strings.builder_from_bytes(backing)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_uint(&b, uint(id))
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result_json)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}
make_wrapped_6492 :: proc() -> []u8 {
	param_types := [3]abi.Abi_Type{abi.Type_Address{}, abi.Type_Bytes{}, abi.Type_Bytes{}}
	factory := addr_fixture(ADDR_B_HEX, 1101)
	calldata := [2]u8{0xde, 0xad}
	inner := [3]u8{1, 2, 3}
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = factory},
		abi.Val_Bytes{data = calldata[:]},
		abi.Val_Bytes{data = inner[:]},
	}
	encoded, eerr := abi.encode_params(param_types[:], values[:], context.allocator)
	check(eerr == abi.Error.None, 1102)
	if eerr != abi.Error.None {
		return nil
	}
	defer delete(encoded, context.allocator)
	magic := siwe.ERC6492_MAGIC_SUFFIX
	out, aerr := make([]u8, len(encoded) + len(magic), context.allocator)
	check(aerr == nil, 1103)
	if aerr != nil {
		return nil
	}
	copy(out, encoded)
	copy(out[len(encoded):], magic[:])
	return out
}
test_async_1271 :: proc() {
	contract := addr_fixture(ADDR_C_HEX, 1001)
	digest: types.Hash
	for i in 0 ..< len(digest) {
		digest[i] = u8(i * 3 + 7)
	}
	sig := [3]u8{0xaa, 0xbb, 0xcc}
	q := siwe.Async_EIP1271_Query{
		contract = contract,
		block = rpc.Block_Tag(u64(42)),
		digest = digest,
		signature = sig[:],
	}
	s, serr := rpc.async_session_init(4, context.allocator)
	check(serr == nil, 1010)
	defer rpc.async_session_destroy(&s)
	id, body, berr := siwe.async_eip1271_begin(&s, &q, context.allocator)
	check(berr == nil, 1011)
	check(id == 1, 1012)
	body_str := string(body)
	check(len(body) > 0 && strings.contains(body_str, `"method":"eth_call"`), 1013)
	check(strings.contains(body_str, `"to":"0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed"`), 1014)
	check(strings.contains(body_str, `"0x1626ba7e`), 1015)
	check(strings.contains(body_str, `,"0x2a"]}`), 1016)
	delete(body, context.allocator)
	response_buf: [320]u8
	ok_resp := rpc_response(1, `"` + A1271_MAGIC + `"`, response_buf[:])
	valid, cerr := siwe.async_eip1271_complete(&s, id, ok_resp, context.allocator)
	check(valid && cerr == nil, 1020)
	client.error_destroy(&cerr, context.allocator)
	check(rpc.async_session_len(&s) == 0, 1021)
	id2, body2, berr2 := siwe.async_eip1271_begin(&s, &q, context.allocator)
	check(berr2 == nil && id2 == 2 && len(body2) > 0, 1022)
	delete(body2, context.allocator)
	client.error_destroy(&berr2, context.allocator)
	short_resp := rpc_response(2, `"0x1626ba7e"`, response_buf[:])
	bad_valid, bad_err := siwe.async_eip1271_complete(&s, id2, short_resp, context.allocator)
	check(!bad_valid && err_is_types(bad_err, .Invalid_Length), 1023)
	client.error_destroy(&bad_err, context.allocator)
	valid_direct, derr := siwe.async_eip1271_decode(`"` + A1271_MAGIC + `"`, context.allocator)
	check(valid_direct && derr == nil, 1030)
	client.error_destroy(&derr, context.allocator)
	wrong, werr := siwe.async_eip1271_decode(`"` + A1271_WRONG + `"`, context.allocator)
	check(!wrong && werr == nil, 1031)
	client.error_destroy(&werr, context.allocator)
	_, pad_err := siwe.async_eip1271_decode(
		`"0x1626ba7e00000000000000000000000000000000000000000000000000000001"`,
		context.allocator,
	)
	check(err_is_abi(pad_err, .Invalid_Padding), 1032)
	client.error_destroy(&pad_err, context.allocator)
}
test_async_6492 :: proc() {
	signer := addr_fixture(ADDR_C_HEX, 1201)
	digest := hash_fixture(uor_hash_str, 1202)
	wrapped := make_wrapped_6492()
	check(len(wrapped) > 32, 1203)
	defer if wrapped != nil {
		delete(wrapped, context.allocator)
	}
	q := siwe.Async_ERC6492_Query{
		signer = signer,
		block = rpc.Block_Tag_Name.Latest,
		digest = digest,
		signature = wrapped,
	}
	s, serr := rpc.async_session_init(4, context.allocator)
	check(serr == nil, 1210)
	defer rpc.async_session_destroy(&s)
	id, body, berr := siwe.async_erc6492_begin(&s, &q, context.allocator)
	check(berr == nil && id == 1 && len(body) > 0, 1211)
	client.error_destroy(&berr, context.allocator)
	body_str := string(body)
	check(strings.contains(body_str, `"method":"eth_call"`), 1212)
	check(!strings.contains(body_str, `"to"`), 1213)
	check(strings.contains(body_str, `"data":"0x6080604052`), 1214)
	check(strings.contains(body_str, `,"latest"]}`), 1215)
	delete(body, context.allocator)
	response_buf: [256]u8
	ok_resp := rpc_response(1, `"0x01"`, response_buf[:])
	valid, cerr := siwe.async_erc6492_complete(&s, id, ok_resp, context.allocator)
	check(valid && cerr == nil, 1220)
	client.error_destroy(&cerr, context.allocator)
	check(rpc.async_session_len(&s) == 0, 1221)
	id2, body2, berr2 := siwe.async_erc6492_begin(&s, &q, context.allocator)
	check(berr2 == nil && id2 == 2 && len(body2) > 0, 1222)
	delete(body2, context.allocator)
	client.error_destroy(&berr2, context.allocator)
	bad_resp := rpc_response(2, `"0x0100"`, response_buf[:])
	bad_valid, bad_err := siwe.async_erc6492_complete(&s, id2, bad_resp, context.allocator)
	check(!bad_valid && err_is_types(bad_err, .Invalid_Length), 1223)
	client.error_destroy(&bad_err, context.allocator)
	canonical, derr := siwe.async_erc6492_decode(`"0x01"`, context.allocator)
	check(canonical && derr == nil, 1230)
	client.error_destroy(&derr, context.allocator)
}
run_async_tests :: proc() {
	test_async_1271()
	test_async_6492()
}
v07_op :: proc() -> client.User_Operation {
	return client.User_Operation{
		version = .V07,
		entry_point = addr_fixture(V07_ENTRY_HEX, 2001),
		chain_id = types.u256_from_u64(1),
		sender = addr_fixture("0x1111111111111111111111111111111111111111", 2002),
		nonce = types.u256_from_u64(42),
		call_data = v07_call_data[:],
		verification_gas_limit = types.u256_from_u64(100000),
		call_gas_limit = types.u256_from_u64(200000),
		pre_verification_gas = types.u256_from_u64(21000),
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas = types.u256_from_u64(2_000_000_000),
	}
}
v08_op :: proc() -> client.User_Operation {
	op := v07_op()
	op.version = .V08
	op.entry_point = addr_fixture(V08_ENTRY_HEX, 2010)
	op.chain_id = types.u256_from_u64(31337)
	op.paymaster = addr_fixture("0x2222222222222222222222222222222222222222", 2011)
	op.paymaster_verification_gas_limit = types.u256_from_u64(30000)
	op.paymaster_post_op_gas_limit = types.u256_from_u64(40000)
	op.paymaster_data = v08_pm_data[:]
	return op
}
test_4337_hash :: proc() {
	v07 := v07_op()
	h07, e07 := client.user_operation_hash(&v07)
	check(e07 == client.User_Operation_Error.None, 2020)
	buf: [66]u8
	check(types.hash_to_hex_buf(h07, &buf) == V07_HASH_HEX, 2021)
	v08 := v08_op()
	h08, e08 := client.user_operation_hash(&v08)
	check(e08 == client.User_Operation_Error.None, 2022)
	check(types.hash_to_hex_buf(h08, &buf) == V08_HASH_HEX, 2023)
	packed07, p07 := client.user_operation_pack_fields(&v07)
	packed08, p08 := client.user_operation_pack_fields(&v08)
	check(p07 == .None && p08 == .None, 2024)
	check(packed07.account_gas_limits == packed08.account_gas_limits, 2025)
	check(client.user_operation_check_aa94(&v07) == .None, 2026)
	over := v08
	over.pre_verification_gas = types.u256_shl(types.u256_from_u64(1), 120)
	_, oerr := client.user_operation_hash(&over)
	check(oerr == .None, 2027)
	check(client.user_operation_check_aa94(&over) == .EntryPoint_AA94_Overflow, 2028)
}
test_bundler_request :: proc(track: ^mem.Tracking_Allocator) {
	op := v08_op()
	entry := addr_fixture("0xcd01c8aa8995a59eb7b2627e69b40e0524b5ecf8", 2101)
	op.entry_point = entry
	op.init_code = []u8{
		0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22,
		0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22, 0x22,
		0xde, 0xad, 0xbe, 0xef,
	}
	op.call_data = []u8{0xa9, 0x05, 0x9c, 0xbb}
	op.paymaster = addr_fixture("0x3333333333333333333333333333333333333333", 2102)
	sig := []u8{0x01, 0x02, 0x03, 0x04, 0x05}
	buf: [2048]u8
	before := track.total_allocation_count
	size, sz_err := client.bundler_request_estimate_params_size(&op, sig)
	out, out_err := client.bundler_request_estimate_params_buf(&op, sig, buf[:])
	after := track.total_allocation_count
	check(sz_err == nil && out_err == nil, 2103)
	check(size == len(BUNDLER_WIRE) && len(out) == size, 2104)
	check(string(out) == BUNDLER_WIRE, 2105)
	check(before == after, 2106)
	size2, sz_err2 := client.bundler_request_send_params_size(&op, sig)
	out2, out_err2 := client.bundler_request_send_params_buf(&op, sig, buf[:size2])
	check(sz_err2 == nil && out_err2 == nil, 2107)
	check(string(out2) == BUNDLER_WIRE, 2108)
}

test_bundler_gas :: proc() {
	raw := `{"preVerificationGas":"0x6000","verificationGasLimit":"0x20000","callGasLimit":"0x40000","paymasterVerificationGasLimit":"0x8000","paymasterPostOpGasLimit":"0x777","unknown":true}`
	est, err := client.bundler_estimate_user_operation_gas_result(raw, true, context.allocator)
	check(err == .None, 2201)
	check(types.u256_eq(est.pre_verification_gas, types.u256_from_u64(0x6000)), 2202)
	check(types.u256_eq(est.call_gas_limit, types.u256_from_u64(0x40000)), 2203)
	pm, has_pm := est.paymaster_verification_gas_limit.?
	check(has_pm && types.u256_eq(pm, types.u256_from_u64(0x8000)), 2204)
	op := v08_op()
	applied, aerr := client.bundler_gas_apply_aa94(&op, est)
	check(aerr == .None, 2205)
	check(types.u256_eq(applied.paymaster_post_op_gas_limit, types.u256_from_u64(40000)), 2206)
	check(types.u256_eq(applied.call_gas_limit, types.u256_from_u64(0x40000)), 2207)
	check(client.bundler_gas_check_aa94(&op, est) == .None, 2208)
	_, missing := client.bundler_estimate_user_operation_gas_result(
		`{"preVerificationGas":"0x1","verificationGasLimit":"0x1"}`,
		false,
		context.allocator,
	)
	check(missing == .Missing_Field, 2209)
	_, dup := client.bundler_estimate_user_operation_gas_result(
		`{"preVerificationGas":"0x1","preVerificationGas":"0x2","verificationGasLimit":"0x1","callGasLimit":"0x1"}`,
		false,
		context.allocator,
	)
	check(dup == .Duplicate_Field, 2210)
	over_est := est
	over_est.pre_verification_gas = types.u256_shl(types.u256_from_u64(1), 120)
	_, over_err := client.bundler_gas_apply_aa94(&op, over_est)
	check(over_err == .EntryPoint_AA94_Overflow, 2211)
}
test_bundler_discovery :: proc() {
	raw := `["` + ADDR_A_HEX + `","` + ADDR_B_HEX + `"]`
	res, err := client.bundler_supported_entry_points_result(raw, context.allocator)
	check(err == nil, 2301)
	check(len(res.entry_points) == 2, 2302)
	check(err == nil && res.entry_points[0] == addr_fixture(ADDR_A_HEX, 2303), 2304)
	check(err == nil && res.entry_points[1] == addr_fixture(ADDR_B_HEX, 2305), 2306)
	client.bundler_discovery_result_destroy(&res, context.allocator)
	check(len(res.entry_points) == 0, 2307)
	dup_raw := `["` + ADDR_A_HEX + `","` + ADDR_A_HEX + `"]`
	_, derr := client.bundler_supported_entry_points_result(dup_raw, context.allocator)
	ce, cok := derr.(client.Client_Error)
	check(cok && ce == .Invalid_Params, 2308)
	client.error_destroy(&derr, context.allocator)
}
bundler_target :: proc(version: client.User_Operation_Version) -> client.Bundler_Entry_Point {
	if version == .V07 {
		return client.Bundler_Entry_Point{
			version = .V07,
			entry_point = addr_fixture(V07_ENTRY_HEX, 2401),
			chain_id = types.u256_from_u64(1),
			verified = true,
		}
	}
	return client.Bundler_Entry_Point{
		version = .V08,
		entry_point = addr_fixture(V08_ENTRY_HEX, 2402),
		chain_id = types.u256_from_u64(31337),
		verified = true,
	}
}
test_bundler_send :: proc() {
	op := v07_op()
	target := bundler_target(.V07)
	sig := []u8{1, 2, 3, 4, 5}
	sq := client.Bundler_Send_Query{target = target, op = &op, signature = sig}
	expected, herr := client.user_operation_hash(&op)
	check(herr == .None, 2405)
	hex_buf: [66]u8
	hex_str := types.hash_to_hex_buf(expected, &hex_buf)
	result_buf: [80]u8
	result_buf[0] = '"'
	copy(result_buf[1:67], hex_str)
	result_buf[67] = '"'
	got, serr := client.bundler_send_user_operation_result(string(result_buf[:68]), &sq, context.allocator)
	check(serr == nil, 2406)
	check(got.outcome == .Submitted, 2407)
	check(got.user_op_hash == expected && got.returned_hash == expected, 2408)
	wrong := expected
	wrong[0] ~= 0xff
	wrong_str := types.hash_to_hex_buf(wrong, &hex_buf)
	result_buf[1] = '"'
	copy(result_buf[1:67], wrong_str)
	mis, merr := client.bundler_send_user_operation_result(string(result_buf[:68]), &sq, context.allocator)
	check(mis.outcome == .Unknown, 2409)
	bce, bok := merr.(client.Bundler_Client_Error)
	check(bok && bce == .Hash_Mismatch, 2410)
	client.bundler_error_destroy(&merr, context.allocator)
	// Structured request params carry the locally computed hash input fields.
	size, psz_err := client.bundler_request_send_params_size(&op, sig)
	check(psz_err == nil && size > 0, 2411)
}
test_receipt_decode :: proc() {
	op_hash := hash_fixture(uor_hash_str, 2501)
	entry := addr_fixture(V08_ENTRY_HEX, 2502)
	sender := addr_fixture(ADDR_A_HEX, 2503)
	nonce := types.u256_from_u64(0x2a)
	pending, perr := rpc.decode_result_user_operation_receipt(
		"null", op_hash, entry, sender, nonce, context.allocator,
	)
	check(perr == nil, 2504)
	_, has_pending := pending.?
	check(!has_pending, 2505)
	rpc.error_destroy(&perr, context.allocator)
	maybe, err := rpc.decode_result_user_operation_receipt(
		uor_full_json, op_hash, entry, sender, nonce, context.allocator,
	)
	check(err == nil, 2506)
	if err == nil {
		rec, ok := maybe.?
		check(ok, 2507)
		if ok {
			check(!rec.success, 2508)
			outer, has_outer := rec.receipt.status.?
			check(has_outer && outer == 1, 2509)
			pm, has_pm := rec.paymaster.?
			check(has_pm && pm == addr_fixture(ADDR_B_HEX, 2510), 2511)
			reason, has_reason := rec.reason.?
			check(has_reason && len(reason) == 4 && reason[0] == 0xde, 2512)
			check(len(rec.logs) == 1 && len(rec.logs[0].data) == 2, 2513)
			check(len(rec.receipt.logs) == 1 && len(rec.receipt.logs[0].topics) == 1, 2514)
			rpc.user_operation_receipt_destroy(&rec, context.allocator)
			check(len(rec.logs) == 0 && len(rec.receipt.logs) == 0, 2515)
		}
	}
	rpc.error_destroy(&err, context.allocator)
	_, derr := rpc.decode_result_user_operation_receipt(
		uor_dup_json, op_hash, entry, sender, nonce, context.allocator,
	)
	check(rpc_is_decode(derr, .Invalid_Json), 2516)
	rpc.error_destroy(&derr, context.allocator)
}
test_by_hash_decode :: proc() {
	entry := addr_fixture(V08_ENTRY_HEX, 2601)
	maybe, err := rpc.decode_result_user_operation_by_hash(uobh_json, entry, context.allocator)
	check(err == nil, 2604)
	if err == nil {
		rec, ok := maybe.?
		check(ok, 2605)
		if ok {
			check(rec.entry_point == entry, 2606)
			bn, has_bn := rec.block_number.?
			check(has_bn && bn == 0x10, 2607)
			check(strings.contains(rec.user_operation, `"callData":"0xdead"`), 2608)
			rpc.user_operation_by_hash_destroy(&rec, context.allocator)
			check(len(rec.user_operation) == 0, 2609)
		}
	}
	rpc.error_destroy(&err, context.allocator)
	_, werr := rpc.decode_result_user_operation_by_hash(`[]`, entry, context.allocator)
	check(rpc_is_decode(werr, .Wrong_Type), 2610)
	rpc.error_destroy(&werr, context.allocator)
}
run_bundler_tests :: proc(track: ^mem.Tracking_Allocator) {
	test_4337_hash()
	test_bundler_request(track)
	test_bundler_request_7702(track)
	test_bundler_gas()
	test_bundler_discovery()
	test_bundler_send()
	test_receipt_decode()
	test_by_hash_decode()
}
test_capabilities :: proc() {
	address := addr_fixture("0xd46e8dd67c5d32be8058bb8eb970870f07244567", 3001)
	chains := [2]u64{0x2105, 0x14A34}
	params, perr := client.wallet_get_capabilities_params_json(
		client.Wallet_Capabilities_Request{address = address, chain_ids = chains[:]},
		context.allocator,
	)
	check(perr == nil, 3002)
	check(params == `["0xd46e8dd67c5d32be8058bb8eb970870f07244567",["0x2105","0x14a34"]]`, 3003)
	delete(params, context.allocator)
	raw := `{"0x0":{"globalCap":{}},"0x1":{"atomic":{"status":"unsupported"},"paymasterService":{}}}`
	res, err := client.wallet_get_capabilities_result(raw, context.allocator)
	check(err == nil, 3004)
	if err == nil {
		atomic := client.wallet_capabilities_atomic_for_chain(&res, 1)
		check(atomic == .Unsupported, 3005)
		check(!client.wallet_capabilities_has(&res, 1, "atomic"), 3006)
		check(client.wallet_capabilities_has(&res, 1, "paymasterService"), 3007)
		check(client.wallet_capabilities_has(&res, 1, "globalCap"), 3008)
		client.wallet_capabilities_result_destroy(&res, context.allocator)
		check(len(res.chains) == 0, 3009)
	}
	client.error_destroy(&err, context.allocator)
}
test_send_calls :: proc() {
	addr_a := addr_fixture(ADDR_A_HEX, 3101)
	addr_b := addr_fixture(ADDR_B_HEX, 3102)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	top_caps := []eip5792.Capability{{name = "sponsor", optional = false}}
	call_caps := []eip5792.Capability{{name = "paymasterService", optional = true}}
	params := eip5792.Send_Calls_Params{
		id = "bundle-1",
		from = addr_a,
		chain_id = 0x2105,
		atomic_required = true,
		calls = []eip5792.Call{
			{to = addr_b, data = data, value = types.u256_from_u64(0x9184e72a), capabilities = call_caps},
			{value = types.U256{}},
		},
		capabilities = top_caps,
	}
	got, err := eip5792.wallet_send_calls_params_json(params, context.allocator)
	check(err == .None, 3103)
	want := `[{"version":"2.0.0","id":"bundle-1","from":"` + ADDR_A_HEX + `","chainId":"0x2105","atomicRequired":true,"calls":[{"to":"` +
		ADDR_B_HEX + `","data":"0xdeadbeef","value":"0x9184e72a","capabilities":{"paymasterService":{"optional":true}}},{"value":"0x0"}],"capabilities":{"sponsor":{}}}]`
	check(got == want, 3104)
	delete(got, context.allocator)
	policy := eip5792.Wallet_Policy{
		chain_supported = true,
		atomic = .Supported,
		supported_capabilities = []string{"sponsor", "paymasterService"},
	}
	check(eip5792.validate_send_calls_policy(params, policy) == .None, 3105)
	bad_chain := policy
	bad_chain.chain_supported = false
	check(eip5792.validate_send_calls_policy(params, bad_chain) == .Unsupported_Chain, 3106)
	ready := policy
	ready.atomic = .Ready
	check(eip5792.validate_send_calls_policy(params, ready) == .Atomic_Upgrade_Rejected, 3107)
	ready.atomic_upgrade_approved = true
	check(eip5792.validate_send_calls_policy(params, ready) == .None, 3108)
	unsupported := policy
	unsupported.atomic = .Unsupported
	check(eip5792.validate_send_calls_policy(params, unsupported) == .Atomicity_Unsupported, 3109)
	no_cap := policy
	no_cap.supported_capabilities = []string{}
	check(eip5792.validate_send_calls_policy(params, no_cap) == .Unsupported_Capability, 3110)
	check(eip5792.rpc_error_code(.Duplicate_Id) == 5720, 3111)
	check(eip5792.rpc_error_code(.Unknown_Bundle_Id) == 5730, 3112)
}
test_calls_status :: proc() {
	params, perr := eip5792.wallet_get_calls_status_params_json("0xabc123", context.allocator)
	check(perr == .None && params == `["0xabc123"]`, 3201)
	delete(params, context.allocator)
	show, serr := eip5792.wallet_show_calls_status_params_json(`a"b\c`, context.allocator)
	check(serr == .None && show == `["a\"b\\c"]`, 3202)
	delete(show, context.allocator)
	result, err := eip5792.wallet_get_calls_status_result(calls_status_full_json, context.allocator)
	check(err == .None, 3203)
	if err == .None {
		check(result.version == eip5792.EIP5792_VERSION, 3204)
		check(result.id == "0xabc123" && result.chain_id == 0x2105, 3205)
		check(result.status == .Confirmed && result.atomic && result.has_receipts, 3206)
		check(len(result.receipts) == 1, 3207)
		if len(result.receipts) == 1 {
			rec := result.receipts[0]
			check(rec.status == 1 && rec.block_number == 0x10 && rec.gas_used == 0x5208, 3208)
			check(rec.block_hash[0] == 0x22 && rec.transaction_hash[0] == 0x33, 3209)
			check(len(rec.logs) == 1 && rec.logs[0].address == addr_fixture(ADDR_B_HEX, 3210), 3211)
			if len(rec.logs) == 1 {
				check(len(rec.logs[0].topics) == 1 && rec.logs[0].topics[0][0] == 0x11, 3212)
				check(len(rec.logs[0].data) == 2 && rec.logs[0].data[0] == 0xab, 3213)
			}
		}
		caps, has_caps := result.capabilities.?
		check(has_caps && string(caps) == `{"paymasterService":{"supported":true}}`, 3214)
		eip5792.calls_status_result_destroy(&result, context.allocator)
		check(len(result.receipts) == 0, 3215)
	}
	_, derr := eip5792.wallet_get_calls_status_result(calls_status_dup_json, context.allocator)
	check(derr == .Duplicate_Field, 3218)
}
test_batch_registry :: proc() {
	reg: eip5792.Batch_Registry
	ierr := eip5792.batch_registry_init(&reg, 2, context.allocator)
	check(ierr == .None, 3301)
	defer eip5792.batch_registry_destroy(&reg, context.allocator)
	from_a := addr_fixture(ADDR_A_HEX, 3302)
	from_b := addr_fixture(ADDR_B_HEX, 3303)
	check(eip5792.batch_registry_register(&reg, "https://a", from_a, 1, "id-1", context.allocator) == .None, 3304)
	check(eip5792.batch_registry_register(&reg, "https://a", from_a, 1, "id-1", context.allocator) == .Duplicate_Id, 3305)
	check(eip5792.batch_registry_register(&reg, "https://b", from_a, 1, "id-1", context.allocator) == .None, 3306)
	entry, lerr := eip5792.batch_registry_lookup(&reg, "https://a", from_a, 1, "id-1")
	check(lerr == .None && entry.origin == "https://a" && entry.id == "id-1", 3307)
	_, werr := eip5792.batch_registry_lookup(&reg, "https://c", from_a, 1, "id-1")
	check(werr == .Unknown_Bundle_Id, 3308)
	_, ferr := eip5792.batch_registry_lookup(&reg, "https://a", from_b, 1, "id-1")
	check(ferr == .Unknown_Bundle_Id, 3309)
	_, cerr := eip5792.batch_registry_lookup(&reg, "https://a", from_a, 2, "id-1")
	check(cerr == .Unknown_Bundle_Id, 3310)
	check(eip5792.batch_registry_register(&reg, "https://c", from_a, 1, "id-2", context.allocator) == .Bundle_Too_Large, 3311)
}
run_eip5792_tests :: proc() {
	test_capabilities()
	test_send_calls()
	test_calls_status()
	test_batch_registry()
}
idx_hash :: proc(tag: u8) -> types.Hash {
	h: types.Hash
	h[0] = tag
	h[31] = tag ~ 0x5a
	return h
}
idx_block :: proc(number: u64, tag, parent_tag: u8) -> indexer.Canonical_Block {
	return indexer.Canonical_Block{
		number = number,
		hash = idx_hash(tag),
		parent_hash = idx_hash(parent_tag),
	}
}
idx_header :: proc(block: indexer.Canonical_Block) -> rpc.Block_Header {
	return rpc.Block_Header{
		number = block.number,
		hash = block.hash,
		parent_hash = block.parent_hash,
	}
}
idx_log :: proc(block_hash: types.Hash, index: u64, removed := false) -> rpc.Log {
	return rpc.Log{block_hash = block_hash, log_index = index, removed = removed}
}
test_indexer_range :: proc() {
	p: indexer.Log_Range_Planner
	pending: [4]indexer.Range_Window
	cfg := indexer.Planner_Config{from_block = 100, to_block = 125, max_span = 10, min_span = 1}
	check(indexer.planner_init(&p, cfg, pending[:]) == .None, 4001)
	check(indexer.planner_complete_window(&p) == .No_Active_Window, 4002)
	w, ok := indexer.planner_next_window(&p)
	check(ok && w == indexer.Range_Window{100, 109}, 4003)
	check(indexer.planner_complete_window(&p) == .None, 4004)
	w, ok = indexer.planner_next_window(&p)
	check(ok && w == indexer.Range_Window{110, 119}, 4005)
	check(indexer.planner_complete_window(&p) == .None, 4006)
	w, ok = indexer.planner_next_window(&p)
	check(ok && w == indexer.Range_Window{120, 125}, 4007)
	check(indexer.planner_complete_window(&p) == .None, 4008)
	_, done := indexer.planner_next_window(&p)
	check(!done && p.done, 4009)
	split: indexer.Log_Range_Planner
	split_pending: [4]indexer.Range_Window
	cfg_split := indexer.Planner_Config{from_block = 0, to_block = 31, max_span = 32, min_span = 1, max_splits = 2}
	check(indexer.planner_init(&split, cfg_split, split_pending[:]) == .None, 4010)
	w, ok = indexer.planner_next_window(&split)
	check(ok && w == indexer.Range_Window{0, 31}, 4011)
	check(indexer.planner_split_window(&split) == .None && split.active == indexer.Range_Window{0, 15}, 4012)
	check(indexer.planner_split_window(&split) == .None && split.active == indexer.Range_Window{0, 7}, 4013)
	check(indexer.planner_split_window(&split) == .Split_Limit_Reached, 4014)
	check(indexer.planner_complete_window(&split) == .None && split.effective_span == 16, 4015)
	w, ok = indexer.planner_next_window(&split)
	check(ok && w == indexer.Range_Window{8, 15}, 4016)
	check(indexer.planner_complete_window(&split) == .None, 4017)
	w, ok = indexer.planner_next_window(&split)
	check(ok && w == indexer.Range_Window{16, 31}, 4018)
	check(indexer.planner_complete_window(&split) == .None, 4019)
	_, done = indexer.planner_next_window(&split)
	check(!done && split.done, 4020)
	check(indexer.planner_init(&p, indexer.Planner_Config{from_block = 5, to_block = 4, max_span = 2, min_span = 1}, pending[:]) == .Invalid_Range, 4021)
}
test_indexer_cursor :: proc() {
	blocks: [8]indexer.Canonical_Block
	seen: [4]indexer.Log_Key
	c: indexer.Canonical_Cursor
	check(indexer.cursor_init_at(&c, blocks[:], seen[:], idx_block(100, 1, 90)) == .None, 4101)
	for i in u64(1) ..= 4 {
		b := idx_block(100 + i, u8(1 + i), u8(i))
		ev := indexer.cursor_observe_header(&c, idx_header(b))
		check(ev.kind == .Appended, 4102)
	}
	fork := idx_block(104, 20, 4)
	ev := indexer.cursor_observe_header(&c, idx_header(fork))
	check(ev.kind == .Reorg && ev.rolled_back == 1, 4103)
	check(ev.common_ancestor == idx_block(103, 4, 3), 4104)
	deeper := idx_block(102, 30, 2)
	ev = indexer.cursor_observe_header(&c, idx_header(deeper))
	check(ev.kind == .Reorg && ev.rolled_back == 3, 4105)
	check(ev.common_ancestor == idx_block(101, 2, 1) && c.count == 3, 4106)
	check(indexer.cursor_observe_header(&c, idx_header(idx_block(102, 30, 2))).kind == .Duplicate, 4107)
	check(indexer.cursor_observe_header(&c, idx_header(idx_block(105, 5, 4))).kind == .Gap, 4108)
	logs_c: indexer.Canonical_Cursor
	log_blocks: [4]indexer.Canonical_Block
	log_seen: [3]indexer.Log_Key
	check(indexer.cursor_init_at(&logs_c, log_blocks[:], log_seen[:], idx_block(50, 1, 0)) == .None, 4110)
	b51 := idx_block(51, 2, 1)
	check(indexer.cursor_observe_header(&logs_c, idx_header(b51)).kind == .Appended, 4111)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 0)).kind == .Accepted, 4112)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 0)).kind == .Duplicate, 4113)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 1)).kind == .Accepted, 4114)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 2, true)).kind == .Removed, 4115)
	check(indexer.cursor_observe_log(&logs_c, idx_log(idx_hash(77), 0)).kind == .Unknown_Block, 4116)
	check(indexer.cursor_observe_log(&logs_c, rpc.Log{}).kind == .Missing_Field, 4117)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 2)).kind == .Accepted, 4118)
	check(indexer.cursor_observe_log(&logs_c, idx_log(b51.hash, 3)).kind == .Dedup_Full, 4119)
	reorg := idx_block(51, 20, 1)
	rev := indexer.cursor_observe_header(&logs_c, idx_header(reorg))
	check(rev.kind == .Reorg && logs_c.seen_count == 0, 4120)
	check(indexer.cursor_observe_log(&logs_c, idx_log(reorg.hash, 0)).kind == .Accepted, 4121)
}
test_indexer_live :: proc() {
	live: indexer.Live_Indexer
	blocks: [8]indexer.Canonical_Block
	seen: [8]indexer.Log_Key
	pending: [4]indexer.Range_Window
	cfg := indexer.Live_Config{
		max_span = 2,
		min_span = 1,
		max_splits = 4,
		reconnect_max_attempts = 2,
		reconnect_base_ms = 25,
	}
	anchor := idx_block(10, 10, 9)
	check(indexer.live_init(&live, blocks[:], seen[:], pending[:], anchor, cfg) == .None, 4201)
	check(live.state == .Streaming, 4202)
	delay, retry := indexer.live_on_disconnect(&live)
	check(retry && delay == 25 && live.state == .Reconnecting, 4203)
	delay, retry = indexer.live_on_disconnect(&live)
	check(retry && delay == 50, 4204)
	check(indexer.live_on_reconnected(&live, idx_block(13, 13, 12)) == .None, 4205)
	check(live.state == .Backfilling, 4206)
	w, ok := indexer.live_next_window(&live)
	check(ok && w == indexer.Range_Window{10, 11}, 4207)
	check(indexer.live_on_header(&live, idx_header(idx_block(11, 11, 10))).kind == .Appended, 4208)
	check(indexer.live_on_log(&live, idx_log(anchor.hash, 0)).kind == .Accepted, 4209)
	check(indexer.live_on_log(&live, idx_log(anchor.hash, 0)).kind == .Duplicate, 4210)
	check(indexer.live_complete_window(&live) == .None, 4211)
	w, ok = indexer.live_next_window(&live)
	check(ok && w == indexer.Range_Window{12, 13}, 4212)
	check(indexer.live_on_header(&live, idx_header(idx_block(12, 12, 11))).kind == .Appended, 4213)
	check(indexer.live_on_header(&live, idx_header(idx_block(13, 13, 12))).kind == .Appended, 4214)
	check(indexer.live_on_log(&live, idx_log(idx_hash(13), 0)).kind == .Accepted, 4215)
	check(indexer.live_complete_window(&live) == .None, 4216)
	check(live.state == .Streaming, 4217)
	_, _ = indexer.live_on_disconnect(&live)
	_, _ = indexer.live_on_disconnect(&live)
	_, retry = indexer.live_on_disconnect(&live)
	check(!retry && live.state == .Needs_Resync, 4218)
	indexer.live_destroy(&live)
	check(live.state == .Idle, 4219)
}
run_indexer_tests :: proc() {
	test_indexer_range()
	test_indexer_cursor()
	test_indexer_live()
}
@(export, link_name="aa_test_run")
aa_test_run :: proc() -> i32 {
	if assertions.assertions != 0 {
		return 900
	}
	assertions = {}
	leak_count = 0
	bad_free_count = 0
	old := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, old)
	context.allocator = mem.tracking_allocator(&track)
	run_async_tests()
	run_bundler_tests(&track)
	run_eip5792_tests()
	run_indexer_tests()
	leak_count = i32(len(track.allocation_map))
	bad_free_count = i32(len(track.bad_free_array))
	live := track.current_memory_allocated
	context.allocator = old
	mem.tracking_allocator_destroy(&track)
	if assertions.failures != 0 {
		return assertions.first_code
	}
	if leak_count != 0 || bad_free_count != 0 || live != 0 {
		return 990
	}
	return 0
}
@(export, link_name="aa_test_assertions")
aa_test_assertions :: proc() -> i32 {
	return i32(assertions.assertions)
}
@(export, link_name="aa_test_leaks")
aa_test_leaks :: proc() -> i32 {
	return leak_count
}
@(export, link_name="aa_test_bad_frees")
aa_test_bad_frees :: proc() -> i32 {
	return bad_free_count
}
main :: proc() {}
