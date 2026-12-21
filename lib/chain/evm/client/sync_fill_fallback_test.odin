package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private, require_results)
sync_fill_auto_req :: proc(to: types.Address) -> Tx_Request {
	return Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		chain_id  = u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
	}
}

@(private)
sync_fill_track_clean :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_sync_fill_auto_fee_history_32601_fallback_cleanup :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found","data":"detail"}}`,
		},
		{
			method   = "eth_gasPrice",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x5"}`,
		},
	}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	filled, err := fill_tx(&c, sync_fill_auto_req(to), alloc)
	testing.expect(t, err == nil)
	if err == nil {
		leg, ok := filled.(tx.Legacy_Tx)
		testing.expect(t, ok)
		if ok {
			testing.expect(t, types.u256_eq(leg.gas_price, types.u256_from_u64(5)))
		}
	}
	tx.tx_destroy(&filled, alloc)
	error_destroy(&err, alloc)
	sync_fill_track_clean(t, &track)
}

@(test)
test_sync_fill_explicit_fee_history_32601_retained :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found","data":"detail"}}`,
		},
	}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	req := sync_fill_auto_req(to)
	req.kind = tx.Tx_Type.Eip_1559
	_, err := fill_tx(&c, req, alloc)
	testing.expect(t, err != nil)
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32601))
		testing.expect_value(t, rerr.message, "Method not found")
		testing.expect_value(t, rerr.data, "detail")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&err, alloc)
	sync_fill_track_clean(t, &track)
}

@(test)
test_sync_fill_fee_history_transport_error_retained :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	mock := rpc.Mock_Transport{}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	_, err := fill_tx(&c, sync_fill_auto_req(to))
	testing.expect(t, err != nil)
	if terr, ok := err.(rpc.Transport_Error); ok {
		testing.expect_value(t, terr, rpc.Transport_Error.Not_Found)
	} else {
		testing.expect(t, false)
	}
	testing.expect(t, strings.contains(string(rec.last_request), "eth_feeHistory"))
	testing.expect(t, !strings.contains(string(rec.last_request), "eth_gasPrice"))
	error_destroy(&err, context.allocator)
}

@(test)
test_sync_fill_fee_history_invalid_data_retained :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	Bad_Case :: struct {
		raw:      string,
		want_err: rpc.Decode_Error,
	}
	cases := [?]Bad_Case{
		{
			`{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1"],"gasUsedRatio":[0.5]}}`,
			.Invalid_Quantity,
		},
		{
			`{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5],"reward":[["0x1","0x2"]]}}`,
			.Invalid_Quantity,
		},
		{
			`{"jsonrpc":"2.0","id":1,"result":"not-json-object"}`,
			.Wrong_Type,
		},
	}
	for c in cases {
		mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
			method   = "eth_feeHistory",
			params   = "",
			response = c.raw,
		}}}
		rec := Recording_Transport{mock = mock, allocator = context.allocator}
		defer if len(rec.last_request) > 0 {
			delete(rec.last_request, rec.allocator)
		}
		transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
		client := client_init(rpc.client_init(transport))
		_, err := fill_tx(&client, sync_fill_auto_req(to))
		testing.expect(t, err != nil)
		if derr, ok := err.(rpc.Decode_Error); ok {
			testing.expect_value(t, derr, c.want_err)
		} else {
			testing.expect(t, false)
		}
		testing.expect(t, strings.contains(string(rec.last_request), "eth_feeHistory"))
		testing.expect(t, !strings.contains(string(rec.last_request), "eth_gasPrice"))
		error_destroy(&err, context.allocator)
		client_destroy(&client)
	}
}

@(private)
Sync_Fill_OOM_Alloc_State :: struct {
	backing: runtime.Allocator,
	armed:   bool,
}

// sync_fill_oom_alloc fails the feeHistory baseFeePerGas U256[2] decode
// allocation once the transport has returned a response.
@(private)
sync_fill_oom_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := cast(^Sync_Fill_OOM_Alloc_State)(allocator_data)
	if st.armed &&
		(mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) &&
		size == 2 * size_of(types.U256) {
		return nil, .Out_Of_Memory
	}
	return st.backing.procedure(
		st.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(private)
sync_fill_oom_send :: proc(
	user: rawptr,
	request: []u8,
	allocator: runtime.Allocator,
) -> ([]u8, rpc.Error) {
	state := cast(^Sync_Fill_OOM_Send_State)(user)
	out, aerr := make([]u8, len(state.response), allocator)
	if aerr != nil {
		return nil, rpc.Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)state.response)
	state.alloc_state.armed = true
	return out, nil
}

@(private)
Sync_Fill_OOM_Send_State :: struct {
	response:    string,
	alloc_state: ^Sync_Fill_OOM_Alloc_State,
}

@(test)
test_sync_fill_fee_history_allocation_failure_retained :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc_state := Sync_Fill_OOM_Alloc_State{backing = mem.tracking_allocator(&track)}
	alloc := runtime.Allocator{procedure = sync_fill_oom_alloc_proc, data = &alloc_state}
	send_state := Sync_Fill_OOM_Send_State{
		response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5]}}`,
		alloc_state = &alloc_state,
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &send_state, send = sync_fill_oom_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	req := sync_fill_auto_req(to)
	req.max_priority_fee_per_gas = types.u256_from_u64(7)
	_, err := fill_tx(&c, req, alloc)
	testing.expect(t, err != nil)
	if derr, ok := err.(rpc.Decode_Error); ok {
		testing.expect_value(t, derr, rpc.Decode_Error.Allocation_Failed)
	} else {
		testing.expect(t, false)
	}
	error_destroy(&err, alloc)
	sync_fill_track_clean(t, &track)
}

@(private)
sync_fill_priority_bad_reward_case :: proc(
	t: ^testing.T,
	to: types.Address,
	priority_response: string,
	probe_response: string,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_maxPriorityFeePerGas",
			params   = "",
			response = priority_response,
		},
		{
			method   = "eth_feeHistory",
			params   = "",
			response = probe_response,
		},
	}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	req := sync_fill_auto_req(to)
	req.kind = tx.Tx_Type.Eip_1559
	req.max_fee_per_gas = types.u256_from_u64(200)
	_, err := fill_tx(&c, req, alloc)
	testing.expect(t, err != nil)
	if rerr, ok := err.(rpc.Rpc_Error); ok {
		testing.expect_value(t, rerr.code, i64(-32010))
		testing.expect_value(t, rerr.message, "priority original")
		testing.expect_value(t, rerr.data, "orig-data")
	} else {
		testing.expect(t, false)
	}
	error_destroy(&err, alloc)
	sync_fill_track_clean(t, &track)
}

@(test)
test_sync_fill_priority_fallback_bad_reward_preserves_priority_error :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	priority_err := `{"jsonrpc":"2.0","id":1,"error":{"code":-32010,"message":"priority original","data":"orig-data"}}`
	bad_reward := `{"jsonrpc":"2.0","id":2,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5],"reward":[["0x1","0x2"]]}}`
	no_reward := `{"jsonrpc":"2.0","id":2,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x2"],"gasUsedRatio":[0.5]}}`
	probe_err := `{"jsonrpc":"2.0","id":2,"error":{"code":-32011,"message":"probe failed","data":"probe-data"}}`
	sync_fill_priority_bad_reward_case(t, to, priority_err, bad_reward)
	sync_fill_priority_bad_reward_case(t, to, priority_err, no_reward)
	sync_fill_priority_bad_reward_case(t, to, priority_err, probe_err)
}
