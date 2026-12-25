package ens

import "base:runtime"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Low-level ENS calldata builders and return-data decoders. Every
// builder allocates the calldata slice with allocator; every decoder
// returns owned strings/bytes that the caller releases with
// delete(value, allocator).

Resolve_Result :: struct {
	result:   []u8,
	resolver: types.Address,
}

// Reverse_Result is the legacy UniversalResolver reverse(bytes) result
// (name, resolved address, reverse resolver, resolver).
Reverse_Result :: struct {
	name:             string,
	address:          types.Address,
	reverse_resolver: types.Address,
	resolver:         types.Address,
}

// Reverse_Coin_Result is the ENSIP-19 UniversalResolver
// reverse(bytes,uint256) result (primary name, resolver, reverse resolver).
Reverse_Coin_Result :: struct {
	primary:          string,
	resolver:         types.Address,
	reverse_resolver: types.Address,
}

// coin_type_evm_chain maps an EIP-155 chain id to an ENSIP-11 coin type:
// chain 1 uses SLIP-0044 ETH (60), other chains use 0x80000000 | chain_id.
// Chain ids >= 0x80000000 are rejected because they would collide.
@(require_results)
coin_type_evm_chain :: proc(chain_id: u64) -> (u64, bool) {
	if chain_id == 1 {
		return ENS_COIN_TYPE_ETH, true
	}
	if chain_id < u64(0x8000_0000) {
		return u64(0x8000_0000) | chain_id, true
	}
	return 0, false
}

@(private, require_results)
hash_value :: proc(node: types.Hash) -> abi.Abi_Value {
	raw := ([32]u8)(node)
	return abi.Val_Fixed_Bytes{data = raw, len = 32}
}

@(private)
ENS_RESOLVER_SELECTOR :: [4]u8{0x01, 0x78, 0xb8, 0xbf}

@(private)
ENS_ADDR_SELECTOR :: [4]u8{0x3b, 0x3b, 0x57, 0xde}

@(private)
ENS_ADDR_MULTICHAIN_SELECTOR :: [4]u8{0xf1, 0xcb, 0x7e, 0x06}

@(private)
ENS_TEXT_SELECTOR :: [4]u8{0x59, 0xd1, 0xd4, 0x3c}

@(private)
ENS_CONTENTHASH_SELECTOR :: [4]u8{0xbc, 0x1c, 0x58, 0xd1}

@(private)
ENS_NAME_SELECTOR :: [4]u8{0x69, 0x1f, 0x34, 0x31}

@(private)
ENS_RESOLVE_SELECTOR :: [4]u8{0x90, 0x61, 0xb9, 0x23}

@(private)
ENS_REVERSE_SELECTOR :: [4]u8{0xec, 0x11, 0xc8, 0x23}

@(private)
ENS_REVERSE_COIN_SELECTOR :: [4]u8{0x5d, 0x78, 0xa2, 0x17}

@(private, require_results)
encode_one :: proc(
	selector: [4]u8,
	param_types: []abi.Abi_Type,
	values: []abi.Abi_Value,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	data, aerr := abi.encode_call_selector(selector, param_types, values, allocator)
	if aerr != .None {
		return nil, .Abi_Error
	}
	return data, .None
}

// resolver_calldata builds ENS registry resolver(bytes32) calldata.
@(require_results)
resolver_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}}
	vals := [1]abi.Abi_Value{hash_value(node)}
	return encode_one(ENS_RESOLVER_SELECTOR, pts[:], vals[:], allocator)
}

// addr_calldata builds the EIP-137 addr(bytes32) resolver call.
@(require_results)
addr_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}}
	vals := [1]abi.Abi_Value{hash_value(node)}
	return encode_one(ENS_ADDR_SELECTOR, pts[:], vals[:], allocator)
}

// addr_multichain_calldata builds the ENSIP-9 multichain
// addr(bytes32,uint256) resolver call.
@(require_results)
addr_multichain_calldata :: proc(
	node: types.Hash,
	coin_type: u64,
	allocator := context.allocator,
) -> ([]u8, Error) {
	pts := [2]abi.Abi_Type{
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_Uint{bits = 256},
	}
	vals := [2]abi.Abi_Value{
		hash_value(node),
		abi.Val_Uint{value = types.u256_from_u64(coin_type)},
	}
	return encode_one(ENS_ADDR_MULTICHAIN_SELECTOR, pts[:], vals[:], allocator)
}

// text_calldata builds the EIP-634 text(bytes32,string) resolver call.
@(require_results)
text_calldata :: proc(
	node: types.Hash,
	key: string,
	allocator := context.allocator,
) -> ([]u8, Error) {
	pts := [2]abi.Abi_Type{
		abi.Type_Fixed_Bytes{len = 32},
		abi.Type_String{},
	}
	vals := [2]abi.Abi_Value{
		hash_value(node),
		abi.Val_String{value = key},
	}
	return encode_one(ENS_TEXT_SELECTOR, pts[:], vals[:], allocator)
}

// contenthash_calldata builds the EIP-1577 contenthash(bytes32) call.
@(require_results)
contenthash_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}}
	vals := [1]abi.Abi_Value{hash_value(node)}
	return encode_one(ENS_CONTENTHASH_SELECTOR, pts[:], vals[:], allocator)
}

// name_calldata builds the EIP-181 name(bytes32) reverse-resolver call.
@(require_results)
name_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Fixed_Bytes{len = 32}}
	vals := [1]abi.Abi_Value{hash_value(node)}
	return encode_one(ENS_NAME_SELECTOR, pts[:], vals[:], allocator)
}

// resolve_calldata builds UniversalResolver resolve(bytes,bytes)
// calldata from a DNS-encoded name and an inner resolver call.
@(require_results)
resolve_calldata :: proc(
	name_dns: []u8,
	data: []u8,
	allocator := context.allocator,
) -> ([]u8, Error) {
	pts := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Bytes{}}
	vals := [2]abi.Abi_Value{
		abi.Val_Bytes{data = name_dns},
		abi.Val_Bytes{data = data},
	}
	return encode_one(ENS_RESOLVE_SELECTOR, pts[:], vals[:], allocator)
}

// reverse_calldata builds the legacy UniversalResolver reverse(bytes)
// calldata. reverse_name_dns is the DNS-encoded reverse name
// (<address>.addr.reverse).
@(require_results)
reverse_calldata :: proc(reverse_name_dns: []u8, allocator := context.allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Bytes{}}
	vals := [1]abi.Abi_Value{abi.Val_Bytes{data = reverse_name_dns}}
	return encode_one(ENS_REVERSE_SELECTOR, pts[:], vals[:], allocator)
}

// reverse_coin_calldata builds the ENSIP-19 UniversalResolver
// reverse(bytes,uint256) calldata. lookup_address is the raw encoded
// address bytes (20 bytes for EVM addresses) and coin_type is the ENSIP-9
// or ENSIP-11 coin type.
@(require_results)
reverse_coin_calldata :: proc(
	lookup_address: []u8,
	coin_type: u64,
	allocator := context.allocator,
) -> ([]u8, Error) {
	pts := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Uint{bits = 256}}
	vals := [2]abi.Abi_Value{
		abi.Val_Bytes{data = lookup_address},
		abi.Val_Uint{value = types.u256_from_u64(coin_type)},
	}
	return encode_one(ENS_REVERSE_COIN_SELECTOR, pts[:], vals[:], allocator)
}

@(private, require_results)
decode_address_single :: proc(data: []u8, allocator: runtime.Allocator) -> (types.Address, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Address{}}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return {}, .Invalid_Response
	}
	defer abi.values_destroy(vals, allocator)
	if len(vals) != 1 {
		return {}, .Invalid_Response
	}
	v, ok := vals[0].(abi.Val_Address)
	if !ok {
		return {}, .Invalid_Response
	}
	return v.value, .None
}

@(private, require_results)
decode_string_single :: proc(data: []u8, allocator: runtime.Allocator) -> (string, Error) {
	pts := [1]abi.Abi_Type{abi.Type_String{}}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return "", .Invalid_Response
	}
	if len(vals) != 1 {
		abi.values_destroy(vals, allocator)
		return "", .Invalid_Response
	}
	v, ok := vals[0].(abi.Val_String)
	if !ok {
		abi.values_destroy(vals, allocator)
		return "", .Invalid_Response
	}
	out := v.value
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, .None
}

@(private, require_results)
decode_bytes_single :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	pts := [1]abi.Abi_Type{abi.Type_Bytes{}}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return nil, .Invalid_Response
	}
	if len(vals) != 1 {
		abi.values_destroy(vals, allocator)
		return nil, .Invalid_Response
	}
	v, ok := vals[0].(abi.Val_Bytes)
	if !ok {
		abi.values_destroy(vals, allocator)
		return nil, .Invalid_Response
	}
	out := v.data
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, .None
}

// decode_resolver_result decodes an ENS registry resolver(bytes32)
// return value.
@(require_results)
decode_resolver_result :: proc(data: []u8, allocator := context.allocator) -> (types.Address, Error) {
	return decode_address_single(data, allocator)
}

// decode_addr_result decodes an addr(bytes32) return value.
@(require_results)
decode_addr_result :: proc(data: []u8, allocator := context.allocator) -> (types.Address, Error) {
	return decode_address_single(data, allocator)
}

// decode_addr_multichain_result decodes an addr(bytes32,uint256) bytes
// return value. The returned slice is owned by the caller.
@(require_results)
decode_addr_multichain_result :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	return decode_bytes_single(data, allocator)
}

// decode_text_result decodes a text(bytes32,string) return value. The
// returned string is owned by the caller.
@(require_results)
decode_text_result :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	return decode_string_single(data, allocator)
}

// decode_contenthash_result decodes a contenthash(bytes32) return
// value. The returned slice is owned by the caller.
@(require_results)
decode_contenthash_result :: proc(data: []u8, allocator := context.allocator) -> ([]u8, Error) {
	return decode_bytes_single(data, allocator)
}

// decode_name_result decodes a name(bytes32) return value. The returned
// string is owned by the caller.
@(require_results)
decode_name_result :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	return decode_string_single(data, allocator)
}

// decode_resolve_result decodes UniversalResolver resolve(bytes,bytes)
// return data as (bytes result, address resolver). result is owned by
// the caller.
@(require_results)
decode_resolve_result :: proc(data: []u8, allocator := context.allocator) -> (Resolve_Result, Error) {
	pts := [2]abi.Abi_Type{abi.Type_Bytes{}, abi.Type_Address{}}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return {}, .Invalid_Response
	}
	if len(vals) != 2 {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	raw, bytes_ok := vals[0].(abi.Val_Bytes)
	addr, addr_ok := vals[1].(abi.Val_Address)
	if !bytes_ok || !addr_ok {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	out := Resolve_Result{result = raw.data, resolver = addr.value}
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, .None
}

// decode_reverse_result decodes the legacy UniversalResolver
// reverse(bytes) return tuple.
@(require_results)
decode_reverse_result :: proc(data: []u8, allocator := context.allocator) -> (Reverse_Result, Error) {
	pts := [4]abi.Abi_Type{
		abi.Type_String{},
		abi.Type_Address{},
		abi.Type_Address{},
		abi.Type_Address{},
	}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return {}, .Invalid_Response
	}
	if len(vals) != 4 {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	name_v, name_ok := vals[0].(abi.Val_String)
	addr_v, addr_ok := vals[1].(abi.Val_Address)
	reverse_v, reverse_ok := vals[2].(abi.Val_Address)
	resolver_v, resolver_ok := vals[3].(abi.Val_Address)
	if !name_ok || !addr_ok || !reverse_ok || !resolver_ok {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	out := Reverse_Result{
		name             = name_v.value,
		address          = addr_v.value,
		reverse_resolver = reverse_v.value,
		resolver         = resolver_v.value,
	}
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, .None
}

// decode_reverse_coin_result decodes the ENSIP-19 UniversalResolver
// reverse(bytes,uint256) return tuple. primary is owned by the caller.
@(require_results)
decode_reverse_coin_result :: proc(data: []u8, allocator := context.allocator) -> (Reverse_Coin_Result, Error) {
	pts := [3]abi.Abi_Type{abi.Type_String{}, abi.Type_Address{}, abi.Type_Address{}}
	vals, derr := abi.decode_params(pts[:], data, allocator)
	if derr != .None {
		return {}, .Invalid_Response
	}
	if len(vals) != 3 {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	name_v, name_ok := vals[0].(abi.Val_String)
	resolver_v, resolver_ok := vals[1].(abi.Val_Address)
	reverse_v, reverse_ok := vals[2].(abi.Val_Address)
	if !name_ok || !resolver_ok || !reverse_ok {
		abi.values_destroy(vals, allocator)
		return {}, .Invalid_Response
	}
	out := Reverse_Coin_Result{
		primary          = name_v.value,
		resolver         = resolver_v.value,
		reverse_resolver = reverse_v.value,
	}
	vals[0] = abi.Val_Uint{}
	abi.values_destroy(vals, allocator)
	return out, .None
}
