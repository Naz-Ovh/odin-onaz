package main

// The only file that names the candidate package.

import cand "onaz:crypto/nsecp256k1"

CANDIDATE_PACKAGE_PATH :: "onaz:crypto/nsecp256k1"

Candidate :: struct {
	ctx: cand.Context,
}

candidate_corrupt_op: Op

candidate_init :: proc() -> (Candidate, Side_Error) {
	ctx, err := cand.context_create(false)
	return Candidate{ctx = ctx}, map_cand_error(err)
}

candidate_destroy :: proc(c: ^Candidate) {
	cand.context_destroy(&c.ctx)
}

@(private)
map_cand_error :: proc(err: cand.Error) -> Side_Error {
	switch err {
	case .None:
		return .None
	case .Unsupported_Platform:
		return .Unsupported_Platform
	case .Context_Create_Failed:
		return .Context_Create_Failed
	case .Context_Invalid:
		return .Context_Invalid
	case .Random_Failed:
		return .Random_Failed
	case .Invalid_Secret_Key:
		return .Invalid_Secret_Key
	case .Invalid_Public_Key:
		return .Invalid_Public_Key
	case .Invalid_Tweak:
		return .Invalid_Tweak
	case .Invalid_Signature:
		return .Invalid_Signature
	case .High_S:
		return .High_S
	case .Invalid_Recovery_Id:
		return .Invalid_Recovery_Id
	case .Sign_Failed:
		return .Sign_Failed
	case .Recover_Failed:
		return .Recover_Failed
	case .Ecdh_Failed:
		return .Ecdh_Failed
	}
	return .Unknown
}

@(private)
corrupt_value :: proc(value: ^$T, op: Op, err: Side_Error) {
	if err == .None && candidate_corrupt_op == op {
		bytes := ([^]u8)(value)[:size_of(T)]
		bytes[0] ~= 1
	}
}

@(private)
corrupt_bool :: proc(ok: bool, op: Op) -> bool {
	if candidate_corrupt_op == op {
		return !ok
	}
	return ok
}

cand_secret_key_verify :: proc(c: ^Candidate, key: Secret_Key) -> bool {
	ok := cand.secret_key_verify(&c.ctx, cand.Secret_Key(key))
	return corrupt_bool(ok, .Secret_Key_Verify)
}

cand_public_key_create_compressed :: proc(c: ^Candidate, key: Secret_Key) -> (Public_Key_Compressed, Side_Error) {
	out, err := cand.public_key_create_compressed(&c.ctx, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := Public_Key_Compressed(out)
	corrupt_value(&res, .Public_Key_Create_Compressed, serr)
	return res, serr
}

cand_public_key_create_uncompressed :: proc(c: ^Candidate, key: Secret_Key) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := cand.public_key_create_uncompressed(&c.ctx, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := Public_Key_Uncompressed(out)
	corrupt_value(&res, .Public_Key_Create_Uncompressed, serr)
	return res, serr
}

cand_public_key_create_xy :: proc(c: ^Candidate, key: Secret_Key) -> (Public_Key_XY, Side_Error) {
	out, err := cand.public_key_create_xy(&c.ctx, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := Public_Key_XY(out)
	corrupt_value(&res, .Public_Key_Create_XY, serr)
	return res, serr
}

cand_public_key_compress :: proc(c: ^Candidate, pub: []u8) -> (Public_Key_Compressed, Side_Error) {
	out, err := cand.public_key_compress(&c.ctx, pub)
	serr := map_cand_error(err)
	res := Public_Key_Compressed(out)
	corrupt_value(&res, .Public_Key_Compress, serr)
	return res, serr
}

cand_public_key_decompress :: proc(c: ^Candidate, pub: []u8) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := cand.public_key_decompress(&c.ctx, pub)
	serr := map_cand_error(err)
	res := Public_Key_Uncompressed(out)
	corrupt_value(&res, .Public_Key_Decompress, serr)
	return res, serr
}

cand_public_key_verify :: proc(c: ^Candidate, pub: []u8) -> bool {
	ok := cand.public_key_verify(&c.ctx, pub)
	return corrupt_bool(ok, .Public_Key_Verify)
}

cand_secret_key_tweak_add :: proc(c: ^Candidate, key: Secret_Key, tweak: [32]u8) -> (Secret_Key, Side_Error) {
	out, err := cand.secret_key_tweak_add(&c.ctx, cand.Secret_Key(key), tweak)
	serr := map_cand_error(err)
	res := Secret_Key(out)
	corrupt_value(&res, .Secret_Key_Tweak_Add, serr)
	return res, serr
}

cand_public_key_tweak_add :: proc(c: ^Candidate, pub: Public_Key_Compressed, tweak: [32]u8) -> (Public_Key_Compressed, Side_Error) {
	out, err := cand.public_key_tweak_add(&c.ctx, cand.Public_Key_Compressed(pub), tweak)
	serr := map_cand_error(err)
	res := Public_Key_Compressed(out)
	corrupt_value(&res, .Public_Key_Tweak_Add, serr)
	return res, serr
}

cand_sign :: proc(c: ^Candidate, hash: [32]u8, key: Secret_Key) -> (Signature, Side_Error) {
	out, err := cand.sign(&c.ctx, hash, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := Signature(out)
	corrupt_value(&res, .Sign, serr)
	return res, serr
}

cand_verify :: proc(c: ^Candidate, hash: [32]u8, sig: Signature, pub: []u8) -> bool {
	ok := cand.verify(&c.ctx, hash, cand.Signature(sig), pub)
	return corrupt_bool(ok, .Verify)
}

cand_sign_recoverable :: proc(c: ^Candidate, hash: [32]u8, key: Secret_Key) -> (Recoverable_Signature, Side_Error) {
	out, err := cand.sign_recoverable(&c.ctx, hash, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := Recoverable_Signature{r = out.r, s = out.s, recovery_id = out.recovery_id}
	corrupt_value(&res, .Sign_Recoverable, serr)
	return res, serr
}

@(private)
to_cand_rec :: proc(sig: Recoverable_Signature) -> cand.Recoverable_Signature {
	return cand.Recoverable_Signature{r = sig.r, s = sig.s, recovery_id = sig.recovery_id}
}

cand_recover_compressed :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Side_Error) {
	out, err := cand.recover_compressed(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_Compressed(out)
	corrupt_value(&res, .Recover_Compressed, serr)
	return res, serr
}

cand_recover_compressed_allow_high_s :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Side_Error) {
	out, err := cand.recover_compressed_allow_high_s(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_Compressed(out)
	corrupt_value(&res, .Recover_Compressed_Allow_High_S, serr)
	return res, serr
}

cand_recover_uncompressed :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := cand.recover_uncompressed(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_Uncompressed(out)
	corrupt_value(&res, .Recover_Uncompressed, serr)
	return res, serr
}

cand_recover_uncompressed_allow_high_s :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := cand.recover_uncompressed_allow_high_s(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_Uncompressed(out)
	corrupt_value(&res, .Recover_Uncompressed_Allow_High_S, serr)
	return res, serr
}

cand_recover_xy :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Side_Error) {
	out, err := cand.recover_xy(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_XY(out)
	corrupt_value(&res, .Recover_XY, serr)
	return res, serr
}

cand_recover_xy_allow_high_s :: proc(c: ^Candidate, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Side_Error) {
	out, err := cand.recover_xy_allow_high_s(&c.ctx, hash, to_cand_rec(sig))
	serr := map_cand_error(err)
	res := Public_Key_XY(out)
	corrupt_value(&res, .Recover_XY_Allow_High_S, serr)
	return res, serr
}

cand_ecdh :: proc(c: ^Candidate, pub: []u8, key: Secret_Key) -> ([32]u8, Side_Error) {
	out, err := cand.ecdh(&c.ctx, pub, cand.Secret_Key(key))
	serr := map_cand_error(err)
	res := out
	corrupt_value(&res, .ECDH, serr)
	return res, serr
}
