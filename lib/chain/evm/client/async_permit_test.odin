package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
AP_TEST_NONCES_WORD :: "000000000000000000000000000000000000000000000000000000000000002a"

@(private)
AP_TEST_DOMAIN_WORD :: "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"

@(private)
async_permit_test_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
async_permit_test_browser_parity :: proc(
	t: ^testing.T,
	req: Async_Read_Request,
	expected_bytes: int,
) {
	s1, e1 := rpc.async_session_init(4)
	testing.expect(t, e1 == nil)
	defer rpc.async_session_destroy(&s1)
	s2, e2 := rpc.async_session_init(4)
	testing.expect(t, e2 == nil)
	defer rpc.async_session_destroy(&s2)
	state1 := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	state2 := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	id1, bytes1, err1 := async_read_begin(&s1, req, make_counting_allocator(&state1))
	testing.expect(t, err1 == nil && id1 == 1 && len(bytes1) == expected_bytes)
	id2, bytes2, err2 := rpc.async_begin_builder(
		&s2, req.method, req.user, req.build, make_counting_allocator(&state2),
	)
	testing.expect(t, err2 == nil && id2 == id1)
	testing.expect_value(t, string(bytes1), string(bytes2))
	testing.expect_value(t, state1.alloc_count, state2.alloc_count)
	async_read_test_delete_bytes(bytes1)
	async_read_test_delete_bytes(bytes2)
}

@(test)
test_async_permit_requests_wire_parity_and_allocations :: proc(t: ^testing.T) {
	contract := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	blocks := [?]rpc.Block_Tag{
		rpc.Block_Tag_Name.Latest,
		rpc.Block_Tag_Name.Pending,
		rpc.Block_Tag(u64(0)),
		rpc.Block_Tag(u64(16)),
		rpc.Block_Tag(max(u64)),
		rpc.Block_Tag_Name.Safe,
	}
	calldata_buf: [ERC20_NONCES_CALLDATA_BYTES]u8
	calldata, cerr := erc20_nonces_calldata_buf(owner, calldata_buf[:])
	testing.expect(t, cerr == nil)
	domain_buf: [ERC20_DOMAIN_SEPARATOR_CALLDATA_BYTES]u8
	domain_data, derr := erc20_domain_separator_calldata_buf(domain_buf[:])
	testing.expect(t, derr == nil)

	s_ours, oerr := rpc.async_session_init(16)
	testing.expect(t, oerr == nil)
	defer rpc.async_session_destroy(&s_ours)
	s_ref, rerr := rpc.async_session_init(16)
	testing.expect(t, rerr == nil)
	defer rpc.async_session_destroy(&s_ref)
	s_browser, berr := rpc.async_session_init(16)
	testing.expect(t, berr == nil)
	defer rpc.async_session_destroy(&s_browser)

	for block in blocks {
		nq := Async_ERC20_Permit_Nonces_Query{
			contract = contract,
			owner    = owner,
			block    = block,
		}
		nreq := async_erc20_permit_nonces_request(&nq)
		call_nq := Async_Call_Query{to = contract, calldata = calldata, block = block}
		st_ours := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		st_ref := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		st_browser := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		id, body, begin_err := async_read_begin(&s_ours, nreq, make_counting_allocator(&st_ours))
		ref_id, ref_body, ref_err := async_read_begin(
			&s_ref, async_call_request(&call_nq), make_counting_allocator(&st_ref),
		)
		browser_id, browser_body, browser_err := rpc.async_begin_builder(
			&s_browser, nreq.method, nreq.user, nreq.build, make_counting_allocator(&st_browser),
		)
		testing.expect(t, begin_err == nil && ref_err == nil && browser_err == nil)
		testing.expect(t, id == ref_id && id == browser_id)
		testing.expect_value(t, string(body), string(ref_body))
		testing.expect_value(t, string(body), string(browser_body))
		testing.expect_value(t, st_ours.alloc_count, st_ref.alloc_count)
		testing.expect_value(t, st_ours.alloc_count, st_browser.alloc_count)
		async_read_test_delete_bytes(body)
		async_read_test_delete_bytes(ref_body)
		async_read_test_delete_bytes(browser_body)

		dq := Async_ERC20_Permit_Domain_Separator_Query{contract = contract, block = block}
		dreq := async_erc20_permit_domain_separator_request(&dq)
		call_dq := Async_Call_Query{to = contract, calldata = domain_data, block = block}
		st_dours := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		st_dref := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		st_dbrowser := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
		did, dbody, dbegin_err := async_read_begin(&s_ours, dreq, make_counting_allocator(&st_dours))
		dref_id, dref_body, dref_err := async_read_begin(
			&s_ref, async_call_request(&call_dq), make_counting_allocator(&st_dref),
		)
		dbrowser_id, dbrowser_body, dbrowser_err := rpc.async_begin_builder(
			&s_browser, dreq.method, dreq.user, dreq.build, make_counting_allocator(&st_dbrowser),
		)
		testing.expect(t, dbegin_err == nil && dref_err == nil && dbrowser_err == nil)
		testing.expect(t, did == dref_id && did == dbrowser_id)
		testing.expect_value(t, string(dbody), string(dref_body))
		testing.expect_value(t, string(dbody), string(dbrowser_body))
		testing.expect_value(t, st_dours.alloc_count, st_dref.alloc_count)
		testing.expect_value(t, st_dours.alloc_count, st_dbrowser.alloc_count)
		async_read_test_delete_bytes(dbody)
		async_read_test_delete_bytes(dref_body)
		async_read_test_delete_bytes(dbrowser_body)
	}
}

@(test)
test_async_permit_requests_exact_wire_and_invalid_fields :: proc(t: ^testing.T) {
	contract := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)

	// Exact wire vector for both reads: contract, calldata and block suffix.
	s_wire, werr := rpc.async_session_init(2)
	testing.expect(t, werr == nil)
	defer rpc.async_session_destroy(&s_wire)
	nq := Async_ERC20_Permit_Nonces_Query{
		contract = contract, owner = owner, block = rpc.Block_Tag_Name.Latest,
	}
	nid, nbody, nbegin := async_read_begin(&s_wire, async_erc20_permit_nonces_request(&nq))
	testing.expect(t, nbegin == nil && nid == 1)
	testing.expect_value(
		t,
		string(nbody),
		`{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX +
		`","data":"0x7ecebe00000000000000000000000000` + ANVIL0_HEX[2:] + `"},"latest"]}`,
	)
	async_read_test_delete_bytes(nbody)
	dq := Async_ERC20_Permit_Domain_Separator_Query{
		contract = contract, block = rpc.Block_Tag(u64(42)),
	}
	did, dbody, dbegin := async_read_begin(&s_wire, async_erc20_permit_domain_separator_request(&dq))
	testing.expect(t, dbegin == nil && did == 2)
	testing.expect_value(
		t,
		string(dbody),
		`{"jsonrpc":"2.0","id":2,"method":"eth_call","params":[{"to":"` + ANVIL1_HEX +
		`","data":"0x3644e515"},"0x2a"]}`,
	)
	async_read_test_delete_bytes(dbody)

	// Exact contract, owner and block are required; invalid descriptors fail
	// before touching the session.
	validation, verr := rpc.async_session_init(2)
	testing.expect(t, verr == nil)
	defer rpc.async_session_destroy(&validation)
	bad_nonces := [?]Async_ERC20_Permit_Nonces_Query{
		{},
		{contract = contract, owner = owner},
		{contract = {}, owner = owner, block = rpc.Block_Tag_Name.Latest},
		{contract = contract, owner = {}, block = rpc.Block_Tag_Name.Latest},
	}
	for &bad in bad_nonces {
		req := async_erc20_permit_nonces_request(&bad)
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
		bid, bbody, berr := async_read_begin(&validation, req)
		testing.expect(t, bid == 0 && len(bbody) == 0)
		testing.expect(t, is_client_error(berr, .Invalid_Params))
	}
	empty_nonces := async_erc20_permit_nonces_request(nil)
	testing.expect(t, empty_nonces.method == "" && empty_nonces.user == nil && empty_nonces.build == nil)
	bad_domains := [?]Async_ERC20_Permit_Domain_Separator_Query{
		{},
		{contract = contract},
		{contract = {}, block = rpc.Block_Tag_Name.Latest},
	}
	for &bad in bad_domains {
		req := async_erc20_permit_domain_separator_request(&bad)
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
		bid, bbody, berr := async_read_begin(&validation, req)
		testing.expect(t, bid == 0 && len(bbody) == 0)
		testing.expect(t, is_client_error(berr, .Invalid_Params))
	}
	empty_domain := async_erc20_permit_domain_separator_request(nil)
	testing.expect(t, empty_domain.method == "" && empty_domain.user == nil && empty_domain.build == nil)
	testing.expect_value(t, rpc.async_session_len(&validation), 0)
}


@(test)
test_async_permit_results_scalar_lengths_errors_and_allocations :: proc(t: ^testing.T) {
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := make_counting_allocator(&state)
	nonces_raw := `"0x` + AP_TEST_NONCES_WORD + `"`
	domain_raw := `"0x` + AP_TEST_DOMAIN_WORD + `"`

	nonces_value, nerr := async_erc20_permit_nonces_result(nonces_raw, alloc)
	testing.expect(t, nerr == nil)
	testing.expect(t, types.u256_eq(nonces_value, types.u256_from_u64(42)))
	domain_value, derr := async_erc20_permit_domain_separator_result(domain_raw, alloc)
	testing.expect(t, derr == nil)
	word: [32]u8
	for i in 0 ..< len(word) {
		word[i] = u8(i)
	}
	testing.expect_value(t, domain_value, types.Hash(word))
	testing.expect_value(t, state.alloc_count, 0)

	// Escaped JSON strings use the temporary fallback and free it.
	escaped_nonces := `"0x\u0030` + AP_TEST_NONCES_WORD[1:] + `"`
	escaped_value, eerr := async_erc20_permit_nonces_result(escaped_nonces, alloc)
	testing.expect(t, eerr == nil && types.u256_eq(escaped_value, types.u256_from_u64(42)))
	testing.expect(t, state.alloc_count > 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	escaped_domain := `"0x\u0030` + AP_TEST_DOMAIN_WORD[1:] + `"`
	got_domain, gderr := async_erc20_permit_domain_separator_result(escaped_domain, ta)
	testing.expect(t, gderr == nil && got_domain == types.Hash(word))
	async_permit_test_track_clean(t, &track)

	oom_state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 0}
	oom_alloc := make_counting_allocator(&oom_state)
	_, oom_err := async_erc20_permit_nonces_result(escaped_nonces, oom_alloc)
	testing.expect(t, is_decode_error(oom_err, .Allocation_Failed))

	// Exact one-word length: short, long, odd, empty and invalid hex fail.
	bad_cases := [?]struct {
		inner:    string,
		want:     types.Error,
	}{
		{"0x" + AP_TEST_NONCES_WORD[:62], .Invalid_Length},
		{"0x" + AP_TEST_NONCES_WORD + "00", .Invalid_Length},
		{"0x" + AP_TEST_NONCES_WORD[:63], .Invalid_Length},
		{"0x", .Invalid_Length},
		{"0x" + AP_TEST_NONCES_WORD[:63] + "g", .Invalid_Hex},
	}
	buf: [160]u8
	for c in bad_cases {
		raw, ok := quote_json_string(buf[:], c.inner)
		testing.expect(t, ok)
		_, e1 := async_erc20_permit_nonces_result(raw, alloc)
		testing.expect(t, is_types_error(e1, c.want))
		_, e2 := async_erc20_permit_domain_separator_result(raw, alloc)
		testing.expect(t, is_types_error(e2, c.want))
	}

	no_prefix, np_ok := quote_json_string(buf[:], AP_TEST_NONCES_WORD)
	testing.expect(t, np_ok)
	_, e3 := async_erc20_permit_nonces_result(no_prefix, alloc)
	testing.expect(t, is_decode_error(e3, .Invalid_Hex))
	_, e4 := async_erc20_permit_domain_separator_result(`null`, alloc)
	testing.expect(t, is_decode_error(e4, .Wrong_Type))
	_, e5 := async_erc20_permit_domain_separator_result(`42`, alloc)
	testing.expect(t, is_decode_error(e5, .Wrong_Type))
	_, e6 := async_erc20_permit_nonces_result(`"0x\q"`, alloc)
	testing.expect(t, is_decode_error(e6, .Invalid_Json))
}

@(test)
test_async_permit_stale_ids_and_request_allocations :: proc(t: ^testing.T) {
	contract := must_addr(ANVIL1_HEX)
	owner := must_addr(ANVIL0_HEX)
	nq := Async_ERC20_Permit_Nonces_Query{
		contract = contract, owner = owner, block = rpc.Block_Tag_Name.Latest,
	}
	dq := Async_ERC20_Permit_Domain_Separator_Query{
		contract = contract, block = rpc.Block_Tag(u64(9)),
	}

	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	nid, nbody, nbegin := async_read_begin(&s, async_erc20_permit_nonces_request(&nq))
	testing.expect(t, nbegin == nil && nid == 1)
	async_read_test_delete_bytes(nbody)
	nonces_response := `{"jsonrpc":"2.0","id":1,"result":"0x` + AP_TEST_NONCES_WORD + `"}`
	raw, cerr := async_read_complete(&s, nid, nonces_response)
	testing.expect(t, cerr == nil)
	value, vderr := async_erc20_permit_nonces_result(raw)
	testing.expect(t, vderr == nil && types.u256_eq(value, types.u256_from_u64(42)))
	async_read_test_delete_string(raw)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Duplicate completion is stale and allocates nothing.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	stale_raw, stale_err := async_read_complete(&s, nid, nonces_response, ta)
	testing.expect(t, len(stale_raw) == 0 && is_transport_error(stale_err, .Not_Found))
	async_permit_test_track_clean(t, &track)

	// Cancelled domain separator id is stale too.
	did, dbody, dbegin := async_read_begin(&s, async_erc20_permit_domain_separator_request(&dq))
	testing.expect(t, dbegin == nil && did == 2)
	async_read_test_delete_bytes(dbody)
	testing.expect(t, rpc.async_cancel(&s, did))
	domain_response := `{"jsonrpc":"2.0","id":1,"result":"0x` + AP_TEST_DOMAIN_WORD + `"}`
	cancelled_raw, cancelled_err := async_read_complete(&s, did, domain_response, ta)
	testing.expect(t, len(cancelled_raw) == 0 && is_transport_error(cancelled_err, .Not_Found))
	async_permit_test_track_clean(t, &track)

	// Browser descriptor and native begin have byte/allocation parity.
	async_permit_test_browser_parity(t, async_erc20_permit_nonces_request(&nq), 200)
	async_permit_test_browser_parity(t, async_erc20_permit_domain_separator_request(&dq), 133)

	// Repeated begins stay within one request allocation each.
	s_limit, lim_err := rpc.async_session_init(16, context.allocator)
	testing.expect(t, lim_err == nil)
	defer rpc.async_session_destroy(&s_limit)
	mem.tracking_allocator_reset(&track)
	iters := 100
	sink := 0
	nreq := async_erc20_permit_nonces_request(&nq)
	for _ in 0 ..< iters {
		s_limit.next_id = 1
		id, body, err := async_read_begin(&s_limit, nreq, ta)
		testing.expect(t, err == nil)
		sink += len(body)
		delete(body, ta)
		testing.expect(t, rpc.async_cancel(&s_limit, id))
	}
	testing.expect_value(t, sink, iters * 200)
	testing.expect(t, track.total_allocation_count > 0)
	testing.expect(t, track.total_allocation_count <= i64(iters * 8))
	testing.expect(t, track.total_memory_allocated <= i64(iters * 1024))
	testing.expect(t, track.peak_memory_allocated <= i64(512))
	async_permit_test_track_clean(t, &track)

	// Domain separator descriptor also stays bounded.
	mem.tracking_allocator_reset(&track)
	dreq := async_erc20_permit_domain_separator_request(&dq)
	dsink := 0
	for _ in 0 ..< iters {
		s_limit.next_id = 1
		id, body, err := async_read_begin(&s_limit, dreq, ta)
		testing.expect(t, err == nil)
		dsink += len(body)
		delete(body, ta)
		testing.expect(t, rpc.async_cancel(&s_limit, id))
	}
	testing.expect_value(t, dsink, iters * 133)
	testing.expect(t, track.total_allocation_count > 0)
	testing.expect(t, track.total_allocation_count <= i64(iters * 8))
	testing.expect(t, track.total_memory_allocated <= i64(iters * 1024))
	testing.expect(t, track.peak_memory_allocated <= i64(512))
	async_permit_test_track_clean(t, &track)
}
