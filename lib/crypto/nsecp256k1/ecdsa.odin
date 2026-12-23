// ECDSA signing, verification and public-key recovery core.
// Port of ecdsa_impl.h and the recovery parts of modules/recovery/main_impl.h.
package nsecp256k1

import "core:crypto"

// Curve order n as a field element (normalized, magnitude 1).
ECDSA_ORDER_AS_FE :: Fe{n = {
	0x25E8CD0364141,
	0x000E6AF48A03BBFD,
	0xFFFFFFEBAAEDC,
	0xFFFFFFFFFFFFF,
	0xFFFFFFFFFFFF,
}}

// Difference p - n as a field element (normalized, magnitude 1).
ECDSA_P_MINUS_ORDER_FE :: Fe{n = {
	0xDA1722FC9BAEE,
	0x1950B75FC4402,
	0x1455123,
	0,
	0,
}}

// Constant-time 1 iff b[32] is a valid nonzero scalar < n; reduces into r.
_sc_set_b32_seckey_flag :: #force_inline proc "contextless" (r: ^Sc, b: ^[32]u8) -> int #no_bounds_check {
	// r.d is a fixed [4]u64 array; indices are constants 0..3.
	over := _sc_set_b32(r, b)
	orv := r.d[0] | r.d[1] | r.d[2] | r.d[3]
	return int((1 - over) & (1 - _sc_is_zero_u64(orv)))
}

// Constant-time int cmov: if flag == 1 set r to a, else leave r.
_int_cmov :: #force_inline proc "contextless" (r: ^int, a: int, flag: int) {
	vflag := u32(_sc_volatile_int(flag))
	mask0 := vflag + ~u32(0)
	mask1 := ~mask0
	r^ = int((u32(r^) & mask0) | (u32(a) & mask1))
}

// Compute r = a*G in affine coordinates; clears the temporary Jacobian point.
ecmult_gen_ge :: proc "contextless" (ctx: ^Ecmult_Gen_Context, r: ^Ge, a: ^Sc) {
	rj: Gej
	ecmult_gen(ctx, &rj, a)
	ge_set_gej(r, &rj)
	gej_clear(&rj)
}

// Verify sigr/sigs against pubkey and message; rejects zero r or s.
// Avoids a field inversion by comparing x via z^2, as in C.
ecdsa_sig_verify :: proc "contextless" (
	sigr, sigs: ^Sc,
	pubkey: ^Ge,
	message: ^Sc,
) -> bool {
	c: [32]u8
	sn, u1, u2: Sc
	pubkeyj, pr: Gej
	xr: Fe

	if sc_is_zero(sigr) || sc_is_zero(sigs) {
		return false
	}

	sc_inverse_var(&sn, sigs)
	sc_mul(&u1, &sn, message)
	sc_mul(&u2, &sn, sigr)
	gej_set_ge(&pubkeyj, pubkey)
	ecmult(&pr, &pubkeyj, &u2, &u1)
	if gej_is_infinity(&pr) {
		return false
	}

	// Interpret sigr as a field element x; sigr < n < p so this succeeds.
	sc_get_b32(&c, sigr)
	_ = fe_set_b32_limit(&xr, &c)
	if gej_eq_x_var(&xr, &pr) {
		return true
	}
	p_minus := ECDSA_P_MINUS_ORDER_FE
	order_fe := ECDSA_ORDER_AS_FE
	if fe_cmp_var(&xr, &p_minus) >= 0 {
		return false
	}
	fe_add(&xr, &order_fe)
	if gej_eq_x_var(&xr, &pr) {
		return true
	}
	return false
}

// Sign with a caller-supplied nonce; constant time in seckey and nonce.
// Writes low-S sigs and optionally recid; returns false on zero r or s.
ecdsa_sig_sign :: proc "contextless" (
	ctx: ^Ecmult_Gen_Context,
	sigr, sigs: ^Sc,
	seckey, message, nonce: ^Sc,
	recid: ^int,
) -> bool {
	b: [32]u8
	r: Ge
	n: Sc

	ecmult_gen_ge(ctx, &r, nonce)
	fe_normalize(&r.x)
	fe_normalize(&r.y)
	fe_get_b32(&b, &r.x)
	overflow := _sc_set_b32(sigr, &b)
	if recid != nil {
		// Overflow is the low bit of the recovery id.
		recid^ = int((overflow << 1) | (r.y.n[0] & 1))
	}
	sc_mul(&n, sigr, seckey)
	_ = sc_add(&n, &n, message)
	sc_inverse(sigs, nonce)
	sc_mul(sigs, sigs, &n)
	sc_clear(&n)
	ge_clear(&r)
	crypto.zero_explicit(&b, size_of(b))
	high := sc_is_high(sigs)
	_ = sc_cond_negate(sigs, int(high))
	if recid != nil {
		recid^ ~= int(high)
	}
	return (int(!sc_is_zero(sigr)) & int(!sc_is_zero(sigs))) != 0
}

// Recover the public key from a signature and recovery id.
ecdsa_sig_recover :: proc "contextless" (
	sigr, sigs: ^Sc,
	pubkey: ^Ge,
	message: ^Sc,
	recid: int,
) -> bool {
	brx: [32]u8
	fx: Fe
	x: Ge
	xj, qj: Gej
	rn, u1, u2: Sc

	if sc_is_zero(sigr) || sc_is_zero(sigs) {
		return false
	}

	sc_get_b32(&brx, sigr)
	// brx comes from a scalar, so it is certainly less than p.
	_ = fe_set_b32_limit(&fx, &brx)
	if (recid & 2) != 0 {
		p_minus := ECDSA_P_MINUS_ORDER_FE
		order_fe := ECDSA_ORDER_AS_FE
		if fe_cmp_var(&fx, &p_minus) >= 0 {
			return false
		}
		fe_add(&fx, &order_fe)
	}
	if !ge_set_xo_var(&x, &fx, recid & 1) {
		return false
	}
	gej_set_ge(&xj, &x)
	sc_inverse_var(&rn, sigr)
	sc_mul(&u1, &rn, message)
	sc_negate(&u1, &u1)
	sc_mul(&u2, &rn, sigs)
	ecmult(&qj, &xj, &u2, &u1)
	ge_set_gej_var(pubkey, &qj)
	ok := !gej_is_infinity(&qj)
	sc_clear(&rn)
	sc_clear(&u1)
	sc_clear(&u2)
	return ok
}

// Internal signer with RFC 6979 nonce retry; returns both success and
// whether the secret key was valid so callers can pick the API error.
// Declassified branches mirror the C sign_inner: nonce validity and the
// final success flag, never secret key validity before the final cmov.
ecdsa_sign_inner :: proc "contextless" (
	ctx: ^Ecmult_Gen_Context,
	r, s: ^Sc,
	recid: ^int,
	msg32, seckey: ^[32]u8,
	sec_valid_out: ^bool,
) -> bool {
	sec, non, msg: Sc
	nonce32: [32]u8
	count: uint
	ret: bool

	r^ = SC_ZERO
	s^ = SC_ZERO
	if recid != nil {
		recid^ = 0
	}

	is_sec_valid := _sc_set_b32_seckey_flag(&sec, seckey)
	one := SC_ONE
	sc_cmov(&sec, &one, 1 - is_sec_valid)
	_ = sc_set_b32(&msg, msg32)

	for {
		ok_nonce := nonce_function_rfc6979(&nonce32, msg32, seckey, nil, nil, count)
		ret = ok_nonce
		if !ok_nonce {
			break
		}
		is_nonce_valid := _sc_set_b32_seckey_flag(&non, &nonce32)
		if is_nonce_valid != 0 {
			ret = ecdsa_sig_sign(ctx, r, s, &sec, &msg, &non, recid)
			if ret {
				break
			}
		}
		count += 1
	}
	final := int(ret) & is_sec_valid

	crypto.zero_explicit(&nonce32, size_of(nonce32))
	sc_clear(&msg)
	sc_clear(&non)
	sc_clear(&sec)
	if sec_valid_out != nil {
		sec_valid_out^ = is_sec_valid != 0
	}
	zero := SC_ZERO
	sc_cmov(r, &zero, 1 - final)
	sc_cmov(s, &zero, 1 - final)
	if recid != nil {
		_int_cmov(recid, 0, 1 - final)
	}
	return final != 0
}

// ECDSA and Ethereum recovery

@(require_results)
sign :: proc(ctx: ^Context, msg_hash: [32]u8, seckey: Secret_Key) -> (Signature, Error) {
	hash := msg_hash
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	r, s: Sc
	defer sc_clear(&r)
	defer sc_clear(&s)
	sec_valid: bool
	if !ecdsa_sign_inner(&ctx.ecmult_gen_ctx, &r, &s, nil, &hash, &key, &sec_valid) {
		if !sec_valid {
			return {}, .Invalid_Secret_Key
		}
		return {}, .Sign_Failed
	}
	out: Signature
	sc_get_b32((^[32]u8)(&out[0]), &r)
	sc_get_b32((^[32]u8)(&out[32]), &s)
	return out, .None
}

verify :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Signature, pub: []u8) -> bool {
	if !context_valid(ctx) {
		return false
	}
	if len(pub) != 33 && len(pub) != 65 {
		return false
	}
	hash := msg_hash
	sig_local := sig
	r, s: Sc
	if _sc_set_b32(&r, (^[32]u8)(&sig_local[0])) != 0 {
		return false
	}
	if _sc_set_b32(&s, (^[32]u8)(&sig_local[32])) != 0 {
		return false
	}
	if sc_is_high(&s) {
		return false
	}
	q: Ge
	if !eckey_pubkey_parse(&q, pub) || fe_is_zero(&q.x) {
		ge_clear(&q)
		return false
	}
	m: Sc
	_ = sc_set_b32(&m, &hash)
	ok := ecdsa_sig_verify(&r, &s, &q, &m)
	ge_clear(&q)
	return ok
}

@(require_results)
sign_recoverable :: proc(ctx: ^Context, msg_hash: [32]u8, seckey: Secret_Key) -> (Recoverable_Signature, Error) {
	hash := msg_hash
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	r, s: Sc
	defer sc_clear(&r)
	defer sc_clear(&s)
	recid: int
	sec_valid: bool
	if !ecdsa_sign_inner(&ctx.ecmult_gen_ctx, &r, &s, &recid, &hash, &key, &sec_valid) {
		if !sec_valid {
			return {}, .Invalid_Secret_Key
		}
		return {}, .Sign_Failed
	}
	if recid < 0 || recid > 3 {
		return {}, .Sign_Failed
	}
	out: Recoverable_Signature
	sc_get_b32(&out.r, &r)
	sc_get_b32(&out.s, &s)
	out.recovery_id = u8(recid)
	return out, .None
}

// recover_* reject a non-canonical high-S signature (s > (n-1)/2)
// with .High_S; the *_allow_high_s forms accept one explicitly for
// callers that handle malleability themselves.
@(require_results)
recover_compressed :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, true, false)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Compressed
	copy(out[:], bytes[:33])
	return out, .None
}

@(require_results)
recover_compressed_allow_high_s :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, true, true)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Compressed
	copy(out[:], bytes[:33])
	return out, .None
}

@(require_results)
recover_uncompressed :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, false, false)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Uncompressed
	copy(out[:], bytes[:])
	return out, .None
}

@(require_results)
recover_uncompressed_allow_high_s :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, false, true)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Uncompressed
	copy(out[:], bytes[:])
	return out, .None
}

@(require_results)
recover_xy :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, false, false)
	if err != .None {
		return {}, err
	}
	out: Public_Key_XY
	copy(out[:], bytes[1:65])
	return out, .None
}

@(require_results)
recover_xy_allow_high_s :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Error) {
	bytes, err := recover_bytes(ctx, msg_hash, sig, false, true)
	if err != .None {
		return {}, err
	}
	out: Public_Key_XY
	copy(out[:], bytes[1:65])
	return out, .None
}

@(private)
recover_bytes :: proc(
	ctx: ^Context,
	msg_hash: [32]u8,
	sig: Recoverable_Signature,
	compressed: bool,
	allow_high_s: bool,
) -> ([65]u8, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if sig.recovery_id > 3 {
		return {}, .Invalid_Recovery_Id
	}
	if !allow_high_s && is_high_s(sig.s) {
		return {}, .High_S
	}
	sig_local := sig
	hash := msg_hash
	r, s, m: Sc
	defer sc_clear(&r)
	defer sc_clear(&s)
	defer sc_clear(&m)
	if _sc_set_b32(&r, (^[32]u8)(&sig_local.r[0])) != 0 {
		return {}, .Recover_Failed
	}
	if _sc_set_b32(&s, (^[32]u8)(&sig_local.s[0])) != 0 {
		return {}, .Recover_Failed
	}
	_ = sc_set_b32(&m, &hash)
	q: Ge
	if !ecdsa_sig_recover(&r, &s, &q, &m, int(sig.recovery_id)) {
		ge_clear(&q)
		return {}, .Recover_Failed
	}
	out: [65]u8
	if compressed {
		tmp: [33]u8
		eckey_pubkey_serialize33(&q, &tmp)
		copy(out[:33], tmp[:])
	} else {
		eckey_pubkey_serialize65(&q, &out)
	}
	ge_clear(&q)
	return out, .None
}
