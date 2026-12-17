package solana_core

import "core:testing"

@(test)
test_on_curve_decode :: proc(t: ^testing.T) {
	basepoint_raw := hex_bytes_test(
		t,
		"5866666666666666666666666666666666666666666666666666666666666666",
	)
	defer delete(basepoint_raw)
	basepoint: Pubkey
	copy(basepoint[:], basepoint_raw)
	testing.expect(t, pubkey_is_on_curve(basepoint))
	testing.expect(t, is_on_curve(basepoint))

	identity_raw: [32]u8
	identity_raw[0] = 1
	identity: Pubkey = Pubkey(identity_raw)
	testing.expect(t, pubkey_is_on_curve(identity))

	// The non-canonical y >= p encoding (all 0xff) is not a curve point.
	noncanonical: Pubkey
	for i in 0 ..< 32 {
		noncanonical[i] = 0xff
	}
	testing.expect(t, !pubkey_is_on_curve(noncanonical))

	pda, err := pubkey_from_base58("BwqrghZA2htAcqq8dzP1WDAhTXYTYWj7CHxF5j7TDBAe")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !pubkey_is_on_curve(pda))
}
