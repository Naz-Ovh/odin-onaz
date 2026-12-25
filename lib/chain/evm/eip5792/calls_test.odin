package eip5792

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
CALLS_ADDR_A :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
@(private)
CALLS_ADDR_B :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"

@(private)
Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Test_Alloc_State)(allocator_data)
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

@(private, require_results)
test_alloc :: proc(st: ^Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = test_alloc_proc, data = st}
}

@(private)
test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
calls_addr :: proc(hex: string) -> types.Address {
	a, err := types.address_from_hex(hex)
	if err != types.Error.None {
		panic("bad test address")
	}
	return a
}

@(private)
CALLS_TEST_CAPS: [1]Capability
@(private)
CALLS_TEST_CALLS: [1]Call

@(private, require_results)
calls_base_params :: proc() -> Send_Calls_Params {
	CALLS_TEST_CAPS[0] = Capability{name = "paymasterService", optional = true}
	CALLS_TEST_CALLS[0] = Call{
		to = calls_addr(CALLS_ADDR_B),
		capabilities = CALLS_TEST_CAPS[:],
	}
	return Send_Calls_Params{
		from = calls_addr(CALLS_ADDR_A),
		chain_id = 1,
		atomic_required = true,
		calls = CALLS_TEST_CALLS[:],
	}
}

@(private)
calls_expect_encode_error :: proc(
	t: ^testing.T,
	params: Send_Calls_Params,
	want: Error,
) {
	state := Test_Alloc_State{backing = context.allocator, fail_at = 0}
	out, err := wallet_send_calls_params_json(params, test_alloc(&state))
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, err, want)
	testing.expect_value(t, state.alloc_count, 0)
}

@(private)
calls_expect_encode_error_working :: proc(t: ^testing.T, params: Send_Calls_Params, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	out, err := wallet_send_calls_params_json(params, ta)
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, err, want)
	test_track_clean(t, &track)
}

@(test)
test_send_calls_request_vectors_and_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	addr_a := calls_addr(CALLS_ADDR_A)
	addr_b := calls_addr(CALLS_ADDR_B)
	value := types.u256_from_u64(0x9184e72a)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	top_caps := []Capability{{name = "sponsor", optional = false}}
	call_caps := []Capability{{name = "paymasterService", optional = true}}
	params := Send_Calls_Params{
		id = "bundle-1",
		from = addr_a,
		chain_id = 0x2105,
		atomic_required = true,
		calls = []Call{
			{to = addr_b, data = data, value = value, capabilities = call_caps},
			{value = types.U256{}},
		},
		capabilities = top_caps,
	}
	got, err := wallet_send_calls_params_json(params, ta)
	testing.expect_value(t, err, Error.None)
	want := `[{"version":"2.0.0","id":"bundle-1","from":"` + CALLS_ADDR_A +
		`","chainId":"0x2105","atomicRequired":true,"calls":[{"to":"` + CALLS_ADDR_B +
		`","data":"0xdeadbeef","value":"0x9184e72a","capabilities":{"paymasterService":{"optional":true}}},{"value":"0x0"}],"capabilities":{"sponsor":{}}}]`
	testing.expect_value(t, got, want)
	delete(got, ta)

	simple := Send_Calls_Params{
		from = addr_a,
		chain_id = max(u64),
		calls = []Call{{to = addr_a}},
	}
	got2, err2 := wallet_send_calls_params_json(simple, ta)
	testing.expect_value(t, err2, Error.None)
	want2 := `[{"version":"2.0.0","from":"` + CALLS_ADDR_A +
		`","chainId":"0xffffffffffffffff","atomicRequired":false,"calls":[{"to":"` + CALLS_ADDR_A + `"}]}]`
	testing.expect_value(t, got2, want2)
	delete(got2, ta)
	test_track_clean(t, &track)

	oom_state := Test_Alloc_State{backing = ta, fail_at = 0}
	out, oerr := wallet_send_calls_params_json(params, test_alloc(&oom_state))
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, oerr, Error.Alloc_Failed)
	test_track_clean(t, &track)
}

@(test)
test_send_calls_validation_bounds :: proc(t: ^testing.T) {
	base := calls_base_params()
	calls_expect_encode_error(t, Send_Calls_Params{}, .Invalid_Request)
	zero_from := base
	zero_from.from = types.Address{}
	calls_expect_encode_error(t, zero_from, .Invalid_Address)
	bad := base
	bad.chain_id = 0
	calls_expect_encode_error(t, bad, .Invalid_Request)
	bad = base
	bad.calls = nil
	calls_expect_encode_error(t, bad, .Invalid_Request)
	bad = base
	bad.id = ""
	calls_expect_encode_error(t, bad, .Invalid_Id)
	bad = base
	bad.capabilities = []Capability{
		{name = "paymasterService"},
		{name = "paymasterService", optional = true},
	}
	calls_expect_encode_error(t, bad, .Invalid_Request)

	long_id_buf: [SEND_CALLS_MAX_ID_BYTES + 1]u8
	for i in 0 ..< len(long_id_buf) {
		long_id_buf[i] = 'a'
	}
	bad = base
	bad.id = string(long_id_buf[:])
	calls_expect_encode_error(t, bad, .Invalid_Id)

	many, merr := make([]Call, SEND_CALLS_MAX_CALLS + 1, context.allocator)
	testing.expect(t, merr == nil)
	if merr == nil {
		bad = base
		bad.calls = many
		calls_expect_encode_error(t, bad, .Bundle_Too_Large)
		delete(many, context.allocator)
	}
}

@(test)
test_send_calls_policy_and_error_codes :: proc(t: ^testing.T) {
	params := calls_base_params()
	params.capabilities = []Capability{{name = "paymasterService"}}
	addr := calls_addr(CALLS_ADDR_A)
	other := addr
	other[0] = other[0] ~ 1
	policy := Wallet_Policy{
		chain_supported = true,
		atomic = .Supported,
		supported_capabilities = []string{"paymasterService"},
	}
	testing.expect_value(t, validate_send_calls_policy(params, policy), Error.None)
	unknown := policy
	unknown.chain_supported = false
	testing.expect_value(t, validate_send_calls_policy(params, unknown), Error.Unsupported_Chain)
	absent := policy
	absent.atomic = .Absent
	testing.expect_value(t, validate_send_calls_policy(params, absent), Error.Atomicity_Unsupported)
	params.atomic_required = false
	testing.expect_value(t, validate_send_calls_policy(params, absent), Error.Atomicity_Unsupported)
	unsupported := policy
	unsupported.atomic = .Unsupported
	testing.expect_value(t, validate_send_calls_policy(params, unsupported), Error.None)
	ready := policy
	ready.atomic = .Ready
	params.atomic_required = true
	testing.expect_value(t, validate_send_calls_policy(params, ready), Error.Atomic_Upgrade_Rejected)
	ready.atomic_upgrade_approved = true
	testing.expect_value(t, validate_send_calls_policy(params, ready), Error.None)
	no_cap := policy
	no_cap.supported_capabilities = nil
	testing.expect_value(t, validate_send_calls_policy(params, no_cap), Error.Unsupported_Capability)
	params.capabilities[0].optional = true
	testing.expect_value(t, validate_send_calls_policy(params, no_cap), Error.None)
	params.capabilities = nil
	params.calls = []Call{{to = addr, capabilities = []Capability{{name = "callCap"}}}}
	testing.expect_value(t, validate_send_calls_policy(params, no_cap), Error.Unsupported_Capability)

	testing.expect_value(t, rpc_error_code(.None), 0)
	testing.expect_value(t, rpc_error_code(.Unauthorized), 4100)
	testing.expect_value(t, rpc_error_code(.User_Rejected), 4001)
	testing.expect_value(t, rpc_error_code(.Unsupported_Capability), 5700)
	testing.expect_value(t, rpc_error_code(.Unsupported_Chain), 5710)
	testing.expect_value(t, rpc_error_code(.Duplicate_Id), 5720)
	testing.expect_value(t, rpc_error_code(.Unknown_Bundle_Id), 5730)
	testing.expect_value(t, rpc_error_code(.Bundle_Too_Large), 5740)
	testing.expect_value(t, rpc_error_code(.Atomic_Upgrade_Rejected), 5750)
	testing.expect_value(t, rpc_error_code(.Atomicity_Unsupported), 5760)
}

@(private)
calls_expect_result_error :: proc(t: ^testing.T, raw: string, want: Error) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	result, err := wallet_send_calls_result(raw, ta)
	testing.expect_value(t, err, want)
	testing.expect_value(t, len(result.id), 0)
	_, has_caps := result.capabilities.?
	testing.expect(t, !has_caps)
	test_track_clean(t, &track)
}

@(test)
test_send_calls_result_decode_and_errors :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	raw_src := `{"id":"0xabc","capabilities":{"paymasterService":{"url":"https://x","optional":true}}}`
	raw_buf, aerr := make([]u8, len(raw_src), context.allocator)
	testing.expect(t, aerr == nil)
	copy(raw_buf, transmute([]u8)string(raw_src))
	result, err := wallet_send_calls_result(string(raw_buf), ta)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(raw_buf) {
		raw_buf[i] = 'x'
	}
	delete(raw_buf, context.allocator)
	if err == Error.None {
		testing.expect_value(t, result.id, "0xabc")
		caps, has := result.capabilities.?
		testing.expect(t, has)
		testing.expect_value(
			t,
			string(caps),
			`{"paymasterService":{"url":"https://x","optional":true}}`,
		)
		send_calls_result_destroy(&result, ta)
		send_calls_result_destroy(&result, ta)
		send_calls_result_destroy(nil)
	}
	test_track_clean(t, &track)

	calls_expect_result_error(t, "", .Invalid_Size)
	calls_expect_result_error(t, "{}", .Missing_Field)
	calls_expect_result_error(t, "[]", .Wrong_Type)
	calls_expect_result_error(t, `{"id":""}`, .Invalid_Id)
	calls_expect_result_error(t, `{"id":123}`, .Wrong_Type)
	calls_expect_result_error(t, `{"id":"x","capabilities":[]}`, .Wrong_Type)
	calls_expect_result_error(t, `{"id":"x","capabilities":null}`, .Wrong_Type)
	calls_expect_result_error(t, `{"id":"a","id":"b"}`, .Duplicate_Field)
	calls_expect_result_error(
		t, `{"id":"x","capabilities":{"a":1,"a":2}}`, .Duplicate_Field,
	)
	calls_expect_result_error(t, `{"id":"x"`, .Invalid_Json)

	long_buf: [SEND_CALLS_MAX_ID_BYTES + 10]u8
	prefix := `{"id":"`
	suffix := `"}`
	for i in 0 ..< len(prefix) {
		long_buf[i] = prefix[i]
	}
	for i in len(prefix) ..< len(prefix) + SEND_CALLS_MAX_ID_BYTES + 1 {
		long_buf[i] = 'a'
	}
	for i in 0 ..< len(suffix) {
		long_buf[len(prefix) + SEND_CALLS_MAX_ID_BYTES + 1 + i] = suffix[i]
	}
	raw_long := string(long_buf[:len(prefix) + SEND_CALLS_MAX_ID_BYTES + 1 + len(suffix)])
	calls_expect_result_error(t, raw_long, .Invalid_Id)

	deep, derr := make([]u8, SEND_CALLS_MAX_JSON_DEPTH + 6, context.allocator)
	testing.expect(t, derr == nil)
	if derr == nil {
		for i in 0 ..< len(deep) {
			deep[i] = '['
		}
		calls_expect_result_error(t, string(deep), .Invalid_Json)
		delete(deep, context.allocator)
	}
	big, berr := make([]u8, SEND_CALLS_MAX_RESULT_BYTES + 1, context.allocator)
	testing.expect(t, berr == nil)
	if berr == nil {
		for i in 0 ..< len(big) {
			big[i] = ' '
		}
		calls_expect_result_error(t, string(big), .Invalid_Size)
		delete(big, context.allocator)
	}
}

@(test)
test_batch_registry_bindings_and_bounds :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	reg: Batch_Registry
	testing.expect_value(t, batch_registry_init(&reg, 2, ta), Error.None)
	addr_a := calls_addr(CALLS_ADDR_A)
	addr_b := calls_addr(CALLS_ADDR_B)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", addr_a, 1, "id-a", ta), Error.None,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", addr_a, 2, "id-a", ta),
		Error.Duplicate_Id,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", addr_b, 7, "id-a", ta),
		Error.Duplicate_Id,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", addr_b, 7, "id-b", ta), Error.None,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://c", addr_a, 1, "id-c", ta),
		Error.Bundle_Too_Large,
	)
	entry, lerr := batch_registry_lookup(&reg, "https://a", addr_a, 1, "id-a")
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, entry.origin, "https://a")
	testing.expect_value(t, entry.id, "id-a")
	testing.expect(t, entry.from == addr_a && entry.chain_id == 1)
	entry, lerr = batch_registry_lookup(&reg, "https://a", addr_b, 7, "id-b")
	testing.expect_value(t, lerr, Error.None)
	testing.expect(t, entry.from == addr_b && entry.chain_id == 7)
	_, lerr = batch_registry_lookup(&reg, "https://b", addr_a, 1, "id-a")
	testing.expect_value(t, lerr, Error.Unknown_Bundle_Id)
	other := addr_a
	other[19] = other[19] ~ 1
	_, lerr = batch_registry_lookup(&reg, "https://a", other, 1, "id-a")
	testing.expect_value(t, lerr, Error.Unknown_Bundle_Id)
	_, lerr = batch_registry_lookup(&reg, "https://a", addr_a, 2, "id-a")
	testing.expect_value(t, lerr, Error.Unknown_Bundle_Id)
	_, lerr = batch_registry_lookup(&reg, "https://a", addr_a, 1, "other")
	testing.expect_value(t, lerr, Error.Unknown_Bundle_Id)
	testing.expect_value(
		t, batch_registry_register(&reg, "", addr_a, 1, "x", ta), Error.Invalid_Origin,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", addr_a, 1, "", ta), Error.Invalid_Id,
	)
	testing.expect_value(
		t, batch_registry_register(&reg, "https://a", types.Address{}, 1, "x", ta),
		Error.Invalid_Request,
	)
	batch_registry_destroy(&reg, ta)
	batch_registry_destroy(&reg, ta)
	batch_registry_destroy(nil)
	test_track_clean(t, &track)

	empty_reg: Batch_Registry
	state0 := Test_Alloc_State{backing = ta, fail_at = 0}
	testing.expect_value(t, batch_registry_init(&empty_reg, 1, test_alloc(&state0)), Error.Alloc_Failed)
	testing.expect_value(t, len(empty_reg.entries), 0)
	test_track_clean(t, &track)
}

@(test)
test_batch_registry_oom_cleanup :: proc(t: ^testing.T) {
	for fail_at in 1 ..< 3 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		state := Test_Alloc_State{backing = ta, fail_at = fail_at}
		alloc := test_alloc(&state)
		reg: Batch_Registry
		testing.expect_value(t, batch_registry_init(&reg, 2, alloc), Error.None)
		err := batch_registry_register(
			&reg, "https://a", calls_addr(CALLS_ADDR_A), 1, "id-a", alloc,
		)
		testing.expect_value(t, err, Error.Alloc_Failed)
		testing.expect_value(t, reg.length, 0)
		batch_registry_destroy(&reg, alloc)
		test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
}

@(test)
test_send_calls_optional_from_and_payload_metadata :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	addr_a := calls_addr(CALLS_ADDR_A)
	addr_b := calls_addr(CALLS_ADDR_B)
	params := Send_Calls_Params{
		chain_id = 1,
		calls = []Call{{to = addr_b}},
		capabilities = []Capability{{
			name = "paymasterService",
			payload_json = ` {"url":"https://pm.example","token":"0xab"} `,
			optional = true,
		}},
	}
	got, err := wallet_send_calls_params_json(params, ta)
	testing.expect_value(t, err, Error.None)
	want := `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{"to":"` +
		CALLS_ADDR_B + `"}],"capabilities":{"paymasterService":{"url":"https://pm.example","token":"0xab","optional":true}}}]`
	testing.expect_value(t, got, want)
	delete(got, ta)

	no_opt := params
	no_opt.capabilities = []Capability{{
		name = "paymasterService",
		payload_json = `{"url":"u"}`,
	}}
	got2, err2 := wallet_send_calls_params_json(no_opt, ta)
	testing.expect_value(t, err2, Error.None)
	testing.expect(
		t,
		string(got2) == `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{"to":"` +
			CALLS_ADDR_B + `"}],"capabilities":{"paymasterService":{"url":"u"}}}]`,
	)
	delete(got2, ta)

	empty_payload := params
	empty_payload.capabilities = []Capability{{
		name = "paymasterService",
		payload_json = ` { } `,
		optional = true,
	}}
	got3, err3 := wallet_send_calls_params_json(empty_payload, ta)
	testing.expect_value(t, err3, Error.None)
	testing.expect(
		t,
		string(got3) == `[{"version":"2.0.0","chainId":"0x1","atomicRequired":false,"calls":[{"to":"` +
			CALLS_ADDR_B + `"}],"capabilities":{"paymasterService":{"optional":true}}}]`,
	)
	delete(got3, ta)
	test_track_clean(t, &track)

	cases := [?]struct{raw: string, err: Error}{
		{`[]`, .Wrong_Type},
		{`{"a":1`, .Invalid_Json},
		{`{"a":1,"a":2}`, .Duplicate_Field},
		{`{"optional":true}`, .Invalid_Request},
		{`{"a":}`, .Invalid_Json},
	}
	for tc in cases {
		bad := params
		bad.capabilities = []Capability{{
			name = "paymasterService",
			payload_json = tc.raw,
		}}
		calls_expect_encode_error_working(t, bad, tc.err)
	}
	long := make([]u8, SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES + 1, context.allocator)
	testing.expect(t, long != nil)
	if long != nil {
		for i in 0 ..< len(long) { long[i] = ' ' }
		bad := params
		bad.capabilities = []Capability{{
			name = "paymasterService",
			payload_json = string(long),
		}}
		calls_expect_encode_error(t, bad, .Invalid_Size)
		delete(long, context.allocator)
	}
	_ = addr_a
	test_track_clean(t, &track)
}
