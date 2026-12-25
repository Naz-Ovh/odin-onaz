package tx

import "base:intrinsics"
import "core:encoding/endian"
import types "onaz:chain/evm/types"

// Strict zero-copy RLP cursor used by transaction decoding. It performs the
// same canonical header, prefix and integer checks as the rlp package and
// maps every failure to this package's Error values. Transaction schemas are
// at most four lists deep, well under rlp.MAX_DEPTH, so no depth counter is
// needed.

@(private)
Tx_Cursor :: struct {
	data: []u8,
	pos:  int,
}

// dec_item_long reads a long-form string or list header and its payload.
// #no_bounds_check proof: pos < len(data); ll > len - pos - 1 is rejected
// before reading the ll length bytes at pos+1..pos+ll; plen is bounded by
// int and checked against the remaining bytes before slicing.
@(private, require_results)
dec_item_long :: proc(d: ^Tx_Cursor, b0: u8) -> ([]u8, Error) #no_bounds_check {
	base: u8 = 0xf7 if b0 >= 0xf8 else 0xb7
	ll := int(b0 - base)
	if ll > len(d.data) - d.pos - 1 {
		return nil, .Invalid_Rlp
	}
	if d.data[d.pos + 1] == 0 {
		return nil, .Invalid_Rlp
	}
	plen_u: u64
	for i in 0 ..< ll {
		plen_u = (plen_u << 8) | u64(d.data[d.pos + 1 + i])
	}
	if plen_u > u64(max(int)) {
		return nil, .Invalid_Rlp
	}
	plen := int(plen_u)
	if plen < 56 {
		return nil, .Invalid_Rlp
	}
	start := d.pos + 1 + ll
	if plen > len(d.data) - start {
		return nil, .Invalid_Rlp
	}
	d.pos = start + plen
	return d.data[start:start + plen], .None
}

// dec_string parses a canonical RLP byte string (inline short forms, cold
// long-string path) and rejects lists.
// #no_bounds_check proof: pos is checked before data[pos]; short payload_len
// is bounded by remaining bytes before slicing; long strings delegate to the
// bounds-proved dec_item_long.
@(private, require_results)
dec_string :: #force_inline proc(d: ^Tx_Cursor) -> ([]u8, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return nil, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0x80 {
		payload := d.data[d.pos:d.pos + 1]
		d.pos += 1
		return payload, .None
	}
	if b0 <= 0xb7 {
		n := int(b0 - 0x80)
		start := d.pos + 1
		if n > len(d.data) - start {
			return nil, .Invalid_Rlp
		}
		if n == 1 && d.data[start] < 0x80 {
			return nil, .Invalid_Rlp
		}
		d.pos = start + n
		return d.data[start:start + n], .None
	}
	if b0 < 0xc0 {
		return dec_item_long(d, b0)
	}
	return nil, .Invalid_Rlp
}

// dec_list parses an RLP list header and returns its bounded payload view.
// #no_bounds_check proof: pos is checked before data[pos]; short list
// payload_len is bounded by remaining bytes before slicing; long lists
// delegate to the bounds-proved dec_item_long.
@(private, require_results)
dec_list :: #force_inline proc(d: ^Tx_Cursor) -> ([]u8, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return nil, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0xc0 {
		return nil, .Invalid_Rlp
	}
	if b0 <= 0xf7 {
		n := int(b0 - 0xc0)
		start := d.pos + 1
		if n > len(d.data) - start {
			return nil, .Invalid_Rlp
		}
		d.pos = start + n
		return d.data[start:start + n], .None
	}
	return dec_item_long(d, b0)
}

// read_be_u64 decodes 0..8 big-endian payload bytes.
// #no_bounds_check proof: every fixed-width load is guarded by len(p) equal
// to that width, and the tail loop runs over exactly len(p) bytes.
@(private, require_results)
read_be_u64 :: #force_inline proc(p: []u8) -> u64 #no_bounds_check {
	switch len(p) {
	case 0:
		return 0
	case 1:
		return u64(p[0])
	case 2:
		return u64(endian.unchecked_get_u16be(p))
	case 4:
		return u64(endian.unchecked_get_u32be(p))
	case 8:
		return endian.unchecked_get_u64be(p)
	}
	v: u64
	for b in p {
		v = (v << 8) | u64(b)
	}
	return v
}

// copy20_from_payload copies a validated 20-byte address payload.
// #no_bounds_check proof: callers check len(p) == 20; the loads read bytes
// 0..19 of p and the stores write exactly within the 20-byte Address.
@(private)
copy20_from_payload :: #force_inline proc(dst: ^types.Address, p: []u8) #no_bounds_check {
	s := uintptr(raw_data(p))
	d := uintptr(dst)
	intrinsics.unaligned_store((^u64)(d), intrinsics.unaligned_load((^u64)(s)))
	intrinsics.unaligned_store((^u64)(d + 8), intrinsics.unaligned_load((^u64)(s + 8)))
	intrinsics.unaligned_store((^u32)(d + 16), intrinsics.unaligned_load((^u32)(s + 16)))
}

// copy32_from_payload copies a validated 32-byte hash payload.
// #no_bounds_check proof: callers check len(p) == 32; the loads read bytes
// 0..31 of p and the stores write exactly within the 32-byte Hash.
@(private)
copy32_from_payload :: #force_inline proc(dst: ^types.Hash, p: []u8) #no_bounds_check {
	s := uintptr(raw_data(p))
	d := uintptr(dst)
	for i in 0 ..< 4 {
		intrinsics.unaligned_store((^u64)(d + uintptr(i * 8)), intrinsics.unaligned_load((^u64)(s + uintptr(i * 8))))
	}
}

// dec_u256_lt compares a < b without allocating or calling across packages.
@(private, require_results)
dec_u256_lt :: #force_inline proc(a, b: types.U256) -> bool {
	if a.limbs[3] != b.limbs[3] { return a.limbs[3] < b.limbs[3] }
	if a.limbs[2] != b.limbs[2] { return a.limbs[2] < b.limbs[2] }
	if a.limbs[1] != b.limbs[1] { return a.limbs[1] < b.limbs[1] }
	return a.limbs[0] < b.limbs[0]
}

// dec_signature_valid matches types.signature_is_valid inline.
@(private, require_results)
dec_signature_valid :: #force_inline proc(sig: types.Signature) -> bool {
	if sig.y_parity > 1 {
		return false
	}
	if (sig.r.limbs[0] | sig.r.limbs[1] | sig.r.limbs[2] | sig.r.limbs[3]) == 0 {
		return false
	}
	if !dec_u256_lt(sig.r, types.SECP256K1_N) {
		return false
	}
	if (sig.s.limbs[0] | sig.s.limbs[1] | sig.s.limbs[2] | sig.s.limbs[3]) == 0 {
		return false
	}
	if !dec_u256_lt(sig.s, types.SECP256K1_N) {
		return false
	}
	return true
}

// u256_from_be_payload reads up to 32 big-endian payload bytes into
// little-endian limbs; the 32-byte case is four unaligned loads.
// #no_bounds_check proof: len(p) <= 32 is enforced by callers, p[24:],
// p[16:], p[8:] each have 8 bytes in the 32-byte case, and the chunk loop
// only slices at off <= len(p)-8.
@(private, require_results)
u256_from_be_payload :: #force_inline proc(p: []u8) -> types.U256 #no_bounds_check {
	u: types.U256
	n := len(p)
	if n == 0 {
		return u
	}
	if n == 32 {
		u.limbs[0] = endian.unchecked_get_u64be(p[24:])
		u.limbs[1] = endian.unchecked_get_u64be(p[16:])
		u.limbs[2] = endian.unchecked_get_u64be(p[8:])
		u.limbs[3] = endian.unchecked_get_u64be(p[0:])
		return u
	}
	off := n
	li := 0
	for off >= 8 {
		off -= 8
		u.limbs[li] = endian.unchecked_get_u64be(p[off:])
		li += 1
	}
	if off > 0 {
		v: u64
		for i in 0 ..< off {
			v = (v << 8) | u64(p[i])
		}
		u.limbs[li] = v
	}
	return u
}

// dec_u64_field parses an RLP integer of at most 8 payload bytes directly
// from the canonical header; every other form is Invalid_Rlp.
// #no_bounds_check proof: pos < len(data) is checked before data[pos]; the
// short-string length is checked against len - (pos+1) before slicing, and
// the fixed-width calls into read_be_u64 only see len <= 8.
@(private, require_results)
dec_u64_field :: #force_inline proc(d: ^Tx_Cursor) -> (u64, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return 0, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0x80 {
		if b0 == 0 {
			return 0, .Invalid_Rlp
		}
		d.pos += 1
		return u64(b0), .None
	}
	if b0 > 0x88 {
		return 0, .Invalid_Rlp
	}
	n := int(b0 - 0x80)
	start := d.pos + 1
	if n > len(d.data) - start {
		return 0, .Invalid_Rlp
	}
	if n == 1 && d.data[start] < 0x80 {
		return 0, .Invalid_Rlp
	}
	if n > 0 && d.data[start] == 0 {
		return 0, .Invalid_Rlp
	}
	d.pos = start + n
	return read_be_u64(d.data[start:start + n]), .None
}

// dec_u256_field parses an RLP integer of at most 32 payload bytes directly.
// #no_bounds_check proof: pos < len(data) is checked before data[pos]; only
// short strings (payload <= 32) reach the slice, whose length was checked
// against the remaining input, and u256_from_be_payload reads within it.
@(private, require_results)
dec_u256_field :: #force_inline proc(d: ^Tx_Cursor) -> (types.U256, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return {}, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0x80 {
		if b0 == 0 {
			return {}, .Invalid_Rlp
		}
		d.pos += 1
		return types.U256{limbs = {u64(b0), 0, 0, 0}}, .None
	}
	if b0 > 0xb7 {
		return {}, .Invalid_Rlp
	}
	n := int(b0 - 0x80)
	start := d.pos + 1
	if n > len(d.data) - start {
		return {}, .Invalid_Rlp
	}
	if n == 1 && d.data[start] < 0x80 {
		return {}, .Invalid_Rlp
	}
	if n > 0 && d.data[start] == 0 {
		return {}, .Invalid_Rlp
	}
	if n > 32 {
		return {}, .Invalid_Rlp
	}
	d.pos = start + n
	return u256_from_be_payload(d.data[start:start + n]), .None
}

// dec_chain_id decodes a 256-bit canonical integer then requires it to fit
// in u64, yielding Invalid_Chain_Id for wider canonical values.
// #no_bounds_check proof: pos < len(data) is checked before data[pos]; short
// string bounds are checked before slicing, and read_be_u64 only runs when
// n <= 8.
@(private, require_results)
dec_chain_id :: #force_inline proc(d: ^Tx_Cursor) -> (u64, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return 0, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0x80 {
		if b0 == 0 {
			return 0, .Invalid_Rlp
		}
		d.pos += 1
		return u64(b0), .None
	}
	if b0 > 0xb7 {
		return 0, .Invalid_Rlp
	}
	n := int(b0 - 0x80)
	start := d.pos + 1
	if n > len(d.data) - start {
		return 0, .Invalid_Rlp
	}
	if n == 1 && d.data[start] < 0x80 {
		return 0, .Invalid_Rlp
	}
	if n > 0 && d.data[start] == 0 {
		return 0, .Invalid_Rlp
	}
	if n > 32 {
		return 0, .Invalid_Rlp
	}
	if n > 8 {
		return 0, .Invalid_Chain_Id
	}
	d.pos = start + n
	return read_be_u64(d.data[start:start + n]), .None
}

// dec_parity decodes the signature y_parity integer: a canonical 0/1 byte
// or empty string. Width overflow maps to Invalid_V after the leading-zero
// check; non-canonical headers and lists map to Invalid_Rlp.
// #no_bounds_check proof: pos is checked before data[pos]; short payload
// bounds are checked before reading data[start]; long strings delegate to
// dec_item_long and have payload length >= 56, so payload[0] is valid.
@(private, require_results)
dec_parity :: #force_inline proc(d: ^Tx_Cursor) -> (u8, Error) #no_bounds_check {
	if d.pos >= len(d.data) {
		return 0, .Invalid_Rlp
	}
	b0 := d.data[d.pos]
	if b0 < 0x80 {
		if b0 == 0 {
			return 0, .Invalid_Rlp
		}
		d.pos += 1
		if b0 > 1 {
			return 0, .Invalid_V
		}
		return b0, .None
	}
	if b0 <= 0xb7 {
		n := int(b0 - 0x80)
		start := d.pos + 1
		if n > len(d.data) - start {
			return 0, .Invalid_Rlp
		}
		if n == 1 && d.data[start] < 0x80 {
			return 0, .Invalid_Rlp
		}
		if n > 0 && d.data[start] == 0 {
			return 0, .Invalid_Rlp
		}
		if n > 1 {
			return 0, .Invalid_V
		}
		d.pos = start + n
		if n == 1 {
			v := d.data[start]
			if v > 1 {
				return 0, .Invalid_V
			}
			return v, .None
		}
		return 0, .None
	}
	if b0 < 0xc0 {
		payload, err := dec_item_long(d, b0)
		if err != .None {
			return 0, err
		}
		if payload[0] == 0 {
			return 0, .Invalid_Rlp
		}
		return 0, .Invalid_V
	}
	return 0, .Invalid_Rlp
}

@(private, require_results)
dec_to_maybe :: #force_inline proc(d: ^Tx_Cursor) -> (Maybe(types.Address), Error) {
	payload, err := dec_string(d)
	if err != .None {
		return nil, err
	}
	if len(payload) == 0 {
		return nil, .None
	}
	if len(payload) != 20 {
		return nil, .Invalid_Address
	}
	addr: types.Address
	copy20_from_payload(&addr, payload)
	return addr, .None
}

@(private, require_results)
dec_signature_tail :: #force_inline proc(d: ^Tx_Cursor) -> (types.Signature, Error) {
	parity, perr := dec_parity(d)
	if perr != .None {
		return {}, perr
	}
	r, rerr := dec_u256_field(d)
	if rerr != .None {
		return {}, rerr
	}
	s, serr := dec_u256_field(d)
	if serr != .None {
		return {}, serr
	}
	sig := types.Signature{r = r, s = s, y_parity = parity}
	if !dec_signature_valid(sig) {
		return {}, .Invalid_Signature
	}
	return sig, .None
}
