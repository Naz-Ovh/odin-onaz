package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
WC_Test_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
wc_test_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^WC_Test_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := state.alloc_count
		state.alloc_count += 1
		if state.fail_at >= 0 && idx >= state.fail_at {
			return nil, .Out_Of_Memory
		}
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(
			state.backing.data, mode, size, alignment, old_memory, old_size, location,
		)
	}
	return nil, .Mode_Not_Implemented
}

@(private, require_results)
wc_test_allocator :: proc(state: ^WC_Test_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = wc_test_alloc_proc, data = state}
}

@(private)
wc_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
wc_test_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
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

@(private, require_results)
wc_test_find_chain :: proc(
	result: ^Wallet_Capabilities_Result,
	chain_id: u64,
) -> (^Wallet_Chain_Capabilities, bool) {
	for &chain in result.chains {
		if chain.chain_id == chain_id {
			return &chain, true
		}
	}
	return nil, false
}

@(private)
wc_test_expect_names :: proc(t: ^testing.T, got: []string, want: []string) {
	testing.expect_value(t, len(got), len(want))
	if len(got) != len(want) {
		return
	}
	for i in 0 ..< len(got) {
		testing.expect_value(t, got[i], want[i])
	}
}

@(private)
wc_test_expect_bad :: proc(t: ^testing.T, raw: string) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	result, err := wallet_get_capabilities_result(raw, alloc)
	testing.expect(t, err != nil)
	wc_test_expect_client_error(t, err, .Invalid_Params)
	testing.expect(t, len(result.chains) == 0 && result.global.unknown == nil)
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_request_vectors_validation_and_oom :: proc(t: ^testing.T) {
	address, aerr := types.address_from_hex("0xd46e8dd67c5d32be8058bb8eb970870f07244567")
	testing.expect_value(t, aerr, types.Error.None)
	chain_ids := [2]u64{0x2105, 0x14A34}
	req := Wallet_Capabilities_Request{address = address, chain_ids = chain_ids[:]}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	params, perr := wallet_get_capabilities_params_json(req, ta)
	testing.expect(t, perr == nil)
	testing.expect_value(
		t,
		params,
		`["0xd46e8dd67c5d32be8058bb8eb970870f07244567",["0x2105","0x14a34"]]`,
	)
	testing.expect_value(t, track.total_allocation_count, i64(1))
	delete(params, ta)
	wc_test_track_clean(t, &track)

	max_chain := [1]u64{max(u64)}
	max_params, max_err := wallet_get_capabilities_params_json(
		Wallet_Capabilities_Request{address = address, chain_ids = max_chain[:]}, ta,
	)
	testing.expect(t, max_err == nil)
	testing.expect_value(
		t,
		max_params,
		`["0xd46e8dd67c5d32be8058bb8eb970870f07244567",["0xffffffffffffffff"]]`,
	)
	delete(max_params, ta)
	wc_test_track_clean(t, &track)

	oom_state := WC_Test_Alloc_State{backing = ta, fail_at = 0}
	oom_params, oom_err := wallet_get_capabilities_params_json(req, wc_test_allocator(&oom_state))
	testing.expect_value(t, len(oom_params), 0)
	wc_test_expect_client_error(t, oom_err, .Alloc_Failed)
	wc_test_track_clean(t, &track)

	// Validation rejects omissions, zero values and duplicate filters before
	// allocating any output.
	state := WC_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := wc_test_allocator(&state)
	zero_addr: types.Address
	bad_requests := [?]Wallet_Capabilities_Request{
		{address = zero_addr, chain_ids = chain_ids[:]},
		{address = address},
		{address = address, chain_ids = []u64{}},
		{address = address, chain_ids = []u64{0}},
		{address = address, chain_ids = []u64{1, 1}},
		{address = address, chain_ids = []u64{2, 1, 2}},
	}
	for bad in bad_requests {
		got, err := wallet_get_capabilities_params_json(bad, alloc)
		testing.expect_value(t, len(got), 0)
		wc_test_expect_client_error(t, err, .Invalid_Params)
	}
	testing.expect_value(t, state.alloc_count, 0)
}

@(test)
test_wallet_capabilities_official_vector_global_and_accessors :: proc(t: ^testing.T) {
	OFFICIAL_RESULT :: `{"0x0":{"flow-control":{"supported":true}},"0x2105":{"paymasterService":{"supported":true},"sessionKeys":{"supported":true}},"0x14A34":{"auxiliaryFunds":{"supported":true}}}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	result, err := wallet_get_capabilities_result(OFFICIAL_RESULT, ta)
	testing.expect(t, err == nil)
	if err != nil {
		return
	}
	testing.expect_value(t, result.global.atomic, Wallet_Capability_Atomic.Absent)
	wc_test_expect_names(t, result.global.unknown, []string{"flow-control"})
	testing.expect_value(t, len(result.chains), 2)
	if len(result.chains) != 2 {
		wallet_capabilities_result_destroy(&result, ta)
		return
	}
	testing.expect_value(t, result.chains[0].chain_id, u64(0x2105))
	testing.expect_value(t, result.chains[1].chain_id, u64(0x14A34))
	wc_test_expect_names(
		t, result.chains[0].capabilities.unknown, []string{"paymasterService", "sessionKeys"},
	)
	wc_test_expect_names(t, result.chains[1].capabilities.unknown, []string{"auxiliaryFunds"})
	for chain in result.chains {
		testing.expect_value(t, chain.capabilities.atomic, Wallet_Capability_Atomic.Absent)
		testing.expect(t, wallet_capabilities_has(&result, chain.chain_id, "flow-control"))
		testing.expect(t, !wallet_capabilities_has(&result, chain.chain_id, "missing"))
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&result, chain.chain_id),
			Wallet_Capability_Atomic.Absent,
		)
	}
	testing.expect(t, wallet_capabilities_has(&result, 0x2105, "paymasterService"))
	testing.expect(t, !wallet_capabilities_has(&result, 0x14A34, "paymasterService"))
	testing.expect(t, wallet_capabilities_has(&result, 0, "flow-control"))
	testing.expect(t, !wallet_capabilities_has(&result, 0, "paymasterService"))
	wallet_capabilities_result_destroy(&result, ta)
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_atomic_states_global_and_unknown_values :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	atomic_raw := `{"0x2105":{"atomic":{"status":"supported"}},"0x14A34":{"atomic":{"status":"unsupported"}}}`
	atomic, aerr := wallet_get_capabilities_result(atomic_raw, ta)
	testing.expect(t, aerr == nil)
	if aerr == nil {
		chain_a, aok := wc_test_find_chain(&atomic, 0x2105)
		chain_b, bok := wc_test_find_chain(&atomic, 0x14A34)
		testing.expect(t, aok && bok)
		if aok && bok {
			testing.expect_value(t, chain_a.capabilities.atomic, Wallet_Capability_Atomic.Supported)
			testing.expect_value(t, chain_b.capabilities.atomic, Wallet_Capability_Atomic.Unsupported)
		}
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&atomic, 0x2105),
			Wallet_Capability_Atomic.Supported,
		)
		testing.expect(t, wallet_capabilities_has(&atomic, 0x2105, "atomic"))
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&atomic, 0x14A34),
			Wallet_Capability_Atomic.Unsupported,
		)
		testing.expect(t, !wallet_capabilities_has(&atomic, 0x14A34, "atomic"))
		testing.expect(t, !wallet_capabilities_has(&atomic, 0x1, "atomic"))
		wallet_capabilities_result_destroy(&atomic, ta)
	}

	ready, rerr := wallet_get_capabilities_result(`{"0x1":{"atomic":{"status":"ready"}}}`, ta)
	testing.expect(t, rerr == nil)
	if rerr == nil {
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&ready, 1), Wallet_Capability_Atomic.Ready,
		)
		wallet_capabilities_result_destroy(&ready, ta)
	}
	absent, abserr := wallet_get_capabilities_result(`{"0x1":{}}`, ta)
	testing.expect(t, abserr == nil)
	if abserr == nil {
		testing.expect_value(t, absent.chains[0].capabilities.atomic, Wallet_Capability_Atomic.Absent)
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&absent, 1), Wallet_Capability_Atomic.Absent,
		)
		testing.expect(t, !wallet_capabilities_has(&absent, 1, "atomic"))
		wallet_capabilities_result_destroy(&absent, ta)
	}
	global_atomic, gerr := wallet_get_capabilities_result(
		`{"0x0":{"atomic":{"status":"supported"}},"0x1":{}}`, ta,
	)
	testing.expect(t, gerr == nil)
	if gerr == nil {
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&global_atomic, 1),
			Wallet_Capability_Atomic.Supported,
		)
		testing.expect_value(
			t, wallet_capabilities_atomic_for_chain(&global_atomic, 2),
			Wallet_Capability_Atomic.Supported,
		)
		wallet_capabilities_result_destroy(&global_atomic, ta)
	}
	unknown_values, uerr := wallet_get_capabilities_result(
		`{"0x1":{"future":null,"complex":{"nested":[1,true,"x"]},"atomic":{"status":"ready"}}}`, ta,
	)
	testing.expect(t, uerr == nil)
	if uerr == nil {
		wc_test_expect_names(
			t, unknown_values.chains[0].capabilities.unknown, []string{"complex", "future"},
		)
		testing.expect(t, wallet_capabilities_has(&unknown_values, 1, "future"))
		testing.expect_value(
			t, unknown_values.chains[0].capabilities.atomic, Wallet_Capability_Atomic.Ready,
		)
		wallet_capabilities_result_destroy(&unknown_values, ta)
	}
	empty_result, eerr := wallet_get_capabilities_result(`{}`, ta)
	testing.expect(t, eerr == nil && len(empty_result.chains) == 0)
	wallet_capabilities_result_destroy(&empty_result, ta)
	wallet_capabilities_result_destroy(nil)
	zero_result: Wallet_Capabilities_Result
	wallet_capabilities_result_destroy(&zero_result, ta)
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_global_repetition_policy :: proc(t: ^testing.T) {
	IDENTICAL :: `{"0x0":{"paymasterService":{"url":"https://x","optional":true},"atomic":{"status":"ready"}},"0x1":{"paymasterService":{"optional":true,"url":"https://x"},"atomic":{"status":"ready"}}}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	identical, ierr := wallet_get_capabilities_result(IDENTICAL, ta)
	testing.expect(t, ierr == nil)
	if ierr != nil {
		return
	}
	wc_test_expect_names(t, identical.global.unknown, []string{"paymasterService"})
	wc_test_expect_names(t, identical.chains[0].capabilities.unknown, []string{"paymasterService"})
	testing.expect_value(t, identical.global.atomic, Wallet_Capability_Atomic.Ready)
	testing.expect_value(t, identical.chains[0].capabilities.atomic, Wallet_Capability_Atomic.Ready)
	testing.expect(t, wallet_capabilities_has(&identical, 1, "paymasterService"))
	wallet_capabilities_result_destroy(&identical, ta)
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_escaped_keys :: proc(t: ^testing.T) {
	ESCAPED :: `{"\u0030x1":{"pay\u006dasterService":{"supported":true},"atom\u0069c":{"status":"supported"},"future\"{{[[":true}}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	escaped, eerr := wallet_get_capabilities_result(ESCAPED, ta)
	testing.expect(t, eerr == nil)
	if eerr == nil {
		testing.expect_value(t, len(escaped.chains), 1)
		if len(escaped.chains) == 1 {
			testing.expect_value(t, escaped.chains[0].chain_id, u64(1))
			testing.expect_value(t, escaped.chains[0].capabilities.atomic, Wallet_Capability_Atomic.Supported)
			wc_test_expect_names(
				t, escaped.chains[0].capabilities.unknown,
				[]string{"future\"{{[[", "paymasterService"},
			)
		}
		wallet_capabilities_result_destroy(&escaped, ta)
	}
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_bounds_raw_size_and_depth :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	// Raw-size boundary: exactly max accepted; one byte over rejected pre-DOM.
	prefix := `{"0x1":{}}`
	padded := make([]u8, WALLET_CAPABILITIES_MAX_RESULT_BYTES, context.allocator)
	defer delete(padded, context.allocator)
	for &b in padded {
		b = ' '
	}
	copy(padded, transmute([]u8)prefix)
	ok_result, ok_err := wallet_get_capabilities_result(string(padded), ta)
	testing.expect(t, ok_err == nil)
	wallet_capabilities_result_destroy(&ok_result, ta)
	wc_test_track_clean(t, &track)
	over := make([]u8, WALLET_CAPABILITIES_MAX_RESULT_BYTES + 1, context.allocator)
	defer delete(over, context.allocator)
	for &b in over {
		b = ' '
	}
	copy(over, transmute([]u8)prefix)
	state := WC_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	_, over_err := wallet_get_capabilities_result(string(over), wc_test_allocator(&state))
	wc_test_expect_client_error(t, over_err, .Invalid_Params)
	testing.expect_value(t, state.alloc_count, 0)

	// Nesting boundary measured before the JSON DOM parser runs.
	build_depth :: proc(buf: ^strings.Builder, arrays: int) {
		strings.write_string(buf, `{"0x1":{"future":`)
		for _ in 0 ..< arrays {
			strings.write_byte(buf, '[')
		}
		strings.write_byte(buf, '0')
		for _ in 0 ..< arrays {
			strings.write_byte(buf, ']')
		}
		strings.write_string(buf, `}}`)
	}
	allowed_b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&allowed_b)
	build_depth(&allowed_b, WALLET_CAPABILITIES_MAX_JSON_DEPTH - 2)
	allowed_raw := strings.to_string(allowed_b)
	depth_ok, depth_err := wallet_get_capabilities_result(allowed_raw, ta)
	testing.expect(t, depth_err == nil)
	wallet_capabilities_result_destroy(&depth_ok, ta)
	wc_test_track_clean(t, &track)
	too_deep_b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&too_deep_b)
	build_depth(&too_deep_b, WALLET_CAPABILITIES_MAX_JSON_DEPTH - 1)
	state2 := WC_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	_, depth_bad := wallet_get_capabilities_result(
		strings.to_string(too_deep_b), wc_test_allocator(&state2),
	)
	wc_test_expect_client_error(t, depth_bad, .Invalid_Params)
	testing.expect_value(t, state2.alloc_count, 0)
}

@(test)
test_wallet_capabilities_bounds_chains_and_capabilities :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	chain_b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&chain_b)
	strings.write_byte(&chain_b, '{')
	for i in 1 ..= WALLET_CAPABILITIES_MAX_CHAINS {
		if i > 1 {
			strings.write_byte(&chain_b, ',')
		}
		strings.write_string(&chain_b, `"0x`)
		strings.write_uint(&chain_b, uint(i), 16)
		strings.write_string(&chain_b, `":{}`)
	}
	strings.write_byte(&chain_b, '}')
	chains_ok, chains_err := wallet_get_capabilities_result(strings.to_string(chain_b), ta)
	testing.expect(t, chains_err == nil && len(chains_ok.chains) == WALLET_CAPABILITIES_MAX_CHAINS)
	wallet_capabilities_result_destroy(&chains_ok, ta)
	// Rebuild with one more chain.
	strings.builder_reset(&chain_b)
	strings.write_byte(&chain_b, '{')
	for i in 1 ..= WALLET_CAPABILITIES_MAX_CHAINS + 1 {
		if i > 1 {
			strings.write_byte(&chain_b, ',')
		}
		strings.write_string(&chain_b, `"0x`)
		strings.write_uint(&chain_b, uint(i), 16)
		strings.write_string(&chain_b, `":{}`)
	}
	strings.write_byte(&chain_b, '}')
	_, chains_bad := wallet_get_capabilities_result(strings.to_string(chain_b), ta)
	wc_test_expect_client_error(t, chains_bad, .Invalid_Params)
	wc_test_track_clean(t, &track)

	cap_b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&cap_b)
	build_caps :: proc(buf: ^strings.Builder, count: int) {
		strings.write_string(buf, `{"0x1":{`)
		for i in 0 ..< count {
			if i > 0 {
				strings.write_byte(buf, ',')
			}
			strings.write_string(buf, `"cap`)
			strings.write_uint(buf, uint(i), 10)
			strings.write_string(buf, `":true`)
		}
		strings.write_string(buf, `}}`)
	}
	build_caps(&cap_b, WALLET_CAPABILITIES_MAX_CAPABILITIES)
	caps_ok, caps_err := wallet_get_capabilities_result(strings.to_string(cap_b), ta)
	testing.expect(t, caps_err == nil &&
		len(caps_ok.chains[0].capabilities.unknown) == WALLET_CAPABILITIES_MAX_CAPABILITIES)
	wallet_capabilities_result_destroy(&caps_ok, ta)
	strings.builder_reset(&cap_b)
	build_caps(&cap_b, WALLET_CAPABILITIES_MAX_CAPABILITIES + 1)
	_, caps_bad := wallet_get_capabilities_result(strings.to_string(cap_b), ta)
	wc_test_expect_client_error(t, caps_bad, .Invalid_Params)
	wc_test_track_clean(t, &track)
}

@(test)
test_wallet_capabilities_request_filter_limit :: proc(t: ^testing.T) {
	address, aerr := types.address_from_hex("0xd46e8dd67c5d32be8058bb8eb970870f07244567")
	testing.expect_value(t, aerr, types.Error.None)
	max_filters := make([]u64, WALLET_CAPABILITIES_MAX_CHAIN_FILTERS, context.allocator)
	defer delete(max_filters, context.allocator)
	for i in 0 ..< len(max_filters) {
		max_filters[i] = u64(i + 1)
	}
	params, perr := wallet_get_capabilities_params_json(
		Wallet_Capabilities_Request{address = address, chain_ids = max_filters}, context.allocator,
	)
	testing.expect(t, perr == nil && len(params) > 0)
	delete(params, context.allocator)
	over := make([]u64, WALLET_CAPABILITIES_MAX_CHAIN_FILTERS + 1, context.allocator)
	defer delete(over, context.allocator)
	for i in 0 ..< len(over) {
		over[i] = u64(i + 1)
	}
	state := WC_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	got, err := wallet_get_capabilities_params_json(
		Wallet_Capabilities_Request{address = address, chain_ids = over}, wc_test_allocator(&state),
	)
	testing.expect_value(t, len(got), 0)
	wc_test_expect_client_error(t, err, .Invalid_Params)
	testing.expect_value(t, state.alloc_count, 0)
}

@(test)
test_wallet_capabilities_malformed_and_duplicate_ambiguity :: proc(t: ^testing.T) {
	cases := [?]string{
		`not json`,
		`{`,
		`[]`,
		`null`,
		`42`,
		`"x"`,
		`{"0x1":null}`,
		`{"0x1":[]}`,
		`{"0x1":"x"}`,
		`{"0x0":[]}`,
		`{"":{"future":{}}}`,
		`{"1":{}}`,
		`{"0x":{}}`,
		`{"0x00":{}}`,
		`{"0x01":{}}`,
		`{"0X1":{}}`,
		`{"0xG":{}}`,
		`{"0x10000000000000000":{}}`,
		`{"0x1":{},"0x1":{}}`,
		`{"0xA":{},"0xa":{}}`,
		`{"0x1":{"future":1,"future":2}}`,
		`{"0x1":{"atomic":{"status":"supported"},"atomic":{"status":"ready"}}}`,
		`{"0x1":{"atomic":{"status":"supported","status":"ready"}}}`,
		`{"0x1":{"atomic":{"status":"supported"},"extra":1,"extra":2}}`,
		`{"0x0":{"paymasterService":{"url":"a"}},"0x1":{"paymasterService":{"url":"b"}}}`,
		`{"0x0":{"future":[1,2]},"0x1":{"future":[1,3]}}`,
		`{"0x0":{"future":{"a":1}},"0x1":{"future":{"a":1,"b":2}}}`,
		`{"0x0":{"atomic":{"status":"supported"}},"0x1":{"atomic":{"status":"unsupported"}}}`,
		`{"0x1":{},"\u0030x1":{}}`,
		`{"0x1":{"future":1,"futur\u0065":2}}`,
		`{"0x1":{"atomic":{"status":"supported"},"\u0061tomic":{"status":"ready"}}}`,
		`{"0x1":{"atomic":null}}`,
		`{"0x1":{"atomic":[]}}`,
		`{"0x1":{"atomic":{}}}`,
		`{"0x1":{"atomic":{"status":null}}}`,
		`{"0x1":{"atomic":{"status":true}}}`,
		`{"0x1":{"atomic":{"status":"Supported"}}}`,
		`{"0x1":{"atomic":{"status":"maybe"}}}`,
		`{"0x1":{"atomic":{"status":"supported","extra":1}}}`,
		`{"0x1":{"atomic":{"extra":1}}}`,
		`{"0x1":{"":{}}}`,
		`{"0x1":{"future":{"a":1,"a":2}}}`,
	}
	for raw in cases {
		wc_test_expect_bad(t, raw)
	}
}

@(test)
test_wallet_capabilities_oom_cleanup :: proc(t: ^testing.T) {
	RAW :: `{"0x0":{"flow-control":{"supported":true}},"0x2105":{"atomic":{"status":"supported"},"pay\u006dasterService":{"supported":true}},"0x14A34":{"atomic":{"status":"ready"},"auxiliaryFunds":{"supported":true}}}`
	saw_failure := false
	saw_success := false
	for fail_at in 0 ..< 128 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		backing := mem.tracking_allocator(&track)
		state := WC_Test_Alloc_State{backing = backing, fail_at = fail_at}
		alloc := wc_test_allocator(&state)
		result, err := wallet_get_capabilities_result(RAW, alloc)
		if err != nil {
			saw_failure = true
			wc_test_expect_client_error(t, err, .Alloc_Failed)
			testing.expect_value(t, len(result.chains), 0)
		} else {
			saw_success = true
			wallet_capabilities_result_destroy(&result, alloc)
		}
		wc_test_track_clean(t, &track)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, saw_failure && saw_success)
}
