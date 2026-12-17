package main

import "core:fmt"
import "core:strings"
import rpc "onaz:chain/sui/rpc"
import sui "onaz:chain/sui/core"

// Public test mnemonic from the @mysten/sui Ed25519 vectors; never a real wallet.
TEST_MNEMONIC :: "film crazy soon outside stand loop subway crumble thrive popular green nuclear struggle pistol arm wife phrase warfare march wheat nephew ask sunny firm"
OWNER_HEX :: "0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133"

BALANCE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"coinType":"0x2::sui::SUI","coinObjectCount":1,"totalBalance":"1000000000","lockedBalance":{}}}`
GAS_PRICE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":"1000"}`
COINS_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"data":[{"coinType":"0x2::sui::SUI","coinObjectId":"0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856","version":"103626","digest":"C9fdokK19BpDCgUgWsJv3cfd4LDyk7WGYBeGhFHbEL2Z","balance":"1000000000","previousTransaction":"tw5DzJTfdxTn4f3rekFrhN7dQTUezBgsEhycDobTBLb"}],"nextCursor":null,"hasNextPage":false}}`
DRY_RUN_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"digest":"DNtx7EmGqSywGbnSC1CKoqmBFEXGvApXpRVt6bU855xP","effects":{"status":{"status":"success"},"executedEpoch":"0","gasUsed":{"computationCost":"100","storageCost":"100","storageRebate":"10","nonRefundableStorageFee":"0"},"transactionDigest":"8UExPV121BEfWkbymSPDYhh23rVNh3MSWtC5juJ9JGMJ"},"balanceChanges":[],"events":[]}}`
EXECUTE_RESPONSE :: `{"jsonrpc":"2.0","id":1,"result":{"digest":"Gx7V6EteEAqSsptc1kbi1nUEMP7mhr4qV2cYS7JjzbBd","effects":{"status":{"status":"success"},"executedEpoch":"0","gasUsed":{"computationCost":"100","storageCost":"100","storageRebate":"10","nonRefundableStorageFee":"0"},"transactionDigest":"9agZ3azEMgMqxrDVG8P4GddELfWag2HhimEkpjixHhGE"}}}`

main :: proc() {
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{
		{
			method   = "suix_getBalance",
			params   = `["0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133","0x2::sui::SUI"]`,
			response = BALANCE_RESPONSE,
		},
		{method = "suix_getReferenceGasPrice", params = "[]", response = GAS_PRICE_RESPONSE},
		{
			method   = "suix_getCoins",
			params   = `["0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133","0x2::sui::SUI",null,50]`,
			response = COINS_RESPONSE,
		},
		{method = "sui_dryRunTransactionBlock", params = "", response = DRY_RUN_RESPONSE},
		{method = "sui_executeTransactionBlock", params = "", response = EXECUTE_RESPONSE},
	}}
	// Live alternative:
	//   c := rpc.client_init(rpc.http_transport_init(rpc.MAINNET_RPC_URL))
	c := rpc.client_init(mock)
	defer rpc.client_destroy(&c)

	owner, aerr := sui.address_from_hex(OWNER_HEX)
	if aerr != .None {
		fmt.println("bad owner address")
		return
	}

	// High-level: typed balance call.
	bal, berr := rpc.get_balance(&c, owner)
	if berr != nil {
		rpc.error_destroy(&berr)
		fmt.println("get_balance failed")
		return
	}
	fmt.printfln("balance: %d %s", bal.total_balance, bal.coin_type)
	rpc.balance_destroy(&bal)

	// Low-level: build the same request, send it, parse and decode manually.
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	rpc.request_begin(&b, 50, "suix_getBalance")
	rpc.param_address(&b, owner)
	rpc.param_string(&b, rpc.DEFAULT_COIN_TYPE)
	rpc.request_end(&b)
	raw_response, terr := rpc.transport_send(c.transport, transmute([]u8)strings.to_string(b))
	if terr != nil {
		rpc.error_destroy(&terr)
		fmt.println("transport_send failed")
		return
	}
	defer delete(raw_response)
	resp, perr := rpc.parse_response(string(raw_response))
	if perr != nil {
		rpc.error_destroy(&perr)
		fmt.println("parse_response failed")
		return
	}
	defer rpc.rpc_response_destroy(&resp)
	low_bal, lerr := rpc.decode_result_balance(resp.result)
	if lerr != nil {
		rpc.error_destroy(&lerr)
		fmt.println("decode_result_balance failed")
		return
	}
	fmt.printfln("low-level balance: %d %s", low_bal.total_balance, low_bal.coin_type)
	rpc.balance_destroy(&low_bal)

	// High-level: gas selection, pay_sui, dry run, signing and execution.
	kp, kerr := sui.keypair_from_mnemonic(TEST_MNEMONIC, "")
	if kerr != .None {
		fmt.println("keypair_from_mnemonic failed")
		return
	}
	defer sui.keypair_wipe(&kp)
	recipient, _ := sui.address_from_hex("0x2")
	executed, eerr := rpc.pay_sui_and_execute(&c, kp, recipient, 1_000_000)
	if eerr != nil {
		rpc.error_destroy(&eerr)
		fmt.println("pay_sui_and_execute failed")
		return
	}
	defer rpc.transaction_block_result_destroy(&executed)
	if effects, has_effects := executed.effects.?; has_effects {
		fmt.printfln("executed: %s success=%v", executed.digest, effects.status.success)
	} else {
		fmt.printfln("executed: %s", executed.digest)
	}
}
