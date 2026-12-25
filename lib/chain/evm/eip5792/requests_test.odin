package eip5792

import "core:mem"
import "core:strconv"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
REQ_ADDR_A :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
REQ_ADDR_B :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
@(private)
REQ_VALID :: `[{"version":"2.0.0","id":"bundle-1","from":"` + REQ_ADDR_A +
	`","chainId":"0x2105","atomicRequired":true,"calls":[` +
	`{"to":"` + REQ_ADDR_B + `","data":"0xdeadbeef","value":"0x9184e72a",` +
	`"capabilities":{"paymasterService":{"url":"https://pay","optional":true}}},` +
	`{"value":"0x0"}],"capabilities":{"sponsor":{"tier":2,"optional":false}}}]`

@(private)
req_expect_send_error :: proc(t: ^testing.T, raw: string, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	params, err := decode_send_calls_params(raw, ta)
	testing.expect_value(t, err, want)
	if err != Error.None {
		_, has_id := params.id.?
		testing.expect(t, !has_id && len(params.calls) == 0 && len(params.capabilities) == 0)
	}
	send_calls_params_destroy(&params, ta)
	test_track_clean(t, &track)
}

@(private)
req_expect_caps_error :: proc(t: ^testing.T, raw: string, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	params, err := decode_get_capabilities_params(raw, ta)
	testing.expect_value(t, err, want)
	if err != Error.None {
		testing.expect(t, types.address_is_zero(params.address) && len(params.chain_ids) == 0)
	}
	get_capabilities_params_destroy(&params, ta)
	test_track_clean(t, &track)
}

@(private)
req_expect_status_error :: proc(t: ^testing.T, raw: string, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	params, err := decode_calls_status_params(raw, ta)
	testing.expect_value(t, err, want)
	if err != Error.None { testing.expect_value(t, len(params.id), 0) }
	calls_status_params_destroy(&params, ta)
	test_track_clean(t, &track)
}

@(test)
test_decode_send_calls_params_valid_and_owned :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer test_track_clean(t, &track)
	params, err := decode_send_calls_params(REQ_VALID, ta)
	testing.expect_value(t, err, Error.None)
	if err != Error.None { return }
	defer send_calls_params_destroy(&params, ta)
	id, has_id := params.id.?
	testing.expect(t, has_id && id == "bundle-1")
	from, has_from := params.from.?
	testing.expect(t, has_from && from == calls_addr(REQ_ADDR_A))
	testing.expect_value(t, params.chain_id, u64(0x2105))
	testing.expect(t, params.atomic_required && len(params.calls) == 2)
	testing.expect(t, len(params.capabilities) == 1)
	if len(params.calls) == 2 && len(params.capabilities) == 1 {
		call0 := params.calls[0]
		to0, has_to0 := call0.to.?
		data0, has_data0 := call0.data.?
		value0, has_value0 := call0.value.?
		testing.expect(t, has_to0 && to0 == calls_addr(REQ_ADDR_B))
		testing.expect(t, has_data0 && len(data0) == 4 && data0[0] == 0xde && data0[3] == 0xef)
		testing.expect(t, has_value0 && value0 == types.u256_from_u64(0x9184e72a))
		testing.expect_value(t, len(call0.capabilities), 1)
		if len(call0.capabilities) == 1 {
			cap0 := call0.capabilities[0]
			payload0, has_p0 := cap0.payload_json.?
			testing.expect(t, cap0.name == "paymasterService" && cap0.optional)
			testing.expect(t, has_p0 && payload0 == `{"url":"https://pay"}`)
		}
		call1 := params.calls[1]
		_, has_to1 := call1.to.?
		_, has_data1 := call1.data.?
		value1, has_value1 := call1.value.?
		testing.expect(t, !has_to1 && !has_data1 && has_value1)
		testing.expect(t, has_value1 && value1 == types.u256_from_u64(0))
		top := params.capabilities[0]
		top_payload, has_top_p := top.payload_json.?
		testing.expect(t, top.name == "sponsor" && !top.optional)
		testing.expect(t, has_top_p && top_payload == `{"tier":2}`)
	}
	encoded, eerr := wallet_send_calls_params_json(params, ta)
	testing.expect_value(t, eerr, Error.None)
	want := `[{"version":"2.0.0","id":"bundle-1","from":"` + REQ_ADDR_A +
		`","chainId":"0x2105","atomicRequired":true,"calls":[{"to":"` + REQ_ADDR_B +
		`","data":"0xdeadbeef","value":"0x9184e72a","capabilities":{"paymasterService":` +
		`{"url":"https://pay","optional":true}}},{"value":"0x0"}],` +
		`"capabilities":{"sponsor":{"tier":2}}}]`
	testing.expect_value(t, encoded, want)
	if eerr == Error.None { delete(encoded, ta) }
}

@(test)
test_decode_send_calls_params_malformed_classes :: proc(t: ^testing.T) {
	req_expect_send_error(t, "", .Invalid_Json)
	req_expect_send_error(t, "{}", .Wrong_Type)
	req_expect_send_error(t, "[]", .Missing_Field)
	req_expect_send_error(t, "[{}]", .Missing_Field)
	req_expect_send_error(t, "[" + REQ_VALID[1:len(REQ_VALID) - 1] + ",{}]", .Invalid_Request)
	req_expect_send_error(t, REQ_VALID + " x", .Invalid_Json)
	req_expect_send_error(
		t,
		`[{"version":"2.0.0","version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{}]}]`,
		.Duplicate_Field,
	)
	req_expect_send_error(
		t,
		`[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{}],"extra":1}]`,
		.Invalid_Request,
	)
	req_expect_send_error(
		t, `[{"chainId":"0x1","atomicRequired":false,"calls":[{}]}]`, .Missing_Field,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","atomicRequired":false,"calls":[{}]}]`, .Missing_Field,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","calls":[{}]}]`, .Missing_Field,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false}]`, .Missing_Field,
	)
	req_expect_send_error(
		t, `[{"version":"1.0.0","chainId":"0x1","atomicRequired":false,"calls":[{}]}]`,
		.Unsupported_Version,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","id":"","chainId":"0x1","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Id,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","id":1,"chainId":"0x1","atomicRequired":false,"calls":[{}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","from":1,"chainId":"0x1","atomicRequired":false,"calls":[{}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","from":"0x12","chainId":"0x1","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Address,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x01","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0X1","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0xzz","atomicRequired":false,"calls":[{}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x10000000000000000","atomicRequired":false,` +
			`"calls":[{}]}]`,
		.Overflow,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":1,"atomicRequired":false,"calls":[{}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":"true","calls":[{}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":{}}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[1]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{"x":1}]}]`,
		.Invalid_Request,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"to":"0x12"}]}]`,
		.Invalid_Address,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"data":"0x1"}]}]`,
		.Invalid_Hex,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"data":1}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"value":"0x01"}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"value":"0x"}]}]`,
		.Invalid_Quantity,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"value":1}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"capabilities":[]}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"capabilities":{"cap":[]}}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"capabilities":{"cap":{"optional":1}}}]}]`,
		.Wrong_Type,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"capabilities":{"cap":{"a":1,"a":2}}}]}]`,
		.Duplicate_Field,
	)
	req_expect_send_error(
		t, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,` +
			`"calls":[{"capabilities":{"":{"a":1}}}]}]`,
		.Invalid_Request,
	)
}

@(test)
test_decode_send_calls_params_size_bounds :: proc(t: ^testing.T) {
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[`)
	for i in 0 ..< SEND_CALLS_MAX_CALLS + 1 {
		if i > 0 { strings.write_byte(&b, ',') }
		strings.write_string(&b, `{"to":"` + REQ_ADDR_A + `"}`)
	}
	strings.write_string(&b, `]}]`)
	req_expect_send_error(t, strings.to_string(b), .Bundle_Too_Large)
	strings.builder_reset(&b)

	// A duplicate-free list of capability names beyond the configured limit.
	strings.write_string(&b, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{}],`)
	strings.write_string(&b, `"capabilities":{`)
	for i in 0 ..< SEND_CALLS_MAX_CAPABILITIES + 1 {
		if i > 0 { strings.write_byte(&b, ',') }
		strings.write_byte(&b, '"')
		strings.write_string(&b, "cap")
		digits := "0123456789"
		strings.write_byte(&b, digits[(i / 10) % 10])
		strings.write_byte(&b, digits[i % 10])
		strings.write_string(&b, `":{"x":1}`)
	}
	strings.write_string(&b, `}}]`)
	req_expect_send_error(t, strings.to_string(b), .Invalid_Json)

	strings.builder_reset(&b)
	strings.write_string(&b, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{}],`)
	strings.write_string(&b, `"capabilities":{"big":{"data":"`)
	for _ in 0 ..< SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES {
		strings.write_byte(&b, 'a')
	}
	strings.write_string(&b, `"}}}]`)
	req_expect_send_error(t, strings.to_string(b), .Invalid_Size)

	strings.builder_reset(&b)
	strings.write_string(&b, `[{"version":"2.0.0","id":"`)
	for _ in 0 ..< SEND_CALLS_MAX_ID_BYTES + 1 {
		strings.write_byte(&b, 'a')
	}
	strings.write_string(&b, `","chainId":"0x1","atomicRequired":false,"calls":[{}]}]`)
	req_expect_send_error(t, strings.to_string(b), .Invalid_Id)

	strings.builder_reset(&b)
	strings.write_string(&b, `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{}],`)
	strings.write_string(&b, `"capabilities":{"`)
	for _ in 0 ..< SEND_CALLS_MAX_ID_BYTES + 1 {
		strings.write_byte(&b, 'n')
	}
	strings.write_string(&b, `":{}}}]`)
	req_expect_send_error(t, strings.to_string(b), .Invalid_Request)

	strings.builder_reset(&b)
	for _ in 0 ..< SEND_CALLS_MAX_REQUEST_BYTES + 1 { strings.write_byte(&b, ' ') }
	req_expect_send_error(t, strings.to_string(b), .Bundle_Too_Large)
}

@(test)
test_decode_send_calls_semantic_validation_stays_separate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer test_track_clean(t, &track)
	raw := `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[]}]`
	params, err := decode_send_calls_params(raw, ta)
	testing.expect_value(t, err, Error.None)
	defer send_calls_params_destroy(&params, ta)
	policy := Wallet_Policy{chain_supported = true, atomic = .Supported}
	testing.expect_value(t, validate_send_calls_policy(params, policy, ta), Error.Invalid_Request)
}

@(test)
test_decode_get_capabilities_and_status_params :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	defer test_track_clean(t, &track)
	raw := `["` + REQ_ADDR_A + `"]`
	cap_params, err := decode_get_capabilities_params(raw, ta)
	testing.expect_value(t, err, Error.None)
	if err == Error.None {
		testing.expect(t, cap_params.address == calls_addr(REQ_ADDR_A))
		testing.expect_value(t, len(cap_params.chain_ids), 0)
	}
	get_capabilities_params_destroy(&cap_params, ta)
	raw2 := `["` + REQ_ADDR_A + `",["0x1","0x2105","0x14a34"]]`
	cap_params, err = decode_get_capabilities_params(raw2, ta)
	testing.expect_value(t, err, Error.None)
	if err == Error.None {
		testing.expect_value(t, len(cap_params.chain_ids), 3)
		if len(cap_params.chain_ids) == 3 {
			testing.expect_value(t, cap_params.chain_ids[0], u64(1))
			testing.expect_value(t, cap_params.chain_ids[1], u64(0x2105))
			testing.expect_value(t, cap_params.chain_ids[2], u64(0x14a34))
		}
	}
	get_capabilities_params_destroy(&cap_params, ta)
	get_capabilities_params_destroy(&cap_params, ta)

	status_raw := `["` + "bundle-1" + `"]`
	status_params, serr := decode_calls_status_params(status_raw, ta)
	testing.expect_value(t, serr, Error.None)
	if serr == Error.None { testing.expect_value(t, status_params.id, "bundle-1") }
	calls_status_params_destroy(&status_params, ta)
	escaped_raw := `["a\"b\n"]`
	status_params, serr = decode_calls_status_params(escaped_raw, ta)
	testing.expect_value(t, serr, Error.None)
	if serr == Error.None { testing.expect_value(t, status_params.id, "a\"b\n") }
	calls_status_params_destroy(&status_params, ta)
	test_track_clean(t, &track)
}

@(test)
test_decode_get_capabilities_and_status_malformed :: proc(t: ^testing.T) {
	req_expect_caps_error(t, "", .Invalid_Json)
	req_expect_caps_error(t, "{}", .Wrong_Type)
	req_expect_caps_error(t, "[]", .Missing_Field)
	req_expect_caps_error(t, `[1]`, .Wrong_Type)
	req_expect_caps_error(t, `["0x12"]`, .Invalid_Address)
	req_expect_caps_error(t, `["0x0000000000000000000000000000000000000000"]`, .Invalid_Address)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",1]`, .Wrong_Type)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",[]]`, .Invalid_Request)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",["0x0"]]`, .Invalid_Request)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",["0x01"]]`, .Invalid_Quantity)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",["0X1"]]`, .Invalid_Quantity)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",["0x1","0x1"]]`, .Invalid_Request)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `",[1]]`, .Wrong_Type)
	req_expect_caps_error(
		t, `["` + REQ_ADDR_A + `",["0x1"],["0x2"]]`, .Invalid_Request,
	)
	req_expect_caps_error(t, `["` + REQ_ADDR_A + `"] x`, .Invalid_Json)

	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `["` + REQ_ADDR_A + `",[`)
	for i in 0 ..< WALLET_HANDLER_MAX_CHAINS + 1 {
		if i > 0 { strings.write_byte(&b, ',') }
		strings.write_string(&b, `"0x`)
		nb: [8]u8
		hex, _ := strconv.write_uint(nb[:], u64(i + 1), 16)
		strings.write_string(&b, string(hex))
		strings.write_byte(&b, '"')
	}
	strings.write_string(&b, `]]`)
	req_expect_caps_error(t, strings.to_string(b), .Invalid_Size)

	req_expect_status_error(t, "", .Invalid_Json)
	req_expect_status_error(t, "{}", .Wrong_Type)
	req_expect_status_error(t, "[]", .Missing_Field)
	req_expect_status_error(t, "[1]", .Wrong_Type)
	req_expect_status_error(t, `[""]`, .Invalid_Id)
	req_expect_status_error(t, `["a","b"]`, .Invalid_Request)
	req_expect_status_error(t, `["a"] x`, .Invalid_Json)
	strings.builder_reset(&b)
	strings.write_string(&b, `["`)
	for _ in 0 ..< CALLS_STATUS_MAX_ID_BYTES + 1 { strings.write_byte(&b, 'a') }
	strings.write_string(&b, `"]`)
	req_expect_status_error(t, strings.to_string(b), .Invalid_Id)
	strings.builder_reset(&b)
	for _ in 0 ..< CALLS_STATUS_MAX_RESULT_BYTES + 1 { strings.write_byte(&b, ' ') }
	req_expect_status_error(t, strings.to_string(b), .Invalid_Size)
}

@(test)
test_requests_allocation_failure_sweep :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	for fail_at := 0; ; fail_at += 1 {
		state := Test_Alloc_State{backing = ta, fail_at = fail_at}
		params, err := decode_send_calls_params(REQ_VALID, test_alloc(&state))
		if err == .None {
			send_calls_params_destroy(&params, ta)
			test_track_clean(t, &track)
			break
		}
		testing.expect_value(t, err, Error.Alloc_Failed)
		_, has_id := params.id.?
		testing.expect(t, !has_id && len(params.calls) == 0 && len(params.capabilities) == 0)
		test_track_clean(t, &track)
	}
	for fail_at := 0; ; fail_at += 1 {
		state := Test_Alloc_State{backing = ta, fail_at = fail_at}
		raw := `["` + REQ_ADDR_A + `",["0x1","0x2"]]`
		params, err := decode_get_capabilities_params(raw, test_alloc(&state))
		if err == .None {
			get_capabilities_params_destroy(&params, ta)
			test_track_clean(t, &track)
			break
		}
		testing.expect_value(t, err, Error.Alloc_Failed)
		testing.expect(t, types.address_is_zero(params.address) && len(params.chain_ids) == 0)
		test_track_clean(t, &track)
	}
	for fail_at := 0; ; fail_at += 1 {
		state := Test_Alloc_State{backing = ta, fail_at = fail_at}
		params, err := decode_calls_status_params(`["bundle-1"]`, test_alloc(&state))
		if err == .None {
			calls_status_params_destroy(&params, ta)
			test_track_clean(t, &track)
			break
		}
		testing.expect_value(t, err, Error.Alloc_Failed)
		testing.expect_value(t, len(params.id), 0)
		test_track_clean(t, &track)
	}
}
