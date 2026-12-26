// Allocation-failure sweep tests for EVM RPC request builders.
package evm_rpc

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "onaz:net/jsonrpc"
import types "onaz:chain/evm/types"

@(private)
Rpc_Alloc_State :: struct {
	track:   ^mem.Tracking_Allocator,
	fail_at: int,
	calls:   int,
}

@(private)
rpc_alloc_proc :: proc(
	ad: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Rpc_Alloc_State)(ad)
	is_alloc := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if is_alloc {
		idx := st.calls
		st.calls += 1
		if st.fail_at >= 0 && idx == st.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	backing := mem.tracking_allocator(st.track)
	return backing.procedure(backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(private)
rpc_alloc :: proc(st: ^Rpc_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = rpc_alloc_proc, data = st}
}

@(private)
Rpc_Send_State :: struct {
	called:        bool,
	calls_at_send: int,
	alloc_state:   ^Rpc_Alloc_State,
	response:      string,
}

@(private)
rpc_capture_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request
	st := (^Rpc_Send_State)(user)
	st.called = true
	st.calls_at_send = st.alloc_state.calls
	out, err := make([]u8, len(st.response), allocator)
	if err != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, st.response)
	return out, nil
}

@(test)
test_client_request_allocation_failure_sends_nothing :: proc(t: ^testing.T) {
	response := `{"jsonrpc":"2.0","id":1,"result":"0x2a"}`
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	ts := Rpc_Send_State{alloc_state = &state, response = response}
	c := client_init(Custom_Transport{user = &ts, send = rpc_capture_send})
	defer client_destroy(&c)
	v, err := chain_id(&c, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, v, u64(42))
	build_calls := ts.calls_at_send
	testing.expect(t, build_calls > 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	for fail_idx in 0 ..< build_calls {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rpc_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rpc_alloc(&state2)
		ts2 := Rpc_Send_State{alloc_state = &state2, response = response}
		c2 := client_init(Custom_Transport{user = &ts2, send = rpc_capture_send})
		_, err2 := chain_id(&c2, alloc2)
		testing.expect_value(t, err2, Error(Decode_Error.Allocation_Failed))
		testing.expect(t, !ts2.called)
		client_destroy(&c2)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(test)
test_call_request_growth_failure_sends_nothing :: proc(t: ^testing.T) {
	response := `{"jsonrpc":"2.0","id":1,"result":"0xdeadbeef"}`
	addr, aerr := types.address_from_hex("0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	testing.expect_value(t, aerr, .None)
	data := make([]u8, 512)
	defer delete(data)
	req := Call_Request{to = addr, data = data}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	ts := Rpc_Send_State{alloc_state = &state, response = response}
	c := client_init(Custom_Transport{user = &ts, send = rpc_capture_send})
	defer client_destroy(&c)
	out, err := call(&c, req, Block_Tag_Name.Latest, alloc)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(out), 4)
	if len(out) > 0 { delete(out, alloc) }
	build_calls := ts.calls_at_send
	testing.expect(t, build_calls > 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	for fail_idx in 0 ..< build_calls {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rpc_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rpc_alloc(&state2)
		ts2 := Rpc_Send_State{alloc_state = &state2, response = response}
		c2 := client_init(Custom_Transport{user = &ts2, send = rpc_capture_send})
		out2, err2 := call(&c2, req, Block_Tag_Name.Latest, alloc2)
		testing.expect_value(t, err2, Error(Decode_Error.Allocation_Failed))
		testing.expect_value(t, len(out2), 0)
		testing.expect(t, !ts2.called)
		client_destroy(&c2)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(test)
test_async_begin_allocation_failure_sweep :: proc(t: ^testing.T) {
	session, serr := async_session_init(4)
	testing.expect(t, serr == nil)
	defer async_session_destroy(&session)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	id, req, err := async_begin(&session, "eth_chainId", "[]", alloc)
	testing.expect(t, err == nil)
	total := state.calls
	testing.expect(t, total >= 1)
	delete(req, alloc)
	testing.expect(t, async_cancel(&session, id))
	testing.expect_value(t, len(track.allocation_map), 0)

	for fail_idx in 0 ..< total {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rpc_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rpc_alloc(&state2)
		bad_id, bad_req, bad_err := async_begin(&session, "eth_chainId", "[]", alloc2)
		testing.expect_value(t, bad_err, Error(Decode_Error.Allocation_Failed))
		testing.expect_value(t, bad_id, u64(0))
		testing.expect_value(t, len(bad_req), 0)
		testing.expect_value(t, async_session_len(&session), 0)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}

@(private)
build_balance_request_into :: proc(b: ^strings.Builder, addr: types.Address) {
	jsonrpc.request_begin(b, 7, "eth_getBalance")
	param_address(b, addr)
	param_block_tag(b, Block_Tag_Name.Latest)
	jsonrpc.request_end(b)
}

@(test)
test_balance_request_plain_builder_allocates_once :: proc(t: ^testing.T) {
	addr, aerr := types.address_from_hex("0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	testing.expect_value(t, aerr, .None)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	b := strings.builder_make(alloc)
	build_balance_request_into(&b, addr)
	testing.expect_value(t, state.calls, 1)
	testing.expect_value(t, cap(b.buf), int(jsonrpc.REQUEST_BEGIN_INITIAL_CAPACITY))
	testing.expect_value(t, strings.to_string(b), `{"jsonrpc":"2.0","id":7,"method":"eth_getBalance","params":["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","latest"]}`)
	strings.builder_destroy(&b)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_balance_request_growth_fails_at_each_step :: proc(t: ^testing.T) {
	addr, aerr := types.address_from_hex("0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	testing.expect_value(t, aerr, .None)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	state := Rpc_Alloc_State{track = &track, fail_at = -1}
	alloc := rpc_alloc(&state)
	rb: jsonrpc.Request_Builder
	jsonrpc.request_builder_init(&rb, alloc, 32)
	b := jsonrpc.request_builder_builder(&rb)
	build_balance_request_into(b, addr)
	build_calls := state.calls
	text, err := jsonrpc.request_builder_finish(&rb)
	testing.expect(t, err == nil)
	testing.expect(t, len(text) > 0)
	delete(text, alloc)
	jsonrpc.request_builder_destroy(&rb)
	total := state.calls
	testing.expect(t, build_calls > 1)
	testing.expect(t, total >= build_calls)
	testing.expect_value(t, len(track.allocation_map), 0)

	for fail_idx in 0 ..< total {
		track2: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track2, context.allocator)
		state2 := Rpc_Alloc_State{track = &track2, fail_at = fail_idx}
		alloc2 := rpc_alloc(&state2)
		rb2: jsonrpc.Request_Builder
		jsonrpc.request_builder_init(&rb2, alloc2, 32)
		b2 := jsonrpc.request_builder_builder(&rb2)
		build_balance_request_into(b2, addr)
		if fail_idx < build_calls {
			testing.expect(t, jsonrpc.request_builder_failed(&rb2))
		}
		bad, ferr := jsonrpc.request_builder_finish(&rb2)
		testing.expect(t, jsonrpc.request_builder_failed(&rb2))
		testing.expect_value(t, Error(generic_error(ferr)), Error(Decode_Error.Allocation_Failed))
		testing.expect_value(t, len(bad), 0)
		jsonrpc.request_builder_destroy(&rb2)
		testing.expect_value(t, len(track2.allocation_map), 0)
		testing.expect_value(t, len(track2.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track2)
	}
}
