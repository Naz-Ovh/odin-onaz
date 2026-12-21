package client

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import "core:testing"
import "core:time"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import secp "onaz:crypto/secp256k1"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

ANVIL0_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
ANVIL1_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
ANVIL0_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
SEND_TX_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"

RECEIPT_JSON :: `{"blockHash":"0x88e96d4537bea4d9c05d12549907b32561d3bf31f45aae734cdc119f13406cb6","blockNumber":"0x103a8b7","contractAddress":null,"cumulativeGasUsed":"0x5208","effectiveGasPrice":"0x3b9aca00","from":"0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","gasUsed":"0x5208","logs":[],"status":"0x1","to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","transactionHash":"0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060","transactionIndex":"0x0","type":"0x2"}`

@(private, require_results)
must_addr :: proc(s: string) -> types.Address {
	a, err := types.address_from_hex(s)
	if err != .None {
		return {}
	}
	return a
}

@(private, require_results)
must_hash :: proc(s: string) -> types.Hash {
	h, err := types.hash_from_hex(s)
	if err != .None {
		return {}
	}
	return h
}

Recording_Transport :: struct {
	mock:         rpc.Mock_Transport,
	last_request: []u8,
	allocator:    runtime.Allocator,
}

@(private)
recording_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	rec := cast(^Recording_Transport)user
	if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	rec.last_request = nil
	if len(request) > 0 {
		copied, aerr := make([]u8, len(request), rec.allocator)
		if aerr != nil {
			return nil, rpc.Transport_Error.Custom_Failed
		}
		copy(copied, request)
		rec.last_request = copied
	}
	return rpc.transport_send(rec.mock, request, allocator)
}

@(private, require_results)
extract_raw_tx :: proc(request: []u8, allocator: runtime.Allocator) -> ([]u8, bool) {
	root, jerr := json.parse_string(string(request), .JSON, true, allocator)
	if jerr != nil {
		return nil, false
	}
	defer json.destroy_value(root, allocator)
	obj, ok := root.(json.Object)
	if !ok {
		return nil, false
	}
	params_v, has := obj["params"]
	if !has {
		return nil, false
	}
	arr, aok := params_v.(json.Array)
	if !aok || len(arr) == 0 {
		return nil, false
	}
	hex_s, sok := arr[0].(json.String)
	if !sok {
		return nil, false
	}
	raw, perr := rpc.parse_data_bytes(string(hex_s), allocator)
	if perr != nil {
		return nil, false
	}
	return raw, true
}

@(test)
test_fill_tx_eip1559_and_legacy :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	from := must_addr(ANVIL0_HEX)
	eip1559_mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_chainId",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		},
		{
			method   = "eth_getTransactionCount",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x9"}`,
		},
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x64","baseFeePerGas":["0x60","0x64"],"gasUsedRatio":[0.67]}}`,
		},
	}}
	c1 := client_init(rpc.client_init(eip1559_mock))
	defer client_destroy(&c1)
	data := []u8{0xde, 0xad, 0xbe, 0xef}
	tx1, err1 := fill_tx(&c1, Tx_Request{
		from                     = from,
		to                       = to,
		value                    = types.u256_from_u64(1234),
		data                     = data,
		gas_limit                = u64(50000),
		max_priority_fee_per_gas = types.u256_from_u64(5),
	})
	testing.expect(t, err1 == nil)
	if err1 == nil {
		e1559, ok := tx1.(tx.Eip1559_Tx)
		testing.expect(t, ok)
		if ok {
			testing.expect_value(t, e1559.chain_id, u64(1))
			testing.expect_value(t, e1559.nonce, u64(9))
			testing.expect_value(t, e1559.gas_limit, u64(50000))
			testing.expect(t, types.u256_eq(e1559.value, types.u256_from_u64(1234)))
			testing.expect(t, types.u256_eq(e1559.max_priority_fee_per_gas, types.u256_from_u64(5)))
			testing.expect(t, types.u256_eq(e1559.max_fee_per_gas, types.u256_from_u64(205)))
			testing.expect(t, e1559.to.? == to)
			testing.expect_value(t, len(e1559.input), 4)
			testing.expect_value(t, e1559.input[0], u8(0xde))
		}
		tx.tx_destroy(&tx1)
	}
	testing.expect(t, c1.chain_id.? == u64(1))

	legacy_mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_chainId",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		},
		{
			method   = "eth_getTransactionCount",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x9"}`,
		},
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32601,"message":"Method not found"}}`,
		},
		{
			method   = "eth_gasPrice",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x3b9aca00"}`,
		},
		{
			method   = "eth_estimateGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`,
		},
	}}
	c2 := client_init(rpc.client_init(legacy_mock))
	defer client_destroy(&c2)
	tx2, err2 := fill_tx(&c2, Tx_Request{
		from  = from,
		to    = to,
		value = types.u256_from_u64(77),
	})
	testing.expect(t, err2 == nil)
	if err2 == nil {
		leg, ok := tx2.(tx.Legacy_Tx)
		testing.expect(t, ok)
		if ok {
			testing.expect(t, leg.chain_id.? == u64(1))
			testing.expect_value(t, leg.nonce, u64(9))
			testing.expect_value(t, leg.gas_limit, u64(21000))
			testing.expect(t, types.u256_eq(leg.gas_price, types.u256_from_u64(0x3b9aca00)))
			testing.expect(t, types.u256_eq(leg.value, types.u256_from_u64(77)))
			testing.expect(t, leg.to.? == to)
		}
		tx.tx_destroy(&tx2)
	}
}

@(test)
test_send_tx_recovers_anvil0 :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	want_sender := must_addr(ANVIL0_HEX)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_chainId",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		},
		{
			method   = "eth_getTransactionCount",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`,
		},
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5]}}`,
		},
		{
			method   = "eth_maxPriorityFeePerGas",
			params   = "[]",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`,
		},
		{
			method   = "eth_estimateGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`,
		},
		{
			method   = "eth_sendRawTransaction",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"` + SEND_TX_HASH + `"}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	local, lerr := signer.from_hex(ANVIL0_KEY)
	testing.expect_value(t, lerr, signer.Error.None)
	s: signer.Signer = local
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport), s)
	defer client_destroy(&c)
	hash, serr := send_tx(&c, Tx_Request{to = to, value = types.u256_from_u64(1)})
	testing.expect(t, serr == nil)
	testing.expect(t, hash == must_hash(SEND_TX_HASH))
	raw, rok := extract_raw_tx(rec.last_request, context.allocator)
	testing.expect(t, rok)
	if rok {
		defer delete(raw, context.allocator)
		decoded, derr := tx.signed_tx_decode(raw, context.allocator)
		testing.expect_value(t, derr, tx.Error.None)
		if derr == .None {
			defer tx.signed_tx_destroy(&decoded, context.allocator)
			ctx, cerr := secp.context_create()
			testing.expect_value(t, cerr, secp.Error.None)
			if cerr == .None {
				defer secp.context_destroy(&ctx)
				sender, recover_err := tx.signed_tx_recover_sender(&ctx, decoded, context.allocator)
				testing.expect_value(t, recover_err, tx.Error.None)
				testing.expect(t, sender == want_sender)
			}
		}
	}
}

Receipt_State :: struct {
	pending_mock: rpc.Mock_Transport,
	ready_mock:   rpc.Mock_Transport,
	calls:        int,
	pending_for:  int,
}

@(private)
receipt_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, rpc.Error) {
	st := cast(^Receipt_State)user
	st.calls += 1
	if st.calls <= st.pending_for {
		return rpc.transport_send(st.pending_mock, request, allocator)
	}
	return rpc.transport_send(st.ready_mock, request, allocator)
}

@(test)
test_wait_for_receipt_polls_and_timeout :: proc(t: ^testing.T) {
	tx_hash := must_hash(SEND_TX_HASH)
	pending_mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getTransactionReceipt",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":null}`,
		},
	}}
	ready_mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_getTransactionReceipt",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":` + RECEIPT_JSON + `}`,
		},
	}}
	state := Receipt_State{pending_mock = pending_mock, ready_mock = ready_mock, pending_for = 2}
	transport := rpc.Transport(rpc.Custom_Transport{user = &state, send = receipt_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	rec, err := wait_for_receipt(&c, tx_hash, 1, 200 * time.Millisecond, time.Millisecond, context.allocator)
	testing.expect(t, err == nil)
	testing.expect(t, state.calls == 3)
	if err == nil {
		testing.expect(t, rec.transaction_hash == tx_hash)
		rpc.receipt_destroy(&rec, context.allocator)
	} else {
		error_destroy(&err, context.allocator)
	}

	timeout_state := Receipt_State{pending_mock = pending_mock, ready_mock = ready_mock, pending_for = 1000}
	timeout_transport := rpc.Transport(rpc.Custom_Transport{user = &timeout_state, send = receipt_send})
	c2 := client_init(rpc.client_init(timeout_transport))
	defer client_destroy(&c2)
	rec2, err2 := wait_for_receipt(&c2, tx_hash, 1, 30 * time.Millisecond, 5 * time.Millisecond, context.allocator)
	testing.expect(t, err2 != nil)
	testing.expect(t, error_code(err2) == EIP1193_INTERNAL_ERROR)
	testing.expect(t, timeout_state.calls >= 2)
	if err2 != nil {
		testing.expect(t, is_client_error(err2, .Timeout))
		error_destroy(&err2, context.allocator)
	} else {
		rpc.receipt_destroy(&rec2, context.allocator)
	}
}

@(private, require_results)
is_client_error :: proc(err: Error, want: Client_Error) -> bool {
	ce, ok := err.(Client_Error)
	return ok && ce == want
}

@(private, require_results)
make_revert_response :: proc(selector: [4]u8, payload: []u8, allocator: runtime.Allocator) -> (string, bool) {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, `{"jsonrpc":"2.0","id":1,"error":{"code":3,"message":"execution reverted","data":"0x`)
	digits := types.HEX_DIGITS_LOWER
	for c in selector {
		strings.write_byte(&b, digits[c >> 4])
		strings.write_byte(&b, digits[c & 0x0f])
	}
	for c in payload {
		strings.write_byte(&b, digits[c >> 4])
		strings.write_byte(&b, digits[c & 0x0f])
	}
	strings.write_string(&b, `"}}`)
	out, cerr := strings.clone(strings.to_string(b), allocator)
	if cerr != nil {
		return "", false
	}
	return out, true
}

@(test)
test_call_contract_revert_decoding :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	calldata := []u8{0xa9, 0x05, 0x9c, 0xbb}
	return_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}

	str_params := [1]abi.Abi_Type{abi.Type_String{}}
	str_values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_String{value = "boom"})}
	str_payload, sperr := abi.encode_params(str_params[:], str_values[:], context.allocator)
	testing.expect_value(t, sperr, abi.Error.None)
	if sperr == .None {
		defer delete(str_payload, context.allocator)
		response, rok := make_revert_response(abi.REVERT_ERROR_SELECTOR, str_payload, context.allocator)
		testing.expect(t, rok)
		if rok {
			defer delete(response, context.allocator)
			mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
				method   = "eth_call",
				params   = "",
				response = response,
			}}}
			c := client_init(rpc.client_init(mock))
			defer client_destroy(&c)
			_, err := call_contract_calldata(&c, to, calldata, return_types[:], rpc.Block_Tag_Name.Latest, context.allocator)
			testing.expect(t, err != nil)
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

	uint_params := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	uint_values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(42)})}
	uint_payload, uerr := abi.encode_params(uint_params[:], uint_values[:], context.allocator)
	testing.expect_value(t, uerr, abi.Error.None)
	if uerr == .None {
		defer delete(uint_payload, context.allocator)
		custom_sel := [4]u8{0xde, 0xad, 0xbe, 0xef}
		response, rok := make_revert_response(custom_sel, uint_payload, context.allocator)
		testing.expect(t, rok)
		if rok {
			defer delete(response, context.allocator)
			mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
				method   = "eth_call",
				params   = "",
				response = response,
			}}}
			c := client_init(rpc.client_init(mock))
			defer client_destroy(&c)
			_, err := call_contract_calldata(&c, to, calldata, return_types[:], rpc.Block_Tag_Name.Latest, context.allocator)
			testing.expect(t, err != nil)
			if err != nil {
				rev, ok := err.(Revert)
				testing.expect(t, ok)
				if ok {
					custom, cok := rev.decoded.(abi.Revert_Custom)
					testing.expect(t, cok && custom.selector == custom_sel)
					testing.expect_value(t, len(custom.data), len(uint_payload))
					if cok && len(custom.data) == len(uint_payload) {
						match := true
						for i in 0 ..< len(uint_payload) {
							if custom.data[i] != uint_payload[i] {
								match = false
							}
						}
						testing.expect(t, match)
					}
				}
				error_destroy(&err, context.allocator)
			}
		}
	}
}
