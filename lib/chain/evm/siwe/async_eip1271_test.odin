package siwe

import "base:runtime"
import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
AE1271_CONTRACT_HEX :: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

@(private)
AE1271_MAGIC_RETURN :: "0x1626ba7e00000000000000000000000000000000000000000000000000000000"

@(private)
AE1271_ESCAPED_MAGIC :: `"0x\u0031626ba7e00000000000000000000000000000000000000000000000000000000"`

@(private)
AE1271_WRONG_RETURN :: "0xdeadbeef00000000000000000000000000000000000000000000000000000000"

@(private)
AE1271_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
ae1271_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^AE1271_Alloc_State)(allocator_data)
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
ae1271_counting_allocator :: proc(state: ^AE1271_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = ae1271_alloc_proc, data = state}
}

@(private)
ae1271_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
ae1271_addr :: proc(t: ^testing.T, hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private, require_results)
ae1271_is_client_error :: proc(err: client.Error, want: client.Client_Error) -> bool {
	e, ok := err.(client.Client_Error)
	return ok && e == want
}

@(private, require_results)
ae1271_is_transport_error :: proc(err: client.Error, want: rpc.Transport_Error) -> bool {
	e, ok := err.(rpc.Transport_Error)
	return ok && e == want
}

@(private, require_results)
ae1271_is_rpc_decode_error :: proc(err: client.Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}

@(private, require_results)
ae1271_is_types_error :: proc(err: client.Error, want: types.Error) -> bool {
	e, ok := err.(types.Error)
	return ok && e == want
}

@(private, require_results)
ae1271_is_abi_error :: proc(err: client.Error, want: abi.Error) -> bool {
	e, ok := err.(abi.Error)
	return ok && e == want
}

@(private, require_results)
ae1271_is_rpc_error_decode :: proc(err: rpc.Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}

@(private, require_results)
ae1271_query :: proc(
	contract: types.Address,
	block: rpc.Block_Tag,
	digest: types.Hash,
	signature: []u8,
) -> Async_EIP1271_Query {
	return Async_EIP1271_Query{
		contract  = contract,
		block     = block,
		digest    = digest,
		signature = signature,
	}
}

@(test)
test_async_eip1271_request_wire_parity :: proc(t: ^testing.T) {
	contract := ae1271_addr(t, AE1271_CONTRACT_HEX)
	digest: types.Hash
	for i in 0 ..< len(digest) {
		digest[i] = u8(i * 7 + 3)
	}
	sig_buf: [96]u8
	for i in 0 ..< len(sig_buf) {
		sig_buf[i] = u8(i * 11 + 1)
	}
	lengths := [?]int{0, 1, 31, 32, 33, 64, 65, 96}
	blocks := [?]rpc.Block_Tag{
		rpc.Block_Tag_Name.Latest,
		rpc.Block_Tag_Name.Pending,
		rpc.Block_Tag_Name.Safe,
		rpc.Block_Tag_Name.Finalized,
		rpc.Block_Tag_Name.Earliest,
		rpc.Block_Tag(u64(0)),
		rpc.Block_Tag(u64(42)),
		rpc.Block_Tag(max(u64)),
	}

	s_ours, oerr := rpc.async_session_init(128)
	testing.expect(t, oerr == nil)
	defer rpc.async_session_destroy(&s_ours)
	s_ref, rerr := rpc.async_session_init(128)
	testing.expect(t, rerr == nil)
	defer rpc.async_session_destroy(&s_ref)
	s_browser, berr := rpc.async_session_init(128)
	testing.expect(t, berr == nil)
	defer rpc.async_session_destroy(&s_browser)

	for block in blocks {
		for length in lengths {
			signature := sig_buf[:length]
			q := ae1271_query(contract, block, digest, signature)
			req := async_eip1271_request(&q)
			testing.expect_value(t, req.method, "eth_call")

			ref_types := [2]abi.Abi_Type{
				abi.Type_Fixed_Bytes{len = 32},
				abi.Type_Bytes{},
			}
			ref_values := [2]abi.Abi_Value{
				abi.Val_Fixed_Bytes{data = digest, len = 32},
				abi.Val_Bytes{data = signature},
			}
			calldata, cerr := abi.encode_call(
				"isValidSignature(bytes32,bytes)",
				ref_types[:],
				ref_values[:],
				context.allocator,
			)
			testing.expect_value(t, cerr, abi.Error.None)
			if cerr != .None {
				continue
			}
			ref_q := client.Async_Call_Query{to = contract, calldata = calldata, block = block}
			st_ours := AE1271_Alloc_State{backing = context.allocator, fail_at = -1}
			st_ref := AE1271_Alloc_State{backing = context.allocator, fail_at = -1}
			st_browser := AE1271_Alloc_State{backing = context.allocator, fail_at = -1}
			id, body, begin_err := async_eip1271_begin(
				&s_ours, &q, ae1271_counting_allocator(&st_ours),
			)
			rid, rbody, ref_err := client.async_read_begin(
				&s_ref,
				client.async_call_request(&ref_q),
				ae1271_counting_allocator(&st_ref),
			)
			bid, bbody, browser_err := rpc.async_begin_builder(
				&s_browser,
				req.method,
				req.user,
				req.build,
				ae1271_counting_allocator(&st_browser),
			)
			testing.expect(t, begin_err == nil && ref_err == nil && browser_err == nil)
			testing.expect(t, id == rid && id == bid)
			testing.expect_value(t, string(body), string(rbody))
			testing.expect_value(t, string(body), string(bbody))
			testing.expect_value(t, st_ours.alloc_count, st_browser.alloc_count)
			if len(body) > 0 {
				delete(body, context.allocator)
			}
			if len(rbody) > 0 {
				delete(rbody, context.allocator)
			}
			if len(bbody) > 0 {
				delete(bbody, context.allocator)
			}
			delete(calldata, context.allocator)
		}
	}
}

@(test)
test_async_eip1271_request_validation_and_eth_call_only :: proc(t: ^testing.T) {
	contract := ae1271_addr(t, AE1271_CONTRACT_HEX)
	digest: types.Hash
	sg := []u8{1, 2, 3}
	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)

	bad_queries := [?]Async_EIP1271_Query{
		{},
		{block = rpc.Block_Tag_Name.Latest, digest = digest, signature = sg},
		{contract = contract, digest = digest, signature = sg},
	}
	for &bad in bad_queries {
		req := async_eip1271_request(&bad)
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
		id, body, err := async_eip1271_begin(&s, &bad)
		testing.expect(t, id == 0 && len(body) == 0)
		testing.expect(t, ae1271_is_client_error(err, .Invalid_Params))
	}
	nil_req := async_eip1271_request(nil)
	testing.expect(t, nil_req.method == "" && nil_req.user == nil && nil_req.build == nil)
	id, body, err := async_eip1271_begin(&s, nil)
	testing.expect(t, id == 0 && len(body) == 0)
	testing.expect(t, ae1271_is_client_error(err, .Invalid_Params))
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	// Explicit block zero and empty signatures are valid eth_call requests.
	valid := ae1271_query(
		contract, rpc.Block_Tag(u64(0)), digest, sg[:0],
	)
	req := async_eip1271_request(&valid)
	testing.expect(t, req.method == "eth_call" && req.build != nil && req.user != nil)
	id, body, err = async_eip1271_begin(&s, &valid)
	testing.expect(t, err == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, context.allocator)
	}

	// Nil session and invalid query ordering both fail without touching state.
	_, _, nil_session_err := async_eip1271_begin(nil, &valid)
	testing.expect(t, ae1271_is_transport_error(nil_session_err, .Not_Configured))
	_, _, nil_both := async_eip1271_begin(nil, nil)
	testing.expect(t, ae1271_is_client_error(nil_both, .Invalid_Params))
}

@(test)
test_async_eip1271_decode_canonical_magic_and_malformed :: proc(t: ^testing.T) {
	// Plain unescaped results allocate nothing.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	valid, verr := async_eip1271_decode(`"` + AE1271_MAGIC_RETURN + `"`, ta)
	testing.expect(t, valid && verr == nil)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	wrong, werr := async_eip1271_decode(`"` + AE1271_WRONG_RETURN + `"`, ta)
	testing.expect(t, !wrong && werr == nil)
	zero_word, zerr := async_eip1271_decode(
		`"0x0000000000000000000000000000000000000000000000000000000000000000"`, ta,
	)
	testing.expect(t, !zero_word && zerr == nil)
	testing.expect_value(t, track.total_allocation_count, i64(0))

	// Escaped JSON strings decode strictly and free their temporary allocation.
	valid, verr = async_eip1271_decode(AE1271_ESCAPED_MAGIC, ta)
	testing.expect(t, valid && verr == nil)
	testing.expect(t, track.total_allocation_count > 0)
	ae1271_track_clean(t, &track)

	// Malformed results are errors, never a silent invalid signature.
	malformed := [?]struct {
		raw:  string,
		kind: int,
	}{
		{`"0x1626ba7e"`, 1}, // short 4-byte magic
		{`"0x"`, 1}, // empty data
		{`"0x1626ba7e000000000000000000000000000000000000000000000000000000"`, 1}, // 31 bytes
		{`"0x1626ba7e0000000000000000000000000000000000000000000000000000000000"`, 1}, // 33 bytes
		{`"0x1626ba7e0000000000000000000000000000000000000000000000000000000g"`, 2}, // bad hex
		{`"0x1626ba7e00000000000000000000000000000000000000000000000000000001"`, 3}, // bad padding
		{`"1626ba7e00000000000000000000000000000000000000000000000000000000"`, 4}, // missing prefix
		{`null`, 5},
		{`42`, 5},
		{`"0x\q"`, 6},
	}
	for c in malformed {
		ok, err := async_eip1271_decode(c.raw, ta)
		testing.expect(t, !ok && err != nil)
		switch c.kind {
		case 1:
			testing.expect(t, ae1271_is_types_error(err, .Invalid_Length))
		case 2:
			testing.expect(t, ae1271_is_types_error(err, .Invalid_Hex))
		case 3:
			testing.expect(t, ae1271_is_abi_error(err, .Invalid_Padding))
		case 4:
			testing.expect(t, ae1271_is_rpc_decode_error(err, .Invalid_Hex))
		case 5:
			testing.expect(t, ae1271_is_rpc_decode_error(err, .Wrong_Type))
		case 6:
			testing.expect(t, ae1271_is_rpc_decode_error(err, .Invalid_Json))
		}
	}
	ae1271_track_clean(t, &track)
}

@(test)
test_async_eip1271_complete_stale_ids_and_rpc_errors :: proc(t: ^testing.T) {
	contract := ae1271_addr(t, AE1271_CONTRACT_HEX)
	digest: types.Hash
	sig := []u8{0xaa, 0xbb, 0xcc}
	q := ae1271_query(contract, rpc.Block_Tag_Name.Latest, digest, sig)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	success_resp := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":\"" + AE1271_MAGIC_RETURN + "\"}"

	// Successful completion consumes the id; duplicate/stale completion is
	// terminal and allocates nothing.
	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	id, body, berr := async_eip1271_begin(&s, &q)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, context.allocator)
	}
	valid, cerr := async_eip1271_complete(&s, id, success_resp, ta)
	testing.expect(t, valid && cerr == nil)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	mem.tracking_allocator_reset(&track)
	dup_valid, dup_err := async_eip1271_complete(&s, id, success_resp, ta)
	testing.expect(t, !dup_valid && ae1271_is_transport_error(dup_err, .Not_Found))
	testing.expect_value(t, track.total_allocation_count, i64(0))
	ae1271_track_clean(t, &track)
	rpc.async_session_destroy(&s)

	// Cancelled and never-issued ids are stale too.
	s2, ierr2 := rpc.async_session_init(4)
	testing.expect(t, ierr2 == nil)
	id2, body2, berr2 := async_eip1271_begin(&s2, &q)
	testing.expect(t, berr2 == nil && id2 == 1 && len(body2) > 0)
	if len(body2) > 0 {
		delete(body2, context.allocator)
	}
	testing.expect(t, rpc.async_cancel(&s2, id2))
	mem.tracking_allocator_reset(&track)
	cancelled_valid, cancelled_err := async_eip1271_complete(&s2, id2, success_resp, ta)
	testing.expect(t, !cancelled_valid && ae1271_is_transport_error(cancelled_err, .Not_Found))
	never_valid, never_err := async_eip1271_complete(&s2, 99, success_resp, ta)
	testing.expect(t, !never_valid && ae1271_is_transport_error(never_err, .Not_Found))
	testing.expect_value(t, track.total_allocation_count, i64(0))
	ae1271_track_clean(t, &track)
	rpc.async_session_destroy(&s2)

	// Malformed contract return consumes the id and reports a decode error.
	s3, ierr3 := rpc.async_session_init(4)
	testing.expect(t, ierr3 == nil)
	id3, body3, berr3 := async_eip1271_begin(&s3, &q)
	testing.expect(t, berr3 == nil && id3 == 1 && len(body3) > 0)
	if len(body3) > 0 {
		delete(body3, context.allocator)
	}
	short_resp := `{"jsonrpc":"2.0","id":1,"result":"0x1626ba7e"}`
	bad_valid, bad_err := async_eip1271_complete(&s3, id3, short_resp, context.allocator)
	testing.expect(t, !bad_valid && ae1271_is_types_error(bad_err, .Invalid_Length))
	testing.expect_value(t, rpc.async_session_len(&s3), 0)
	stale_valid, stale_err := async_eip1271_complete(&s3, id3, short_resp, context.allocator)
	testing.expect(t, !stale_valid && ae1271_is_transport_error(stale_err, .Not_Found))
	rpc.async_session_destroy(&s3)

	// RPC errors are preserved with owned strings; malformed JSON remains a
	// decode error. Both consume the id.
	s4, ierr4 := rpc.async_session_init(4)
	testing.expect(t, ierr4 == nil)
	id4, body4, berr4 := async_eip1271_begin(&s4, &q)
	testing.expect(t, berr4 == nil && id4 == 1 && len(body4) > 0)
	if len(body4) > 0 {
		delete(body4, context.allocator)
	}
	rpc_err_resp := `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"boom","data":"0x1234"}}`
	rpc_valid, rpc_err := async_eip1271_complete(&s4, id4, rpc_err_resp, context.allocator)
	testing.expect(t, !rpc_valid)
	if rerr, ok := rpc_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32000))
		testing.expect_value(t, rerr.message, "boom")
		testing.expect_value(t, rerr.data, "0x1234")
	} else {
		testing.expect(t, false)
	}
	client.error_destroy(&rpc_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s4), 0)

	id5, body5, berr5 := async_eip1271_begin(&s4, &q)
	testing.expect(t, berr5 == nil && id5 == 2 && len(body5) > 0)
	if len(body5) > 0 {
		delete(body5, context.allocator)
	}
	bad_json_valid, bad_json_err := async_eip1271_complete(&s4, id5, `not json`, context.allocator)
	testing.expect(t, !bad_json_valid && ae1271_is_rpc_decode_error(bad_json_err, .Invalid_Json))
	testing.expect_value(t, rpc.async_session_len(&s4), 0)
	rpc.async_session_destroy(&s4)
}

@(private, require_results)
ae1271_oom_test_query :: proc(t: ^testing.T, sig_buf: []u8) -> Async_EIP1271_Query {
	contract := ae1271_addr(t, AE1271_CONTRACT_HEX)
	digest: types.Hash
	for i in 0 ..< len(digest) {
		digest[i] = u8(i + 1)
	}
	for i in 0 ..< len(sig_buf) {
		sig_buf[i] = u8(i + 0x20)
	}
	return ae1271_query(contract, rpc.Block_Tag(u64(7)), digest, sig_buf)
}

@(test)
test_async_eip1271_oom_decode_begin_and_cleanup :: proc(t: ^testing.T) {
	sig_buf: [65]u8
	q := ae1271_oom_test_query(t, sig_buf[:])

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	// Browser decoder OOM on the escaped-string fallback is explicit and
	// leaves no partial allocation.
	saw_decode_success := false
	for fail_at in 0 ..< 16 {
		state := AE1271_Alloc_State{backing = ta, fail_at = fail_at}
		alloc := ae1271_counting_allocator(&state)
		ok, err := async_eip1271_decode(AE1271_ESCAPED_MAGIC, alloc)
		if err == nil {
			testing.expect(t, ok)
			saw_decode_success = true
		} else {
			testing.expect(t, ae1271_is_rpc_decode_error(err, .Allocation_Failed))
		}
		ae1271_track_clean(t, &track)
	}
	testing.expect(t, saw_decode_success)

	// Native begin and browser descriptor OOM reject silently truncated JSON
	// before leaving a pending id, and free all temporary builder storage.
	req := async_eip1271_request(&q)
	testing.expect(t, req.method == "eth_call")
	saw_native_success := false
	saw_browser_success := false
	for fail_at in 0 ..< 16 {
		s_native, nerr := rpc.async_session_init(2, ta)
		testing.expect(t, nerr == nil)
		state_native := AE1271_Alloc_State{backing = ta, fail_at = fail_at}
		nid, nbody, berr := async_eip1271_begin(
			&s_native, &q, ae1271_counting_allocator(&state_native),
		)
		if berr == nil {
			testing.expect(t, nid == 1 && len(nbody) > 0)
			saw_native_success = true
			if len(nbody) > 0 {
				delete(nbody, ta)
			}
			testing.expect(t, rpc.async_cancel(&s_native, nid))
		} else {
			testing.expect(t, nid == 0 && len(nbody) == 0)
			testing.expect(t, ae1271_is_rpc_decode_error(berr, .Allocation_Failed))
			testing.expect_value(t, rpc.async_session_len(&s_native), 0)
		}
		rpc.async_session_destroy(&s_native)
		ae1271_track_clean(t, &track)

		s_browser, serr := rpc.async_session_init(2, ta)
		testing.expect(t, serr == nil)
		state_browser := AE1271_Alloc_State{backing = ta, fail_at = fail_at}
		bid, bbody, bberr := rpc.async_begin_builder(
			&s_browser,
			req.method,
			req.user,
			req.build,
			ae1271_counting_allocator(&state_browser),
		)
		if bberr == nil {
			testing.expect(t, bid == 1 && len(bbody) > 0)
			saw_browser_success = true
			if len(bbody) > 0 {
				delete(bbody, ta)
			}
			testing.expect(t, rpc.async_cancel(&s_browser, bid))
		} else {
			testing.expect(t, bid == 0 && len(bbody) == 0)
			testing.expect(t, ae1271_is_rpc_error_decode(bberr, .Allocation_Failed))
			testing.expect_value(t, rpc.async_session_len(&s_browser), 0)
		}
		rpc.async_session_destroy(&s_browser)
		ae1271_track_clean(t, &track)
	}
	testing.expect(t, saw_native_success && saw_browser_success)
}

@(test)
test_async_eip1271_oom_complete_cleanup :: proc(t: ^testing.T) {
	sig_buf: [65]u8
	q := ae1271_oom_test_query(t, sig_buf[:])

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	// Complete OOM during envelope/result decode is explicit, consumes the
	// id terminally, and frees any raw result it allocated.
	escaped_resp := "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":" + AE1271_ESCAPED_MAGIC + "}"
	saw_complete_success := false
	for fail_at in 0 ..< 24 {
		s, serr := rpc.async_session_init(2, ta)
		testing.expect(t, serr == nil)
		id, body, berr := async_eip1271_begin(&s, &q, ta)
		testing.expect(t, berr == nil && id == 1 && len(body) > 0)
		if len(body) > 0 {
			delete(body, ta)
		}
		state := AE1271_Alloc_State{backing = ta, fail_at = fail_at}
		valid, err := async_eip1271_complete(
			&s, id, escaped_resp, ae1271_counting_allocator(&state),
		)
		if err == nil {
			testing.expect(t, valid)
			saw_complete_success = true
		} else {
			testing.expect(t, ae1271_is_rpc_decode_error(err, .Allocation_Failed))
		}
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		rpc.async_session_destroy(&s)
		ae1271_track_clean(t, &track)
	}
	testing.expect(t, saw_complete_success)
}

@(test)
test_eip1271_sync_async_decoder_parity :: proc(t: ^testing.T) {
	cases := [?]struct {
		json:   string,
		status: EIP1271_Result_Status,
	}{
		{`"` + AE1271_MAGIC_RETURN + `"`, .Valid},
		{`"` + AE1271_WRONG_RETURN + `"`, .Invalid_Signature},
		{`"0x"`, .Invalid_Length},
		{`"0x1626ba7e"`, .Invalid_Length},
		{`"0x1626ba7e000000000000000000000000000000000000000000000000000000"`, .Invalid_Length},
		{`"0x1626ba7e0000000000000000000000000000000000000000000000000000000000"`, .Invalid_Length},
		{`"0x1626ba7e000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000"`, .Invalid_Length},
		{`"0x1626ba7e00000000000000000000000000000000000000000000000000000001"`, .Invalid_Padding},
	}
	for c in cases {
		open := len(c.json) - 1
		raw_hex := c.json[3:open]
		buf: [64]u8
		decoded_len, herr := types.hex_decode_buf(raw_hex, buf[:len(raw_hex) / 2])
		testing.expect_value(t, herr, types.Error.None)
		testing.expect_value(t, eip1271_decode_result_bytes(buf[:decoded_len]), c.status)
		ok, err := async_eip1271_decode(c.json, context.allocator)
		switch c.status {
		case .Valid:
			testing.expect(t, ok && err == nil)
		case .Invalid_Signature:
			testing.expect(t, !ok && err == nil)
		case .Invalid_Length:
			testing.expect(t, !ok && ae1271_is_types_error(err, .Invalid_Length))
		case .Invalid_Padding:
			testing.expect(t, !ok && ae1271_is_abi_error(err, .Invalid_Padding))
		}
	}
}
