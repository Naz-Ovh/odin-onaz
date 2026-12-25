package ens

import "base:runtime"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Low-level ENS return-data decoders; callers free owned strings/bytes.

@(private, require_results)
ens_clone_bytes :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(data) == 0 {
		return nil, .None
	}
	out, aerr := make([]u8, len(data), allocator)
	if aerr != nil {
		return nil, .Invalid_Response
	}
	copy(out, data)
	return out, .None
}

@(private, require_results)
ens_clone_string :: proc(data: string, allocator: runtime.Allocator) -> (string, Error) {
	if len(data) == 0 {
		return "", .None
	}
	out, aerr := make([]u8, len(data), allocator)
	if aerr != nil {
		return "", .Invalid_Response
	}
	copy(out, transmute([]u8)data)
	return string(out), .None
}

@(private, require_results)
decode_address_single :: proc(data: []u8, allocator: runtime.Allocator) -> (types.Address, Error) {
	_ = allocator
	r := abi.word_reader_init(data)
	v, verr := abi.word_reader_address(&r)
	if verr != .None {
		return {}, .Invalid_Response
	}
	return v, .None
}

@(private, require_results)
decode_string_single :: proc(data: []u8, allocator: runtime.Allocator) -> (string, Error) {
	r := abi.word_reader_init(data)
	offset, oerr := abi.word_reader_offset(&r, abi.WORD_BYTES)
	if oerr != .None {
		return "", .Invalid_Response
	}
	tail := abi.word_reader_at(data, offset, offset)
	raw, serr := abi.word_reader_string(&tail)
	if serr != .None {
		return "", .Invalid_Response
	}
	return ens_clone_string(raw, allocator)
}

@(private, require_results)
decode_bytes_single :: proc(data: []u8, allocator: runtime.Allocator) -> ([]u8, Error) {
	r := abi.word_reader_init(data)
	offset, oerr := abi.word_reader_offset(&r, abi.WORD_BYTES)
	if oerr != .None {
		return nil, .Invalid_Response
	}
	tail := abi.word_reader_at(data, offset, offset)
	raw, berr := abi.word_reader_bytes(&tail)
	if berr != .None {
		return nil, .Invalid_Response
	}
	return ens_clone_bytes(raw, allocator)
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
	r := abi.word_reader_init(data)
	if nerr := abi.word_reader_need(&r, 2 * abi.WORD_BYTES); nerr != .None {
		return {}, .Invalid_Response
	}
	offset, oerr := abi.word_reader_offset(&r, 2 * abi.WORD_BYTES)
	if oerr != .None {
		return {}, .Invalid_Response
	}
	resolver, aerr := abi.word_reader_address(&r)
	if aerr != .None {
		return {}, .Invalid_Response
	}
	tail := abi.word_reader_at(data, offset, offset)
	raw, berr := abi.word_reader_bytes(&tail)
	if berr != .None {
		return {}, .Invalid_Response
	}
	result, cerr := ens_clone_bytes(raw, allocator)
	if cerr != .None {
		return {}, .Invalid_Response
	}
	return Resolve_Result{result = result, resolver = resolver}, .None
}

// decode_reverse_result decodes the legacy UniversalResolver
// reverse(bytes) return tuple.
@(require_results)
decode_reverse_result :: proc(data: []u8, allocator := context.allocator) -> (Reverse_Result, Error) {
	r := abi.word_reader_init(data)
	if nerr := abi.word_reader_need(&r, 4 * abi.WORD_BYTES); nerr != .None {
		return {}, .Invalid_Response
	}
	offset, oerr := abi.word_reader_offset(&r, 4 * abi.WORD_BYTES)
	if oerr != .None {
		return {}, .Invalid_Response
	}
	resolved, a1err := abi.word_reader_address(&r)
	if a1err != .None {
		return {}, .Invalid_Response
	}
	reverse_resolver, a2err := abi.word_reader_address(&r)
	if a2err != .None {
		return {}, .Invalid_Response
	}
	resolver, a3err := abi.word_reader_address(&r)
	if a3err != .None {
		return {}, .Invalid_Response
	}
	tail := abi.word_reader_at(data, offset, offset)
	raw, serr := abi.word_reader_string(&tail)
	if serr != .None {
		return {}, .Invalid_Response
	}
	name, cerr := ens_clone_string(raw, allocator)
	if cerr != .None {
		return {}, .Invalid_Response
	}
	return Reverse_Result{
		name             = name,
		address          = resolved,
		reverse_resolver = reverse_resolver,
		resolver         = resolver,
	}, .None
}

// decode_reverse_coin_result decodes the ENSIP-19 UniversalResolver
// reverse(bytes,uint256) return tuple. primary is owned by the caller.
@(require_results)
decode_reverse_coin_result :: proc(data: []u8, allocator := context.allocator) -> (Reverse_Coin_Result, Error) {
	r := abi.word_reader_init(data)
	if nerr := abi.word_reader_need(&r, 3 * abi.WORD_BYTES); nerr != .None {
		return {}, .Invalid_Response
	}
	offset, oerr := abi.word_reader_offset(&r, 3 * abi.WORD_BYTES)
	if oerr != .None {
		return {}, .Invalid_Response
	}
	resolver, a1err := abi.word_reader_address(&r)
	if a1err != .None {
		return {}, .Invalid_Response
	}
	reverse_resolver, a2err := abi.word_reader_address(&r)
	if a2err != .None {
		return {}, .Invalid_Response
	}
	tail := abi.word_reader_at(data, offset, offset)
	raw, serr := abi.word_reader_string(&tail)
	if serr != .None {
		return {}, .Invalid_Response
	}
	primary, cerr := ens_clone_string(raw, allocator)
	if cerr != .None {
		return {}, .Invalid_Response
	}
	return Reverse_Coin_Result{
		primary          = primary,
		resolver         = resolver,
		reverse_resolver = reverse_resolver,
	}, .None
}
