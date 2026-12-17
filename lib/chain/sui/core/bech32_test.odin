package sui_core

import "core:testing"

// BIP-173 valid Bech32 strings (bitcoin/bips bip-0173.mediawiki, BSD-2-Clause).
BIP173_VALID :: []string{
	"A12UEL5L",
	"a12uel5l",
	"an83characterlonghumanreadablepartthatcontainsthenumber1andtheexcludedcharactersbio1tt5tgs",
	"abcdef1qpzry9x8gf2tvdw0s3jn54khce6mua7lmqqqxw",
	"11qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqc8247j",
	"split1checkupstagehandshakeupstreamerranterredcaperred2y9e3w",
	"?1ezyfcl",
}

// BIP-173 invalid Bech32 strings (same source).
BIP173_INVALID :: []string{
	"an84characterslonghumanreadablepartthatcontainsthenumber1andtheexcludedcharactersbio1569pvx",
	"pzry9x0s0muk",
	"1pzry9x0s0muk",
	"x1b4n0q5v",
	"li1dgmt3",
	"A1G7SGD8",
	"10a06t8",
	"1qzzfhee",
}

@(test)
test_bech32_bip173_vectors :: proc(t: ^testing.T) {
	for s in BIP173_VALID {
		decoded, err := bech32_decode(s)
		testing.expect_value(t, err, Error.None)
		if err != .None {
			continue
		}
		encoded, eerr := bech32_encode(decoded.hrp, decoded.data)
		testing.expect_value(t, eerr, Error.None)
		testing.expect_value(t, len(encoded), len(s))
		if len(encoded) == len(s) {
			for i in 0 ..< len(s) {
				testing.expect_value(t, encoded[i], ascii_lower(s[i]))
			}
		}
		delete(encoded)
		bech32_decoded_destroy(&decoded)
	}
	for s in BIP173_INVALID {
		decoded, err := bech32_decode(s)
		testing.expect(t, err != .None, s)
		if err == .None {
			bech32_decoded_destroy(&decoded)
		}
	}
}

@(test)
test_bech32_payload_and_negative_cases :: proc(t: ^testing.T) {
	payload := [33]u8{0x00, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
		17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32}
	encoded, err := bech32_encode("suiprivkey", payload[:])
	testing.expect_value(t, err, Error.None)
	defer delete(encoded)
	decoded, derr := bech32_decode(encoded)
	testing.expect_value(t, derr, Error.None)
	defer bech32_decoded_destroy(&decoded)
	testing.expect_value(t, decoded.hrp, "suiprivkey")
	testing.expect_value(t, len(decoded.data), len(payload))
	if len(decoded.data) == len(payload) {
		for i in 0 ..< len(payload) {
			testing.expect_value(t, decoded.data[i], payload[i])
		}
	}

	// Checksum error: mutate the last checksum character to another valid
	// charset character.
	mutated := make([]u8, len(encoded))
	defer delete(mutated)
	copy(mutated, transmute([]u8)encoded)
	mutated[len(mutated) - 1] = 'q' if mutated[len(mutated) - 1] != 'q' else 'p'
	bad, berr := bech32_decode(string(mutated))
	testing.expect_value(t, berr, Error.Invalid_Bech32_Checksum)
	if berr == .None {
		bech32_decoded_destroy(&bad)
	}

	// Mixed case is rejected.
	mixed, merr := bech32_decode("A12uel5l")
	testing.expect_value(t, merr, Error.Invalid_Bech32_Mixed_Case)
	if merr == .None {
		bech32_decoded_destroy(&mixed)
	}

	// Too long (> 90 chars).
	too_long := make([]u8, 91)
	defer delete(too_long)
	for i in 0 ..< len(too_long) {
		too_long[i] = 'q'
	}
	too_long[0] = 'a'
	too_long[1] = '1'
	_, lerr := bech32_decode(string(too_long))
	testing.expect(t, lerr != .None)
}
