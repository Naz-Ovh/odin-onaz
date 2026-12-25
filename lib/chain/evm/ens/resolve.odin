package ens

import "base:runtime"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// High-level ENS resolution through chain/evm/client and chain/evm/rpc.
// Calls target the ENS Universal Resolver proxy by default; every proc
// accepts an override address and block tag.

@(private, require_results)
map_rpc_error :: proc(err: ^rpc.Error, allocator: runtime.Allocator) -> Error {
	if err == nil || err^ == nil {
		return .None
	}
	mapped := Error.Rpc_Decode_Error
	switch _ in err^ {
	case rpc.Transport_Error:
		mapped = .Rpc_Transport_Error
	case rpc.Rpc_Error:
		mapped = .Rpc_Server_Error
	case rpc.Decode_Error:
		mapped = .Rpc_Decode_Error
	}
	rpc.error_destroy(err, allocator)
	return mapped
}

@(private, require_results)
call_universal :: proc(
	c: ^client.Client,
	universal_resolver: types.Address,
	data: []u8,
	block: rpc.Block_Tag,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	if c == nil {
		return nil, .Null_Client
	}
	req := rpc.Call_Request{to = universal_resolver, data = data}
	ret, rerr := rpc.call(&c.rpc, req, block, allocator)
	if rerr != nil {
		return nil, map_rpc_error(&rerr, allocator)
	}
	return ret, .None
}

@(private, require_results)
encode_resolve_address_call :: proc(
	name: string,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	node, nerr := namehash(name)
	if nerr != .None {
		return nil, nerr
	}
	dns, derr := dns_encode(name, allocator)
	if derr != .None {
		return nil, derr
	}
	defer delete(dns, allocator)
	inner, ierr := addr_calldata(node, allocator)
	if ierr != .None {
		return nil, ierr
	}
	defer delete(inner, allocator)
	return resolve_calldata(dns, inner, allocator)
}

@(private, require_results)
encode_get_text_call :: proc(
	name: string,
	key: string,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	node, nerr := namehash(name)
	if nerr != .None {
		return nil, nerr
	}
	dns, derr := dns_encode(name, allocator)
	if derr != .None {
		return nil, derr
	}
	defer delete(dns, allocator)
	inner, ierr := text_calldata(node, key, allocator)
	if ierr != .None {
		return nil, ierr
	}
	defer delete(inner, allocator)
	return resolve_calldata(dns, inner, allocator)
}

@(private, require_results)
encode_lookup_address_call :: proc(
	addr: types.Address,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	lookup := ([20]u8)(addr)
	return reverse_coin_calldata(lookup[:], ENS_COIN_TYPE_ETH, allocator)
}

@(private, require_results)
decode_address_resolution :: proc(
	ret: []u8,
	allocator: runtime.Allocator,
) -> (types.Address, Error) {
	res, derr := decode_resolve_result(ret, allocator)
	if derr != .None {
		return {}, derr
	}
	defer delete(res.result, allocator)
	if types.address_is_zero(res.resolver) || len(res.result) == 0 {
		return {}, .Resolver_Not_Found
	}
	addr, aerr := decode_addr_result(res.result, allocator)
	if aerr != .None {
		return {}, aerr
	}
	if types.address_is_zero(addr) {
		return {}, .Address_Not_Found
	}
	return addr, .None
}

@(private, require_results)
decode_text_resolution :: proc(
	ret: []u8,
	allocator: runtime.Allocator,
) -> (string, Error) {
	res, derr := decode_resolve_result(ret, allocator)
	if derr != .None {
		return "", derr
	}
	defer delete(res.result, allocator)
	if types.address_is_zero(res.resolver) || len(res.result) == 0 {
		return "", .Resolver_Not_Found
	}
	return decode_text_result(res.result, allocator)
}

@(private, require_results)
decode_reverse_coin_primary :: proc(
	ret: []u8,
	allocator: runtime.Allocator,
) -> (string, Error) {
	res, derr := decode_reverse_coin_result(ret, allocator)
	if derr != .None {
		return "", derr
	}
	if len(res.primary) == 0 {
		return "", .Name_Not_Found
	}
	return res.primary, .None
}

// resolve_address resolves an ENS name to its Ethereum address through
// the Universal Resolver addr(bytes32) call. Invalid names, missing
// records and zero addresses return errors. The address parameter
// universal_resolver defaults to UNIVERSAL_RESOLVER_ADDRESS.
@(require_results)
resolve_address :: proc(
	c: ^client.Client,
	name: string,
	universal_resolver := UNIVERSAL_RESOLVER_ADDRESS,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (types.Address, Error) {
	if c == nil {
		return {}, .Null_Client
	}
	outer, oerr := encode_resolve_address_call(name, allocator)
	if oerr != .None {
		return {}, oerr
	}
	defer delete(outer, allocator)
	ret, rerr := call_universal(c, universal_resolver, outer, block, allocator)
	if rerr != .None {
		return {}, rerr
	}
	defer delete(ret, allocator)
	return decode_address_resolution(ret, allocator)
}

// get_text reads one ENS text record (EIP-634) for name through the
// Universal Resolver. The returned string is owned by the caller.
@(require_results)
get_text :: proc(
	c: ^client.Client,
	name: string,
	key: string,
	universal_resolver := UNIVERSAL_RESOLVER_ADDRESS,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	if c == nil {
		return "", .Null_Client
	}
	outer, oerr := encode_get_text_call(name, key, allocator)
	if oerr != .None {
		return "", oerr
	}
	defer delete(outer, allocator)
	ret, rerr := call_universal(c, universal_resolver, outer, block, allocator)
	if rerr != .None {
		return "", rerr
	}
	defer delete(ret, allocator)
	return decode_text_resolution(ret, allocator)
}

// lookup_address performs reverse resolution for addr through the
// Universal Resolver ENSIP-19 reverse(bytes,uint256) call and then
// verifies the candidate primary name by forward-resolving it. A
// mismatch returns .Forward_Mismatch. The returned name is owned by the
// caller.
@(require_results)
lookup_address :: proc(
	c: ^client.Client,
	addr: types.Address,
	universal_resolver := UNIVERSAL_RESOLVER_ADDRESS,
	block: rpc.Block_Tag = rpc.Block_Tag_Name.Latest,
	allocator := context.allocator,
) -> (string, Error) {
	if c == nil {
		return "", .Null_Client
	}
	outer, oerr := encode_lookup_address_call(addr, allocator)
	if oerr != .None {
		return "", oerr
	}
	defer delete(outer, allocator)
	ret, rerr := call_universal(c, universal_resolver, outer, block, allocator)
	if rerr != .None {
		return "", rerr
	}
	defer delete(ret, allocator)
	primary, perr := decode_reverse_coin_primary(ret, allocator)
	if perr != .None {
		return "", perr
	}
	forward, ferr := resolve_address(c, primary, universal_resolver, block, allocator)
	if ferr != .None {
		delete(primary, allocator)
		return "", ferr
	}
	if forward != addr {
		delete(primary, allocator)
		return "", .Forward_Mismatch
	}
	return primary, .None
}
