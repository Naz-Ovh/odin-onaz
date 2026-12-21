package client

import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private, require_results)
async_read_test_encode_revert_string :: proc(message: string) -> ([]u8, abi.Error) {
	param_types := [1]abi.Abi_Type{abi.Type_String{}}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_String{value = message})}
	return abi.encode_params(param_types[:], values[:], context.allocator)
}

@(private, require_results)
async_read_test_revert_data_hex :: proc(selector: [4]u8, payload: []u8) -> string {
	hb := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&hb)
	strings.write_string(&hb, "0x")
	digits := types.HEX_DIGITS_LOWER
	for c in selector {
		strings.write_byte(&hb, digits[c >> 4])
		strings.write_byte(&hb, digits[c & 0x0f])
	}
	for c in payload {
		strings.write_byte(&hb, digits[c >> 4])
		strings.write_byte(&hb, digits[c & 0x0f])
	}
	data, _ := strings.clone(strings.to_string(hb), context.allocator)
	return data
}

@(test)
test_async_read_complete_decodes_revert_error :: proc(t: ^testing.T) {
	s, ierr := rpc.async_session_init(1)
	testing.expect(t, ierr == nil)
	defer rpc.async_session_destroy(&s)
	to := must_addr(ANVIL1_HEX)

	payload, perr := async_read_test_encode_revert_string("boom")
	testing.expect_value(t, perr, abi.Error.None)
	if perr == .None {
		defer delete(payload, context.allocator)
		response, rok := make_revert_response(abi.REVERT_ERROR_SELECTOR, payload, context.allocator)
		testing.expect(t, rok)
		if rok {
			defer delete(response, context.allocator)
			q := Async_Call_Query{to = to, calldata = []u8{0xa9, 0x05, 0x9c, 0xbb}}
			id, body, berr := async_read_begin(&s, async_call_request(&q))
			testing.expect(t, berr == nil)
			async_read_test_delete_bytes(body)
			raw, err := async_read_complete(&s, id, response)
			testing.expect(t, err != nil)
			testing.expect_value(t, len(raw), 0)
			if err != nil {
				rev, ok := err.(Revert)
				testing.expect(t, ok)
				if ok {
					testing.expect_value(t, rev.reason, "boom")
					msg, mok := rev.decoded.(abi.Revert_Error)
					testing.expect(t, mok && msg.message == "boom")
				}
				error_destroy(&err, context.allocator)
			}
		}
	}
}

@(test)
test_async_read_error_clone_nil_and_transport :: proc(t: ^testing.T) {
	testing.expect(t, async_read_error_clone(nil) == nil)

	transport_err: rpc.Error = rpc.Transport_Error.Custom_Failed
	tclone := async_read_error_clone(transport_err)
	testing.expect(t, is_transport_error(tclone, .Custom_Failed))
	error_destroy(&tclone)
}

@(test)
test_async_read_error_clone_rpc_error_owns_strings :: proc(t: ^testing.T) {
	// Revoke source ownership after cloning to prove the clone stands alone.
	msg_copy, _ := strings.clone("execution reverted", context.allocator)
	data_copy, _ := strings.clone("0x1234", context.allocator)
	borrowed: rpc.Error = rpc.Rpc_Error{code = 3, message = msg_copy, data = data_copy}
	plain_clone := async_read_error_clone(borrowed)
	if rerr, ok := plain_clone.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.message, "execution reverted")
		testing.expect_value(t, rerr.data, "0x1234")
	} else {
		testing.expect(t, false)
	}
	original := borrowed
	rpc.error_destroy(&original, context.allocator)
	if rerr, ok := plain_clone.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.message, "execution reverted")
		testing.expect_value(t, rerr.data, "0x1234")
	}
	error_destroy(&plain_clone, context.allocator)
}

@(test)
test_async_read_error_clone_short_revert_falls_back :: proc(t: ^testing.T) {
	msg_copy, _ := strings.clone("execution reverted", context.allocator)
	revert_data, _ := strings.clone("0x08c379a0", context.allocator)
	borrowed_revert: rpc.Error = rpc.Rpc_Error{
		code    = 3,
		message = msg_copy,
		data    = revert_data,
	}
	// Short revert payload is not decodable, so the clone keeps the Rpc_Error.
	revert_clone := async_read_error_clone(borrowed_revert)
	if rerr, ok := revert_clone.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.data, "0x08c379a0")
		testing.expect_value(t, rerr.message, "execution reverted")
	} else {
		testing.expect(t, false)
	}
	original := borrowed_revert
	rpc.error_destroy(&original, context.allocator)
	if rerr, ok := revert_clone.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.data, "0x08c379a0")
	}
	error_destroy(&revert_clone, context.allocator)
}

@(test)
test_async_read_error_clone_decodes_revert :: proc(t: ^testing.T) {
	rev_payload, rperr := async_read_test_encode_revert_string("boom")
	testing.expect_value(t, rperr, abi.Error.None)
	if rperr == .None {
		defer delete(rev_payload, context.allocator)
		rev_data := async_read_test_revert_data_hex(abi.REVERT_ERROR_SELECTOR, rev_payload)
		rev_msg, _ := strings.clone("execution reverted", context.allocator)
		borrowed: rpc.Error = rpc.Rpc_Error{code = 3, message = rev_msg, data = rev_data}
		ok_clone := async_read_error_clone(borrowed)
		if rev, ok := ok_clone.(Revert); ok {
			testing.expect_value(t, rev.reason, "boom")
		} else {
			testing.expect(t, false)
		}
		if rev, ok := ok_clone.(Revert); ok {
			testing.expect_value(t, rev.reason, "boom")
			msg, mok := rev.decoded.(abi.Revert_Error)
			testing.expect(t, mok && msg.message == "boom")
		}
		error_destroy(&ok_clone, context.allocator)
		orig := borrowed
		rpc.error_destroy(&orig, context.allocator)
	}
}

@(test)
test_async_read_error_clone_revert_oom :: proc(t: ^testing.T) {
	rev_payload, rperr := async_read_test_encode_revert_string("boom")
	testing.expect_value(t, rperr, abi.Error.None)
	if rperr == .None {
		defer delete(rev_payload, context.allocator)
		rev_data := async_read_test_revert_data_hex(abi.REVERT_ERROR_SELECTOR, rev_payload)
		rev_msg, _ := strings.clone("execution reverted", context.allocator)
		borrowed: rpc.Error = rpc.Rpc_Error{code = 3, message = rev_msg, data = rev_data}

		// OOM during revert decode is explicit, leaks nothing and leaves the
		// borrowed source intact; a later fail point still succeeds.
		saw_revert := false
		for fail_at in 0 ..< 8 {
			state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = fail_at}
			alloc := make_counting_allocator(&state)
			oom_clone := async_read_error_clone(borrowed, alloc)
			if ce, ok := oom_clone.(Client_Error); ok {
				testing.expect_value(t, ce, .Alloc_Failed)
			} else if rev, rok := oom_clone.(Revert); rok {
				saw_revert = true
				testing.expect_value(t, rev.reason, "boom")
			} else {
				testing.expect(t, false)
			}
			error_destroy(&oom_clone, alloc)
			src, sok := borrowed.(rpc.Rpc_Error)
			testing.expect(t, sok && src.message == "execution reverted" && src.data == rev_data)
		}
		testing.expect(t, saw_revert)

		orig := borrowed
		rpc.error_destroy(&orig, context.allocator)
	}
}

@(test)
test_async_read_error_clone_oom_owns_and_frees :: proc(t: ^testing.T) {
	msg, _ := strings.clone("execution reverted", context.allocator)
	data, _ := strings.clone("0x1234", context.allocator)
	borrowed: rpc.Error = rpc.Rpc_Error{code = -32000, message = msg, data = data}
	defer {
		orig := borrowed
		rpc.error_destroy(&orig, context.allocator)
	}

	// fail_at 0: message clone fails; fail_at 1: data clone fails and the
	// already-cloned message must be freed.
	for fail_at in 0 ..< 2 {
		state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = fail_at}
		alloc := make_counting_allocator(&state)
		clone := async_read_error_clone(borrowed, alloc)
		testing.expect(t, is_client_error(clone, .Alloc_Failed))
		error_destroy(&clone, alloc)
	}

	// Enough budget: the clone owns independent strings.
	state := Async_Read_Test_Alloc_State{backing = context.allocator, fail_at = 8}
	alloc := make_counting_allocator(&state)
	clone := async_read_error_clone(borrowed, alloc)
	rerr, ok := clone.(rpc.Rpc_Error)
	testing.expect(t, ok && rerr.code == -32000 && rerr.message == "execution reverted" && rerr.data == "0x1234")
	error_destroy(&clone, alloc)

	src, sok := borrowed.(rpc.Rpc_Error)
	testing.expect(t, sok && src.message == "execution reverted" && src.data == "0x1234")
}
