package main

import "core:fmt"
import "core:strings"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

main :: proc() {
	// Offline mock transport with recorded-style geth/anvil responses.
	mock := rpc.Mock_Transport{
		entries = []rpc.Mock_Entry{
			{
				method   = "eth_chainId",
				params   = "[]",
				response = `{"jsonrpc":"2.0","id":1,"result":"0x1"}`,
			},
			{
				method   = "eth_getBalance",
				params   = `["0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266","latest"]`,
				response = `{"jsonrpc":"2.0","id":2,"result":"0x1bc16d674ec80000"}`,
			},
		},
	}
	// Live HTTP construction (uncomment to use a real endpoint):
	//   ht := rpc.http_transport_init("https://eth.llamarpc.com")
	//   c := rpc.client_init(ht)
	//   defer rpc.client_destroy(&c)
	c := rpc.client_init(mock)
	defer rpc.client_destroy(&c)

	// High-level: one call per JSON-RPC method.
	cid, err := rpc.chain_id(&c)
	if err != nil {
		fmt.eprintln("chain_id failed")
		return
	}
	fmt.println("chain_id:", cid)

	addr, aerr := rpc.parse_data_address("0xf39fd6e51aad88f6f4ce6ab8827279cfffb92266")
	if aerr != nil {
		fmt.eprintln("bad address")
		return
	}
	bal, berr := rpc.get_balance(&c, addr, rpc.Block_Tag_Name.Latest)
	if berr != nil {
		fmt.eprintln("get_balance failed")
		return
	}
	bal_hex := types.u256_to_hex_string(bal)
	defer delete(bal_hex)
	fmt.println("balance:", bal_hex)

	// Low-level: build the same request, send it and inspect raw JSON.
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	rpc.request_begin(&b, 7, "eth_getBalance")
	rpc.param_address(&b, addr)
	rpc.param_block_tag(&b, rpc.Block_Tag_Name.Latest)
	rpc.request_end(&b)
	raw_response, terr := rpc.transport_send(c.transport, transmute([]u8)strings.to_string(b))
	if terr != nil {
		fmt.eprintln("transport_send failed")
		return
	}
	defer delete(raw_response)
	resp, perr := rpc.parse_response(string(raw_response))
	if perr != nil {
		fmt.eprintln("parse_response failed")
		return
	}
	defer rpc.rpc_response_destroy(&resp)
	if _, has_err := resp.error.?; has_err {
		fmt.eprintln("rpc error")
		return
	}
	fmt.println("raw result:", resp.result)
}
