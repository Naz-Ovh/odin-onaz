package sui_rpc

import "base:runtime"
import "core:testing"
import "core:time"
import sui "onaz:chain/sui/core"

GAS_COIN_1_JSON :: `{"coinType":"0x2::sui::SUI","coinObjectId":"0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856","version":"103626","digest":"C9fdokK19BpDCgUgWsJv3cfd4LDyk7WGYBeGhFHbEL2Z","balance":"600","previousTransaction":"tw5DzJTfdxTn4f3rekFrhN7dQTUezBgsEhycDobTBLb"}`
GAS_COIN_2_JSON :: `{"coinType":"0x2::sui::SUI","coinObjectId":"0xf44d295a385dc3544d211411b865e8bc4f01f49186970c7cf61e1cc829cc0be7","version":"103626","digest":"5qZkmtN5J5uGHURtiy9BtBhnXATPR2Wa6BJBDLrMzCaf","balance":"600","previousTransaction":"AfgFe7ZfjJ5dWV6VAy2LbtvBFhcABkvdvwEjLrRcFqtr"}`

GAS_PAGE1_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"data":[` + GAS_COIN_1_JSON + `],"nextCursor":"c1","hasNextPage":true}}`
GAS_PAGE2_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"data":[` + GAS_COIN_2_JSON + `],"nextCursor":null,"hasNextPage":false}}`
GAS_PAGE1_ONLY_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"data":[` + GAS_COIN_1_JSON + `],"nextCursor":null,"hasNextPage":false}}`
GAS_PRICE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":"1000"}`
GAS_ENOUGH_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"data":[{"coinType":"0x2::sui::SUI","coinObjectId":"0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856","version":"103626","digest":"C9fdokK19BpDCgUgWsJv3cfd4LDyk7WGYBeGhFHbEL2Z","balance":"1000000000","previousTransaction":"tw5DzJTfdxTn4f3rekFrhN7dQTUezBgsEhycDobTBLb"}],"nextCursor":null,"hasNextPage":false}}`

POLL_ERROR_RESPONSE :: `{"jsonrpc":"2.0","id":1,"error":{"code":-32000,"message":"Transaction not found"}}`
POLL_SUCCESS_RESPONSE :: `{"jsonrpc":"2.0","id":2,"result":` + EXECUTE_JSON + `}`

@(test)
test_select_gas_coins_paging_and_insufficient :: proc(t: ^testing.T) {
	owner := test_addr(OWNER_HEX)
	mock := Mock_Transport{entries = []Mock_Entry{
		{
			method   = "suix_getCoins",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI",null,50]`,
			response = GAS_PAGE1_RESPONSE,
		},
		{
			method   = "suix_getCoins",
			params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI","c1",50]`,
			response = GAS_PAGE2_RESPONSE,
		},
	}}
	c := client_init(mock)
	defer client_destroy(&c)
	coins, err := select_gas_coins(&c, owner, 1000)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(coins), 2)
	if len(coins) == 2 {
		testing.expect(t, coins[0].object_id == test_addr("0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856"))
		testing.expect_value(t, coins[1].version, u64(103626))
	}
	delete(coins)

	mock_short := Mock_Transport{entries = []Mock_Entry{{
		method   = "suix_getCoins",
		params   = `["0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4","0x2::sui::SUI",null,50]`,
		response = GAS_PAGE1_ONLY_RESPONSE,
	}}}
	c2 := client_init(mock_short)
	defer client_destroy(&c2)
	_, short_err := select_gas_coins(&c2, owner, 1000)
	matched := false
	switch e in short_err {
	case Operation_Error:
		matched = e == .Insufficient_Balance
	case Transport_Error, Rpc_Error, Decode_Error, sui.Error:
		matched = false
	}
	testing.expect(t, matched)
}

@(test)
test_pay_sui_and_execute_flow_and_dry_run_failure :: proc(t: ^testing.T) {
	kp, kerr := sui.keypair_from_mnemonic(TEST_MNEMONIC, "")
	testing.expect_value(t, kerr, sui.Error.None)
	if kerr != .None {
		return
	}
	defer sui.keypair_wipe(&kp)
	recipient, _ := sui.address_from_hex("0x2")
	mock := Mock_Transport{entries = []Mock_Entry{
		{method = "suix_getReferenceGasPrice", params = "[]", response = GAS_PRICE_RESPONSE},
		{
			method   = "suix_getCoins",
			params   = `["0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133","0x2::sui::SUI",null,50]`,
			response = GAS_ENOUGH_RESPONSE,
		},
		{method = "sui_dryRunTransactionBlock", params = "", response = DRY_RUN_RESPONSE},
		{method = "sui_executeTransactionBlock", params = "", response = EXECUTE_RESPONSE},
	}}
	c := client_init(mock)
	defer client_destroy(&c)
	result, err := pay_sui_and_execute(&c, kp, recipient, 1_000_000)
	testing.expect(t, err == nil)
	testing.expect_value(t, result.digest, DIGEST_B58)
	effects, has_effects := result.effects.?
	testing.expect(t, has_effects && effects.status.success)
	transaction_block_result_destroy(&result)
	testing.expect(t, kp.address == test_addr(TEST_KP_OWNER_HEX))

	fail_mock := Mock_Transport{entries = []Mock_Entry{
		{method = "suix_getReferenceGasPrice", params = "[]", response = GAS_PRICE_RESPONSE},
		{
			method   = "suix_getCoins",
			params   = `["0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133","0x2::sui::SUI",null,50]`,
			response = GAS_ENOUGH_RESPONSE,
		},
		{method = "sui_dryRunTransactionBlock", params = "", response = DRY_RUN_FAILURE_RESPONSE},
	}}
	c2 := client_init(fail_mock)
	defer client_destroy(&c2)
	_, fail_err := pay_sui_and_execute(&c2, kp, recipient, 1_000_000)
	matched := false
	switch e in fail_err {
	case Operation_Error:
		matched = e == .Dry_Run_Failed
	case Transport_Error, Rpc_Error, Decode_Error, sui.Error:
		matched = false
	}
	testing.expect(t, matched)
}

@(test)
test_wait_for_transaction_immediate_and_timeout :: proc(t: ^testing.T) {
	mock := Mock_Transport{entries = []Mock_Entry{{
		method   = "sui_getTransactionBlock",
		params   = `["Gx7V6EteEAqSsptc1kbi1nUEMP7mhr4qV2cYS7JjzbBd",{"showEffects":true}]`,
		response = EXECUTE_RESPONSE,
	}}}
	c := client_init(mock)
	defer client_destroy(&c)
	result, err := wait_for_transaction(&c, DIGEST_B58, time.Second, time.Millisecond)
	testing.expect(t, err == nil)
	testing.expect_value(t, result.digest, DIGEST_B58)
	transaction_block_result_destroy(&result)

	timeout_mock := Mock_Transport{entries = []Mock_Entry{{
		method   = "sui_getTransactionBlock",
		params   = "",
		response = POLL_ERROR_RESPONSE,
	}}}
	c2 := client_init(timeout_mock)
	defer client_destroy(&c2)
	_, terr := wait_for_transaction(&c2, DIGEST_B58, 0, time.Millisecond)
	matched := false
	switch e in terr {
	case Operation_Error:
		matched = e == .Wait_Timeout
	case Transport_Error, Rpc_Error, Decode_Error, sui.Error:
		matched = false
	}
	testing.expect(t, matched)
}

@(private)
Poll_Frames :: struct {
	frames: []string,
	index:  int,
}

@(private)
poll_send :: proc(user: rawptr, request: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	_ = request
	state := (^Poll_Frames)(user)
	if state.index >= len(state.frames) {
		return nil, Transport_Error.Custom_Failed
	}
	frame := state.frames[state.index]
	state.index += 1
	out, err := make([]u8, len(frame), allocator)
	if err != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	copy(out, transmute([]u8)frame)
	return out, nil
}

@(test)
test_wait_for_transaction_retries_not_found :: proc(t: ^testing.T) {
	state := Poll_Frames{
		frames = []string{POLL_ERROR_RESPONSE, POLL_SUCCESS_RESPONSE},
	}
	c := client_init(Custom_Transport{user = rawptr(&state), send = poll_send})
	defer client_destroy(&c)
	result, err := wait_for_transaction(&c, DIGEST_B58, time.Second, time.Millisecond)
	testing.expect(t, err == nil)
	testing.expect_value(t, state.index, 2)
	testing.expect_value(t, result.digest, DIGEST_B58)
	transaction_block_result_destroy(&result)
}
