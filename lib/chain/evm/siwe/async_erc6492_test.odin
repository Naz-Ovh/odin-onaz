package siwe

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
AE6492_SIGNER_HEX :: "0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed"

@(private)
AE6492_ESCAPED_ONE :: `"0x0\u0031"`

@(private)
AE6492_Alloc_State :: struct {
	backing:     runtime.Allocator,
	fail_at:     int,
	alloc_count: int,
}

@(private)
ae6492_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^AE6492_Alloc_State)(allocator_data)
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
ae6492_counting_allocator :: proc(state: ^AE6492_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = ae6492_alloc_proc, data = state}
}

@(private)
ae6492_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private, require_results)
ae6492_addr :: proc(t: ^testing.T, hex: string) -> types.Address {
	addr, err := types.address_from_hex(hex)
	testing.expect_value(t, err, types.Error.None)
	return addr
}

@(private, require_results)
ae6492_is_client_error :: proc(err: client.Error, want: client.Client_Error) -> bool {
	e, ok := err.(client.Client_Error)
	return ok && e == want
}

@(private, require_results)
ae6492_is_transport_error :: proc(err: client.Error, want: rpc.Transport_Error) -> bool {
	e, ok := err.(rpc.Transport_Error)
	return ok && e == want
}

@(private, require_results)
ae6492_is_rpc_decode_error :: proc(err: client.Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}

@(private, require_results)
ae6492_is_rpc_error_decode :: proc(err: rpc.Error, want: rpc.Decode_Error) -> bool {
	e, ok := err.(rpc.Decode_Error)
	return ok && e == want
}

@(private, require_results)
ae6492_is_types_error :: proc(err: client.Error, want: types.Error) -> bool {
	e, ok := err.(types.Error)
	return ok && e == want
}

@(private, require_results)
ae6492_is_abi_error :: proc(err: client.Error, want: abi.Error) -> bool {
	e, ok := err.(abi.Error)
	return ok && e == want
}

@(private, require_results)
ae6492_make_wrapped :: proc(
	t: ^testing.T,
	factory: types.Address,
	calldata: []u8,
	inner_sig: []u8,
) -> []u8 {
	param_types := [3]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Bytes{},
		abi.Type_Bytes{},
	}
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = factory},
		abi.Val_Bytes{data = calldata},
		abi.Val_Bytes{data = inner_sig},
	}
	encoded, eerr := abi.encode_params(param_types[:], values[:], context.allocator)
	testing.expect_value(t, eerr, abi.Error.None)
	if eerr != .None {
		return nil
	}
	defer delete(encoded, context.allocator)
	out, aerr := make([]u8, len(encoded) + len(ERC6492_MAGIC_SUFFIX), context.allocator)
	testing.expect(t, aerr == nil)
	if aerr != nil {
		return nil
	}
	magic := ERC6492_MAGIC_SUFFIX
	copy(out, encoded)
	copy(out[len(encoded):], magic[:])
	return out
}

@(private, require_results)
ae6492_query :: proc(
	signer: types.Address,
	block: rpc.Block_Tag,
	digest: types.Hash,
	signature: []u8,
) -> Async_ERC6492_Query {
	return Async_ERC6492_Query{
		signer    = signer,
		block     = block,
		digest    = digest,
		signature = signature,
	}
}

@(private)
ae6492_write_expected :: proc(
	t: ^testing.T,
	b: ^strings.Builder,
	q: ^Async_ERC6492_Query,
	tag: string,
) {
	param_types := [3]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_Bytes{},
	}
	values := [3]abi.Abi_Value{
		abi.Val_Address{value = q.signer},
		abi.Val_Fixed_Bytes{data = q.digest, len = 32},
		abi.Val_Bytes{data = q.signature},
	}
	encoded, eerr := abi.encode_params(param_types[:], values[:], context.allocator)
	testing.expect_value(t, eerr, abi.Error.None)
	if eerr != .None {
		return
	}
	defer delete(encoded, context.allocator)
	strings.write_string(b, `{"jsonrpc":"2.0","id":1,"method":"eth_call","params":[{"data":"0x`)
	strings.write_string(b, ERC6492_VALIDATOR_BYTECODE_HEX[2:])
	digits := types.HEX_DIGITS_LOWER
	for x in encoded {
		strings.write_byte(b, digits[x >> 4])
		strings.write_byte(b, digits[x & 0x0f])
	}
	strings.write_string(b, `"},"`)
	strings.write_string(b, tag)
	strings.write_string(b, `"]}`)
}

@(test)
test_async_erc6492_request_wire_parity :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	for i in 0 ..< len(digest) {
		digest[i] = u8(i * 7 + 3)
	}
	inner: [65]u8
	for i in 0 ..< len(inner) {
		inner[i] = u8(i * 11 + 1)
	}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner[:])
	defer delete(wrapped, context.allocator)

	cases := [?]struct {
		block: rpc.Block_Tag,
		tag:   string,
	}{
		{rpc.Block_Tag_Name.Latest, "latest"},
		{rpc.Block_Tag(u64(0)), "0x0"},
		{rpc.Block_Tag(u64(42)), "0x2a"},
		{rpc.Block_Tag_Name.Finalized, "finalized"},
	}
	for c in cases {
		q := ae6492_query(signer, c.block, digest, wrapped)
		req := async_erc6492_request(&q)
		testing.expect_value(t, req.method, "eth_call")

		s_ours, oerr := rpc.async_session_init(16)
		testing.expect(t, oerr == nil)
		defer rpc.async_session_destroy(&s_ours)
		s_browser, berr := rpc.async_session_init(16)
		testing.expect(t, berr == nil)
		defer rpc.async_session_destroy(&s_browser)
		st_native := AE6492_Alloc_State{backing = context.allocator, fail_at = -1}
		st_browser := AE6492_Alloc_State{backing = context.allocator, fail_at = -1}
		id, body, nerr := async_erc6492_begin(&s_ours, &q, ae6492_counting_allocator(&st_native))
		bid, bbody, bberr := rpc.async_begin_builder(
			&s_browser, req.method, req.user, req.build, ae6492_counting_allocator(&st_browser),
		)
		testing.expect(t, nerr == nil && bberr == nil)
		testing.expect_value(t, id, u64(1))
		testing.expect_value(t, bid, u64(1))
		testing.expect_value(t, st_native.alloc_count, st_browser.alloc_count)
		testing.expect_value(t, string(body), string(bbody))
		testing.expect(t, !strings.contains(string(body), `"to":`))
		testing.expect(t, strings.contains(string(body), ERC6492_VALIDATOR_BYTECODE_HEX[2:]))

		exp, mberr := strings.builder_make_none()
		testing.expect(t, mberr == nil)
		ae6492_write_expected(t, &exp, &q, c.tag)
		testing.expect_value(t, string(body), strings.to_string(exp))
		strings.builder_destroy(&exp)
		if len(body) > 0 {
			delete(body, context.allocator)
		}
		if len(bbody) > 0 {
			delete(bbody, context.allocator)
		}
	}
}

@(test)
test_async_erc6492_request_validation_and_eth_call_only :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	inner := []u8{1, 2, 3}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner)
	defer delete(wrapped, context.allocator)

	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)

	bad := [?]Async_ERC6492_Query{
		{},
		{block = rpc.Block_Tag_Name.Latest, digest = digest, signature = wrapped},
		{signer = signer, digest = digest, signature = wrapped},
		{signer = signer, block = rpc.Block_Tag_Name.Latest, digest = digest, signature = inner},
		{signer = signer, block = rpc.Block_Tag_Name.Latest, digest = digest},
	}
	for &q in bad {
		req := async_erc6492_request(&q)
		testing.expect(t, req.method == "" && req.user == nil && req.build == nil)
		id, body, err := async_erc6492_begin(&s, &q)
		testing.expect(t, id == 0 && len(body) == 0)
		testing.expect(t, ae6492_is_client_error(err, .Invalid_Params))
	}
	// Suffix-only empty payload and malformed offset are rejected locally.
	suffix := ERC6492_MAGIC_SUFFIX
	empty_wrap := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, suffix[:])
	req_empty := async_erc6492_request(&empty_wrap)
	testing.expect(t, req_empty.method == "" && req_empty.user == nil && req_empty.build == nil)
	bad_offset := make([]u8, len(wrapped))
	defer delete(bad_offset, context.allocator)
	copy(bad_offset, wrapped)
	for i in 32 ..< 64 {
		bad_offset[i] = 0xff
	}
	q_off := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, bad_offset)
	req_off := async_erc6492_request(&q_off)
	testing.expect(t, req_off.method == "" && req_off.user == nil && req_off.build == nil)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	nil_req := async_erc6492_request(nil)
	testing.expect(t, nil_req.method == "" && nil_req.user == nil && nil_req.build == nil)
	id, body, err := async_erc6492_begin(&s, nil)
	testing.expect(t, id == 0 && len(body) == 0)
	testing.expect(t, ae6492_is_client_error(err, .Invalid_Params))

	valid := ae6492_query(signer, rpc.Block_Tag(u64(0)), digest, wrapped)
	req := async_erc6492_request(&valid)
	testing.expect(t, req.method == "eth_call" && req.build != nil && req.user != nil)
	id, body, err = async_erc6492_begin(&s, &valid)
	testing.expect(t, err == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, context.allocator)
	}
	rpc.async_session_destroy(&s)
	_, _, nil_session_err := async_erc6492_begin(nil, &valid)
	testing.expect(t, ae6492_is_transport_error(nil_session_err, .Not_Configured))
	_, _, nil_both := async_erc6492_begin(nil, nil)
	testing.expect(t, ae6492_is_client_error(nil_both, .Invalid_Params))
}

@(test)
test_async_erc6492_decode_canonical_and_malformed :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	valid, verr := async_erc6492_decode(`"0x01"`, ta)
	testing.expect(t, valid && verr == nil)
	upper, uerr := async_erc6492_decode(`"0X01"`, ta)
	testing.expect(t, upper && uerr == nil)
	invalid, ierr := async_erc6492_decode(`"0x00"`, ta)
	testing.expect(t, !invalid && ierr == nil)
	testing.expect_value(t, track.total_allocation_count, i64(0))

	escaped, eerr := async_erc6492_decode(AE6492_ESCAPED_ONE, ta)
	testing.expect(t, escaped && eerr == nil)
	testing.expect(t, track.total_allocation_count > 0)
	ae6492_track_clean(t, &track)

	malformed := [?]struct {
		raw:  string,
		kind: int,
	}{
		{`"0x"`, 1},
		{`"0x1"`, 1},
		{`"0x001"`, 1},
		{`"0x0001"`, 1},
		{`"0x0100"`, 1},
		{`"0x0g"`, 2},
		{`"0x02"`, 3},
		{`"0xfe"`, 3},
		{`"0x1"`, 1},
		{`"01"`, 4},
		{`null`, 5},
		{`42`, 5},
		{`"0x\q"`, 6},
	}
	for c in malformed {
		ok, err := async_erc6492_decode(c.raw, ta)
		testing.expect(t, !ok && err != nil)
		switch c.kind {
		case 1:
			testing.expect(t, ae6492_is_types_error(err, .Invalid_Length))
		case 2:
			testing.expect(t, ae6492_is_types_error(err, .Invalid_Hex))
		case 3:
			testing.expect(t, ae6492_is_abi_error(err, .Invalid_Bool))
		case 4:
			testing.expect(t, ae6492_is_rpc_decode_error(err, .Invalid_Hex))
		case 5:
			testing.expect(t, ae6492_is_rpc_decode_error(err, .Wrong_Type))
		case 6:
			testing.expect(t, ae6492_is_rpc_decode_error(err, .Invalid_Json))
		}
	}
	ae6492_track_clean(t, &track)
}

@(test)
test_async_erc6492_complete_success_invalid_and_malformed :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	inner := []u8{1, 2, 3}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner)
	defer delete(wrapped, context.allocator)
	q := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, wrapped)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	ok_resp := `{"jsonrpc":"2.0","id":1,"result":"0x01"}`
	invalid_resp := `{"jsonrpc":"2.0","id":1,"result":"0x00"}`
	bad_resp := `{"jsonrpc":"2.0","id":2,"result":"0x0100"}`

	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	id, body, berr := async_erc6492_begin(&s, &q)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, context.allocator)
	}
	valid, cerr := async_erc6492_complete(&s, id, ok_resp, ta)
	testing.expect(t, valid && cerr == nil)
	testing.expect_value(t, rpc.async_session_len(&s), 0)
	mem.tracking_allocator_reset(&track)
	dup_valid, dup_err := async_erc6492_complete(&s, id, ok_resp, ta)
	testing.expect(t, !dup_valid && ae6492_is_transport_error(dup_err, .Not_Found))
	testing.expect_value(t, track.total_allocation_count, i64(0))
	ae6492_track_clean(t, &track)
	rpc.async_session_destroy(&s)

	s2, ierr2 := rpc.async_session_init(4)
	testing.expect(t, ierr2 == nil)
	id2, body2, berr2 := async_erc6492_begin(&s2, &q)
	testing.expect(t, berr2 == nil && id2 == 1 && len(body2) > 0)
	if len(body2) > 0 {
		delete(body2, context.allocator)
	}
	inv_valid, inv_err := async_erc6492_complete(&s2, id2, invalid_resp, ta)
	testing.expect(t, !inv_valid && inv_err == nil)
	testing.expect_value(t, rpc.async_session_len(&s2), 0)
	ae6492_track_clean(t, &track)

	id3, body3, berr3 := async_erc6492_begin(&s2, &q)
	testing.expect(t, berr3 == nil && id3 == 2 && len(body3) > 0)
	if len(body3) > 0 {
		delete(body3, context.allocator)
	}
	bad_valid, bad_err := async_erc6492_complete(&s2, id3, bad_resp, ta)
	testing.expect(t, !bad_valid && ae6492_is_types_error(bad_err, .Invalid_Length))
	testing.expect_value(t, rpc.async_session_len(&s2), 0)
	stale_valid, stale_err := async_erc6492_complete(&s2, id3, bad_resp, ta)
	testing.expect(t, !stale_valid && ae6492_is_transport_error(stale_err, .Not_Found))
	ae6492_track_clean(t, &track)
	rpc.async_session_destroy(&s2)

	s3, ierr3 := rpc.async_session_init(4)
	testing.expect(t, ierr3 == nil)
	id4, body4, berr4 := async_erc6492_begin(&s3, &q)
	testing.expect(t, berr4 == nil && id4 == 1 && len(body4) > 0)
	if len(body4) > 0 {
		delete(body4, context.allocator)
	}
	testing.expect(t, rpc.async_cancel(&s3, id4))
	mem.tracking_allocator_reset(&track)
	cancelled_valid, cancelled_err := async_erc6492_complete(&s3, id4, ok_resp, ta)
	testing.expect(t, !cancelled_valid && ae6492_is_transport_error(cancelled_err, .Not_Found))
	never_valid, never_err := async_erc6492_complete(&s3, 99, ok_resp, ta)
	testing.expect(t, !never_valid && ae6492_is_transport_error(never_err, .Not_Found))
	testing.expect_value(t, track.total_allocation_count, i64(0))
	ae6492_track_clean(t, &track)
	rpc.async_session_destroy(&s3)
}

@(test)
test_async_erc6492_complete_rpc_errors_preserved :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	inner := []u8{1, 2, 3}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner)
	defer delete(wrapped, context.allocator)
	q := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, wrapped)

	s, ierr := rpc.async_session_init(4)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	id, body, berr := async_erc6492_begin(&s, &q)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, context.allocator)
	}
	rpc_resp := `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"revert","data":"0x1234"}}`
	valid, rpc_err := async_erc6492_complete(&s, id, rpc_resp, context.allocator)
	testing.expect(t, !valid)
	if rerr, ok := rpc_err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32000))
		testing.expect_value(t, rerr.message, "revert")
		testing.expect_value(t, rerr.data, "0x1234")
	} else {
		testing.expect(t, false)
	}
	client.error_destroy(&rpc_err, context.allocator)
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	id2, body2, berr2 := async_erc6492_begin(&s, &q)
	testing.expect(t, berr2 == nil && id2 == 2 && len(body2) > 0)
	if len(body2) > 0 {
		delete(body2, context.allocator)
	}
	bad_valid, bad_err := async_erc6492_complete(&s, id2, `not json`, context.allocator)
	testing.expect(t, !bad_valid && ae6492_is_rpc_decode_error(bad_err, .Invalid_Json))
	testing.expect_value(t, rpc.async_session_len(&s), 0)

	_, nil_err := async_erc6492_complete(nil, 1, rpc_resp, context.allocator)
	testing.expect(t, ae6492_is_transport_error(nil_err, .Not_Configured))
}

@(test)
test_async_erc6492_oom_decode_escaped_and_begin :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	saw_decode := false
	for fail_at in 0 ..< 16 {
		state := AE6492_Alloc_State{backing = ta, fail_at = fail_at}
		ok, err := async_erc6492_decode(AE6492_ESCAPED_ONE, ae6492_counting_allocator(&state))
		if err == nil {
			testing.expect(t, ok)
			saw_decode = true
		} else {
			testing.expect(t, ae6492_is_rpc_decode_error(err, .Allocation_Failed))
		}
		ae6492_track_clean(t, &track)
	}
	testing.expect(t, saw_decode)

	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	inner := []u8{1, 2, 3}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner)
	defer delete(wrapped, context.allocator)
	q := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, wrapped)
	req := async_erc6492_request(&q)
	testing.expect(t, req.method == "eth_call")

	saw_native := false
	saw_browser := false
	for fail_at in 0 ..< 24 {
		s_native, nerr := rpc.async_session_init(2, ta)
		testing.expect(t, nerr == nil)
		st_n := AE6492_Alloc_State{backing = ta, fail_at = fail_at}
		nid, nbody, berr := async_erc6492_begin(
			&s_native, &q, ae6492_counting_allocator(&st_n),
		)
		if berr == nil {
			testing.expect(t, nid == 1 && len(nbody) > 0)
			saw_native = true
			if len(nbody) > 0 {
				delete(nbody, ta)
			}
			testing.expect(t, rpc.async_cancel(&s_native, nid))
		} else {
			testing.expect(t, nid == 0 && len(nbody) == 0)
			testing.expect(t, ae6492_is_rpc_decode_error(berr, .Allocation_Failed))
			testing.expect_value(t, rpc.async_session_len(&s_native), 0)
		}
		rpc.async_session_destroy(&s_native)
		ae6492_track_clean(t, &track)

		s_browser, serr := rpc.async_session_init(2, ta)
		testing.expect(t, serr == nil)
		st_b := AE6492_Alloc_State{backing = ta, fail_at = fail_at}
		bid, bbody, bberr := rpc.async_begin_builder(
			&s_browser, req.method, req.user, req.build, ae6492_counting_allocator(&st_b),
		)
		if bberr == nil {
			testing.expect(t, bid == 1 && len(bbody) > 0)
			saw_browser = true
			if len(bbody) > 0 {
				delete(bbody, ta)
			}
			testing.expect(t, rpc.async_cancel(&s_browser, bid))
		} else {
			testing.expect(t, bid == 0 && len(bbody) == 0)
			testing.expect(t, ae6492_is_rpc_error_decode(bberr, .Allocation_Failed))
			testing.expect_value(t, rpc.async_session_len(&s_browser), 0)
		}
		rpc.async_session_destroy(&s_browser)
		ae6492_track_clean(t, &track)
	}
	testing.expect(t, saw_native && saw_browser)
}

@(test)
test_async_erc6492_request_no_context_allocator :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, []u8{1, 2, 3})
	defer delete(wrapped, context.allocator)
	q := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, wrapped)

	ctx_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ctx_track, context.allocator)
	defer mem.tracking_allocator_destroy(&ctx_track)
	req_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&req_track, context.allocator)
	defer mem.tracking_allocator_destroy(&req_track)
	req_alloc := mem.tracking_allocator(&req_track)
	prev := context.allocator
	context.allocator = mem.tracking_allocator(&ctx_track)
	defer context.allocator = prev

	s, ierr := rpc.async_session_init(4, req_alloc)
	testing.expect(t, ierr == nil)
	req := async_erc6492_request(&q)
	testing.expect(t, req.method == "eth_call")
	id, body, berr := async_erc6492_begin(&s, &q, req_alloc)
	testing.expect(t, berr == nil && id == 1 && len(body) > 0)
	if len(body) > 0 {
		delete(body, req_alloc)
	}
	rpc.async_session_destroy(&s)
	testing.expect_value(t, ctx_track.total_allocation_count, i64(0))
	testing.expect_value(t, len(ctx_track.allocation_map), 0)
	ae6492_track_clean(t, &req_track)
}

@(test)
test_async_erc6492_oom_complete_cleanup :: proc(t: ^testing.T) {
	signer := ae6492_addr(t, AE6492_SIGNER_HEX)
	factory := ae6492_addr(t, AE6492_SIGNER_HEX)
	digest: types.Hash
	inner := []u8{1, 2, 3}
	wrapped := ae6492_make_wrapped(t, factory, []u8{0xde, 0xad}, inner)
	defer delete(wrapped, context.allocator)
	q := ae6492_query(signer, rpc.Block_Tag_Name.Latest, digest, wrapped)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)
	escaped_resp := `{"jsonrpc":"2.0","id":1,"result":"0x\u0030\u0031"}`
	saw := false
	for fail_at in 0 ..< 24 {
		s, serr := rpc.async_session_init(2, ta)
		testing.expect(t, serr == nil)
		id, body, berr := async_erc6492_begin(&s, &q, ta)
		testing.expect(t, berr == nil && id == 1 && len(body) > 0)
		if len(body) > 0 {
			delete(body, ta)
		}
		state := AE6492_Alloc_State{backing = ta, fail_at = fail_at}
		valid, err := async_erc6492_complete(
			&s, id, escaped_resp, ae6492_counting_allocator(&state),
		)
		if err == nil {
			testing.expect(t, valid)
			saw = true
		} else {
			testing.expect(t, ae6492_is_rpc_decode_error(err, .Allocation_Failed))
		}
		testing.expect_value(t, rpc.async_session_len(&s), 0)
		rpc.async_session_destroy(&s)
		ae6492_track_clean(t, &track)
	}
	testing.expect(t, saw)
}
