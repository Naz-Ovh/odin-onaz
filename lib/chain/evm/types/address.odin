package types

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

// address_checksum_hex writes the 40-char EIP-55 mixed-case hex form
// (no 0x prefix) of addr into out.
address_checksum_hex :: proc(addr: Address, out: ^[40]u8) {
	aa := addr
	lower: [40]u8
	_, lerr := hex_encode_buf(aa[:], lower[:])
	if lerr != .None {
		return
	}
	h := keccak256(lower[:])
	for i in 0 ..< 40 {
		c := lower[i]
		nib := h[i / 2] >> 4
		if i % 2 == 1 {
			nib = h[i / 2] & 0x0F
		}
		if hex_is_alpha(c) && nib >= 8 {
			out[i] = c - 'a' + 'A'
		} else {
			out[i] = c
		}
	}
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
address_checksum_matches :: proc(addr: Address, hexpart: string) -> bool {
	aa := addr
	lower: [40]u8
	_, lerr := hex_encode_buf(aa[:], lower[:])
	if lerr != .None {
		return false
	}
	h := keccak256(lower[:])
	for i in 0 ..< 40 {
		c := lower[i]
		nib := h[i / 2] >> 4
		if i % 2 == 1 {
			nib = h[i / 2] & 0x0F
		}
		want := c
		if hex_is_alpha(c) && nib >= 8 {
			want = c - 'a' + 'A'
		}
		if hexpart[i] != want {
			return false
		}
	}
	return true
}

// address_from_hex parses a 20-byte address with an optional 0x/0X
// prefix. All-lowercase and all-uppercase hex are accepted as-is;
// mixed-case hex must match the EIP-55 checksum exactly, otherwise
// .Invalid_Checksum is returned. Case is classified during the same
// pass as hex decoding; only mixed-case input hashes for EIP-55.
// #no_bounds_check proof: len(hexpart) == 40 is checked before the
// loop; indices 2*i and 2*i+1 for i in 0..<20 stay in 0..39.
@(require_results)
address_from_hex :: proc(s: string) -> (Address, Error) #no_bounds_check {
	hexpart := strip_hex_prefix(s)
	if len(hexpart) != 40 {
		return {}, .Invalid_Length
	}
	addr: Address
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
	body: [40]u8
	address_checksum_hex(addr, &body)
	for i in 0 ..< 40 {
		buf[2 + i] = body[i]
	}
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
