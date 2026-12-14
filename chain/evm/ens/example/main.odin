package main

import "core:fmt"
import "core:strings"
import client "onaz:chain/evm/client"
import ens "onaz:chain/evm/ens"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Recorded mainnet eth_call result for UniversalResolver.resolve(bytes,bytes)
// on vitalik.eth (addr(bytes32)).
RECORDED_RESULT :: "0x0000000000000000000000000000000000000000000000000000000000000040000000000000000000000000394d8eb4a4fdf599384deab25f31d111d755c3980000000000000000000000000000000000000000000000000000000000000020000000000000000000000000d8da6bf26964af9d7eed9e03e53415d37aa96045"

main :: proc() {
	response := strings.concatenate({
		`{"jsonrpc":"2.0","id":1,"result":"`,
		RECORDED_RESULT,
		`"}`,
	})
	defer delete(response)
	mock := rpc.Mock_Transport{entries = []rpc.Mock_Entry{{
		method   = "eth_call",
		params   = "",
		response = response,
	}}}
	c := client.client_init(rpc.client_init(mock))
	defer client.client_destroy(&c)

	// High-level: one-call Universal Resolver lookup.
	high, herr := ens.resolve_address(&c, "vitalik.eth")
	if herr != .None {
		fmt.println("resolve failed:", herr)
		return
	}
	buf: [42]u8
	fmt.println("resolve_address:", types.address_to_checksum_buf(high, &buf))

	// Low-level: namehash -> dns_encode -> calldata -> eth_call -> decoders.
	node, nerr := ens.namehash("vitalik.eth")
	if nerr != .None {
		return
	}
	dns, derr := ens.dns_encode("vitalik.eth")
	if derr != .None {
		return
	}
	defer delete(dns)
	inner, ierr := ens.addr_calldata(node)
	if ierr != .None {
		return
	}
	defer delete(inner)
	outer, oerr := ens.resolve_calldata(dns, inner)
	if oerr != .None {
		return
	}
	defer delete(outer)
	ret, rerr := rpc.call(
		&c.rpc,
		rpc.Call_Request{to = ens.UNIVERSAL_RESOLVER_ADDRESS, data = outer},
		rpc.Block_Tag_Name.Latest,
	)
	if rerr != nil {
		return
	}
	defer delete(ret)
	res, dderr := ens.decode_resolve_result(ret)
	if dderr != .None {
		return
	}
	defer delete(res.result)
	low, aerr := ens.decode_addr_result(res.result)
	if aerr != .None {
		return
	}
	fmt.println("low-level same address:", low == high)
}
