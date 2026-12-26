package types

import "base:intrinsics"
import "core:simd"

ADDRESS_ZERO :: Address{}
HASH_ZERO :: Hash{}
BLOOM_ZERO :: Bloom{}

address_is_zero :: proc "contextless" (a: Address) -> bool {
	return a == ADDRESS_ZERO
}

hash_is_zero :: proc "contextless" (h: Hash) -> bool {
	return h == HASH_ZERO
}

bloom_is_zero :: proc "contextless" (b: Bloom) -> bool {
	return b == BLOOM_ZERO
}

when simd.HAS_HARDWARE_SIMD {
	// address_scan16 decodes 16 hex letters and marks valid, lowercase and uppercase lanes.
	@(private)
	address_scan16 :: #force_inline proc "contextless" (v: simd.u8x16) -> (decoded: Hex_Vec8, valid: simd.u8x16, lower: simd.u8x16, upper: simd.u8x16) {
		V :: simd.u8x16
		digit := simd.lanes_eq(simd.clamp(v, V('0'), V('9')), v)
		folded := v | V(0x20)
		letter := simd.lanes_eq(simd.clamp(folded, V('a'), V('f')), folded)
		low := v & V(0x0F)
		nib := simd.add(low, letter & V(9))
		ev, od := simd.deinterleave(nib, 2)
		decoded = simd.shl(ev, Hex_Vec8(4)) | od
		valid = digit | letter
		case_bits := v & V(0x60)
		lower = simd.lanes_eq(case_bits, V(0x60))
		upper = simd.lanes_eq(case_bits, V(0x40))
		return
	}

	// address_encode40_lower writes the 40 lowercase hex letters of addr.
	@(private)
	address_encode40_lower :: #force_inline proc "contextless" (addr: ^Address, out: []u8) #no_bounds_check {
		V16 :: simd.u8x16
		V32 :: simd.u8x32
		// #no_bounds_check proof: addr is [20]u8, so 16-byte loads at 0 and 4
		// stay in 0..19; out has 40 bytes, so 32-byte stores at 0 and 8 stay in 0..39.
		ab := uintptr(addr)
		ob := uintptr(raw_data(out))
		v0 := intrinsics.unaligned_load((^V16)(ab))
		v1 := intrinsics.unaligned_load((^V16)(ab + 4))
		o0 := simd.interleave(hex_nibble_chars16(simd.shr(v0, V16(4))), hex_nibble_chars16(v0 & V16(0x0F)))
		o1 := simd.interleave(hex_nibble_chars16(simd.shr(v1, V16(4))), hex_nibble_chars16(v1 & V16(0x0F)))
		intrinsics.unaligned_store((^V32)(ob), o0)
		intrinsics.unaligned_store((^V32)(ob + 8), o1)
	}

	// address_mask32_value upper-cases each letter whose hash nibble is 8 or more.
	@(private)
	address_mask32_value :: #force_inline proc "contextless" (chars: []u8, hbytes: []u8) -> simd.u8x32 #no_bounds_check {
		V16 :: simd.u8x16
		V32 :: simd.u8x32
		// #no_bounds_check proof: chars has at least 32 bytes and hbytes at
		// least 16 bytes at every call site below.
		c := intrinsics.unaligned_load((^V32)(uintptr(raw_data(chars))))
		hv := intrinsics.unaligned_load((^V16)(uintptr(raw_data(hbytes))))
		nib := simd.interleave(simd.shr(hv, V16(4)), hv & V16(0x0F))
		letter := simd.lanes_ge(c & V32(0x40), V32(1))
		high := simd.lanes_ge(nib, V32(8))
		toggle := (letter & high) & V32(0x20)
		return c ~ toggle
	}

	// address_checksum_mask40 applies the EIP-55 case mask of h to 40 lowercase letters.
	@(private)
	address_checksum_mask40 :: #force_inline proc "contextless" (out: []u8, h: []u8) #no_bounds_check {
		V32 :: simd.u8x32
		// #no_bounds_check proof: out has 40 bytes and h has 32 bytes; the two
		// 32-char windows at 0 and 8 cover all 40 chars without reading outside
		// either buffer. Both windows are computed before either store so the
		// overlapping 8..31 range is masked once from the lowercase text.
		r0 := address_mask32_value(out[:32], h[:16])
		r1 := address_mask32_value(out[8:40], h[4:20])
		op := uintptr(raw_data(out))
		intrinsics.unaligned_store((^V32)(op), r0)
		intrinsics.unaligned_store((^V32)(op + 8), r1)
	}

	// address_equal40 compares two 40-byte texts.
	@(private)
	address_equal40 :: #force_inline proc "contextless" (a: ^[40]u8, b: string) -> bool #no_bounds_check {
		V16 :: simd.u8x16
		// #no_bounds_check proof: both operands are 40 bytes; loads at 0, 16
		// and 24 read 16 bytes each within 0..39.
		ap := uintptr(a)
		bp := uintptr(raw_data(transmute([]u8)b))
		e0 := simd.lanes_eq(intrinsics.unaligned_load((^V16)(ap)), intrinsics.unaligned_load((^V16)(bp)))
		e1 := simd.lanes_eq(intrinsics.unaligned_load((^V16)(ap + 16)), intrinsics.unaligned_load((^V16)(bp + 16)))
		e2 := simd.lanes_eq(intrinsics.unaligned_load((^V16)(ap + 24)), intrinsics.unaligned_load((^V16)(bp + 24)))
		all := e0 & e1 & e2
		return u16(transmute(u16)intrinsics.simd_extract_msbs(all)) == 0xFFFF
	}
}

// address_checksum_hex_into writes the 40-char EIP-55 mixed-case hex form of
// addr into out (no prefix, exactly 40 bytes).
@(private)
address_checksum_hex_into :: #force_no_inline proc(addr: Address, out: []u8) #no_bounds_check {
	// #no_bounds_check proof: callers pass a 40-byte slice.
	aa := addr
	when simd.HAS_HARDWARE_SIMD {
		address_encode40_lower(&aa, out)
		h := keccak256(out[:40])
		address_checksum_mask40(out, h[:])
	} else {
		_, _ = hex_encode_buf(aa[:], out[:40])
		h := keccak256(out[:40])
		for i in 0 ..< 40 {
			c := out[i]
			nib := h[i / 2] >> 4
			if i % 2 == 1 {
				nib = h[i / 2] & 0x0F
			}
			if hex_is_alpha(c) && nib >= 8 {
				out[i] = c - 'a' + 'A'
			}
		}
	}
}

// address_checksum_hex writes the 40-char EIP-55 mixed-case hex form
// (no 0x prefix) of addr into out.
address_checksum_hex :: proc(addr: Address, out: ^[40]u8) {
	address_checksum_hex_into(addr, out[:])
}

// address_decode_hex40 decodes a 40-char hex part (no prefix) to an
// Address. Caller guarantees len(hexpart) == 40.
@(require_results)
address_decode_hex40 :: proc(hexpart: string) -> (Address, Error) {
	addr: Address
	_, err := hex_decode_buf(hexpart, addr[:])
	if err != .None {
		return {}, err
	}
	return addr, .None
}

// address_checksum_matches reports whether hexpart equals the EIP-55
// checksum encoding of addr (hexpart is 40 valid hex digits).
@(private, require_results)
address_checksum_matches :: #force_no_inline proc(addr: Address, hexpart: string) -> bool {
	want: [40]u8
	address_checksum_hex_into(addr, want[:])
	when simd.HAS_HARDWARE_SIMD {
		return address_equal40(&want, hexpart)
	} else {
		for i in 0 ..< 40 {
			if want[i] != hexpart[i] {
				return false
			}
		}
		return true
	}
}

// address_from_hex parses a 20-byte address with an optional 0x/0X
// prefix. All-lowercase and all-uppercase hex are accepted as-is;
// mixed-case hex must match the EIP-55 checksum exactly, otherwise
// .Invalid_Checksum is returned. Case is classified during the same
// pass as hex decoding; only mixed-case input hashes for EIP-55.
// #no_bounds_check proof: len(hexpart) == 40 is checked before access;
// SIMD 16-byte loads at 0, 16 and 24 read within 0..39, 8-byte stores at
// 0, 8 and 12 write within 0..19; scalar indices 2*i and 2*i+1 stay in 0..39.
@(require_results)
address_from_hex :: proc(s: string) -> (Address, Error) #no_bounds_check {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return {}, .Invalid_Length
	}
	addr: Address
	when simd.HAS_HARDWARE_SIMD {
		V16 :: simd.u8x16
		base := uintptr(raw_data(transmute([]u8)hexpart))
		v0 := intrinsics.unaligned_load((^V16)(base))
		v1 := intrinsics.unaligned_load((^V16)(base + 16))
		v2 := intrinsics.unaligned_load((^V16)(base + 24))
		d0, ok0, lo0, up0 := address_scan16(v0)
		d1, ok1, lo1, up1 := address_scan16(v1)
		d2, ok2, lo2, up2 := address_scan16(v2)
		valid := ok0 & ok1 & ok2
		if u16(transmute(u16)intrinsics.simd_extract_msbs(valid)) != 0xFFFF {
			return {}, .Invalid_Hex
		}
		intrinsics.unaligned_store((^Hex_Vec8)(&addr[0]), d0)
		intrinsics.unaligned_store((^Hex_Vec8)(&addr[8]), d1)
		intrinsics.unaligned_store((^Hex_Vec8)(&addr[12]), d2)
		has_lower := u16(transmute(u16)intrinsics.simd_extract_msbs(lo0 | lo1 | lo2)) != 0
		has_upper := u16(transmute(u16)intrinsics.simd_extract_msbs(up0 | up1 | up2)) != 0
		if has_lower && has_upper {
			if !address_checksum_matches(addr, hexpart) {
				return {}, .Invalid_Checksum
			}
		}
		return addr, .None
	} else {
		flags: u8
		for i in 0 ..< 20 {
			hi := hex_decode_table[hexpart[2 * i]]
			lo := hex_decode_table[hexpart[2 * i + 1]]
			both := hi | lo
			if both & 0x80 != 0 {
				return {}, .Invalid_Hex
			}
			addr[i] = ((hi & 0x0F) << 4) | (lo & 0x0F)
			flags |= both
		}
		if flags & 0x10 != 0 && flags & 0x20 != 0 {
			if !address_checksum_matches(addr, hexpart) {
				return {}, .Invalid_Checksum
			}
		}
		return addr, .None
	}
}

// address_from_hex_eip55 is the strict variant: the hex part must
// equal the EIP-55 checksum encoding exactly (all-lowercase and
// all-uppercase inputs are rejected unless they already match it).
@(require_results)
address_from_hex_eip55 :: proc(s: string) -> (Address, Error) {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return {}, .Invalid_Length
	}
	addr, err := address_decode_hex40(hexpart)
	if err != .None {
		return {}, err
	}
	if !address_checksum_matches(addr, hexpart) {
		return {}, .Invalid_Checksum
	}
	return addr, .None
}

// address_is_valid_checksum reports whether s (optional 0x prefix)
// is a 40-char hex string equal to its EIP-55 checksum encoding.
address_is_valid_checksum :: proc(s: string) -> bool {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return false
	}
	addr, err := address_decode_hex40(hexpart)
	if err != .None {
		return false
	}
	return address_checksum_matches(addr, hexpart)
}

// address_to_checksum_buf writes "0x" plus the EIP-55 checksum form
// (42 bytes) into buf and returns it as a string. Zero allocation.
address_to_checksum_buf :: proc(addr: Address, buf: ^[42]u8) -> string {
	buf[0] = '0'
	buf[1] = 'x'
	address_checksum_hex_into(addr, buf[2:42])
	return string(buf[:])
}

// address_to_checksum is the allocating form of
// address_to_checksum_buf. Returns "" on allocation failure.
@(require_results)
address_to_checksum :: proc(addr: Address, allocator := context.allocator) -> string {
	buf: [42]u8
	s := address_to_checksum_buf(addr, &buf)
	return alloc_string_copy(s, allocator)
}

// address_from_uncompressed_pubkey derives the address from the
// 64-byte uncompressed public key (X||Y, no 0x04 prefix).
address_from_uncompressed_pubkey :: proc(pub64: [64]u8) -> Address {
	pk := pub64
	h := keccak256(pk[:])
	addr: Address
	for i in 0 ..< 20 {
		addr[i] = h[12 + i]
	}
	return addr
}

// address_from_pubkey65 derives the address from a 65-byte uncompressed
// public key. The 0x04 prefix is validated (.Invalid_Signature).
@(require_results)
address_from_pubkey65 :: proc(pub65: [65]u8) -> (Address, Error) {
	if pub65[0] != 0x04 {
		return {}, .Invalid_Signature
	}
	pub64: [64]u8
	for i in 0 ..< 64 {
		pub64[i] = pub65[1 + i]
	}
	return address_from_uncompressed_pubkey(pub64), .None
}

// hash_from_hex parses a 32-byte hash with an optional 0x/0X prefix.
@(require_results)
hash_from_hex :: proc(s: string) -> (Hash, Error) {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 64 {
		return {}, .Invalid_Length
	}
	h: Hash
	_, err := hex_decode_buf(hexpart, h[:])
	if err != .None {
		return {}, err
	}
	return h, .None
}

// hash_to_hex_buf writes "0x" plus 64 lowercase hex digits (66 bytes).
hash_to_hex_buf :: proc(h: Hash, buf: ^[66]u8) -> string {
	buf[0] = '0'
	buf[1] = 'x'
	hh := h
	_, _ = hex_encode_buf(hh[:], buf[2:])
	return string(buf[:])
}

// hash_to_hex is the allocating form of hash_to_hex_buf.
// Returns "" on allocation failure.
@(require_results)
hash_to_hex :: proc(h: Hash, allocator := context.allocator) -> string {
	buf: [66]u8
	s := hash_to_hex_buf(h, &buf)
	return alloc_string_copy(s, allocator)
}
