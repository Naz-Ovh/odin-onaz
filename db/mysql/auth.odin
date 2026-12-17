package mysql

import "core:crypto"
import grp "core:crypto/_edwards25519"
import "core:crypto/legacy/sha1"
import "core:crypto/rsa"
import "core:crypto/sha2"
import "core:encoding/asn1"
import "core:encoding/pem"

// auth_native_password computes mysql_native_password scramble response.
@(require_results)
auth_native_password :: proc(password: string, scramble: []u8, out: []u8) -> (n: int, ok: bool) {
	if len(password) == 0 {
		return 0, true
	}
	if len(out) < 20 {
		return 0, false
	}
	stage1: [20]u8 = ---
	stage2: [20]u8 = ---
	stage3: [20]u8 = ---
	_sha1(transmute([]u8)password, &stage1)
	_sha1(stage1[:], &stage2)
	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, scramble)
	sha1.update(&ctx, stage2[:])
	sha1.final(&ctx, stage3[:])
	for i in 0 ..< 20 {
		out[i] = stage1[i] ~ stage3[i]
	}
	return 20, true
}

// auth_caching_sha2_password computes caching_sha2_password fast-auth scramble response.
@(require_results)
auth_caching_sha2_password :: proc(password: string, scramble: []u8, out: []u8) -> (n: int, ok: bool) {
	if len(password) == 0 {
		return 0, true
	}
	if len(out) < 32 {
		return 0, false
	}
	stage1: [32]u8 = ---
	stage2: [32]u8 = ---
	stage3: [32]u8 = ---
	_sha256(transmute([]u8)password, &stage1)
	_sha256(stage1[:], &stage2)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, stage2[:])
	sha2.update(&ctx, scramble)
	sha2.final(&ctx, stage3[:])
	for i in 0 ..< 32 {
		out[i] = stage1[i] ~ stage3[i]
	}
	return 32, true
}

// auth_caching_sha2_cleartext writes password followed by NUL for a secure connection.
@(require_results)
auth_caching_sha2_cleartext :: proc(password: string, out: []u8) -> (n: int, ok: bool) {
	if len(out) < len(password) + 1 {
		return 0, false
	}
	copy(out[:len(password)], transmute([]u8)password)
	out[len(password)] = 0
	return len(password) + 1, true
}

// parse_rsa_public_key_pem parses a PEM SubjectPublicKeyInfo RSA public key.
@(require_results)
parse_rsa_public_key_pem :: proc(data: []u8, pub: ^rsa.Public_Key, allocator := context.allocator) -> bool {
	blk, _, perr := pem.decode(data, allocator)
	if perr != nil || blk == nil {
		return false
	}
	defer pem.block_delete(blk)
	der := pem.block_bytes(blk)
	root: asn1.Cursor
	asn1.cursor_init(&root, der)
	top, terr := asn1.read_sequence(&root)
	if terr != .None || asn1.done(&root) != .None {
		return false
	}
	alg, aerr := asn1.read_sequence(&top)
	if aerr != .None {
		return false
	}
	oid, oerr := asn1.read_oid(&alg)
	if oerr != .None || len(oid) != 9 {
		return false
	}
	rsa_oid := [9]u8{0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01}
	for i in 0 ..< 9 {
		if oid[i] != rsa_oid[i] {
			return false
		}
	}
	if !asn1.is_empty(&alg) {
		if asn1.skip(&alg) != .None {
			return false
		}
	}
	bits, berr := asn1.read_bit_string_octets(&top)
	if berr != .None || asn1.done(&top) != .None {
		return false
	}
	kroot: asn1.Cursor
	asn1.cursor_init(&kroot, bits)
	key, kerr := asn1.read_sequence(&kroot)
	if kerr != .None || asn1.done(&kroot) != .None {
		return false
	}
	nbytes, nerr := asn1.read_unsigned_integer_bytes(&key)
	if nerr != .None {
		return false
	}
	ebytes, eerr := asn1.read_unsigned_integer_bytes(&key)
	if eerr != .None || asn1.done(&key) != .None {
		return false
	}
	return rsa.public_key_set_bytes(pub, nbytes, ebytes)
}

// auth_caching_sha2_rsa encrypts the XOR-obfuscated password with the server RSA OAEP key.
@(require_results)
auth_caching_sha2_rsa :: proc(
	password: string,
	scramble: []u8,
	pub_pem: []u8,
	out: []u8,
	allocator := context.allocator,
) -> (
	n: int,
	ok: bool,
) {
	if len(scramble) == 0 || len(password) >= 1023 {
		return 0, false
	}
	pub: rsa.Public_Key
	if !parse_rsa_public_key_pem(pub_pem, &pub, allocator) {
		return 0, false
	}
	defer rsa.public_key_clear(&pub)
	mod_len := rsa.public_key_size(&pub)
	if len(out) < mod_len {
		return 0, false
	}
	plain: [1024]u8 = ---
	defer crypto.zero_explicit(&plain, size_of(plain))
	plen := len(password) + 1
	copy(plain[:len(password)], transmute([]u8)password)
	plain[len(password)] = 0
	for i in 0 ..< plen {
		plain[i] ~= scramble[i % len(scramble)]
	}
	if !rsa.encrypt_oaep(&pub, .Insecure_SHA1, plain[:plen], out[:mod_len]) {
		return 0, false
	}
	return mod_len, true
}

// auth_ed25519 signs the scramble using MariaDB client_ed25519 password-derived key math.
@(require_results)
auth_ed25519 :: proc(password: string, scramble: []u8, out: []u8) -> (n: int, ok: bool) {
	if len(out) < 64 {
		return 0, false
	}
	h: [64]u8 = ---
	defer crypto.zero_explicit(&h, size_of(h))
	_sha512(transmute([]u8)password, &h)
	secret: grp.Scalar
	defer grp.sc_clear(&secret)
	grp.sc_set_bytes_rfc8032(&secret, h[:32])
	prefix := h[32:]
	pub_point: grp.Group_Element
	pub_bytes: [32]u8 = ---
	grp.ge_scalarmult_basepoint(&pub_point, &secret)
	grp.ge_bytes(&pub_point, pub_bytes[:])

	r_digest: [64]u8 = ---
	defer crypto.zero_explicit(&r_digest, size_of(r_digest))
	hash_ctx: sha2.Context_512
	sha2.init_512(&hash_ctx)
	sha2.update(&hash_ctx, prefix)
	sha2.update(&hash_ctx, scramble)
	sha2.final(&hash_ctx, r_digest[:])
	r_scalar: grp.Scalar
	defer grp.sc_clear(&r_scalar)
	grp.sc_set_bytes_wide(&r_scalar, &r_digest)
	r_point: grp.Group_Element
	grp.ge_scalarmult_basepoint(&r_point, &r_scalar)
	grp.ge_bytes(&r_point, out[:32])

	k_digest: [64]u8 = ---
	defer crypto.zero_explicit(&k_digest, size_of(k_digest))
	sha2.init_512(&hash_ctx)
	sha2.update(&hash_ctx, out[:32])
	sha2.update(&hash_ctx, pub_bytes[:])
	sha2.update(&hash_ctx, scramble)
	sha2.final(&hash_ctx, k_digest[:])
	k_scalar: grp.Scalar
	defer grp.sc_clear(&k_scalar)
	grp.sc_set_bytes_wide(&k_scalar, &k_digest)
	s_scalar: grp.Scalar
	defer grp.sc_clear(&s_scalar)
	grp.sc_mul(&s_scalar, &k_scalar, &secret)
	grp.sc_add(&s_scalar, &s_scalar, &r_scalar)
	grp.sc_bytes(out[32:64], &s_scalar)
	return 64, true
}

// ed25519_public_key derives the MariaDB ed25519 public key from a password.
@(require_results)
ed25519_public_key :: proc(password: string, out: []u8) -> bool {
	if len(out) < 32 {
		return false
	}
	h: [64]u8 = ---
	defer crypto.zero_explicit(&h, size_of(h))
	_sha512(transmute([]u8)password, &h)
	secret: grp.Scalar
	defer grp.sc_clear(&secret)
	grp.sc_set_bytes_rfc8032(&secret, h[:32])
	pub_point: grp.Group_Element
	grp.ge_scalarmult_basepoint(&pub_point, &secret)
	grp.ge_bytes(&pub_point, out[:32])
	return true
}

@(private)
_sha1 :: proc(data: []u8, out: ^[20]u8) {
	ctx: sha1.Context
	sha1.init(&ctx)
	sha1.update(&ctx, data)
	sha1.final(&ctx, out[:])
}

@(private)
_sha256 :: proc(data: []u8, out: ^[32]u8) {
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, out[:])
}

@(private)
_sha512 :: proc(data: []u8, out: ^[64]u8) {
	ctx: sha2.Context_512
	sha2.init_512(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, out[:])
}
