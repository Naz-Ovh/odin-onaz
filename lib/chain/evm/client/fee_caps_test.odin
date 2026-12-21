package client

import "core:mem"
import "core:strings"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

@(private, require_results)
fee_caps_auth_item :: proc(to: types.Address) -> tx.Signed_Authorization {
	return tx.Signed_Authorization{
		auth = tx.Authorization{chain_id = types.u256_from_u64(1), address = to, nonce = 1},
		signature = types.Signature{
			r = types.u256_from_u64(0xaa),
			s = types.u256_from_u64(0xbb),
			y_parity = 1,
		},
	}
}

@(private, require_results)
fee_caps_req :: proc(kind: tx.Tx_Type, to: types.Address) -> Tx_Request {
	return Tx_Request{
		to        = to,
		value     = types.u256_from_u64(1),
		nonce     = u64(1),
		gas_limit = u64(21000),
		chain_id  = u64(1),
		kind      = kind,
	}
}

@(private)
fee_caps_expect_invalid :: proc(t: ^testing.T, err: ^Error) {
	testing.expect(t, is_client_error(err^, .Invalid_Params))
	error_destroy(err, context.allocator)
	testing.expect(t, err^ == nil)
}

@(private)
fee_caps_expect_filled :: proc(
	t: ^testing.T,
	filled: tx.Tx,
	want_max_fee: u64,
	want_priority: u64,
) {
	ok := false
	switch v in filled {
	case tx.Eip1559_Tx:
		ok = types.u256_eq(v.max_fee_per_gas, types.u256_from_u64(want_max_fee)) &&
			types.u256_eq(v.max_priority_fee_per_gas, types.u256_from_u64(want_priority))
	case tx.Eip7702_Tx:
		ok = types.u256_eq(v.max_fee_per_gas, types.u256_from_u64(want_max_fee)) &&
			types.u256_eq(v.max_priority_fee_per_gas, types.u256_from_u64(want_priority))
	case tx.Legacy_Tx, tx.Eip2930_Tx:
	}
	testing.expect(t, ok)
}

Fee_Caps_Signer_Spy :: struct {
	tx_calls: int,
}

@(private)
fee_caps_sign_tx_spy :: proc(
	user: rawptr,
	transaction: tx.Tx,
	allocator: mem.Allocator,
) -> (types.Signature, signer.Error) {
	spy := cast(^Fee_Caps_Signer_Spy)user
	spy.tx_calls += 1
	return {}, .Transaction_Failed
}

@(private, require_results)
fee_caps_external_signer :: proc(spy: ^Fee_Caps_Signer_Spy) -> signer.Signer {
	return signer.External_Signer{
		user = spy,
		address = must_addr(ANVIL0_HEX),
		sign_tx = fee_caps_sign_tx_spy,
	}
}

@(private)
fee_caps_sync_reject_caller :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	rec := Recording_Transport{allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.nonce = nil
	req.gas_limit = nil
	req.max_fee_per_gas = types.u256_from_u64(100)
	req.max_priority_fee_per_gas = types.u256_from_u64(101)
	filled, err := fill_tx(&c, req)
	testing.expect(t, len(rec.last_request) == 0)
	fee_caps_expect_invalid(t, &err)
	tx.tx_destroy(&filled, context.allocator)
	client_destroy(&c)

	spy := Fee_Caps_Signer_Spy{}
	sgn := fee_caps_external_signer(&spy)
	transport2 := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	sc := client_init(rpc.client_init(transport2), sgn)
	defer client_destroy(&sc)
	_, serr := send_tx(&sc, req)
	testing.expect(t, len(rec.last_request) == 0)
	testing.expect_value(t, spy.tx_calls, 0)
	fee_caps_expect_invalid(t, &serr)
}

@(private)
fee_caps_sync_reject_fetched :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_maxPriorityFeePerGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x65"}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	spy := Fee_Caps_Signer_Spy{}
	sgn := fee_caps_external_signer(&spy)
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport), sgn)
	defer client_destroy(&c)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(100)
	_, err := send_tx(&c, req)
	testing.expect(t, len(rec.last_request) > 0)
	testing.expect(t, strings.contains(string(rec.last_request), "eth_maxPriorityFeePerGas"))
	testing.expect(t, !strings.contains(string(rec.last_request), "eth_sendRawTransaction"))
	testing.expect_value(t, spy.tx_calls, 0)
	fee_caps_expect_invalid(t, &err)
}

@(test)
test_fee_caps_sync_caller_and_fetched_reject :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	for kind in ([2]tx.Tx_Type{tx.Tx_Type.Eip_1559, tx.Tx_Type.Eip_7702}) {
		fee_caps_sync_reject_caller(t, kind, to, auth[:])
		fee_caps_sync_reject_fetched(t, kind, to, auth[:])
	}
}

@(private)
fee_caps_sync_fallback_case :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
	max_fee: u64,
	reward: u64,
	fee_history_response: string,
	expect_ok: bool,
) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_maxPriorityFeePerGas",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"priority unavailable","data":"0xdead"}}`,
		},
		{
			method   = "eth_feeHistory",
			params   = "",
			response = fee_history_response,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(max_fee)
	filled, err := fill_tx(&c, req)
	if expect_ok {
		testing.expect(t, err == nil)
		if err == nil {
			fee_caps_expect_filled(t, filled, max_fee, reward)
		}
	} else {
		fee_caps_expect_invalid(t, &err)
	}
	tx.tx_destroy(&filled, context.allocator)
}

@(test)
test_fee_caps_sync_reward_and_transient_base :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	overflow := `{"jsonrpc":"2.0","id":2,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x65"]]}}`
	under_base := `{"jsonrpc":"2.0","id":2,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x5"]]}}`
	for kind in ([2]tx.Tx_Type{tx.Tx_Type.Eip_1559, tx.Tx_Type.Eip_7702}) {
		fee_caps_sync_fallback_case(t, kind, to, auth[:], 100, 101, overflow, false)
		fee_caps_sync_fallback_case(t, kind, to, auth[:], 50, 5, under_base, true)
	}
}

@(private)
fee_caps_sync_derived_case :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_feeHistory",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x1","0x1"],"gasUsedRatio":[0.5]}}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_priority_fee_per_gas = types.u256_from_u64(500)
	filled, err := fill_tx(&c, req)
	testing.expect(t, err == nil)
	if err == nil {
		fee_caps_expect_filled(t, filled, 502, 500)
	}
	tx.tx_destroy(&filled, context.allocator)
}

@(private)
fee_caps_sync_equal_zero_case :: proc(
	t: ^testing.T,
	kind: tx.Tx_Type,
	to: types.Address,
	auth: []tx.Signed_Authorization,
	cap: u64,
) {
	rec := Recording_Transport{allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport))
	defer client_destroy(&c)
	req := fee_caps_req(kind, to)
	if kind == .Eip_7702 {
		req.authorization_list = auth
	}
	req.max_fee_per_gas = types.u256_from_u64(cap)
	req.max_priority_fee_per_gas = types.u256_from_u64(cap)
	filled, err := fill_tx(&c, req)
	testing.expect(t, err == nil)
	testing.expect(t, len(rec.last_request) == 0)
	if err == nil {
		fee_caps_expect_filled(t, filled, cap, cap)
	}
	tx.tx_destroy(&filled, context.allocator)
}

@(test)
test_fee_caps_sync_equal_zero_and_derived :: proc(t: ^testing.T) {
	to := must_addr(ANVIL1_HEX)
	auth := [1]tx.Signed_Authorization{fee_caps_auth_item(to)}
	for kind in ([2]tx.Tx_Type{tx.Tx_Type.Eip_1559, tx.Tx_Type.Eip_7702}) {
		fee_caps_sync_equal_zero_case(t, kind, to, auth[:], 100)
		fee_caps_sync_equal_zero_case(t, kind, to, auth[:], 0)
		fee_caps_sync_derived_case(t, kind, to, auth[:])
	}
}

Fee_Caps_Approval_State :: struct {
	calls: int,
}

@(private)
fee_caps_approval_hook :: proc(user: rawptr, req: Approval_Request) -> bool {
	state := cast(^Fee_Caps_Approval_State)user
	state.calls += 1
	return true
}

@(test)
test_fee_caps_sync_wallet_reject_before_approval_and_estimate :: proc(t: ^testing.T) {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "eth_chainId",
			params   = "",
			response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
		},
	}}
	rec := Recording_Transport{mock = mock, allocator = context.allocator}
	defer if len(rec.last_request) > 0 {
		delete(rec.last_request, rec.allocator)
	}
	spy := Fee_Caps_Signer_Spy{}
	sgn := fee_caps_external_signer(&spy)
	transport := rpc.Transport(rpc.Custom_Transport{user = &rec, send = recording_send})
	c := client_init(rpc.client_init(transport), sgn)
	defer client_destroy(&c)
	approval := Fee_Caps_Approval_State{}
	client_set_approval_hook(&c, &approval, fee_caps_approval_hook)
	params := `[{"to":"0x70997970c51812dc3a010c7d01b50e0d17dc79c8","nonce":"0x1","gas":"0x5208","maxFeePerGas":"0x64","maxPriorityFeePerGas":"0x65","chainId":"0x1","type":"0x2"}]`
	result, err := wallet_handle_request(&c, "eth_sendTransaction", params, context.allocator)
	if len(result) > 0 {
		delete(result, context.allocator)
	}
	testing.expect_value(t, approval.calls, 0)
	testing.expect_value(t, spy.tx_calls, 0)
	testing.expect(t, len(rec.last_request) > 0)
	testing.expect(t, strings.contains(string(rec.last_request), "eth_chainId"))
	testing.expect(t, !strings.contains(string(rec.last_request), "eth_estimateGas"))
	testing.expect(t, !strings.contains(string(rec.last_request), "eth_sendRawTransaction"))
	fee_caps_expect_invalid(t, &err)
}
