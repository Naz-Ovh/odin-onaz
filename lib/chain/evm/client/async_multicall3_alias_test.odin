package client

import "core:testing"
import abi "onaz:chain/evm/abi"

@(private)
Async_Mc3_Alias_Buf :: struct #raw_union {
	bytes: [1024]u8,
	views: [16]Multicall3_Result_View,
	calls: [8]Multicall3_Call,
}

@(test)
test_async_multicall3_borrowed_rejects_scratch_aliases_before_writes :: proc(t: ^testing.T) {
	payload := []u8{1, 2, 3, 4}
	wire, werr := async_mc3_result_wire(
		[]Multicall3_Result_View{{success = true, return_data = payload}},
		context.allocator,
	)
	testing.expect_value(t, werr, abi.Error.None)
	if werr != .None {
		return
	}
	defer delete(wire, context.allocator)
	response := async_mc3_json_result(wire, context.allocator)
	defer async_mc3_test_delete_string(response, context.allocator)
	base_calls := []Multicall3_Call{{target = async_mc3_addr(1), allow_failure = false}}
	q := async_mc3_test_query(base_calls)

	// bytes_dst aliases views_dst.
	buf: Async_Mc3_Alias_Buf
	for i in 0 ..< len(buf.bytes) {
		buf.bytes[i] = 0x5a
	}
	views_other: [1]Multicall3_Result_View
	_ = views_other
	_, err_views := async_multicall3_decode_borrowed(&q, response, buf.bytes[:], buf.views[:1])
	async_mc3_expect_client_error(t, err_views, .Invalid_Params)
	for b in buf.bytes {
		testing.expect_value(t, b, u8(0x5a))
	}

	// bytes_dst aliases raw JSON input.
	buf = {}
	for i in 0 ..< len(response) {
		buf.bytes[i] = response[i]
	}
	raw_alias := string(buf.bytes[:len(response)])
	views_sep: [1]Multicall3_Result_View
	_, err_raw_bytes := async_multicall3_decode_borrowed(
		&q, raw_alias, buf.bytes[:], views_sep[:],
	)
	async_mc3_expect_client_error(t, err_raw_bytes, .Invalid_Params)
	testing.expect_value(t, string(buf.bytes[:len(response)]), response)

	// views_dst aliases raw JSON input.
	buf = {}
	for i in 0 ..< len(response) {
		buf.bytes[i] = response[i]
	}
	raw_alias = string(buf.bytes[:len(response)])
	bytes_sep: [512]u8
	_, err_raw_views := async_multicall3_decode_borrowed(
		&q, raw_alias, bytes_sep[:], buf.views[:1],
	)
	async_mc3_expect_client_error(t, err_raw_views, .Invalid_Params)
	testing.expect_value(t, string(buf.bytes[:len(response)]), response)

	// bytes_dst aliases q.calls descriptors; allowFailure must stay immutable.
	buf = {}
	buf.calls[0] = Multicall3_Call{
		target = async_mc3_addr(1),
		allow_failure = false,
		call_data = payload,
	}
	call_alias_q := async_mc3_test_query(buf.calls[:1])
	before_ptr := raw_data(buf.calls[0].call_data)
	_, err_calls_bytes := async_multicall3_decode_borrowed(
		&call_alias_q, response, buf.bytes[:], views_sep[:],
	)
	async_mc3_expect_client_error(t, err_calls_bytes, .Invalid_Params)
	testing.expect(t, buf.calls[0].allow_failure == false)
	testing.expect(t, raw_data(buf.calls[0].call_data) == before_ptr)

	// views_dst aliases q.calls descriptors.
	buf = {}
	buf.calls[0] = Multicall3_Call{
		target = async_mc3_addr(2),
		allow_failure = false,
		call_data = payload,
	}
	call_alias_q = async_mc3_test_query(buf.calls[:1])
	_, err_calls_views := async_multicall3_decode_borrowed(
		&call_alias_q, response, bytes_sep[:], buf.views[:1],
	)
	async_mc3_expect_client_error(t, err_calls_views, .Invalid_Params)
	testing.expect(t, buf.calls[0].allow_failure == false && buf.calls[0].target == async_mc3_addr(2))

	// bytes_dst aliases q.calls[0].call_data.
	data_buf: [256]u8
	data_buf[0] = 0x77
	call_data_q := async_mc3_test_query([]Multicall3_Call{{
		target = async_mc3_addr(3),
		allow_failure = false,
		call_data = data_buf[:1],
	}})
	_, err_call_data := async_multicall3_decode_borrowed(
		&call_data_q, response, data_buf[:], views_sep[:],
	)
	async_mc3_expect_client_error(t, err_call_data, .Invalid_Params)
	testing.expect_value(t, data_buf[0], u8(0x77))
}
