package client

import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(test)
test_erc20_calldata_known_bytes :: proc(t: ^testing.T) {
	from := must_addr(ANVIL0_HEX)
	to := must_addr(ANVIL1_HEX)
	amount := types.u256_from_u64(1_000_000)

	transfer, terr := erc20_transfer_calldata(to, amount, context.allocator)
	testing.expect(t, terr == nil)
	if terr == nil {
		defer delete(transfer, context.allocator)
		testing.expect_value(t, len(transfer), 68)
		want := "a9059cbb" +
			"00000000000000000000000070997970c51812dc3a010c7d01b50e0d17dc79c8" +
			"00000000000000000000000000000000000000000000000000000000000f4240"
		buf: [136]u8
		n, herr := types.hex_encode_buf(transfer, buf[:])
		testing.expect_value(t, herr, types.Error.None)
		testing.expect_value(t, string(buf[:n]), want)
		testing.expect_value(t, transfer[0], u8(0xa9))
		testing.expect_value(t, transfer[1], u8(0x05))
		testing.expect_value(t, transfer[2], u8(0x9c))
		testing.expect_value(t, transfer[3], u8(0xbb))
	}

	balance, berr := erc20_balance_of_calldata(from, context.allocator)
	testing.expect(t, berr == nil)
	if berr == nil {
		defer delete(balance, context.allocator)
		testing.expect_value(t, len(balance), 36)
		testing.expect_value(t, balance[0], u8(0x70))
		testing.expect_value(t, balance[1], u8(0xa0))
		testing.expect_value(t, balance[2], u8(0x82))
		testing.expect_value(t, balance[3], u8(0x31))
	}

	token := must_addr("0x5FbDB2315678afecb367f032d93F642f64180aa3")
	req, rerr := erc20_transfer_request(token, to, amount, context.allocator)
	testing.expect(t, rerr == nil)
	if rerr == nil {
		testing.expect(t, req.to.? == token)
		data, dok := req.data.?
		testing.expect(t, dok && len(data) == 68)
		tx_request_destroy(&req, context.allocator)
	}
}

@(test)
test_erc20_high_level_balance_of :: proc(t: ^testing.T) {
	token := must_addr("0x5FbDB2315678afecb367f032d93F642f64180aa3")
	owner := must_addr(ANVIL0_HEX)
	response := `{"jsonrpc":"2.0","id":1,"result":"0x00000000000000000000000000000000000000000000000000000000000003e8"}`
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = response,
	}}}
	c := client_init(rpc.client_init(mock))
	defer client_destroy(&c)
	bal, err := erc20_balance_of(&c, token, owner, rpc.Block_Tag_Name.Latest, context.allocator)
	testing.expect(t, err == nil)
	if err == nil {
		testing.expect(t, types.u256_eq(bal, types.u256_from_u64(1000)))
	} else {
		error_destroy(&err, context.allocator)
	}
}

@(private, require_results)
make_multicall_return :: proc(ret_bytes: []u8, allocator := context.allocator) -> ([]u8, abi.Error) {
	components := [2]abi.Abi_Param{
		{name = "success", type = abi.Type_Bool{}},
		{name = "returnData", type = abi.Type_Bytes{}},
	}
	fields := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Bool{value = true}),
		abi.Abi_Value(abi.Val_Bytes{data = ret_bytes}),
	}
	items := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Tuple{fields = fields[:]})}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items[:]})}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	return abi.encode_params(param_types[:], values[:], allocator)
}

@(test)
test_multicall3_aggregate3_encode_decode :: proc(t: ^testing.T) {
	target := must_addr(ANVIL1_HEX)
	call_data := []u8{0x70, 0xa0, 0x82, 0x31}
	calls := []Multicall3_Call{{
		target        = target,
		allow_failure = true,
		call_data     = call_data,
	}}
	calldata, cerr := multicall3_aggregate3_calldata(calls, context.allocator)
	testing.expect(t, cerr == nil)
	if cerr == nil {
		defer delete(calldata, context.allocator)
		selector := abi.function_selector("aggregate3((address,bool,bytes)[])")
		testing.expect_value(t, calldata[0], selector[0])
		testing.expect_value(t, calldata[1], selector[1])
		testing.expect_value(t, calldata[2], selector[2])
		testing.expect_value(t, calldata[3], selector[3])
		testing.expect_value(t, calldata[0], u8(0x82))
		testing.expect_value(t, calldata[1], u8(0xad))
		testing.expect_value(t, calldata[2], u8(0x56))
		testing.expect_value(t, calldata[3], u8(0xcb))

		components := [3]abi.Abi_Param{
			{name = "target", type = abi.Type_Address{}},
			{name = "allowFailure", type = abi.Type_Bool{}},
			{name = "callData", type = abi.Type_Bytes{}},
		}
		tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
		array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
		param_types := [1]abi.Abi_Type{array_type}
		decoded, derr := abi.decode_call(selector, param_types[:], calldata, context.allocator)
		testing.expect_value(t, derr, abi.Error.None)
		if derr == .None {
			defer abi.values_destroy(decoded, context.allocator)
			outer, ok := decoded[0].(abi.Val_Array)
			testing.expect(t, ok && len(outer.items) == 1)
			if ok && len(outer.items) == 1 {
				tup, tok := outer.items[0].(abi.Val_Tuple)
				testing.expect(t, tok && len(tup.fields) == 3)
				if tok && len(tup.fields) == 3 {
					addr_v, aok := tup.fields[0].(abi.Val_Address)
					bool_v, bok := tup.fields[1].(abi.Val_Bool)
					bytes_v, byok := tup.fields[2].(abi.Val_Bytes)
					testing.expect(t, aok && addr_v.value == target)
					testing.expect(t, bok && bool_v.value)
					testing.expect(t, byok && len(bytes_v.data) == 4 && bytes_v.data[0] == 0x70)
				}
			}
		}
	}

	ret_payload := []u8{0x12, 0x34}
	ret_data, rerr := make_multicall_return(ret_payload, context.allocator)
	testing.expect_value(t, rerr, abi.Error.None)
	if rerr == .None {
		defer delete(ret_data, context.allocator)
		results, derr := multicall3_decode_aggregate3(ret_data, context.allocator)
		testing.expect(t, derr == nil)
		if derr == nil {
			testing.expect_value(t, len(results), 1)
			if len(results) == 1 {
				testing.expect(t, results[0].success)
				testing.expect_value(t, len(results[0].return_data), 2)
				testing.expect_value(t, results[0].return_data[0], u8(0x12))
				testing.expect_value(t, results[0].return_data[1], u8(0x34))
			}
			results_slice := results
			multicall3_destroy_results(&results_slice, context.allocator)
		}
	}
}
