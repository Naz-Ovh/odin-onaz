package types

import "core:testing"

@(test)
test_keccak256_vectors :: proc(t: ^testing.T) {
	e := keccak256({})
	es := hash_to_hex(e)
	defer delete(es)
	testing.expect_value(t, es, "0xc5d2460186f7233c927e7db2dcc703c0e500b653ca82273b7bfad8045d85a470")
	abc := keccak256(transmute([]u8)string("abc"))
	as := hash_to_hex(abc)
	defer delete(as)
	testing.expect_value(t, as, "0x4e03657aea45a94fc7d47ba826c8d667c0d1e6e33a64a036ec44f58fa12d6c45")
	tr := keccak256(transmute([]u8)string("transfer(address,uint256)"))
	ts := hash_to_hex(tr)
	defer delete(ts)
	testing.expect_value(t, ts, "0xa9059cbb2ab09eb219583f4a59a5d0623ade346d962bcd4e46b11da047c9049b")
}

@(test)
test_keccak256_multi :: proc(t: ^testing.T) {
	empty := keccak256_multi()
	testing.expect(t, empty == keccak256({}))
	joined := keccak256_multi(transmute([]u8)string("transfer(address,"), transmute([]u8)string("uint256)"))
	single := keccak256(transmute([]u8)string("transfer(address,uint256)"))
	testing.expect(t, joined == single)
	// Split across the 136-byte Keccak rate boundary.
	data: [200]u8
	for i in 0 ..< 200 {
		data[i] = u8(i * 7 + 1)
	}
	whole := keccak256(data[:])
	split := keccak256_multi(data[:137], data[137:])
	testing.expect(t, whole == split)
}

@(test)
test_hex_helpers :: proc(t: ^testing.T) {
	src := []u8{0xDE, 0xAD, 0xBE, 0xEF}
	buf: [8]u8
	n, err := hex_encode_buf(src, buf[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 8)
	testing.expect_value(t, string(buf[:n]), "deadbeef")
	back: [4]u8
	dn, derr := hex_decode_buf("DEADbeef", back[:])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dn, 4)
	testing.expect(t, back == [4]u8{0xDE, 0xAD, 0xBE, 0xEF})
	_, e1 := hex_decode_buf("abc", {0, 0})
	testing.expect_value(t, e1, Error.Invalid_Length)
	_, e2 := hex_decode_buf("zz", {0})
	testing.expect_value(t, e2, Error.Invalid_Hex)
	_, e3 := hex_encode_buf(src, {0, 0})
	testing.expect_value(t, e3, Error.Buffer_Too_Small)
}

EIP55_VECTORS :: [8]string{
	"0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
	"0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
	"0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB",
	"0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb",
	"0x52908400098527886E0F7030069857D2E4169EE7",
	"0x8617E340B3D01FA5F11F306F4090FD50E238070D",
	"0xde0B295669a9FD93d5F28D9Ec85E40f4cb697BAe",
	"0x27b1fdb04752bbc536007a920d24acb045561c26",
}

@(test)
test_eip55_vectors :: proc(t: ^testing.T) {
	for want in EIP55_VECTORS {
		addr, err := address_from_hex(want)
		testing.expect_value(t, err, Error.None)
		buf: [42]u8
		got := address_to_checksum_buf(addr, &buf)
		testing.expect_value(t, got, want)
		testing.expect(t, address_is_valid_checksum(want))
		lower := want
		// Lowercase the hex part for the lenient parser path.
		lb: [42]u8
		lb[0] = '0'
		lb[1] = 'x'
		for i in 0 ..< 40 {
			c := want[2 + i]
			if c >= 'A' && c <= 'F' {
				c += 32
			}
			lb[2 + i] = c
		}
		lower = string(lb[:])
		addr2, lerr := address_from_hex(lower)
		testing.expect_value(t, lerr, Error.None)
		testing.expect(t, addr2 == addr)
		strict_addr, serr := address_from_hex_eip55(want)
		testing.expect_value(t, serr, Error.None)
		testing.expect(t, strict_addr == addr)
		acs := address_to_checksum(addr)
		defer delete(acs)
		testing.expect_value(t, acs, want)
	}
}

@(test)
test_address_rejection :: proc(t: ^testing.T) {
	// Flip one letter's case in a checksummed vector: must reject.
	bad := "0x5aaeb6053F3E94C9b9A09f33669435E7Ef1BeAed"
	_, err := address_from_hex(bad)
	testing.expect_value(t, err, Error.Invalid_Checksum)
	_, serr := address_from_hex_eip55("0x5aaeb6053f3e94c9b9a09f33669435e7ef1beaed")
	testing.expect_value(t, serr, Error.Invalid_Checksum)
	testing.expect(t, !address_is_valid_checksum(bad))
	_, e1 := address_from_hex("0x1234")
	testing.expect_value(t, e1, Error.Invalid_Length)
	_, e2 := address_from_hex("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	testing.expect_value(t, e2, Error.Invalid_Hex)
	testing.expect(t, address_is_zero(ADDRESS_ZERO))
	testing.expect(t, hash_is_zero(HASH_ZERO))
	zaddr, _ := address_from_hex("0x0000000000000000000000000000000000000000")
	testing.expect(t, address_is_zero(zaddr))
	zh, _ := hash_from_hex("0x0000000000000000000000000000000000000000000000000000000000000000")
	testing.expect(t, hash_is_zero(zh))
}

@(test)
test_pubkey_to_address :: proc(t: ^testing.T) {
	// secp256k1 generator point (private key 1).
	hexstr := "04" +
		"79be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798" +
		"483ada7726a3c4655da4fbfc0e1108a8fd17b448a68554199c47d08ffb10d4b8"
	pub65: [65]u8
	dn, derr := hex_decode_buf(hexstr, pub65[:])
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dn, 65)
	addr, aerr := address_from_pubkey65(pub65)
	testing.expect_value(t, aerr, Error.None)
	want, _ := address_from_hex("0x7e5f4552091a69125d5dfcb7b8c2659029395bdf")
	testing.expect(t, addr == want)
	buf: [42]u8
	cs := address_to_checksum_buf(addr, &buf)
	testing.expect_value(t, cs, "0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf")
	pub64: [64]u8
	for i in 0 ..< 64 {
		pub64[i] = pub65[1 + i]
	}
	testing.expect(t, address_from_uncompressed_pubkey(pub64) == addr)
	bad := pub65
	bad[0] = 0x05
	_, berr := address_from_pubkey65(bad)
	testing.expect_value(t, berr, Error.Invalid_Signature)
}

@(test)
test_hash_hex :: proc(t: ^testing.T) {
	h, err := hash_from_hex("0xa9059cbb2ab09eb219583f4a59a5d0623ade346d962bcd4e46b11da047c9049b")
	testing.expect_value(t, err, Error.None)
	buf: [66]u8
	s := hash_to_hex_buf(h, &buf)
	testing.expect_value(t, s, "0xa9059cbb2ab09eb219583f4a59a5d0623ade346d962bcd4e46b11da047c9049b")
	hs := hash_to_hex(h)
	defer delete(hs)
	testing.expect_value(t, hs, s)
	_, e1 := hash_from_hex("0x1234")
	testing.expect_value(t, e1, Error.Invalid_Length)
	_, e2 := hash_from_hex("zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz")
	testing.expect_value(t, e2, Error.Invalid_Hex)
}

@(test)
test_signature_validity :: proc(t: ^testing.T) {
	// HALF_N*2 + 1 == N (guards the constants).
	half2, _ := u256_checked_mul(SECP256K1_HALF_N, u256_from_u64(2))
	dbl := u256_add(half2, u256_from_u64(1))
	testing.expect(t, dbl == SECP256K1_N)
	testing.expect_value(t, SECP256K1_N.limbs[0], u64(0xBFD2_5E8C_D036_4141))
	testing.expect_value(t, SECP256K1_N.limbs[1], u64(0xBAAE_DCE6_AF48_A03B))
	testing.expect_value(t, SECP256K1_N.limbs[2], u64(0xFFFF_FFFF_FFFF_FFFE))
	good := Signature{r = u256_from_u64(1), s = u256_from_u64(1), y_parity = 0}
	testing.expect(t, signature_is_valid(good))
	testing.expect(t, signature_is_low_s(good))
	bad_r0 := good
	bad_r0.r = {}
	testing.expect(t, !signature_is_valid(bad_r0))
	bad_rn := good
	bad_rn.r = SECP256K1_N
	testing.expect(t, !signature_is_valid(bad_rn))
	bad_sn := good
	bad_sn.s = SECP256K1_N
	testing.expect(t, !signature_is_valid(bad_sn))
	bad_p := good
	bad_p.y_parity = 2
	testing.expect(t, !signature_is_valid(bad_p))
	half := good
	half.s = SECP256K1_HALF_N
	testing.expect(t, signature_is_low_s(half))
	over, _ := u256_checked_add(SECP256K1_HALF_N, u256_from_u64(1))
	halfp := good
	halfp.s = over
	testing.expect(t, !signature_is_low_s(halfp))
}

@(test)
test_signature_normalize :: proc(t: ^testing.T) {
	// s = N-1 flips to s = 1 with parity flipped.
	s_nm1, _ := u256_checked_sub(SECP256K1_N, u256_from_u64(1))
	sig := Signature{r = u256_from_u64(7), s = s_nm1, y_parity = 0}
	out, flipped := signature_normalize_low_s(sig)
	testing.expect(t, flipped)
	testing.expect(t, out.s == u256_from_u64(1))
	testing.expect_value(t, out.y_parity, u8(1))
	testing.expect(t, out == Signature{r = u256_from_u64(7), s = u256_from_u64(1), y_parity = 1})
	low := Signature{r = u256_from_u64(7), s = SECP256K1_HALF_N, y_parity = 1}
	out2, flipped2 := signature_normalize_low_s(low)
	testing.expect(t, !flipped2)
	testing.expect(t, out2 == low)
}

@(test)
test_signature_bytes65 :: proc(t: ^testing.T) {
	sig := Signature{r = u256_from_u64(0xDEAD), s = u256_from_u64(0xBEEF), y_parity = 1}
	b := signature_to_bytes65(sig, true)
	testing.expect_value(t, b[64], u8(28))
	back, err := signature_from_bytes65(b)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, back == sig)
	b2 := signature_to_bytes65(sig)
	testing.expect_value(t, b2[64], u8(1))
	back2, _ := signature_from_bytes65(b2)
	testing.expect(t, back2 == sig)
	bad := b2
	bad[64] = 37
	_, berr := signature_from_bytes65(bad)
	testing.expect_value(t, berr, Error.Invalid_V)
	bad2 := b2
	bad2[64] = 2
	_, berr2 := signature_from_bytes65(bad2)
	testing.expect_value(t, berr2, Error.Invalid_V)
}

@(test)
test_signature_v :: proc(t: ^testing.T) {
	p0, c0, e0 := signature_v_to_parity(0)
	testing.expect_value(t, e0, Error.None)
	testing.expect_value(t, p0, u8(0))
	testing.expect(t, c0 == nil)
	p1, _, _ := signature_v_to_parity(1)
	testing.expect_value(t, p1, u8(1))
	p27, _, _ := signature_v_to_parity(27)
	testing.expect_value(t, p27, u8(0))
	p28, c28, _ := signature_v_to_parity(28)
	testing.expect_value(t, p28, u8(1))
	testing.expect(t, c28 == nil)
	// EIP-155 mainnet: chain 1 -> v 37/38.
	pm, cm, _ := signature_v_to_parity(37)
	testing.expect_value(t, pm, u8(0))
	switch cv in cm {
	case u64:
		testing.expect_value(t, cv, u64(1))
	case:
		testing.expect(t, false)
	}
	pm2, cm2, _ := signature_v_to_parity(38)
	testing.expect_value(t, pm2, u8(1))
	switch cv2 in cm2 {
	case u64:
		testing.expect_value(t, cv2, u64(1))
	case:
		testing.expect(t, false)
	}
	_, _, e2 := signature_v_to_parity(2)
	testing.expect_value(t, e2, Error.Invalid_V)
	_, _, e3 := signature_v_to_parity(34)
	testing.expect_value(t, e3, Error.Invalid_V)
	v37, verr := signature_to_eip155_v(0, 1)
	testing.expect_value(t, verr, Error.None)
	testing.expect_value(t, v37, u64(37))
	v38, _ := signature_to_eip155_v(1, 1)
	testing.expect_value(t, v38, u64(38))
	_, oerr := signature_to_eip155_v(0, max(u64))
	testing.expect_value(t, oerr, Error.Overflow)
	_, perr := signature_to_eip155_v(2, 1)
	testing.expect_value(t, perr, Error.Invalid_V)
	testing.expect_value(t, signature_to_legacy_v(0), u8(27))
	testing.expect_value(t, signature_to_legacy_v(1), u8(28))
}
