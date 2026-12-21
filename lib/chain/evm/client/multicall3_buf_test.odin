package client

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
MCBUF_TEST_ZERO :: "0000000000000000000000000000000000000000000000000000000000000000"
@(private)
MCBUF_TEST_W32 :: "0000000000000000000000000000000000000000000000000000000000000020"
@(private)
MCBUF_TEST_W1 :: "0000000000000000000000000000000000000000000000000000000000000001"
@(private)
MCBUF_TEST_W64 :: "0000000000000000000000000000000000000000000000000000000000000040"
@(private)
MCBUF_TEST_W60 :: "0000000000000000000000000000000000000000000000000000000000000060"
@(private)
MCBUF_TEST_W4 :: "0000000000000000000000000000000000000000000000000000000000000004"
@(private)
MCBUF_TEST_WTRUE :: "0000000000000000000000000000000000000000000000000000000000000001"
@(private)
MCBUF_TEST_WTARGET :: "0000000000000000000000001111111111111111111111111111111111111111"

@(private)
mc_buf_test_addr :: proc(last: u8) -> types.Address {
	addr: types.Address
	for i in 0 ..< len(addr) {
		addr[i] = last
	}
	return addr
}

@(private, require_results)
mc_buf_make_result_wire :: proc(
	results: []Multicall3_Result_View,
	allocator := context.allocator,
) -> ([]u8, abi.Error) {
	components := [2]abi.Abi_Param{
		{name = "success", type = abi.Type_Bool{}},
		{name = "returnData", type = abi.Type_Bytes{}},
	}
	fields := make([][2]abi.Abi_Value, len(results), allocator)
	defer delete(fields, allocator)
	items := make([]abi.Abi_Value, len(results), allocator)
	defer delete(items, allocator)
	for result, i in results {
		fields[i][0] = abi.Abi_Value(abi.Val_Bool{value = result.success})
		fields[i][1] = abi.Abi_Value(abi.Val_Bytes{data = result.return_data})
		items[i] = abi.Abi_Value(abi.Val_Tuple{fields = fields[i][:]})
	}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items})}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	return abi.encode_params(param_types[:], values[:], allocator)
}

@(private)
mc_buf_expect_abi_error :: proc(t: ^testing.T, err: Error, want: abi.Error) {
	testing.expect(t, err != nil)
	if err == nil {
		return
	}
	got, ok := err.(abi.Error)
	testing.expect(t, ok)
	if ok {
		testing.expect_value(t, got, want)
	}
}

@(private)
mc_buf_expect_client_error :: proc(t: ^testing.T, err: Error, want: Client_Error) {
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

@(test)
test_multicall3_buf_calldata_vectors_and_abi_parity :: proc(t: ^testing.T) {
	target := mc_buf_test_addr(0x99)
	empty: []u8
	d1 := []u8{0xde}
	d4 := []u8{0xde, 0xad, 0xbe, 0xef}
	d32: [32]u8
	for i in 0 ..< len(d32) {
		d32[i] = u8(i + 1)
	}
	d33: [33]u8
	for i in 0 ..< len(d33) {
		d33[i] = u8(0xa0 + i)
	}
	call_sets := []struct {
		calls: []Multicall3_Call,
	}{
		{[]Multicall3_Call{}},
		{[]Multicall3_Call{{
			target = target, allow_failure = true, call_data = d4,
		}}},
		{[]Multicall3_Call{
			{target = mc_buf_test_addr(0x22), allow_failure = false, call_data = empty},
			{target = mc_buf_test_addr(0x33), allow_failure = true, call_data = d1},
			{target = mc_buf_test_addr(0x44), allow_failure = false, call_data = d32[:]},
			{target = mc_buf_test_addr(0x55), allow_failure = true, call_data = d33[:]},
		}},
	}
	buf: [2048]u8
	for set in call_sets {
		existing, cerr := multicall3_aggregate3_calldata(set.calls, context.allocator)
		testing.expect(t, cerr == nil)
		if cerr != nil {
			continue
		}
		defer delete(existing, context.allocator)
		required, rerr := multicall3_aggregate3_required_bytes(set.calls)
		testing.expect(t, rerr == nil)
		if rerr != nil {
			continue
		}
		testing.expect_value(t, required, len(existing))
		out, oerr := multicall3_aggregate3_calldata_buf(set.calls, buf[:required])
		testing.expect(t, oerr == nil)
		if oerr != nil {
			continue
		}
		testing.expect_value(t, len(out), len(existing))
		testing.expect_value(t, string(out), string(existing))
	}

	// Deterministic empty-call vector: selector, offset 32, length 0.
	zero_want := "82ad56cb" + MCBUF_TEST_W32 + MCBUF_TEST_ZERO
	zero_out, zero_err := multicall3_aggregate3_calldata_buf({}, buf[:68])
	testing.expect(t, zero_err == nil)
	if zero_err == nil {
		hex_buf: [256]u8
		n, herr := types.hex_encode_buf(zero_out, hex_buf[:])
		testing.expect_value(t, herr, types.Error.None)
		testing.expect_value(t, string(hex_buf[:n]), zero_want)
	}

	// Deterministic one-call vector: target 0x11..11, allowFailure true,
	// callData 0xdeadbeef padded to 32 bytes.
	one_calls := []Multicall3_Call{{
		target = mc_buf_test_addr(0x11),
		allow_failure = true,
		call_data = d4,
	}}
	one_want := "82ad56cb" + MCBUF_TEST_W32 + MCBUF_TEST_W1 + MCBUF_TEST_W32 +
		MCBUF_TEST_WTARGET + MCBUF_TEST_WTRUE + MCBUF_TEST_W60 + MCBUF_TEST_W4 +
		"deadbeef" + MCBUF_TEST_ZERO[:56]
	one_out, one_err := multicall3_aggregate3_calldata_buf(one_calls, buf[:260])
	testing.expect(t, one_err == nil)
	if one_err == nil {
		hex_buf: [600]u8
		n, herr := types.hex_encode_buf(one_out, hex_buf[:])
		testing.expect_value(t, herr, types.Error.None)
		testing.expect_value(t, string(hex_buf[:n]), one_want)
	}
}

@(test)
test_multicall3_buf_encode_errors_leave_dst_untouched :: proc(t: ^testing.T) {
	target := mc_buf_test_addr(0x77)
	call_data := []u8{0x01, 0x02, 0x03, 0x04}
	calls := []Multicall3_Call{{target = target, allow_failure = true, call_data = call_data}}
	required, rerr := multicall3_aggregate3_required_bytes(calls)
	testing.expect(t, rerr == nil)
	if rerr != nil {
		return
	}
	dst: [512]u8
	for i in 0 ..< len(dst) {
		dst[i] = 0xa5
	}
	short, serr := multicall3_aggregate3_calldata_buf(calls, dst[:required - 1])
	testing.expect(t, short == nil)
	mc_buf_expect_abi_error(t, serr, .Buffer_Too_Small)
	for b in dst {
		testing.expect_value(t, b, u8(0xa5))
	}

	// Destination aliases borrowed callData: reject before any write.
	alias_buf: [512]u8
	for i in 0 ..< len(alias_buf) {
		alias_buf[i] = 0x5a
	}
	alias_call := []Multicall3_Call{{
		target = target,
		allow_failure = false,
		call_data = alias_buf[:4],
	}}
	aliased, aerr := multicall3_aggregate3_calldata_buf(alias_call, alias_buf[:required])
	testing.expect(t, aliased == nil)
	mc_buf_expect_client_error(t, aerr, .Invalid_Params)
	for b in alias_buf {
		testing.expect_value(t, b, u8(0x5a))
	}

	// Checked layout rejects every boundary overflow before touching buffers.
	empty_calls := []Multicall3_Call{{target = target, allow_failure = false}}
	_, lerr_under := mcbuf_layout(empty_calls, 100)
	mc_buf_expect_abi_error(t, lerr_under, .Out_Of_Range)
	_, lerr := mcbuf_layout(empty_calls, 227)
	mc_buf_expect_abi_error(t, lerr, .Out_Of_Range)
	_, lerr2 := mcbuf_layout(empty_calls, 228)
	testing.expect(t, lerr2 == nil)
	one_byte := []u8{1}
	one_byte_calls := []Multicall3_Call{{target = target, call_data = one_byte}}
	_, lerr3 := mcbuf_layout(one_byte_calls, 259)
	mc_buf_expect_abi_error(t, lerr3, .Out_Of_Range)
	_, lerr4 := mcbuf_layout(one_byte_calls, 260)
	testing.expect(t, lerr4 == nil)
	_, lerr5 := mcbuf_layout(empty_calls, 68)
	mc_buf_expect_abi_error(t, lerr5, .Out_Of_Range)
	_, lerr6 := mcbuf_layout(empty_calls, -1)
	mc_buf_expect_abi_error(t, lerr6, .Out_Of_Range)
	_, perr := mcbuf_round_padded(~u64(0), ~u64(0))
	mc_buf_expect_abi_error(t, perr, .Out_Of_Range)
}

@(test)
test_multicall3_buf_decode_strict_views_and_counts :: proc(t: ^testing.T) {
	payload_a := []u8{0x01, 0x02}
	payload_b: [33]u8
	for i in 0 ..< len(payload_b) {
		payload_b[i] = u8(0x40 + i)
	}
	want := []Multicall3_Result_View{
		{success = true, return_data = nil},
		{success = false, return_data = payload_a},
		{success = true, return_data = payload_b[:]},
	}
	wire, werr := mc_buf_make_result_wire(want, context.allocator)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	views: [3]Multicall3_Result_View
	for i in 0 ..< len(views) {
		views[i] = Multicall3_Result_View{success = true, return_data = wire[:1]}
	}
	one_empty_calls := []Multicall3_Call{{target = mc_buf_test_addr(0x12), call_data = nil}}
	tmp_buf: [228]u8

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	got, gerr := multicall3_decode_aggregate3_view(wire, 3, views[:])
	enc, enc_err := multicall3_aggregate3_calldata_buf(one_empty_calls, tmp_buf[:])
	required, req_err := multicall3_aggregate3_required_bytes(one_empty_calls)
	context.allocator = old
	testing.expect(t, gerr == nil)
	if gerr == nil {
		testing.expect_value(t, len(got), 3)
		for i in 0 ..< 3 {
			testing.expect_value(t, got[i].success, want[i].success)
			testing.expect_value(t, string(got[i].return_data), string(want[i].return_data))
			if len(got[i].return_data) > 0 {
				base := uintptr(raw_data(wire))
				ptr := uintptr(raw_data(got[i].return_data))
				testing.expect(t, ptr >= base && ptr < base + uintptr(len(wire)))
			}
		}
	}
	testing.expect(t, enc_err == nil && enc != nil)
	testing.expect(t, req_err == nil && required == 228)
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	// Expected count and output capacity checks do not write dst.
	sentinel := Multicall3_Result_View{success = true, return_data = wire[:1]}
	dst: [3]Multicall3_Result_View
	for i in 0 ..< len(dst) {
		dst[i] = sentinel
	}
	_, count_err := multicall3_decode_aggregate3_view(wire, 2, dst[:])
	mc_buf_expect_abi_error(t, count_err, .Invalid_Length)
	_, cap_err := multicall3_decode_aggregate3_view(wire, 3, dst[:2])
	mc_buf_expect_abi_error(t, cap_err, .Buffer_Too_Small)
	_, neg_err := multicall3_decode_aggregate3_view(wire, -1, dst[:])
	mc_buf_expect_client_error(t, neg_err, .Invalid_Params)
	for view in dst {
		testing.expect_value(t, view.success, sentinel.success)
		testing.expect_value(t, raw_data(view.return_data), raw_data(sentinel.return_data))
		testing.expect_value(t, len(view.return_data), len(sentinel.return_data))
	}

	// Empty result set is exactly offset 32 plus length 0.
	empty_wire := [64]u8{}
	empty_wire[31] = 32
	empty_views, empty_err := multicall3_decode_aggregate3_view(empty_wire[:], 0, dst[:0])
	testing.expect(t, empty_err == nil && len(empty_views) == 0)
}

@(private)
mc_buf_check_unchanged :: proc(
	t: ^testing.T,
	dst: []Multicall3_Result_View,
	sentinel: Multicall3_Result_View,
) {
	for view in dst {
		testing.expect_value(t, view.success, sentinel.success)
		testing.expect_value(t, raw_data(view.return_data), raw_data(sentinel.return_data))
		testing.expect_value(t, len(view.return_data), len(sentinel.return_data))
	}
}

@(private)
mc_buf_expect_bad :: proc(
	t: ^testing.T,
	data: []u8,
	expected: int,
	dst: []Multicall3_Result_View,
	sentinel: Multicall3_Result_View,
	want: abi.Error,
) {
	for i in 0 ..< len(dst) {
		dst[i] = sentinel
	}
	_, err := multicall3_decode_aggregate3_view(data, expected, dst)
	mc_buf_expect_abi_error(t, err, want)
	mc_buf_check_unchanged(t, dst, sentinel)
}

@(test)
test_multicall3_buf_decode_rejects_malformed_and_never_writes :: proc(t: ^testing.T) {
	payload := []u8{1, 2, 3, 4}
	base_wire, werr := mc_buf_make_result_wire(
		[]Multicall3_Result_View{{success = true, return_data = payload}},
		context.allocator,
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(base_wire, context.allocator)
	wire: [512]u8
	dst: [2]Multicall3_Result_View
	sentinel := Multicall3_Result_View{success = true, return_data = []u8{9, 8, 7}}

	// One result wire has fixed canonical field positions.
	copy(wire[:], base_wire)
	mc_buf_expect_bad(t, wire[:0], 1, dst[:1], sentinel, .Input_Too_Short)
	mc_buf_expect_bad(t, wire[:31], 1, dst[:1], sentinel, .Input_Too_Short)
	// Top offset must be exactly 32.
	wire[31] = 64
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	copy(wire[:], base_wire)
	wire[0] = 1
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	// Count high bytes and count mismatch.
	copy(wire[:], base_wire)
	wire[32] = 1
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Length)
	copy(wire[:], base_wire)
	wire[32] = 2
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Length)
	// Count claims more heads than existing bytes.
	copy(wire[:], base_wire)
	wire[63] = 2
	mc_buf_expect_bad(t, wire[:96], 2, dst[:2], sentinel, .Input_Too_Short)
	// Array element offset: wrong, unaligned, overlapping the head.
	copy(wire[:], base_wire)
	wire[95] = 64
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	copy(wire[:], base_wire)
	wire[95] = 33
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	copy(wire[:], base_wire)
	wire[95] = 0
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	// Tuple bool word padding and bool value.
	copy(wire[:], base_wire)
	wire[96] = 1
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Padding)
	copy(wire[:], base_wire)
	wire[127] = 2
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Bool)
	// Bytes offset must equal the 64-byte tuple head; 32 overlaps bool word.
	copy(wire[:], base_wire)
	wire[159] = 32
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Offset)
	// Bytes length high byte, oversized length, and missing tail bytes.
	copy(wire[:], base_wire)
	wire[160] = 1
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Length)
	copy(wire[:], base_wire)
	wire[191] = 33
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Input_Too_Short)
	copy(wire[:], base_wire)
	mc_buf_expect_bad(t, wire[:len(base_wire) - 1], 1, dst[:1], sentinel, .Input_Too_Short)
	// Nonzero bytes padding and trailing bytes.
	copy(wire[:], base_wire)
	wire[196] = 1
	mc_buf_expect_bad(t, wire[:len(base_wire)], 1, dst[:1], sentinel, .Invalid_Padding)
	copy(wire[:], base_wire)
	wire[len(base_wire)] = 0
	mc_buf_expect_bad(t, wire[:len(base_wire) + 1], 1, dst[:1], sentinel, .Invalid_Length)
	// Truncated tuple head after a valid-looking offset.
	copy(wire[:], base_wire)
	mc_buf_expect_bad(t, wire[:len(base_wire) - 1], 1, dst[:1], sentinel, .Input_Too_Short)
}

@(test)
test_multicall3_buf_decode_rejects_overlapping_result_tails :: proc(t: ^testing.T) {
	payload := []u8{1, 2, 3, 4}
	wire, werr := mc_buf_make_result_wire(
		[]Multicall3_Result_View{
			{success = true, return_data = payload},
			{success = false, return_data = nil},
		},
		context.allocator,
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	testing.expect_value(t, len(wire), 352)
	dst: [2]Multicall3_Result_View
	sentinel := Multicall3_Result_View{success = true, return_data = []u8{9, 8, 7}}
	// The second dynamic tail may not overlap the first, point into it, or
	// leave a gap before its canonical cursor.
	wire[127] = 64
	mc_buf_expect_bad(t, wire, 2, dst[:], sentinel, .Invalid_Offset)
	wire[127] = 160
	mc_buf_expect_bad(t, wire, 2, dst[:], sentinel, .Invalid_Offset)
	wire[127] = 224
	mc_buf_expect_bad(t, wire, 2, dst[:], sentinel, .Invalid_Offset)
}
