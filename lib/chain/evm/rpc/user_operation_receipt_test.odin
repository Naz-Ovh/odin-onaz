package evm_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
UOR_HASH_HEX :: "0x1111111111111111111111111111111111111111111111111111111111111111"
@(private)
UOR_ENTRY_HEX :: "0x4337084d9e255ff0702461cf8895ce9e3b5ff108"
@(private)
UOR_SENDER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
UOR_PAYMASTER_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
UOR_TX_HASH_HEX :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"
@(private)
UOR_BLOCK_HASH_HEX :: "0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6"
@(private)
UOR_TOPIC_HEX :: "0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

@(private)
UOR_USER_OP_HASH_FIELD :: `"userOpHash":"` + UOR_HASH_HEX + `"`
@(private)
UOR_TX_HASH_FIELD :: `"transactionHash":"` + UOR_TX_HASH_HEX + `"`

@(private)
UOR_NESTED_RECEIPT_JSON :: `{"transactionHash":"` + UOR_TX_HASH_HEX +
	`","transactionIndex":"0x1","blockHash":"` + UOR_BLOCK_HASH_HEX +
	`","blockNumber":"0x10","from":"` + UOR_SENDER_HEX +
	`","to":"` + UOR_ENTRY_HEX +
	`","cumulativeGasUsed":"0x5208","gasUsed":"0x5208","effectiveGasPrice":"0x3b9aca00"` +
	`,"status":"0x1","type":"0x2","logs":[{"address":"` + UOR_PAYMASTER_HEX +
	`","topics":["` + UOR_TOPIC_HEX + `"],"data":"0x"}]}`

@(private)
UOR_TOP_LOG_JSON :: `{"address":"` + UOR_SENDER_HEX +
	`","topics":["` + UOR_TOPIC_HEX + `"],"data":"0x1234","blockNumber":"0x10"` +
	`,"blockHash":"` + UOR_BLOCK_HASH_HEX +
	`","transactionHash":"` + UOR_TX_HASH_HEX +
	`","transactionIndex":"0x1","logIndex":"0x0","removed":false}`

@(private)
UOR_FULL_JSON :: `{"userOpHash":"` + UOR_HASH_HEX +
	`","entryPoint":"` + UOR_ENTRY_HEX +
	`","sender":"` + UOR_SENDER_HEX +
	`","nonce":"0x2a","paymaster":"` + UOR_PAYMASTER_HEX +
	`","actualGasCost":"0xde0b6b3a7640000","actualGasUsed":"0x5208","success":false` +
	`,"reason":"0xdeadbeef","logs":[` + UOR_TOP_LOG_JSON + `],"receipt":` +
	UOR_NESTED_RECEIPT_JSON + `}`

@(private)
UOR_OPTIONAL_NESTED_JSON :: `{"transactionHash":"` + UOR_TX_HASH_HEX +
	`","transactionIndex":"0x0","from":"` + UOR_SENDER_HEX +
	`","cumulativeGasUsed":"0x1","gasUsed":"0x1","status":"0x0","logs":[]}`

@(private)
UOR_OPTIONAL_JSON :: `{"userOpHash":"` + UOR_HASH_HEX +
	`","entryPoint":"` + UOR_ENTRY_HEX +
	`","sender":"` + UOR_SENDER_HEX +
	`","nonce":"0x0","paymaster":null,"actualGasCost":"0x0","actualGasUsed":"0x0"` +
	`,"success":true,"reason":null,"logs":[],"receipt":` + UOR_OPTIONAL_NESTED_JSON + `}`

@(private)
UOR_ABSENT_OPTIONAL_JSON :: `{"userOpHash":"` + UOR_HASH_HEX +
	`","entryPoint":"` + UOR_ENTRY_HEX +
	`","sender":"` + UOR_SENDER_HEX +
	`","nonce":"0x0","actualGasCost":"0x0","actualGasUsed":"0x0","success":true` +
	`,"logs":[],"receipt":` + UOR_OPTIONAL_NESTED_JSON + `}`

@(private, require_results)
uor_addr :: proc(hex: string) -> types.Address {
	a, err := parse_data_address(hex)
	if err != nil {
		panic("bad test address")
	}
	return a
}

@(private, require_results)
uor_hash :: proc(hex: string) -> types.Hash {
	h, err := parse_data_hash(hex)
	if err != nil {
		panic("bad test hash")
	}
	return h
}

@(private)
uor_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
uor_test_expected :: proc() -> (types.Hash, types.Address, types.Address, types.U256) {
	return uor_hash(UOR_HASH_HEX), uor_addr(UOR_ENTRY_HEX), uor_addr(UOR_SENDER_HEX),
		types.u256_from_u64(0x2a)
}

@(test)
test_user_operation_receipt_decode_and_ownership :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()
	paymaster := uor_addr(UOR_PAYMASTER_HEX)

	// Decode from a mutable copy, then overwrite raw before checking owned data.
	raw_buf, rerr := make([]u8, len(UOR_FULL_JSON), context.allocator)
	testing.expect(t, rerr == nil)
	copy(raw_buf, transmute([]u8)string(UOR_FULL_JSON))

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	maybe_receipt, err := decode_result_user_operation_receipt(
		string(raw_buf), op_hash, entry_point, sender, nonce, ta,
	)
	testing.expect(t, err == nil)
	if err != nil {
		error_destroy(&err, ta)
		delete(raw_buf, context.allocator)
		return
	}
	for i in 0 ..< len(raw_buf) {
		raw_buf[i] = 'x'
	}
	receipt, has_receipt := maybe_receipt.?
	testing.expect(t, has_receipt)
	if has_receipt {
		testing.expect(t, receipt.user_op_hash == op_hash)
		testing.expect(t, receipt.entry_point == entry_point)
		testing.expect(t, receipt.sender == sender)
		testing.expect(t, types.u256_eq(receipt.nonce, nonce))
		pm, has_pm := receipt.paymaster.?
		testing.expect(t, has_pm && pm == paymaster)
		testing.expect(t, types.u256_eq(receipt.actual_gas_cost, types.u256_from_u64(1_000_000_000_000_000_000)))
		testing.expect(t, types.u256_eq(receipt.actual_gas_used, types.u256_from_u64(21000)))
		// success is independent from the enclosing transaction receipt status.
		testing.expect(t, !receipt.success)
		outer_status, has_status := receipt.receipt.status.?
		testing.expect(t, has_status && outer_status == 1)
		reason, has_reason := receipt.reason.?
		testing.expect(t, has_reason && len(reason) == 4 &&
			reason[0] == 0xde && reason[1] == 0xad && reason[2] == 0xbe && reason[3] == 0xef)
		testing.expect_value(t, len(receipt.logs), 1)
		if len(receipt.logs) == 1 {
			testing.expect_value(t, len(receipt.logs[0].data), 2)
			testing.expect(t, receipt.logs[0].data[0] == 0x12 && receipt.logs[0].data[1] == 0x34)
			testing.expect_value(t, len(receipt.logs[0].topics), 1)
		}
		testing.expect(t, receipt.receipt.transaction_hash == uor_hash(UOR_TX_HASH_HEX))
		testing.expect_value(t, receipt.receipt.transaction_index, u64(1))
		testing.expect_value(t, len(receipt.receipt.logs), 1)
		if len(receipt.receipt.logs) == 1 {
			testing.expect(t, receipt.receipt.logs[0].address == paymaster)
			testing.expect_value(t, len(receipt.receipt.logs[0].topics), 1)
		}
		user_operation_receipt_destroy(&receipt, ta)
		testing.expect(t, receipt.logs == nil && receipt.receipt.logs == nil && receipt.reason == nil)
		user_operation_receipt_destroy(&receipt, ta)
	}
	user_operation_receipt_destroy(nil)
	delete(raw_buf, context.allocator)
	uor_track_clean(t, &track)
}

@(test)
test_user_operation_receipt_nulls_optional_and_absent_fields :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, _ := uor_test_expected()

	null_receipt, null_err := decode_result_user_operation_receipt("null", op_hash, entry_point)
	testing.expect(t, null_err == nil)
	_, has_null := null_receipt.?
	testing.expect(t, !has_null)
	if null_err != nil {
		error_destroy(&null_err)
	}

	// Null paymaster/reason, success true while outer status is 0, optional block fields absent.
	nullable, nerr := decode_result_user_operation_receipt(UOR_OPTIONAL_JSON, op_hash, entry_point)
	testing.expect(t, nerr == nil)
	if nerr != nil {
		error_destroy(&nerr)
	} else {
		rec, ok := nullable.?
		testing.expect(t, ok)
		testing.expect(t, ok && rec.success && rec.paymaster == nil && rec.reason == nil)
		testing.expect(t, ok && len(rec.logs) == 0 && len(rec.receipt.logs) == 0)
		status, has_status := rec.receipt.status.?
		testing.expect(t, ok && has_status && status == 0)
		_, has_block_number := rec.receipt.block_number.?
		_, has_block_hash := rec.receipt.block_hash.?
		testing.expect(t, ok && !has_block_number && !has_block_hash)
		if ok {
			user_operation_receipt_destroy(&rec)
		}
	}

	// Absent optional fields decode exactly like null; expected sender/nonce omitted.
	absent, aerr := decode_result_user_operation_receipt(
		UOR_ABSENT_OPTIONAL_JSON, op_hash, entry_point, sender, types.u256_from_u64(0),
	)
	testing.expect(t, aerr == nil)
	if aerr != nil {
		error_destroy(&aerr)
	} else {
		rec, ok := absent.?
		testing.expect(t, ok && rec.success && rec.paymaster == nil && rec.reason == nil)
		if ok {
			user_operation_receipt_destroy(&rec)
		}
	}
}

@(private)
uor_expect_error :: proc(
	t: ^testing.T,
	raw: string,
	op_hash: types.Hash,
	entry_point: types.Address,
	sender: Maybe(types.Address),
	nonce: Maybe(types.U256),
	want: Decode_Error,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	out, err := decode_result_user_operation_receipt(raw, op_hash, entry_point, sender, nonce, ta)
	testing.expect(t, err == want)
	_, has_out := out.?
	testing.expect(t, !has_out)
	free_err := err
	error_destroy(&free_err, ta)
	uor_track_clean(t, &track)
}

@(test)
test_user_operation_receipt_expectation_mismatches :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()

	// Expected hash, EntryPoint and optional sender/nonce mismatches all reject.
	uor_expect_error(t, UOR_FULL_JSON, types.Hash{}, entry_point, sender, nonce, .Wrong_Type)
	other_hash := op_hash
	other_hash[31] = other_hash[31] ~ 1
	uor_expect_error(t, UOR_FULL_JSON, other_hash, entry_point, sender, nonce, .Wrong_Type)
	other_entry := entry_point
	other_entry[19] = other_entry[19] ~ 1
	uor_expect_error(t, UOR_FULL_JSON, op_hash, other_entry, sender, nonce, .Wrong_Type)
	other_sender := sender
	other_sender[19] = other_sender[19] ~ 1
	uor_expect_error(t, UOR_FULL_JSON, op_hash, entry_point, other_sender, nonce, .Wrong_Type)
	other_nonce := types.u256_from_u64(0x2b)
	uor_expect_error(t, UOR_FULL_JSON, op_hash, entry_point, sender, other_nonce, .Wrong_Type)
}

@(test)
test_user_operation_receipt_malformed_fields :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()

	uor_expect_error(t, "0x", op_hash, entry_point, sender, nonce, .Invalid_Json)
	uor_expect_error(t, "[]", op_hash, entry_point, sender, nonce, .Wrong_Type)
	uor_expect_error(t, "{}", op_hash, entry_point, sender, nonce, .Missing_Field)

	// Malformed payload fields reject cleanly after partial allocation.
	bad_success, _ := strings.replace_all(UOR_FULL_JSON, `"success":false`, `"success":"false"`)
	defer delete(bad_success)
	uor_expect_error(t, bad_success, op_hash, entry_point, sender, nonce, .Wrong_Type)
	bad_reason, _ := strings.replace_all(UOR_FULL_JSON, `"reason":"0xdeadbeef"`, `"reason":"dead"`)
	defer delete(bad_reason)
	uor_expect_error(t, bad_reason, op_hash, entry_point, sender, nonce, .Invalid_Hex)
	bad_paymaster, _ := strings.replace_all(UOR_FULL_JSON, `"paymaster":"`+UOR_PAYMASTER_HEX+`"`, `"paymaster":"0x12"`)
	defer delete(bad_paymaster)
	uor_expect_error(t, bad_paymaster, op_hash, entry_point, sender, nonce, .Invalid_Address)
	bad_logs, _ := strings.replace_all(UOR_FULL_JSON, `"logs":[`+UOR_TOP_LOG_JSON+`]`, `"logs":{}`)
	defer delete(bad_logs)
	uor_expect_error(t, bad_logs, op_hash, entry_point, sender, nonce, .Wrong_Type)
	bad_receipt, _ := strings.replace_all(UOR_FULL_JSON, `"receipt":`+UOR_NESTED_RECEIPT_JSON, `"receipt":null`)
	defer delete(bad_receipt)
	uor_expect_error(t, bad_receipt, op_hash, entry_point, sender, nonce, .Wrong_Type)
}

@(test)
test_user_operation_receipt_duplicate_keys :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()

	dup_success, _ := strings.replace_all(UOR_FULL_JSON, `"success":false`, `"success":false,"success":true`)
	defer delete(dup_success)
	uor_expect_error(t, dup_success, op_hash, entry_point, sender, nonce, .Invalid_Json)

	dup_hash, _ := strings.replace_all(
		UOR_FULL_JSON, UOR_USER_OP_HASH_FIELD, UOR_USER_OP_HASH_FIELD + `,` + UOR_USER_OP_HASH_FIELD,
	)
	defer delete(dup_hash)
	uor_expect_error(t, dup_hash, op_hash, entry_point, sender, nonce, .Invalid_Json)

	dup_escaped, _ := strings.replace_all(
		UOR_FULL_JSON, `"success":false`, `"succe\u0073s":false,"success":false`,
	)
	defer delete(dup_escaped)
	uor_expect_error(t, dup_escaped, op_hash, entry_point, sender, nonce, .Invalid_Json)

	dup_nested, _ := strings.replace_all(
		UOR_FULL_JSON, `"status":"0x1"`, `"status":"0x1","status":"0x0"`,
	)
	defer delete(dup_nested)
	uor_expect_error(t, dup_nested, op_hash, entry_point, sender, nonce, .Invalid_Json)

	dup_nested_hash, _ := strings.replace_all(
		UOR_NESTED_RECEIPT_JSON, UOR_TX_HASH_FIELD, UOR_TX_HASH_FIELD + `,` + UOR_TX_HASH_FIELD,
	)
	defer delete(dup_nested_hash)
	dup_nested_raw, _ := strings.replace_all(
		UOR_FULL_JSON, UOR_NESTED_RECEIPT_JSON, dup_nested_hash,
	)
	defer delete(dup_nested_raw)
	uor_expect_error(t, dup_nested_raw, op_hash, entry_point, sender, nonce, .Invalid_Json)
}

@(test)
test_user_operation_receipt_size_and_depth_bounds :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()

	// Bound is enforced before JSON parsing/allocation.
	oversized, oerr := make([]u8, USER_OPERATION_RECEIPT_MAX_JSON_BYTES + 1, context.allocator)
	testing.expect(t, oerr == nil)
	if oerr == nil {
		for i in 0 ..< len(oversized) {
			oversized[i] = ' '
		}
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		_, big_err := decode_result_user_operation_receipt(
			string(oversized), op_hash, entry_point, sender, nonce, mem.tracking_allocator(&track),
		)
		testing.expect(t, big_err == Decode_Error.Overflow)
		free_big := big_err
		error_destroy(&free_big, mem.tracking_allocator(&track))
		uor_track_clean(t, &track)
		delete(oversized, context.allocator)
	}

	// Depth above USER_OPERATION_RECEIPT_MAX_JSON_DEPTH is rejected with no leaks.
	deep := strings.builder_make()
	defer strings.builder_destroy(&deep)
	for _ in 0 ..< USER_OPERATION_RECEIPT_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&deep, '[')
	}
	strings.write_byte(&deep, '0')
	for _ in 0 ..< USER_OPERATION_RECEIPT_MAX_JSON_DEPTH + 1 {
		strings.write_byte(&deep, ']')
	}
	uor_expect_error(t, strings.to_string(deep), op_hash, entry_point, sender, nonce, .Invalid_Json)
}

@(private)
UOR_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
uor_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^UOR_Alloc_State)(allocator_data)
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
uor_alloc :: proc(st: ^UOR_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = uor_alloc_proc, data = st}
}

@(test)
test_user_operation_receipt_oom_cleanup :: proc(t: ^testing.T) {
	op_hash, entry_point, sender, nonce := uor_test_expected()

	track_count: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track_count, context.allocator)
	count_state := UOR_Alloc_State{backing = mem.tracking_allocator(&track_count), fail_at = -1}
	out, err := decode_result_user_operation_receipt(
		UOR_FULL_JSON, op_hash, entry_point, sender, nonce, uor_alloc(&count_state),
	)
	testing.expect(t, err == nil)
	total := count_state.alloc_count
	if err == nil {
		rec, ok := out.?
		testing.expect(t, ok)
		if ok {
			user_operation_receipt_destroy(&rec, uor_alloc(&count_state))
		}
	} else {
		error_destroy(&err, uor_alloc(&count_state))
	}
	uor_track_clean(t, &track_count)
	mem.tracking_allocator_destroy(&track_count)
	testing.expect(t, total >= 1)

	for fail_idx in 0 ..< total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := UOR_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = fail_idx}
		fail_alloc := uor_alloc(&fail_state)
		fail_out, fail_err := decode_result_user_operation_receipt(
			UOR_FULL_JSON, op_hash, entry_point, sender, nonce, fail_alloc,
		)
		testing.expect(t, fail_err != nil)
		_, has_out := fail_out.?
		testing.expect(t, !has_out)
		free_err := fail_err
		error_destroy(&free_err, fail_alloc)
		uor_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}
