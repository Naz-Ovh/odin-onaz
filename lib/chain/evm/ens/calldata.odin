package ens

import "base:runtime"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Low-level ENS calldata builders and return-data decoders. Builders have an
// allocation-free `_buf` form and a one-allocation form; callers free results.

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

ENS_RESOLVER_CALLDATA_BYTES :: 4 + 32
ENS_ADDR_CALLDATA_BYTES :: 4 + 32
ENS_ADDR_MULTICHAIN_CALLDATA_BYTES :: 4 + 2 * 32
ENS_CONTENTHASH_CALLDATA_BYTES :: 4 + 32
ENS_NAME_CALLDATA_BYTES :: 4 + 32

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
ens_finish :: proc(w: ^abi.Word_Writer) -> (out: []u8, err: Error) {
	res, derr := abi.word_writer_done(w)
	if derr != .None {
		return nil, .Abi_Error
	}
	return res, nil
}

@(private, require_results)
ens_span_total :: proc(base, a_len: int, b_len := -1) -> (int, Error) {
	sa, aerr := abi.word_bytes_span(a_len)
	if aerr != .None {
		return 0, .Abi_Error
	}
	total, terr := abi.word_add_len(base, sa)
	if terr != .None {
		return 0, .Abi_Error
	}
	if b_len >= 0 {
		sb, berr := abi.word_bytes_span(b_len)
		if berr != .None {
			return 0, .Abi_Error
		}
		total, terr = abi.word_add_len(total, sb)
		if terr != .None {
			return 0, .Abi_Error
		}
	}
	return total, nil
}

@(private, require_results)
encode_fixed32_buf :: proc(selector: [4]u8, node: types.Hash, dst: []u8) -> (out: []u8, err: Error) {
	w, werr := abi.word_writer_init(dst, ENS_RESOLVER_CALLDATA_BYTES)
	if werr != .None {
		return nil, .Abi_Error
	}
	h := node
	abi.word_put_selector(&w, selector)
	abi.word_put_fixed_bytes(&w, h[:])
	return ens_finish(&w)
}

@(private, require_results)
ens_fixed32_calldata :: proc(
	selector: [4]u8,
	node: types.Hash,
	allocator: runtime.Allocator,
) -> ([]u8, Error) {
	buf, berr := ens_alloc_buf(ENS_RESOLVER_CALLDATA_BYTES, allocator)
	if berr != .None {
		return nil, berr
	}
	return encode_fixed32_buf(selector, node, buf)
}

@(require_results)
resolver_calldata_buf :: proc(node: types.Hash, dst: []u8) -> (out: []u8, err: Error) {
	return encode_fixed32_buf(ENS_RESOLVER_SELECTOR, node, dst)
}

// addr_calldata_buf builds the EIP-137 addr(bytes32) resolver call.
@(require_results)
addr_calldata_buf :: proc(node: types.Hash, dst: []u8) -> (out: []u8, err: Error) {
	return encode_fixed32_buf(ENS_ADDR_SELECTOR, node, dst)
}

@(require_results)
addr_multichain_calldata_buf :: proc(node: types.Hash, coin_type: u64, dst: []u8) -> (out: []u8, err: Error) {
	w, werr := abi.word_writer_init(dst, ENS_ADDR_MULTICHAIN_CALLDATA_BYTES)
	if werr != .None {
		return nil, .Abi_Error
	}
	h := node
	abi.word_put_selector(&w, ENS_ADDR_MULTICHAIN_SELECTOR)
	abi.word_put_fixed_bytes(&w, h[:])
	abi.word_put_u64(&w, coin_type)
	return ens_finish(&w)
}

@(require_results)
text_calldata_buf :: proc(node: types.Hash, key: string, dst: []u8) -> (out: []u8, err: Error) {
	total, terr := ens_span_total(4 + 2 * 32, len(key))
	if terr != .None {
		return nil, terr
	}
	w, werr := abi.word_writer_init(dst, total)
	if werr != .None {
		return nil, .Abi_Error
	}
	h := node
	abi.word_put_selector(&w, ENS_TEXT_SELECTOR)
	abi.word_put_fixed_bytes(&w, h[:])
	abi.word_put_u64(&w, 64)
	abi.word_put_string(&w, key)
	return ens_finish(&w)
}

@(require_results)
contenthash_calldata_buf :: proc(node: types.Hash, dst: []u8) -> (out: []u8, err: Error) {
	return encode_fixed32_buf(ENS_CONTENTHASH_SELECTOR, node, dst)
}

@(require_results)
name_calldata_buf :: proc(node: types.Hash, dst: []u8) -> (out: []u8, err: Error) {
	return encode_fixed32_buf(ENS_NAME_SELECTOR, node, dst)
}

@(require_results)
resolve_calldata_buf :: proc(name_dns: []u8, data: []u8, dst: []u8) -> (out: []u8, err: Error) {
	total, terr := ens_span_total(4 + 2 * 32, len(name_dns), len(data))
	if terr != .None {
		return nil, terr
	}
	s1, _ := abi.word_bytes_span(len(name_dns))
	w, werr := abi.word_writer_init(dst, total)
	if werr != .None {
		return nil, .Abi_Error
	}
	abi.word_put_selector(&w, ENS_RESOLVE_SELECTOR)
	abi.word_put_u64(&w, 64)
	abi.word_put_u64(&w, 64 + u64(s1))
	abi.word_put_bytes(&w, name_dns)
	abi.word_put_bytes(&w, data)
	return ens_finish(&w)
}

@(require_results)
reverse_calldata_buf :: proc(reverse_name_dns: []u8, dst: []u8) -> (out: []u8, err: Error) {
	total, terr := ens_span_total(4 + 32, len(reverse_name_dns))
	if terr != .None {
		return nil, terr
	}
	w, werr := abi.word_writer_init(dst, total)
	if werr != .None {
		return nil, .Abi_Error
	}
	abi.word_put_selector(&w, ENS_REVERSE_SELECTOR)
	abi.word_put_u64(&w, 32)
	abi.word_put_bytes(&w, reverse_name_dns)
	return ens_finish(&w)
}

@(require_results)
reverse_coin_calldata_buf :: proc(
	lookup_address: []u8,
	coin_type: u64,
	dst: []u8,
) -> (out: []u8, err: Error) {
	total, terr := ens_span_total(4 + 2 * 32, len(lookup_address))
	if terr != .None {
		return nil, terr
	}
	w, werr := abi.word_writer_init(dst, total)
	if werr != .None {
		return nil, .Abi_Error
	}
	abi.word_put_selector(&w, ENS_REVERSE_COIN_SELECTOR)
	abi.word_put_u64(&w, 64)
	abi.word_put_u64(&w, coin_type)
	abi.word_put_bytes(&w, lookup_address)
	return ens_finish(&w)
}

@(private, require_results)
ens_alloc_buf :: proc(size: int, allocator: runtime.Allocator) -> (buf: []u8, err: Error) {
	if size < 0 {
		return nil, .Abi_Error
	}
	out, aerr := make([]u8, size, allocator)
	if aerr != nil {
		return nil, .Abi_Error
	}
	return out, nil
}

// resolver_calldata builds ENS registry resolver(bytes32) calldata.
@(require_results)
resolver_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	return ens_fixed32_calldata(ENS_RESOLVER_SELECTOR, node, allocator)
}

// addr_calldata builds the EIP-137 addr(bytes32) resolver call.
@(require_results)
addr_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	return ens_fixed32_calldata(ENS_ADDR_SELECTOR, node, allocator)
}

// addr_multichain_calldata builds the ENSIP-9 multichain
// addr(bytes32,uint256) resolver call.
@(require_results)
addr_multichain_calldata :: proc(
	node: types.Hash,
	coin_type: u64,
	allocator := context.allocator,
) -> ([]u8, Error) {
	buf, berr := ens_alloc_buf(ENS_ADDR_MULTICHAIN_CALLDATA_BYTES, allocator)
	if berr != .None {
		return nil, berr
	}
	return addr_multichain_calldata_buf(node, coin_type, buf)
}

// text_calldata builds the EIP-634 text(bytes32,string) resolver call.
@(require_results)
text_calldata :: proc(
	node: types.Hash,
	key: string,
	allocator := context.allocator,
) -> ([]u8, Error) {
	total, terr := ens_span_total(4 + 2 * 32, len(key))
	if terr != .None {
		return nil, terr
	}
	buf, berr := ens_alloc_buf(total, allocator)
	if berr != .None {
		return nil, berr
	}
	return text_calldata_buf(node, key, buf)
}

// contenthash_calldata builds the EIP-1577 contenthash(bytes32) call.
@(require_results)
contenthash_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	return ens_fixed32_calldata(ENS_CONTENTHASH_SELECTOR, node, allocator)
}

// name_calldata builds the EIP-181 name(bytes32) reverse-resolver call.
@(require_results)
name_calldata :: proc(node: types.Hash, allocator := context.allocator) -> ([]u8, Error) {
	return ens_fixed32_calldata(ENS_NAME_SELECTOR, node, allocator)
}

// resolve_calldata builds UniversalResolver resolve(bytes,bytes)
// calldata from a DNS-encoded name and an inner resolver call.
@(require_results)
resolve_calldata :: proc(
	name_dns: []u8,
	data: []u8,
	allocator := context.allocator,
) -> ([]u8, Error) {
	total, terr := ens_span_total(4 + 2 * 32, len(name_dns), len(data))
	if terr != .None {
		return nil, terr
	}
	buf, berr := ens_alloc_buf(total, allocator)
	if berr != .None {
		return nil, berr
	}
	return resolve_calldata_buf(name_dns, data, buf)
}

// reverse_calldata builds the legacy UniversalResolver reverse(bytes)
// calldata. reverse_name_dns is the DNS-encoded reverse name
// (<address>.addr.reverse).
@(require_results)
reverse_calldata :: proc(reverse_name_dns: []u8, allocator := context.allocator) -> ([]u8, Error) {
	total, terr := ens_span_total(4 + 32, len(reverse_name_dns))
	if terr != .None {
		return nil, terr
	}
	buf, berr := ens_alloc_buf(total, allocator)
	if berr != .None {
		return nil, berr
	}
	return reverse_calldata_buf(reverse_name_dns, buf)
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
	total, terr := ens_span_total(4 + 2 * 32, len(lookup_address))
	if terr != .None {
		return nil, terr
	}
	buf, berr := ens_alloc_buf(total, allocator)
	if berr != .None {
		return nil, berr
	}
	return reverse_coin_calldata_buf(lookup_address, coin_type, buf)
}
