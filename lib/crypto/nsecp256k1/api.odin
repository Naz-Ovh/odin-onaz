// Public secp256k1 API: keys, BIP-32 tweaks, ECDSA, recovery and ECDH.
// Mirrors the lib/crypto/secp256k1 binding's names, signatures and errors,
// with a plain-value Context (no heap, no globals).
package nsecp256k1

import "core:crypto"
import "core:crypto/sha2"

Error :: enum {
	None,
	Unsupported_Platform,
	Context_Create_Failed,
	Context_Invalid,
	Random_Failed,
	Invalid_Secret_Key,
	Invalid_Public_Key,
	Invalid_Tweak,
	Invalid_Signature,
	High_S,
	Invalid_Recovery_Id,
	Sign_Failed,
	Recover_Failed,
	Ecdh_Failed,
}

// Context holds the fixed-base multiplication blinding state in place.
Context :: struct {
	ecmult_gen_ctx: Ecmult_Gen_Context,
	ready:          bool,
}

Secret_Key :: [32]u8
Public_Key_Compressed :: [33]u8
Public_Key_Uncompressed :: [65]u8
Public_Key_XY :: [64]u8
Signature :: [64]u8

Recoverable_Signature :: struct {
	r:           [32]u8,
	s:           [32]u8,
	recovery_id: u8,
}

GENERATE_ATTEMPTS :: 128
SECP256K1_SUPPORTED :: true

// HALF_N is (n-1)/2 for the secp256k1 group order n; recovery rejects
// s > HALF_N unless the caller explicitly allows a non-canonical
// (high-S) signature via a recover_*_allow_high_s proc.
HALF_N :: [32]u8{
	0x7f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
	0x5d, 0x57, 0x6e, 0x73, 0x57, 0xa4, 0x50, 0x1d, 0xdf, 0xe9, 0x2f, 0x46, 0x68, 0x1b, 0x20, 0xa0,
}

@(private, require_results)
is_high_s :: proc "contextless" (s: [32]u8) -> bool {
	half := HALF_N
	for i in 0 ..< 32 {
		if s[i] != half[i] {
			return s[i] > half[i]
		}
	}
	return false
}

@(private)
context_valid :: proc "contextless" (ctx: ^Context) -> bool {
	return ctx != nil && ctx.ready
}

@(private)
_seckey_verify_key :: proc "contextless" (key: ^[32]u8) -> bool {
	sc: Sc
	valid := sc_set_b32_seckey(&sc, key)
	sc_clear(&sc)
	return valid
}

// Helper: scalar from seckey (cmov to 1 if invalid) then seckey*G.
@(private)
_pubkey_create_ge :: proc "contextless" (gen: ^Ecmult_Gen_Context, p: ^Ge, key: ^[32]u8) -> bool {
	sc: Sc
	valid := _sc_set_b32_seckey_flag(&sc, key)
	one := SC_ONE
	sc_cmov(&sc, &one, 1 - valid)
	ecmult_gen_ge(gen, p, &sc)
	sc_clear(&sc)
	return valid != 0
}

// Lifecycle

@(require_results)
context_create :: proc(randomize: bool = true) -> (Context, Error) {
	ctx: Context
	ecmult_gen_context_init(&ctx.ecmult_gen_ctx)
	ctx.ready = true
	if randomize {
		seed: [32]u8
		crypto.rand_bytes(seed[:])
		err := _context_randomize(&ctx, &seed)
		crypto.zero_explicit(&seed, size_of(seed))
		if err != .None {
			context_destroy(&ctx)
			return {}, err
		}
	}
	return ctx, .None
}

context_destroy :: proc(ctx: ^Context) {
	if ctx == nil {
		return
	}
	crypto.zero_explicit(ctx, size_of(Context))
}

@(require_results)
context_randomize :: proc(ctx: ^Context, seed: [32]u8) -> Error {
	s := seed
	defer crypto.zero_explicit(&s, size_of(s))
	return _context_randomize(ctx, &s)
}

@(private)
_context_randomize :: proc(ctx: ^Context, seed: ^[32]u8) -> Error {
	if !context_valid(ctx) {
		return .Context_Invalid
	}
	scalar_offset_bytes: [32]u8
	keydata: [64]u8
	nonce32: [32]u8
	rng: Rfc6979_Hmac_Sha256
	b: Sc
	f: Fe
	defer crypto.zero_explicit(&scalar_offset_bytes, size_of(scalar_offset_bytes))
	defer crypto.zero_explicit(&keydata, size_of(keydata))
	defer crypto.zero_explicit(&nonce32, size_of(nonce32))
	defer rfc6979_hmac_sha256_clear(&rng)
	defer sc_clear(&b)
	defer fe_clear(&f)

	// Chain the prior blinding value into the RFC 6979 key input.
	sc_get_b32(&scalar_offset_bytes, &ctx.ecmult_gen_ctx.scalar_offset)
	copy(keydata[:32], scalar_offset_bytes[:])
	copy(keydata[32:64], seed[:])
	rfc6979_hmac_sha256_initialize(&rng, keydata[:])
	crypto.zero_explicit(&keydata, size_of(keydata))
	crypto.zero_explicit(&scalar_offset_bytes, size_of(scalar_offset_bytes))

	// Projective blinding factor (cannot be zero).
	rfc6979_hmac_sha256_generate(&rng, nonce32[:])
	fe_set_b32_mod(&f, &nonce32)
	fe_one := FE_ONE
	fe_cmov(&f, &fe_one, int(fe_normalizes_to_zero(&f)))
	// Scalar blind (cannot be zero, as that would make ge_offset infinity).
	rfc6979_hmac_sha256_generate(&rng, nonce32[:])
	_ = sc_set_b32(&b, &nonce32)
	sc_one := SC_ONE
	sc_cmov(&b, &sc_one, int(sc_is_zero(&b)))

	ecmult_gen_blind(&ctx.ecmult_gen_ctx, &b, &f)
	return .None
}

// Keys

secret_key_verify :: proc(ctx: ^Context, seckey: Secret_Key) -> bool {
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return false
	}
	return _seckey_verify_key(&key)
}

@(require_results)
secret_key_generate :: proc(ctx: ^Context) -> (Secret_Key, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	key: Secret_Key
	defer secret_key_zero(&key)
	for _ in 0 ..< GENERATE_ATTEMPTS {
		crypto.rand_bytes(key[:])
		if _seckey_verify_key(&key) {
			return key, .None
		}
	}
	return {}, .Random_Failed
}

secret_key_zero :: proc(seckey: ^Secret_Key) {
	if seckey == nil {
		return
	}
	crypto.zero_explicit(seckey, size_of(Secret_Key))
}

@(require_results)
public_key_create_compressed :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_Compressed, Error) {
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	p: Ge
	if !_pubkey_create_ge(&ctx.ecmult_gen_ctx, &p, &key) {
		ge_clear(&p)
		return {}, .Invalid_Secret_Key
	}
	out: Public_Key_Compressed
	eckey_pubkey_serialize33(&p, &out)
	ge_clear(&p)
	return out, .None
}

@(require_results)
public_key_create_uncompressed :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_Uncompressed, Error) {
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	p: Ge
	if !_pubkey_create_ge(&ctx.ecmult_gen_ctx, &p, &key) {
		ge_clear(&p)
		return {}, .Invalid_Secret_Key
	}
	out: Public_Key_Uncompressed
	eckey_pubkey_serialize65(&p, &out)
	ge_clear(&p)
	return out, .None
}

@(require_results)
public_key_create_xy :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_XY, Error) {
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	p: Ge
	if !_pubkey_create_ge(&ctx.ecmult_gen_ctx, &p, &key) {
		ge_clear(&p)
		return {}, .Invalid_Secret_Key
	}
	buf: [65]u8
	eckey_pubkey_serialize65(&p, &buf)
	ge_clear(&p)
	out: Public_Key_XY
	copy(out[:], buf[1:65])
	return out, .None
}

@(require_results)
public_key_compress :: proc(ctx: ^Context, pub: []u8) -> (Public_Key_Compressed, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if len(pub) != 33 && len(pub) != 65 {
		return {}, .Invalid_Public_Key
	}
	q: Ge
	if !eckey_pubkey_parse(&q, pub) || fe_is_zero(&q.x) {
		ge_clear(&q)
		return {}, .Invalid_Public_Key
	}
	out: Public_Key_Compressed
	eckey_pubkey_serialize33(&q, &out)
	ge_clear(&q)
	return out, .None
}

@(require_results)
public_key_decompress :: proc(ctx: ^Context, pub: []u8) -> (Public_Key_Uncompressed, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if len(pub) != 33 && len(pub) != 65 {
		return {}, .Invalid_Public_Key
	}
	q: Ge
	if !eckey_pubkey_parse(&q, pub) || fe_is_zero(&q.x) {
		ge_clear(&q)
		return {}, .Invalid_Public_Key
	}
	out: Public_Key_Uncompressed
	eckey_pubkey_serialize65(&q, &out)
	ge_clear(&q)
	return out, .None
}

public_key_verify :: proc(ctx: ^Context, pub: []u8) -> bool {
	if !context_valid(ctx) {
		return false
	}
	if len(pub) != 33 && len(pub) != 65 {
		return false
	}
	q: Ge
	ok := eckey_pubkey_parse(&q, pub)
	ge_clear(&q)
	return ok
}

// BIP-32 tweaks

@(require_results)
secret_key_tweak_add :: proc(ctx: ^Context, seckey: Secret_Key, tweak: [32]u8) -> (Secret_Key, Error) {
	key := seckey
	tw := tweak
	defer secret_key_zero(&key)
	defer crypto.zero_explicit(&tw, size_of(tw))
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !_seckey_verify_key(&key) {
		return {}, .Invalid_Secret_Key
	}
	sec, term: Sc
	defer sc_clear(&sec)
	defer sc_clear(&term)
	_ = sc_set_b32(&sec, &key)
	if _sc_set_b32(&term, &tw) != 0 {
		return {}, .Invalid_Tweak
	}
	if !eckey_privkey_tweak_add(&sec, &term) {
		return {}, .Invalid_Tweak
	}
	out: Secret_Key
	defer secret_key_zero(&out)
	sc_get_b32(&out, &sec)
	return out, .None
}

@(require_results)
public_key_tweak_add :: proc(ctx: ^Context, pub: Public_Key_Compressed, tweak: [32]u8) -> (Public_Key_Compressed, Error) {
	pub_local := pub
	tw := tweak
	defer crypto.zero_explicit(&tw, size_of(tw))
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	q: Ge
	if !eckey_pubkey_parse(&q, pub_local[:]) {
		ge_clear(&q)
		return {}, .Invalid_Public_Key
	}
	term: Sc
	defer sc_clear(&term)
	if _sc_set_b32(&term, &tw) != 0 {
		ge_clear(&q)
		return {}, .Invalid_Tweak
	}
	if !eckey_pubkey_tweak_add(&q, &term) {
		ge_clear(&q)
		return {}, .Invalid_Tweak
	}
	out: Public_Key_Compressed
	eckey_pubkey_serialize33(&q, &out)
	ge_clear(&q)
	return out, .None
}

// ECDH

@(require_results)
ecdh :: proc(ctx: ^Context, pub: []u8, seckey: Secret_Key) -> ([32]u8, Error) {
	key := seckey
	defer secret_key_zero(&key)
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !_seckey_verify_key(&key) {
		return {}, .Invalid_Secret_Key
	}
	if len(pub) != 33 && len(pub) != 65 {
		return {}, .Invalid_Public_Key
	}
	q: Ge
	defer ge_clear(&q)
	if !eckey_pubkey_parse(&q, pub) {
		return {}, .Invalid_Public_Key
	}
	s: Sc
	defer sc_clear(&s)
	overflow := int(_sc_set_b32(&s, &key) != 0)
	overflow |= int(sc_is_zero(&s))
	one := SC_ONE
	sc_cmov(&s, &one, overflow)
	res: Gej
	defer gej_clear(&res)
	ecmult_const(&res, &q, &s)
	pt: Ge
	defer ge_clear(&pt)
	ge_set_gej(&pt, &res)
	fe_normalize(&pt.x)
	fe_normalize(&pt.y)
	x, y: [32]u8
	defer crypto.zero_explicit(&x, size_of(x))
	defer crypto.zero_explicit(&y, size_of(y))
	fe_get_b32(&x, &pt.x)
	fe_get_b32(&y, &pt.y)
	// Default upstream hash: SHA-256(compressed point).
	version := [1]u8{(y[31] & 1) | 0x02}
	sha: sha2.Context_256
	sha2.init_256(&sha)
	sha2.update(&sha, version[:])
	sha2.update(&sha, x[:])
	out: [32]u8
	defer crypto.zero_explicit(&out, size_of(out))
	sha2.final(&sha, out[:])
	crypto.zero_explicit(&sha, size_of(sha))
	if overflow != 0 {
		return {}, .Ecdh_Failed
	}
	return out, .None
}
