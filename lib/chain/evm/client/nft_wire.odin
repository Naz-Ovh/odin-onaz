package client

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

// Shared allocation-free NFT ABI wire primitives for checked calldata
// encoders and strict scalar result decoders.

@(private)
NFT_WIRE_WORD_BYTES :: 32

@(private)
nft_wire_write_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 24 {
		dst[pos + i] = 0
	}
	v := value
	for i in 0 ..< 8 {
		dst[pos + 31 - i] = u8(v & 0xff)
		v >>= 8
	}
}

@(private)
nft_wire_write_u256 :: proc(dst: []u8, pos: int, value: types.U256) {
	word := types.u256_to_be_bytes(value)
	copy(dst[pos:pos + NFT_WIRE_WORD_BYTES], word[:])
}

@(private)
nft_wire_write_address :: proc(dst: []u8, pos: int, address: types.Address) {
	for i in 0 ..< 12 {
		dst[pos + i] = 0
	}
	a := address
	copy(dst[pos + 12:pos + 32], a[:])
}

@(private)
nft_wire_write_bool :: proc(dst: []u8, pos: int, value: bool) {
	for i in 0 ..< NFT_WIRE_WORD_BYTES {
		dst[pos + i] = 0
	}
	dst[pos + 31] = 1 if value else 0
}

@(private, require_results)
nft_wire_ranges_overlap :: proc(a: rawptr, a_len: int, b: rawptr, b_len: int) -> bool {
	if a == nil || b == nil || a_len <= 0 || b_len <= 0 {
		return false
	}
	ap := uintptr(a)
	bp := uintptr(b)
	al := uintptr(a_len)
	bl := uintptr(b_len)
	if ap <= bp {
		return bp - ap < al
	}
	return ap - bp < bl
}

// nft_wire_decode_bool_word strictly decodes exactly one canonical ABI bool
// result word: 32 bytes, zero upper padding, final byte 0 or 1.
@(private, require_results)
nft_wire_decode_bool_word :: proc(data: []u8) -> (bool, Error) {
	if len(data) < NFT_WIRE_WORD_BYTES {
		return false, Error(abi.Error.Input_Too_Short)
	}
	if len(data) > NFT_WIRE_WORD_BYTES {
		return false, Error(abi.Error.Invalid_Length)
	}
	for i in 0 ..< NFT_WIRE_WORD_BYTES - 1 {
		if data[i] != 0 {
			return false, Error(abi.Error.Invalid_Padding)
		}
	}
	if data[NFT_WIRE_WORD_BYTES - 1] > 1 {
		return false, Error(abi.Error.Invalid_Bool)
	}
	return data[NFT_WIRE_WORD_BYTES - 1] == 1, nil
}
