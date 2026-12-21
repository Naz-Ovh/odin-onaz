package main

import "core:fmt"
import abi "onaz:chain/evm/abi"
import "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"

ANVIL0_KEY :: "ac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
TOKEN_HEX :: "0x5FbDB2315678afecb367f032d93F642f64180aa3"
RECIPIENT_HEX :: "0x70997970c51812dc3a010c7d01b50e0d17dc79c8"
OWNER_HEX :: "0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266"
TX_HASH :: "0x5c504ed432cb51138bcf09aa5e8a410dd4a1e204ef84bfed1be16dfba1b22060"

MOCK_ENTRIES := []rpc.Mock_Entry{
	{method = "eth_chainId", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`},
	{method = "eth_call", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x00000000000000000000000000000000000000000000000000000000000003e8"}`},
	{method = "eth_getTransactionCount", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
	{method = "eth_feeHistory", params = "", response = `{"jsonrpc":"2.0","id":1,"result":{"oldestBlock":"0x1","baseFeePerGas":["0x64","0x64"],"gasUsedRatio":[0.5],"reward":[["0x2"]]}}`},
	{method = "eth_maxPriorityFeePerGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x2"}`},
	{method = "eth_estimateGas", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"0x5208"}`},
	{method = "eth_sendRawTransaction", params = "", response = `{"jsonrpc":"2.0","id":1,"result":"` + TX_HASH + `"}`},
}

must_addr :: proc(s: string) -> types.Address {
	a, err := types.address_from_hex(s)
	if err != .None {
		panic("bad example address")
	}
	return a
}

print_u256 :: proc(label: string, v: types.U256) {
	dec := types.u256_to_dec_string(v)
	defer delete(dec)
	fmt.println(label, dec)
}

print_hash :: proc(label: string, h: types.Hash) {
	hhex := types.hash_to_hex(h)
	defer delete(hhex)
	fmt.println(label, hhex)
}

run_high_level :: proc(token, recipient, owner: types.Address) {
	local, lerr := signer.from_hex(ANVIL0_KEY)
	if lerr != .None {
		panic("bad example key")
	}
	s: signer.Signer = local
	mock := rpc.Mock_Transport{entries = MOCK_ENTRIES}
	c := client.client_init(rpc.client_init(mock), s)
	defer client.client_destroy(&c)
	bal, berr := client.erc20_balance_of(&c, token, owner)
	if berr != nil {
		fmt.eprintln("high-level balance failed")
	} else {
		print_u256("high-level balance:", bal)
	}
	hash, terr := client.erc20_transfer(&c, token, recipient, types.u256_from_u64(1000))
	if terr != nil {
		fmt.eprintln("high-level transfer failed")
	} else {
		print_hash("high-level transfer hash:", hash)
	}
}

run_low_level_balance :: proc(rc: ^rpc.Client, token, owner: types.Address) {
	calldata, cerr := client.erc20_balance_of_calldata(owner)
	if cerr != nil {
		panic("calldata failed")
	}
	defer delete(calldata)
	ret, rerr := rpc.call(rc, rpc.Call_Request{to = token, data = calldata}, rpc.Block_Tag_Name.Latest)
	if rerr != nil {
		fmt.eprintln("low-level call failed")
		return
	}
	defer delete(ret)
	types_arr := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	vals, aerr := abi.decode_params(types_arr[:], ret)
	if aerr != .None {
		fmt.eprintln("low-level decode failed")
		return
	}
	defer abi.values_destroy(vals)
	if v, ok := vals[0].(abi.Val_Uint); ok {
		print_u256("low-level balance:", v.value)
	}
}

run_low_level_transfer :: proc(rc: ^rpc.Client, token, recipient, owner: types.Address) {
	calldata, cerr := client.erc20_transfer_calldata(recipient, types.u256_from_u64(1000))
	if cerr != nil {
		panic("transfer calldata failed")
	}
	defer delete(calldata)
	cid, cid_err := rpc.chain_id(rc)
	if cid_err != nil {
		panic("chain id failed")
	}
	nonce_value, nonce_err := rpc.get_transaction_count(rc, owner, rpc.Block_Tag_Name.Pending)
	if nonce_err != nil {
		panic("nonce failed")
	}
	fh, fh_err := rpc.fee_history(rc, 1, rpc.Block_Tag_Name.Latest, []f64{50})
	if fh_err != nil {
		panic("fee history failed")
	}
	defer rpc.fee_history_destroy(&fh)
	base_fee := fh.base_fee_per_gas[len(fh.base_fee_per_gas) - 1]
	priority, prio_err := rpc.max_priority_fee_per_gas(rc)
	if prio_err != nil {
		panic("priority fee failed")
	}
	doubled, _ := types.u256_checked_add(base_fee, base_fee)
	max_fee, _ := types.u256_checked_add(doubled, priority)
	gas_est, gas_err := rpc.estimate_gas(rc, rpc.Call_Request{
		from = owner,
		to   = token,
		data = calldata,
	})
	if gas_err != nil {
		panic("estimate gas failed")
	}
	low_local, key_err := signer.from_hex(ANVIL0_KEY)
	if key_err != .None {
		panic("example signer failed")
	}
	low_signer: signer.Signer = low_local
	defer signer.signer_destroy(&low_signer)
	unsigned: tx.Tx = tx.Eip1559_Tx{
		chain_id                 = cid,
		nonce                    = nonce_value,
		max_priority_fee_per_gas = priority,
		max_fee_per_gas          = max_fee,
		gas_limit                = gas_est,
		to                       = token,
		value                    = types.u256_from_u64(0),
		input                    = calldata,
	}
	signed, sign_err := signer.signer_sign_tx(&low_signer, unsigned)
	if sign_err != .None {
		panic("sign failed")
	}
	raw, enc_err := tx.signed_tx_encode(signed)
	if enc_err != .None {
		panic("encode failed")
	}
	defer delete(raw)
	low_hash, send_err := rpc.send_raw_transaction(rc, raw)
	if send_err != nil {
		fmt.eprintln("low-level send failed")
	} else {
		print_hash("low-level transfer hash:", low_hash)
	}
}

main :: proc() {
	token := must_addr(TOKEN_HEX)
	recipient := must_addr(RECIPIENT_HEX)
	owner := must_addr(OWNER_HEX)
	run_high_level(token, recipient, owner)

	rc := rpc.client_init(rpc.Mock_Transport{entries = MOCK_ENTRIES})
	defer rpc.client_destroy(&rc)
	run_low_level_balance(&rc, token, owner)
	run_low_level_transfer(&rc, token, recipient, owner)
}
