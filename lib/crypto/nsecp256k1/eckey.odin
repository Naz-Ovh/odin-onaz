// Public-key serialization, parsing and BIP-32 tweak helpers.
// Port of eckey.h and eckey_impl.h.
package nsecp256k1

@(private = "file")
TAG_PUBKEY_EVEN :: u8(0x02)
@(private = "file")
TAG_PUBKEY_ODD :: u8(0x03)
@(private = "file")
TAG_PUBKEY_UNCOMPRESSED :: u8(0x04)
@(private = "file")
TAG_PUBKEY_HYBRID_EVEN :: u8(0x06)
@(private = "file")
TAG_PUBKEY_HYBRID_ODD :: u8(0x07)

// Parse a 33-byte compressed or 65-byte uncompressed/hybrid public key
// into elem; returns whether the encoding is a valid curve point.
eckey_pubkey_parse :: proc "contextless" (elem: ^Ge, pub: []u8) -> bool {
	if len(pub) == 33 && (pub[0] == TAG_PUBKEY_EVEN || pub[0] == TAG_PUBKEY_ODD) {
		xb: [32]u8
		copy(xb[:], pub[1:33])
		x: Fe
		if !fe_set_b32_limit(&x, &xb) {
			return false
		}
		return ge_set_xo_var(elem, &x, int(pub[0] == TAG_PUBKEY_ODD))
	} else if len(pub) == 65 && (pub[0] == TAG_PUBKEY_UNCOMPRESSED ||
		pub[0] == TAG_PUBKEY_HYBRID_EVEN || pub[0] == TAG_PUBKEY_HYBRID_ODD) {
		xb, yb: [32]u8
		copy(xb[:], pub[1:33])
		copy(yb[:], pub[33:65])
		x, y: Fe
		if !fe_set_b32_limit(&x, &xb) || !fe_set_b32_limit(&y, &yb) {
			return false
		}
		ge_set_xy(elem, &x, &y)
		if (pub[0] == TAG_PUBKEY_HYBRID_EVEN || pub[0] == TAG_PUBKEY_HYBRID_ODD) &&
			fe_is_odd(&y) != (pub[0] == TAG_PUBKEY_HYBRID_ODD) {
			return false
		}
		return ge_is_valid_var(elem)
	}
	return false
}

// Serialize elem as a 33-byte compressed public key.
eckey_pubkey_serialize33 :: proc "contextless" (elem: ^Ge, pub33: ^[33]u8) {
	fe_normalize_var(&elem.x)
	fe_normalize_var(&elem.y)
	pub33[0] = TAG_PUBKEY_ODD if fe_is_odd(&elem.y) else TAG_PUBKEY_EVEN
	xb: [32]u8
	fe_get_b32(&xb, &elem.x)
	copy(pub33[1:33], xb[:])
}

// Serialize elem as a 65-byte uncompressed public key.
eckey_pubkey_serialize65 :: proc "contextless" (elem: ^Ge, pub65: ^[65]u8) {
	fe_normalize_var(&elem.x)
	fe_normalize_var(&elem.y)
	pub65[0] = TAG_PUBKEY_UNCOMPRESSED
	xb, yb: [32]u8
	fe_get_b32(&xb, &elem.x)
	fe_get_b32(&yb, &elem.y)
	copy(pub65[1:33], xb[:])
	copy(pub65[33:65], yb[:])
}

// Add tweak to a secret scalar; false when the result is zero.
eckey_privkey_tweak_add :: proc "contextless" (key, tweak: ^Sc) -> bool {
	_ = sc_add(key, key, tweak)
	return !sc_is_zero(key)
}

// Add tweak*G to public point key; false when the result is infinity.
eckey_pubkey_tweak_add :: proc "contextless" (key: ^Ge, tweak: ^Sc) -> bool {
	pt: Gej
	gej_set_ge(&pt, key)
	one := SC_ONE
	ecmult(&pt, &pt, &one, tweak)
	if gej_is_infinity(&pt) {
		return false
	}
	ge_set_gej(key, &pt)
	return true
}
