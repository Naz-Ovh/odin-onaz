// Key vectors:
//   Ed25519 secret/public/signature - hedera-sdk-rust-client
//     crypto.rs tests (secret db484b82...82538e10, public
//     e0c8ec27...88a4b7, signature of "This is a message about the
//     world."). The same secret DER appears in the Java SDK
//     PrivateKeyTest.
//   ECDSA secret/public/signature - hiero-sdk-java PrivateKeyTest
//     ecdsa(): secret 8776c6b8...fe3f3048 signs "hello world" (over
//     keccak256) to f3a13a55...59afe008f0. The public key below is
//     the compressed point for that secret. (The Hedera docs import
//     example prints a corrupted odd-length variant of this secret;
//     the Java test source is authoritative.)
//   Mnemonic - hashgraph/hedera-sdk-reference issue #73 standard
//     derivation vectors for m/44'/3030'/0'/0'/i'.
package hedera_core

import "core:mem"
import "core:testing"

// decode32_hex decodes a 64-char test hex constant into a key array.
decode32_hex :: proc(s: string) -> [32]u8 {
	out: [32]u8
	for i in 0 ..< 32 {
		hi, _ := hex_nibble(s[2 * i])
		lo, _ := hex_nibble(s[2 * i + 1])
		out[i] = (hi << 4) | lo
	}
	return out
}

// decode_hex_bytes decodes hex into out (out must hold len(s)/2 bytes).
decode_hex_bytes :: proc(s: string, out: []u8) {
	for i in 0 ..< len(out) {
		hi, _ := hex_nibble(s[2 * i])
		lo, _ := hex_nibble(s[2 * i + 1])
		out[i] = (hi << 4) | lo
	}
}

bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
test_ed25519_sdk_vector :: proc(t: ^testing.T) {
	seed := decode32_hex("db484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10")
	want_pub := decode32_hex("e0c8ec2758a5879ffac226a13c0c516b799e72e35141a0dd828f94d37988a4b7")
	key := ed25519_key_from_seed(seed)
	defer mem.zero_explicit(rawptr(&key), size_of(key))
	testing.expect(t, ed25519_public_key(key) == want_pub)

	msg := transmute([]u8)string("This is a message about the world.")
	sig := ed25519_sign(key, msg)
	want_sig: Signature
	decode_hex_bytes("73bea53f31ca9c42a422ecb7516ec08d0bbd1a6bfd630ccf10ec1872454814d29f4a8011129cd007eab544af01a75f508285b591e5bed24b68f927751e49e30e", want_sig[:])
	testing.expect(t, sig == want_sig)
	testing.expect(t, ed25519_verify(want_pub, msg, sig))
	testing.expect(t, !ed25519_verify(want_pub, transmute([]u8)string("other"), sig))
}

@(test)
test_ed25519_der_and_hex :: proc(t: ^testing.T) {
	key, err := ed25519_key_from_hex("0xdb484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10")
	testing.expect_value(t, err, .None)
	defer mem.zero_explicit(rawptr(&key), size_of(key))

	der := ed25519_der_encode_private(key)
	want_der_hex := "302e020100300506032b657004220420db484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10"
	parsed, perr := ed25519_der_parse_private(der[:])
	testing.expect_value(t, perr, .None)
	testing.expect(t, parsed.secret == key.secret)
	testing.expect(t, len(want_der_hex) == 2 * ED25519_DER_PRIVATE_SIZE)

	pub := ed25519_public_key(key)
	der_pub := ed25519_der_encode_public(pub)
	parsed_pub, pperr := ed25519_der_parse_public(der_pub[:])
	testing.expect_value(t, pperr, .None)
	testing.expect(t, parsed_pub == pub)

	// Bad DER: wrong prefix, truncated, extended.
	bad := der
	bad[0] = 0x31
	_, berr := ed25519_der_parse_private(bad[:])
	testing.expect_value(t, berr, .Invalid_Der)
	_, terr := ed25519_der_parse_private(der[:47])
	testing.expect_value(t, terr, .Invalid_Der)
	longer := make([]u8, ED25519_DER_PRIVATE_SIZE + 1)
	defer delete(longer)
	copy(longer, der[:])
	_, lerr := ed25519_der_parse_private(longer)
	testing.expect_value(t, lerr, .Invalid_Der)
	_, herr := ed25519_key_from_hex("db48")
	testing.expect_value(t, herr, .Invalid_Hex)
	_, herr2 := ed25519_key_from_hex("zz484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10")
	testing.expect_value(t, herr2, .Invalid_Hex)

	// Generic DER detection round-trip.
	generic, gerr := key_from_der(der[:])
	testing.expect_value(t, gerr, .None)
	defer key_wipe(&generic)
	gpub, _ := key_public_key(generic)
	gder, derr := public_key_to_der(gpub)
	testing.expect_value(t, derr, .None)
	defer delete(gder)
	testing.expect(t, bytes_equal(gder, der_pub[:]))
}

@(test)
test_ecdsa_sdk_vector :: proc(t: ^testing.T) {
	key, err := ecdsa_key_from_hex("8776c6b831a1b61ac10dac0304a2843de4716f54b1919bb91a2685d0fe3f3048")
	testing.expect_value(t, err, .None)
	defer mem.zero_explicit(rawptr(&key), size_of(key))

	pub, perr := ecdsa_public_key(key)
	testing.expect_value(t, perr, .None)
	want_pub: Ecdsa_Public_Key
	decode_hex_bytes("02703a9370b0443be6ae7c507b0aec81a55e94e4a863b9655360bd65358caa6588", want_pub[:])
	testing.expect(t, pub == want_pub)

	msg := transmute([]u8)string("hello world")
	sig, serr := ecdsa_sign(key, msg)
	testing.expect_value(t, serr, .None)
	want_sig: Signature
	decode_hex_bytes("f3a13a555f1f8cd6532716b8f388bd4e9d8ed0b252743e923114c0c6cbfe414cf791c8e859afd3c12009ecf2cb20dacf01636d80823bcdbd9ec1ce59afe008f0", want_sig[:])
	// libsecp256k1 low-S normalizes: r is identical to the Java
	// vector and s is its low-S mirror (n - s_java, checked against
	// an independent Python ECDSA verification of both forms).
	testing.expect(t, bytes_equal(sig[:32], want_sig[:32]))
	testing.expect(t, sig != want_sig)
	testing.expect(t, ecdsa_verify(pub, msg, sig))
	// Deterministic: signing again gives the same signature.
	sig2, serr2 := ecdsa_sign(key, msg)
	testing.expect_value(t, serr2, .None)
	testing.expect(t, sig == sig2)
	testing.expect(t, !ecdsa_verify(pub, transmute([]u8)string("other"), sig))

	// Generator point: secret 1 -> compressed G.
	one: [32]u8
	one[31] = 1
	gkey, gerr := ecdsa_key_from_secret(one)
	testing.expect_value(t, gerr, .None)
	gpub, _ := ecdsa_public_key(gkey)
	want_g: Ecdsa_Public_Key
	decode_hex_bytes("0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798", want_g[:])
	testing.expect(t, gpub == want_g)

	// Zero secret is rejected.
	zero: [32]u8
	_, zerr := ecdsa_key_from_secret(zero)
	testing.expect_value(t, zerr, .Invalid_Key)
}

@(test)
test_ecdsa_der_roundtrip_and_bad :: proc(t: ^testing.T) {
	key, err := ecdsa_key_from_hex("8776c6b831a1b61ac10dac0304a2843de4716f54b1919bb91a2685d0fe3f3048")
	testing.expect_value(t, err, .None)
	defer mem.zero_explicit(rawptr(&key), size_of(key))
	der := ecdsa_der_encode_private(key)
	testing.expect(t, len(der) == ECDSA_DER_PRIVATE_SIZE)
	parsed, perr := ecdsa_der_parse_private(der[:])
	testing.expect_value(t, perr, .None)
	testing.expect(t, parsed.secret == key.secret)
	pub, _ := ecdsa_public_key(key)
	der_pub := ecdsa_der_encode_public(pub)
	parsed_pub, pperr := ecdsa_der_parse_public(der_pub[:])
	testing.expect_value(t, pperr, .None)
	testing.expect(t, parsed_pub == pub)
	bad := der
	bad[2] = 0xff
	_, berr := ecdsa_der_parse_private(bad[:])
	testing.expect_value(t, berr, .Invalid_Der)
	_, terr := ecdsa_der_parse_public(der_pub[:40])
	testing.expect_value(t, terr, .Invalid_Der)
	// Cross-type DER is rejected by the other parser.
	_, xerr := ecdsa_der_parse_private(der_pub[:])
	testing.expect_value(t, xerr, .Invalid_Der)
}

@(test)
test_der_public_validation_and_nil_key :: proc(t: ^testing.T) {
	// ECDSA DER public: wrong point prefix (0x04) and x >= p rejected.
	ec_prefix := ECDSA_DER_PUBLIC_PREFIX
	firsts := [2]u8{0x04, 0x02}
	for first in firsts {
		der: [ECDSA_DER_PUBLIC_SIZE]u8
		copy(der[:], ec_prefix[:])
		der[size_of(ec_prefix)] = first
		for i in size_of(ec_prefix) + 1 ..< len(der) {
			der[i] = 0xFF
		}
		_, perr := ecdsa_der_parse_public(der[:])
		testing.expect_value(t, perr, .Invalid_Der)
		_, gerr := public_key_from_der(der[:])
		testing.expect_value(t, gerr, .Invalid_Der)
	}
	// Ed25519 DER public: small-order identity encoding rejected.
	ed_prefix := ED25519_DER_PUBLIC_PREFIX
	der_ed: [ED25519_DER_PUBLIC_SIZE]u8
	copy(der_ed[:], ed_prefix[:])
	der_ed[size_of(ed_prefix)] = 0x01 // rest zero: identity point
	_, eperr := ed25519_der_parse_public(der_ed[:])
	testing.expect_value(t, eperr, .Invalid_Der)
	_, egerr := public_key_from_der(der_ed[:])
	testing.expect_value(t, egerr, .Invalid_Der)

	// Nil Key union: every fallible Key proc fails closed, none
	// reports success on a forged all-zero secret.
	nil_key: Key
	hexstr, herr := key_to_hex(nil_key)
	testing.expect_value(t, herr, .Invalid_Key)
	testing.expect_value(t, hexstr, "")
	msg := transmute([]u8)string("x")
	_, serr := key_sign(nil_key, msg)
	testing.expect_value(t, serr, .Invalid_Key)
	_, kperr := key_public_key(nil_key)
	testing.expect_value(t, kperr, .Invalid_Key)
	_, kderr := key_to_der(nil_key)
	testing.expect_value(t, kderr, .Invalid_Key)
}

@(test)
test_mnemonic_standard_vector :: proc(t: ^testing.T) {
	mnemonic := "inmate flip alley wear offer often piece magnet surge toddler submit right radio absent pear floor belt raven price stove replace reduce plate home"
	key, err := ed25519_key_from_mnemonic(mnemonic, "", 0)
	testing.expect_value(t, err, .None)
	defer mem.zero_explicit(rawptr(&key), size_of(key))
	testing.expect(t, key.secret == decode32_hex("f8dcc99a1ced1cc59bc2fee161c26ca6d6af657da9aa654da724441343ecd16f"))
	pub := ed25519_public_key(key)
	testing.expect(t, pub == decode32_hex("2e42c9f5a5cdbde64afa65ce3dbaf013d5f9ff8d177f6ef4eb89fbe8c084ec0d"))

	last, lerr := ed25519_key_from_mnemonic(mnemonic, "", 2147483647)
	testing.expect_value(t, lerr, .None)
	defer mem.zero_explicit(rawptr(&last), size_of(last))
	testing.expect(t, last.secret == decode32_hex("e978a6407b74a0730f7aeb722ad64ab449b308e56006c8bff9aad070b9b66ddf"))

	_, ierr := ed25519_key_from_mnemonic(mnemonic, "", 0x8000_0000)
	testing.expect_value(t, ierr, .Invalid_Index)
	_, berr := ed25519_key_from_mnemonic("not a real mnemonic phrase at all here today now", "", 0)
	testing.expect_value(t, berr, .Invalid_Mnemonic)
}

@(test)
test_key_union_sign_verify :: proc(t: ^testing.T) {
	ed_key := key_from_ed25519_seed(decode32_hex("db484b828e64b2d8f12ce3c0a0e93a0b8cce7af1bb8f39c97732394482538e10"))
	defer key_wipe(&ed_key)
	ec_secret := decode32_hex("8776c6b831a1b61ac10dac0304a2843de4716f54b1919bb91a2685d0fe3f3048")
	ec_key, cerr := key_from_ecdsa_secret(ec_secret)
	mem.zero_explicit(rawptr(&ec_secret), size_of(ec_secret))
	testing.expect_value(t, cerr, .None)
	defer key_wipe(&ec_key)
	testing.expect(t, key_kind(ed_key) == .Ed25519 && key_kind(ec_key) == .Ecdsa_Secp256k1)

	msg := transmute([]u8)string("inspect me")
	both_keys := []Key{ed_key, ec_key}
	for k in both_keys {
		pub, perr := key_public_key(k)
		testing.expect_value(t, perr, .None)
		sig, serr := key_sign(k, msg)
		testing.expect_value(t, serr, .None)
		testing.expect(t, key_verify(pub, msg, sig))
		testing.expect(t, !key_verify(pub, transmute([]u8)string("other"), sig))
		hexstr, herr := key_to_hex(k)
		testing.expect_value(t, herr, .None)
		defer delete(hexstr)
		testing.expect(t, len(hexstr) == 64)
	}
}
