package main

// Reference C binding adapters.

import ref "onaz:crypto/secp256k1"

REFERENCE_PACKAGE_PATH :: "onaz:crypto/secp256k1"

Reference :: struct {
	ctx: ref.Context,
}

reference_init :: proc() -> (Reference, Side_Error) {
	ctx, err := ref.context_create(false)
	return Reference{ctx = ctx}, map_ref_error(err)
}

reference_destroy :: proc(r: ^Reference) {
	ref.context_destroy(&r.ctx)
}

@(private)
map_ref_error :: proc(err: ref.Error) -> Side_Error {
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

ref_secret_key_verify :: proc(r: ^Reference, key: Secret_Key) -> bool {
	return ref.secret_key_verify(&r.ctx, ref.Secret_Key(key))
}

ref_public_key_create_compressed :: proc(r: ^Reference, key: Secret_Key) -> (Public_Key_Compressed, Side_Error) {
	out, err := ref.public_key_create_compressed(&r.ctx, ref.Secret_Key(key))
	return Public_Key_Compressed(out), map_ref_error(err)
}

ref_public_key_create_uncompressed :: proc(r: ^Reference, key: Secret_Key) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := ref.public_key_create_uncompressed(&r.ctx, ref.Secret_Key(key))
	return Public_Key_Uncompressed(out), map_ref_error(err)
}

ref_public_key_create_xy :: proc(r: ^Reference, key: Secret_Key) -> (Public_Key_XY, Side_Error) {
	out, err := ref.public_key_create_xy(&r.ctx, ref.Secret_Key(key))
	return Public_Key_XY(out), map_ref_error(err)
}

ref_public_key_compress :: proc(r: ^Reference, pub: []u8) -> (Public_Key_Compressed, Side_Error) {
	out, err := ref.public_key_compress(&r.ctx, pub)
	return Public_Key_Compressed(out), map_ref_error(err)
}

ref_public_key_decompress :: proc(r: ^Reference, pub: []u8) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := ref.public_key_decompress(&r.ctx, pub)
	return Public_Key_Uncompressed(out), map_ref_error(err)
}

ref_public_key_verify :: proc(r: ^Reference, pub: []u8) -> bool {
	return ref.public_key_verify(&r.ctx, pub)
}

ref_secret_key_tweak_add :: proc(r: ^Reference, key: Secret_Key, tweak: [32]u8) -> (Secret_Key, Side_Error) {
	out, err := ref.secret_key_tweak_add(&r.ctx, ref.Secret_Key(key), tweak)
	return Secret_Key(out), map_ref_error(err)
}

ref_public_key_tweak_add :: proc(r: ^Reference, pub: Public_Key_Compressed, tweak: [32]u8) -> (Public_Key_Compressed, Side_Error) {
	out, err := ref.public_key_tweak_add(&r.ctx, ref.Public_Key_Compressed(pub), tweak)
	return Public_Key_Compressed(out), map_ref_error(err)
}

ref_sign :: proc(r: ^Reference, hash: [32]u8, key: Secret_Key) -> (Signature, Side_Error) {
	out, err := ref.sign(&r.ctx, hash, ref.Secret_Key(key))
	return Signature(out), map_ref_error(err)
}

ref_verify :: proc(r: ^Reference, hash: [32]u8, sig: Signature, pub: []u8) -> bool {
	return ref.verify(&r.ctx, hash, ref.Signature(sig), pub)
}

ref_sign_recoverable :: proc(r: ^Reference, hash: [32]u8, key: Secret_Key) -> (Recoverable_Signature, Side_Error) {
	out, err := ref.sign_recoverable(&r.ctx, hash, ref.Secret_Key(key))
	return Recoverable_Signature{r = out.r, s = out.s, recovery_id = out.recovery_id}, map_ref_error(err)
}

@(private)
to_ref_rec :: proc(sig: Recoverable_Signature) -> ref.Recoverable_Signature {
	return ref.Recoverable_Signature{r = sig.r, s = sig.s, recovery_id = sig.recovery_id}
}

ref_recover_compressed :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Side_Error) {
	out, err := ref.recover_compressed(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_Compressed(out), map_ref_error(err)
}

ref_recover_compressed_allow_high_s :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Compressed, Side_Error) {
	out, err := ref.recover_compressed_allow_high_s(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_Compressed(out), map_ref_error(err)
}

ref_recover_uncompressed :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := ref.recover_uncompressed(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_Uncompressed(out), map_ref_error(err)
}

ref_recover_uncompressed_allow_high_s :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_Uncompressed, Side_Error) {
	out, err := ref.recover_uncompressed_allow_high_s(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_Uncompressed(out), map_ref_error(err)
}

ref_recover_xy :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Side_Error) {
	out, err := ref.recover_xy(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_XY(out), map_ref_error(err)
}

ref_recover_xy_allow_high_s :: proc(r: ^Reference, hash: [32]u8, sig: Recoverable_Signature) -> (Public_Key_XY, Side_Error) {
	out, err := ref.recover_xy_allow_high_s(&r.ctx, hash, to_ref_rec(sig))
	return Public_Key_XY(out), map_ref_error(err)
}

ref_ecdh :: proc(r: ^Reference, pub: []u8, key: Secret_Key) -> ([32]u8, Side_Error) {
	out, err := ref.ecdh(&r.ctx, pub, ref.Secret_Key(key))
	return out, map_ref_error(err)
}
