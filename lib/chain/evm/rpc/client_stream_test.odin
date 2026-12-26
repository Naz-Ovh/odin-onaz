package evm_rpc

import "base:runtime"
import "core:mem"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import types "onaz:chain/evm/types"

@(private)
Stream_Test_Transport :: struct {
	response: string,
}

@(private)
stream_test_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request
	st := (^Stream_Test_Transport)(user)
	out, aerr := make([]u8, len(st.response), allocator)
	if aerr != nil { return nil, Decode_Error.Allocation_Failed }
	copy(out, transmute([]u8)st.response)
	return out, nil
}

@(private)
stream_test_reply :: proc(result_raw, id, extra: string) -> string {
	b := strings.builder_make()
	strings.write_string(&b, `{"jsonrpc":"2.0","id":`)
	strings.write_string(&b, id)
	strings.write_string(&b, `,"result":`)
	strings.write_string(&b, result_raw)
	strings.write_string(&b, extra)
	strings.write_byte(&b, '}')
	return strings.to_string(b)
}

@(test)
test_client_stream_error_cleanup_and_order :: proc(t: ^testing.T) {
	result := HARD_LOGS_JSON
	full := stream_test_reply(result, "1", "")
	defer delete(full)
	bad_after := stream_test_reply(result, "1", `,"result":null`)
	defer delete(bad_after)
	bad_decoder := stream_test_reply(`[{"address":"0x12"}]`, "1", "")
	defer delete(bad_decoder)
	bad_rpc := `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"boom","data":"0xdead"}}`
	bad_id := stream_test_reply(result, "2", "")
	defer delete(bad_id)

	bad := [5]string{full, bad_after, bad_decoder, bad_rpc, bad_id}
	for raw in bad {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ta := mem.tracking_allocator(&track)
		st := Stream_Test_Transport{response = raw}
		c := client_init(Custom_Transport{user = &st, send = stream_test_send}, ta)
		logs, err := get_logs(&c, Log_Filter{}, ta)
		if err != nil {
			e := err
			error_destroy(&e, ta)
		} else {
			logs_destroy(&logs, ta)
		}
		if raw == full { testing.expect(t, err == nil) }
		if raw == bad_after { testing.expect_value(t, err, Error(Decode_Error.Invalid_Envelope)) }
		if raw == bad_decoder { testing.expect(t, err != nil) }
		if raw == bad_rpc {
			if rpc_err, ok := err.(Rpc_Error); ok {
				testing.expect_value(t, rpc_err.code, i64(-32000))
				testing.expect_value(t, rpc_err.message, "boom")
				testing.expect_value(t, rpc_err.data, "0xdead")
			} else { testing.expect(t, false) }
		}
		if raw == bad_id { testing.expect_value(t, err, Error(Decode_Error.Invalid_Id)) }
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
}

@(private)
Protected_State :: struct {
	backing:    runtime.Allocator,
	body:       []u8,
	protect_lo: uintptr,
	protect_hi: uintptr,
}

@(private)
protected_alloc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Protected_State)(data)
	if mode == .Free || mode == .Free_All {
		p := uintptr(old_memory)
		if p >= st.protect_lo && p <= st.protect_hi {
			return nil, nil
		}
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private)
Cut_Transport :: struct { state: ^Protected_State }

@(private)
cut_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request; _ = allocator
	ct := (^Cut_Transport)(user)
	return ct.state.body, nil
}

@(test)
test_client_stream_protected_cut_positions :: proc(t: ^testing.T) {
	PAGE :: 64 * 1024
	pages, perr := virtual.reserve_and_commit(2 * PAGE)
	if !testing.expect_value(t, perr, nil) { return }
	defer virtual.release(raw_data(pages), 2 * PAGE)
	if !testing.expect(t, virtual.protect(raw_data(pages[PAGE:]), PAGE, {})) { return }
	lo := uintptr(raw_data(pages))
	hi := lo + 2 * PAGE

	replies := [?]string{
		stream_test_reply(GETH_LOGS_JSON, "1", ""),
		stream_test_reply(HARD_RECEIPT_JSON, "1", ""),
		stream_test_reply(HARD_BLOCK_JSON, "1", ""),
	}
	defer for raw in replies { delete(raw) }

	for raw, idx in replies {
		for n in 1 ..< len(raw) {
			cut := pages[PAGE - n:PAGE]
			copy(cut, transmute([]u8)raw[:n])
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			state := Protected_State{
				backing = mem.tracking_allocator(&track),
				body = cut,
				protect_lo = lo,
				protect_hi = hi,
			}
			pa := runtime.Allocator{procedure = protected_alloc, data = &state}
			ct := Cut_Transport{state = &state}
			c := client_init(Custom_Transport{user = &ct, send = cut_send}, pa)
			err: Error
			switch idx {
			case 0:
				logs, e := get_logs(&c, Log_Filter{}, pa)
				err = e
				if e == nil { logs_destroy(&logs, pa) }
			case 1:
				rec, e := get_transaction_receipt(&c, types.Hash{}, pa)
				err = e
				if r, ok := rec.?; ok { rr := r; receipt_destroy(&rr, pa) }
			case 2:
				blk, e := get_block_by_number(&c, .Latest, false, pa)
				err = e
				if b, ok := blk.?; ok { bb := b; block_header_destroy(&bb, pa) }
			}
			if err != nil {
				e := err
				error_destroy(&e, pa)
			}
			testing.expect(t, err != nil)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			testing.expect_value(t, len(track.allocation_map), 0)
			testing.expect_value(t, len(track.bad_free_array), 0)
			mem.tracking_allocator_destroy(&track)
		}
	}
}

@(private)
No_Alloc_State :: struct {
	body:       []u8,
	body_ptr:   rawptr,
	body_size:  int,
	alloc_fail: bool,
}

@(private)
no_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	_ = size; _ = alignment; _ = old_size; _ = location
	st := (^No_Alloc_State)(data)
	if mode == .Free || mode == .Free_All {
		if old_memory == st.body_ptr {
			return nil, nil
		}
		return nil, nil
	}
	st.alloc_fail = true
	return nil, .Out_Of_Memory
}

@(private)
No_Alloc_Transport :: struct { state: ^No_Alloc_State }

@(private)
no_alloc_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request; _ = allocator
	tr := (^No_Alloc_Transport)(user)
	return tr.state.body, nil
}

@(private)
repeat_char_string :: proc(c: u8, n: int) -> string {
	buf := make([]u8, n)
	for i in 0 ..< n { buf[i] = c }
	return string(buf)
}

@(test)
test_client_stream_result_size_before_decode :: proc(t: ^testing.T) {
	ep := make_test_addr(UOR_ENTRY_HEX)
	h := repeat_char_string('a', USER_OPERATION_BY_HASH_MAX_JSON_BYTES)
	defer delete(h)
	big_result := strings.concatenate({`"`, h, `"`})
	defer delete(big_result)
	big_reply := stream_test_reply(big_result, "1", "")
	defer delete(big_reply)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	ta := mem.tracking_allocator(&track)
	st := Stream_Test_Transport{response = big_reply}
	c := client_init(Custom_Transport{user = &st, send = stream_test_send}, ta)
	out, err := get_user_operation_by_hash(&c, types.Hash{}, nil, ta)
	testing.expect_value(t, err, Error(Decode_Error.Overflow))
	testing.expect(t, out == nil)
	testing.expect_value(t, track.total_allocation_count, i64(1))
	testing.expect_value(t, track.total_memory_allocated, i64(len(big_reply)))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	mem.tracking_allocator_destroy(&track)

	// No client allocation at all is needed before Overflow is reported.
	na := No_Alloc_State{body = transmute([]u8)big_reply, body_ptr = raw_data(big_reply), body_size = len(big_reply)}
	pa := runtime.Allocator{procedure = no_alloc_proc, data = &na}
	nt := No_Alloc_Transport{state = &na}
	c2 := client_init(Custom_Transport{user = &nt, send = no_alloc_send}, pa)
	out2, err2 := get_user_operation_by_hash(&c2, types.Hash{}, nil, pa)
	testing.expect_value(t, err2, Error(Decode_Error.Overflow))
	testing.expect(t, out2 == nil)
	testing.expect(t, !na.alloc_fail)

	// Envelope errors still win over Overflow.
	bad_big := strings.concatenate({`{"jsonrpc":"2.0","id":1,"result":"`, h})
	defer delete(bad_big)
	st_bad := Stream_Test_Transport{response = bad_big}
	c3 := client_init(Custom_Transport{user = &st_bad, send = stream_test_send}, context.allocator)
	_, err3 := get_user_operation_by_hash(&c3, types.Hash{}, nil, context.allocator)
	testing.expect_value(t, err3, Error(Decode_Error.Invalid_Json))

	wrong_id := stream_test_reply(big_result, "2", "")
	defer delete(wrong_id)
	st_id := Stream_Test_Transport{response = wrong_id}
	c4 := client_init(Custom_Transport{user = &st_id, send = stream_test_send}, context.allocator)
	_, err4 := get_user_operation_by_hash(&c4, types.Hash{}, nil, context.allocator)
	testing.expect_value(t, err4, Error(Decode_Error.Invalid_Id))

	// A small result in a long reply still decodes.
	small := `{"userOperation":{},"entryPoint":"` + UOR_ENTRY_HEX + `"}`
	pad := repeat_char_string('x', USER_OPERATION_BY_HASH_MAX_JSON_BYTES + 1024)
	defer delete(pad)
	b := strings.builder_make()
	strings.write_string(&b, `{"jsonrpc":"2.0","id":1,"result":`)
	strings.write_string(&b, small)
	strings.write_string(&b, `,"extra":"`)
	strings.write_string(&b, pad)
	strings.write_string(&b, `"}`)
	long_reply := strings.to_string(b)
	defer delete(long_reply)
	st_long := Stream_Test_Transport{response = long_reply}
	c5 := client_init(Custom_Transport{user = &st_long, send = stream_test_send}, context.allocator)
	got, err5 := get_user_operation_by_hash(&c5, types.Hash{}, ep, context.allocator)
	testing.expect(t, err5 == nil)
	if op, ok := got.?; ok {
		testing.expect_value(t, op.entry_point, ep)
		rr := op
		user_operation_by_hash_destroy(&rr, context.allocator)
	} else {
		testing.expect(t, false)
	}
}

@(private)
make_test_addr :: proc(hex: string) -> types.Address {
	a, err := parse_data_address(hex)
	if err != nil { panic("bad address") }
	return a
}
