package eip5792

import "core:mem"
import "core:testing"

@(private)
STATUS_HASH_A :: "0x1111111111111111111111111111111111111111111111111111111111111111"
@(private)
STATUS_HASH_B :: "0x2222222222222222222222222222222222222222222222222222222222222222"
@(private)
STATUS_HASH_C :: "0x3333333333333333333333333333333333333333333333333333333333333333"

@(private)
STATUS_FULL_JSON :: `{"version":"2.0.0","id":"0xabc123","chainId":"0x2105","status":200,"atomic":true,"receipts":[{"logs":[{"address":"` +
	CALLS_ADDR_B + `","topics":["` + STATUS_HASH_A + `"],"data":"0xabcd"}],"status":"0x1","blockHash":"` +
	STATUS_HASH_B + `","blockNumber":"0x10","gasUsed":"0x5208","transactionHash":"` + STATUS_HASH_C +
	`"}],"capabilities":{"paymasterService":{"supported":true}}}`

@(private)
STATUS_MIN_RECEIPT :: `{"logs":[],"status":"0x1","blockHash":"` + STATUS_HASH_B +
	`","blockNumber":"0x1","gasUsed":"0x1","transactionHash":"` + STATUS_HASH_C + `"}`

@(private)
status_expect_error :: proc(t: ^testing.T, raw: string, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	result, err := wallet_get_calls_status_result(raw, ta)
	testing.expect_value(t, err, want)
	testing.expect_value(t, len(result.id), 0)
	testing.expect_value(t, len(result.receipts), 0)
	_, has_caps := result.capabilities.?
	testing.expect(t, !has_caps)
	test_track_clean(t, &track)
}

@(test)
test_calls_status_request_encoders_and_oom :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	got, err := wallet_get_calls_status_params_json("0xabc", ta)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, `["0xabc"]`)
	delete(got, ta)
	shown, serr := wallet_show_calls_status_params_json("a\"b\\c\n", ta)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, shown, `["a\"b\\c\u000a"]`)
	delete(shown, ta)
	test_track_clean(t, &track)

	state := Test_Alloc_State{backing = ta, fail_at = 0}
	oom, oerr := wallet_get_calls_status_params_json("0xabc", test_alloc(&state))
	testing.expect_value(t, len(oom), 0)
	testing.expect_value(t, oerr, Error.Alloc_Failed)
	test_track_clean(t, &track)

	empty, eerr := wallet_get_calls_status_params_json("", ta)
	testing.expect_value(t, len(empty), 0)
	testing.expect_value(t, eerr, Error.Invalid_Id)
	long_buf: [CALLS_STATUS_MAX_ID_BYTES + 1]u8
	for i in 0 ..< len(long_buf) {
		long_buf[i] = 'a'
	}
	long, lerr := wallet_show_calls_status_params_json(string(long_buf[:]), ta)
	testing.expect_value(t, len(long), 0)
	testing.expect_value(t, lerr, Error.Invalid_Id)
	test_track_clean(t, &track)
}

@(test)
test_calls_status_result_full_decode :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	raw_buf, aerr := make([]u8, len(STATUS_FULL_JSON), context.allocator)
	testing.expect(t, aerr == nil)
	copy(raw_buf, transmute([]u8)string(STATUS_FULL_JSON))
	result, err := wallet_get_calls_status_result(string(raw_buf), ta)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(raw_buf) {
		raw_buf[i] = 'x'
	}
	delete(raw_buf, context.allocator)
	if err == Error.None {
		testing.expect_value(t, result.version, EIP5792_VERSION)
		testing.expect_value(t, result.id, "0xabc123")
		testing.expect_value(t, result.chain_id, u64(0x2105))
		testing.expect_value(t, result.status, Calls_Status_Code.Confirmed)
		testing.expect(t, result.atomic && result.has_receipts)
		testing.expect_value(t, len(result.receipts), 1)
		if len(result.receipts) == 1 {
			rec := result.receipts[0]
			testing.expect_value(t, rec.status, u64(1))
			testing.expect_value(t, rec.block_number, u64(0x10))
			testing.expect_value(t, rec.gas_used, u64(0x5208))
			testing.expect_value(t, rec.block_hash[0], u8(0x22))
			testing.expect_value(t, rec.transaction_hash[0], u8(0x33))
			testing.expect_value(t, len(rec.logs), 1)
			if len(rec.logs) == 1 {
				log := rec.logs[0]
				testing.expect_value(t, log.address, calls_addr(CALLS_ADDR_B))
				testing.expect_value(t, len(log.topics), 1)
				if len(log.topics) == 1 {
					testing.expect_value(t, log.topics[0][0], u8(0x11))
				}
				testing.expect_value(t, len(log.data), 2)
				if len(log.data) == 2 {
					testing.expect(t, log.data[0] == 0xab && log.data[1] == 0xcd)
				}
			}
		}
		caps, has := result.capabilities.?
		testing.expect(t, has)
		testing.expect_value(t, string(caps), `{"paymasterService":{"supported":true}}`)
		calls_status_result_destroy(&result, ta)
		calls_status_result_destroy(&result, ta)
		calls_status_result_destroy(nil)
	}
	test_track_clean(t, &track)
}

@(test)
test_calls_status_codes_and_optional_fields :: proc(t: ^testing.T) {
	codes := [?]Calls_Status_Code{.Pending, .Confirmed, .Failed, .Reverted, .Partial_Revert}
	raws := [?]string{
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":100,"atomic":false}`,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":false,"receipts":[` +
			STATUS_MIN_RECEIPT + `]}`,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":400,"atomic":false}`,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":500,"atomic":false,"receipts":[` +
			STATUS_MIN_RECEIPT + `]}`,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":600,"atomic":false,"receipts":[` +
			STATUS_MIN_RECEIPT + `]}`,
	}
	for raw, i in raws {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		result, err := wallet_get_calls_status_result(raw, ta)
		testing.expect_value(t, err, Error.None)
		if err == Error.None {
			testing.expect_value(t, result.status, codes[i])
			testing.expect(t, !result.atomic)
			want_has := i == 1 || i == 3 || i == 4
			testing.expect_value(t, result.has_receipts, want_has)
			testing.expect_value(t, len(result.receipts), want_has ? 1 : 0)
			_, has_caps := result.capabilities.?
			testing.expect(t, !has_caps)
			calls_status_result_destroy(&result, ta)
		}
		test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_calls_status_result_malformed :: proc(t: ^testing.T) {
	status_expect_error(t, "", .Invalid_Size)
	status_expect_error(t, "[]", .Wrong_Type)
	status_expect_error(t, "{", .Invalid_Json)
	status_expect_error(t, `{}`, .Missing_Field)
	status_expect_error(
		t,
		`{"version":"1.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true}`,
		.Unsupported_Version,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"","chainId":"0x1","status":200,"atomic":true}`,
		.Invalid_Id,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x0","status":200,"atomic":true}`,
		.Invalid_Quantity,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x01","status":200,"atomic":true}`,
		.Invalid_Quantity,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":"200","atomic":true}`,
		.Wrong_Type,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":201,"atomic":true}`,
		.Invalid_Status,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":"true"}`,
		.Wrong_Type,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":{}}`,
		.Wrong_Type,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"capabilities":[]}`,
		.Wrong_Type,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"atomic":false}`,
		.Duplicate_Field,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"capabilities":{"a":1,"a":2}}`,
		.Duplicate_Field,
	)
}

@(test)
test_calls_status_receipt_validation :: proc(t: ^testing.T) {
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[{}]}`,
		.Missing_Field,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[{"logs":[],"status":"0x2","blockHash":"` +
		STATUS_HASH_B + `","blockNumber":"0x1","gasUsed":"0x1","transactionHash":"` + STATUS_HASH_C + `"}]}`,
		.Invalid_Quantity,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[{"logs":[],"status":"0x1","blockHash":"0x12","blockNumber":"0x1","gasUsed":"0x1","transactionHash":"` +
		STATUS_HASH_C + `"}]}`,
		.Invalid_Hash,
	)
	status_expect_error(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[{"logs":[{"address":"` +
		CALLS_ADDR_B + `","topics":["` + STATUS_HASH_A + `"],"data":"0xdead","address":"` + CALLS_ADDR_B +
		`"}],"status":"0x0","blockHash":"` + STATUS_HASH_B + `","blockNumber":"0x1","gasUsed":"0x1","transactionHash":"` +
		STATUS_HASH_C + `"}]}`,
		.Duplicate_Field,
	)
}

@(test)
test_calls_status_size_and_depth_bounds :: proc(t: ^testing.T) {
	big, berr := make([]u8, CALLS_STATUS_MAX_RESULT_BYTES + 1, context.allocator)
	testing.expect(t, berr == nil)
	if berr == nil {
		for i in 0 ..< len(big) {
			big[i] = ' '
		}
		status_expect_error(t, string(big), .Invalid_Size)
		delete(big, context.allocator)
	}
	deep, derr := make([]u8, CALLS_STATUS_MAX_JSON_DEPTH + 6, context.allocator)
	testing.expect(t, derr == nil)
	if derr == nil {
		for i in 0 ..< len(deep) {
			deep[i] = '['
		}
		status_expect_error(t, string(deep), .Invalid_Json)
		delete(deep, context.allocator)
	}
}

@(private)
status_expect_success_free :: proc(t: ^testing.T, raw: string) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	result, err := wallet_get_calls_status_result(raw, ta)
	testing.expect_value(t, err, Error.None)
	if err == Error.None {
		calls_status_result_destroy(&result, ta)
	}
	test_track_clean(t, &track)
}

@(test)
test_calls_status_receipt_zero_status_and_logs :: proc(t: ^testing.T) {
	status_expect_success_free(
		t,
		`{"version":"2.0.0","id":"0x1","chainId":"0x1","status":500,"atomic":true,"receipts":[{"logs":[{"address":"` +
		CALLS_ADDR_B + `","topics":[],"data":"0x"}],"status":"0x0","blockHash":"` + STATUS_HASH_B +
		`","blockNumber":"0x1","gasUsed":"0x1","transactionHash":"` + STATUS_HASH_C + `"}]}`,
	)
}

@(test)
test_calls_status_terminal_receipts_required :: proc(t: ^testing.T) {
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true}`,
		.Missing_Field,
	)
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":500,"atomic":true}`,
		.Missing_Field,
	)
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":600,"atomic":true}`,
		.Missing_Field,
	)
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[]}`,
		.Invalid_Status,
	)
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":500,"atomic":true,"receipts":[]}`,
		.Invalid_Status,
	)
	status_expect_error(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":600,"atomic":true,"receipts":[]}`,
		.Invalid_Status,
	)
	status_expect_success_free(
		t, `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":400,"atomic":true}`,
	)
}

@(test)
test_calls_status_context_verify :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	raw := `{"version":"2.0.0","id":"0x1","chainId":"0x1","status":200,"atomic":true,"receipts":[` +
		STATUS_MIN_RECEIPT + `]}`
	result, err := wallet_get_calls_status_result(raw, ta)
	testing.expect_value(t, err, Error.None)
	if err == Error.None {
		testing.expect_value(
			t, wallet_get_calls_status_verify(result, "0x1", 1, true), Error.None,
		)
		testing.expect_value(
			t, wallet_get_calls_status_verify(result, "0x2", 1, true), Error.Unknown_Bundle_Id,
		)
		testing.expect_value(
			t, wallet_get_calls_status_verify(result, "0x1", 2, true), Error.Invalid_Status,
		)
		testing.expect_value(
			t, wallet_get_calls_status_verify(result, "", 1, true), Error.Invalid_Id,
		)
		testing.expect_value(
			t, wallet_get_calls_status_verify(result, "0x1", 0, true), Error.Invalid_Request,
		)
		downgraded := result
		downgraded.atomic = false
		testing.expect_value(
			t, wallet_get_calls_status_verify(downgraded, "0x1", 1, true), Error.Invalid_Status,
		)
		testing.expect_value(
			t, wallet_get_calls_status_verify(downgraded, "0x1", 1, false), Error.None,
		)
		hand_built := result
		hand_built.has_receipts = false
		hand_built.receipts = nil
		testing.expect_value(
			t, wallet_get_calls_status_verify(hand_built, "0x1", 1, true), Error.Missing_Field,
		)
		hand_built.has_receipts = true
		testing.expect_value(
			t, wallet_get_calls_status_verify(hand_built, "0x1", 1, true), Error.Invalid_Status,
		)
		calls_status_result_destroy(&result, ta)
	}
	test_track_clean(t, &track)
}
