package types

// SECP256K1_N is the secp256k1 group order:
// 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141.
SECP256K1_N :: U256{
	limbs = {
		0xBFD2_5E8C_D036_4141,
		0xBAAE_DCE6_AF48_A03B,
		0xFFFF_FFFF_FFFF_FFFE,
		0xFFFF_FFFF_FFFF_FFFF,
	},
}

// SECP256K1_HALF_N is floor(N/2), the EIP-2 low-s bound:
// 0x7FFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0.
SECP256K1_HALF_N :: U256{
	limbs = {
		0xDFE9_2F46_681B_20A0,
		0x5D57_6E73_57A4_501D,
		0xFFFF_FFFF_FFFF_FFFF,
		0x7FFF_FFFF_FFFF_FFFF,
	},
}

// signature_is_valid checks 0 < r < N, 0 < s < N, y_parity <= 1.
signature_is_valid :: proc(sig: Signature) -> bool {
	if sig.y_parity > 1 {
		return false
	}
	if u256_is_zero(sig.r) || u256_cmp(sig.r, SECP256K1_N) >= 0 {
		return false
	}
	if u256_is_zero(sig.s) || u256_cmp(sig.s, SECP256K1_N) >= 0 {
		return false
	}
	return true
}

signature_is_low_s :: proc(sig: Signature) -> bool {
	return u256_cmp(sig.s, SECP256K1_HALF_N) <= 0
}

// signature_normalize_low_s applies EIP-2: if s > HALF_N, replace s
// with N-s and flip y_parity. The bool reports whether it flipped.
// Assumes s <= N (see signature_is_valid); other inputs wrap.
signature_normalize_low_s :: proc(sig: Signature) -> (Signature, bool) {
	if u256_cmp(sig.s, SECP256K1_HALF_N) <= 0 {
		return sig, false
	}
	out := sig
	ns, _ := u256_checked_sub(SECP256K1_N, sig.s)
	out.s = ns
	out.y_parity ~= 1
	return out, true
}

// signature_from_bytes65 decodes r||s||v. v must be 0, 1, 27, or 28;
// anything else is .Invalid_V. r and s ranges are not validated
// (use signature_is_valid).
@(require_results)
signature_from_bytes65 :: proc(b: [65]u8) -> (Signature, Error) {
	bb := b
	sig: Signature
	sig.r = u256_from_be_slice(bb[:32]) or_else {}
	sig.s = u256_from_be_slice(bb[32:64]) or_else {}
	v := b[64]
	switch v {
	case 0, 1:
		sig.y_parity = v
	case 27:
		sig.y_parity = 0
	case 28:
		sig.y_parity = 1
	case:
		return {}, .Invalid_V
	}
	return sig, .None
}

// signature_to_bytes65 serialises r||s||v. With legacy_v the v byte
// is 27+y_parity, otherwise it is y_parity itself. Requires
// y_parity <= 1 for a canonical encoding.
signature_to_bytes65 :: proc(sig: Signature, legacy_v: bool = false) -> [65]u8 {
	out: [65]u8
	rb := u256_to_be_bytes(sig.r)
	sb := u256_to_be_bytes(sig.s)
	for i in 0 ..< 32 {
		out[i] = rb[i]
		out[32 + i] = sb[i]
	}
	if legacy_v {
		out[64] = u8(27 + u16(sig.y_parity))
	} else {
		out[64] = sig.y_parity
	}
	return out
}

// signature_v_to_parity decodes an Ethereum v value: 0/1 (typed
// transactions), 27/28 (legacy pre-EIP-155), or >= 35 (EIP-155:
// chain_id = (v-35)/2, parity = (v-35)&1). Other values (2..26,
// 29..34) are .Invalid_V.
@(require_results)
signature_v_to_parity :: proc(v: u64) -> (parity: u8, chain_id: Maybe(u64), err: Error) {
	switch {
	case v == 0 || v == 1:
		return u8(v), nil, .None
	case v == 27:
		return 0, nil, .None
	case v == 28:
		return 1, nil, .None
	case v >= 35:
		e := v - 35
		return u8(e & 1), e / 2, .None
	case:
		return 0, nil, .Invalid_V
	}
}

// signature_to_eip155_v computes v = chain_id*2 + 35 + parity with
// overflow checking. parity > 1 is .Invalid_V.
@(require_results)
signature_to_eip155_v :: proc(parity: u8, chain_id: u64) -> (u64, Error) {
	if parity > 1 {
		return 0, .Invalid_V
	}
	vv := u128(chain_id) * 2 + 35 + u128(parity)
	if vv > u128(max(u64)) {
		return 0, .Overflow
	}
	return u64(vv), .None
}

// signature_to_legacy_v returns 27+parity. Requires parity <= 1 for
// a canonical result.
signature_to_legacy_v :: proc(parity: u8) -> u8 {
	return u8(27 + u16(parity))
}
