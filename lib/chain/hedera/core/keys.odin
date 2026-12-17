// Hedera primitive keys: Ed25519 and ECDSA secp256k1, DER
// encode/parse, raw hex, mnemonic derivation, signing and verifying.
//
// Ed25519 keys are 32-byte seeds; signing is pure EdDSA over the
// message through core:crypto/ed25519. ECDSA keys are 32-byte secrets;
// signing is secp256k1 over keccak256(message) through
// onaz:crypto/secp256k1 (RFC 6979 deterministic nonce generation in
// libsecp256k1, low-S normalized), and the public key is the 33-byte
// compressed point, exactly as the Hedera SDKs require.
//
// DER forms are the fixed Hedera layouts named by the *_DER_*_PREFIX
// constants in hedera_core.odin: parses are exact (length, prefix).
// Public keys are additionally validated (ECDSA compressed point
// on-curve; Ed25519 canonical encoding and not small-order). ECDSA
// private parses stay structural; scalar validity is enforced by
// ecdsa_key_from_secret / ecdsa_public_key.
//
// ECDSA operations create and destroy a libsecp256k1 context per call
// (with randomization disabled, so signatures are the deterministic
// RFC 6979 signatures the Java SDK test vector publishes). That keeps
// Key a plain copyable value with no retained context handle; bulk
// signers pay one context creation per operation.
package hedera_core

import "core:crypto"
import "core:crypto/ed25519"
import "core:crypto/legacy/keccak"
import "core:mem"
import bip39 "onaz:crypto/bip39"
import secp256k1 "onaz:crypto/secp256k1"
import slip10 "onaz:crypto/slip10"

// Ed25519_Key is an Ed25519 private key held as its 32-byte seed.
Ed25519_Key :: struct {
	secret: [32]u8,
}

// Ecdsa_Key is an ECDSA secp256k1 private key held as its 32-byte
// secret scalar.
Ecdsa_Key :: struct {
	secret: [32]u8,
}

// Key is a Hedera primitive private key: Ed25519 or ECDSA secp256k1.
// Key values are copied by value; wipe every copy with key_wipe (or
// mem.zero_explicit) when it is no longer needed.
Key :: union {
	Ed25519_Key,
	Ecdsa_Key,
}

// Ed25519_Public_Key is a raw 32-byte Ed25519 public key.
Ed25519_Public_Key :: [32]u8

// Ecdsa_Public_Key is a compressed 33-byte secp256k1 public key.
Ecdsa_Public_Key :: [33]u8

// Public_Key is a Hedera primitive public key.
Public_Key :: union {
	Ed25519_Public_Key,
	Ecdsa_Public_Key,
}

// Signature is a 64-byte Hedera signature: an Ed25519 signature, or an
// ECDSA r||s pair.
Signature :: [64]u8

// Key_Kind identifies which primitive scheme a public key or
// signature belongs to.
Key_Kind :: enum {
	Ed25519,
	Ecdsa_Secp256k1,
}

// key_wipe zeroes the secret held by k in place.
key_wipe :: proc(k: ^Key) {
	if k == nil {
		return
	}
	mem.zero_explicit(rawptr(k), size_of(Key))
}

// keccak256_hash returns the legacy Keccak-256 digest of data (the
// pre-NIST padding Hedera ECDSA signing uses, not SHA3-256).
keccak256_hash :: proc(data: []u8) -> [32]u8 {
	ctx: keccak.Context
	keccak.init_256(&ctx)
	keccak.update(&ctx, data)
	out: [32]u8
	keccak.final(&ctx, out[:])
	return out
}

// secp_sign signs hash with secret under a fresh deterministic
// libsecp256k1 context, destroying it on every path.
@(private = "package", require_results)
secp_sign :: proc(secret: [32]u8, hash: [32]u8) -> (Signature, Error) {
	ctx, cerr := secp256k1.context_create(false)
	if cerr != .None {
		return {}, .Crypto_Failed
	}
	defer secp256k1.context_destroy(&ctx)
	key := secret
	defer mem.zero_explicit(raw_data(&key), size_of(key))
	out, serr := secp256k1.sign(&ctx, hash, key)
	if serr != .None {
		return {}, .Crypto_Failed
	}
	return out, .None
}

// Ed25519 constructors and public keys

// ed25519_key_from_seed builds a key from a 32-byte seed. Every
// 32-byte seed is a valid Ed25519 private key.
ed25519_key_from_seed :: proc(seed: [32]u8) -> Ed25519_Key {
	return Ed25519_Key{secret = seed}
}

// ed25519_public_key derives the raw 32-byte public key of key.
ed25519_public_key :: proc(key: Ed25519_Key) -> Ed25519_Public_Key {
	out: Ed25519_Public_Key
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	seed := key.secret
	defer mem.zero_explicit(raw_data(&seed), size_of(seed))
	if !ed25519.private_key_set_bytes(&priv, seed[:]) {
		return {}
	}
	ed25519.private_key_public_bytes(&priv, out[:])
	return out
}

// ed25519_sign signs msg with key (pure EdDSA, RFC 8032).
ed25519_sign :: proc(key: Ed25519_Key, msg: []u8) -> Signature {
	priv: ed25519.Private_Key
	defer ed25519.private_key_clear(&priv)
	seed := key.secret
	defer mem.zero_explicit(raw_data(&seed), size_of(seed))
	out: Signature
	if !ed25519.private_key_set_bytes(&priv, seed[:]) {
		return {}
	}
	ed25519.sign(&priv, msg, out[:])
	return out
}

// ed25519_verify reports whether sig is a valid Ed25519 signature by
// pub over msg.
ed25519_verify :: proc(pub: Ed25519_Public_Key, msg: []u8, sig: Signature) -> bool {
	pk: ed25519.Public_Key
	defer ed25519.public_key_clear(&pk)
	pub_local := pub
	sig_local := sig
	if !ed25519.public_key_set_bytes(&pk, pub_local[:]) {
		return false
	}
	return ed25519.verify(&pk, msg, sig_local[:])
}

// ECDSA constructors and public keys

// ecdsa_key_from_secret validates a 32-byte secp256k1 secret (nonzero
// and below the curve order) and builds a key from it.
@(require_results)
ecdsa_key_from_secret :: proc(secret: [32]u8) -> (Ecdsa_Key, Error) {
	ctx, cerr := secp256k1.context_create(false)
	if cerr != .None {
		return {}, .Crypto_Failed
	}
	defer secp256k1.context_destroy(&ctx)
	key := secret
	defer mem.zero_explicit(raw_data(&key), size_of(key))
	if !secp256k1.secret_key_verify(&ctx, key) {
		return {}, .Invalid_Key
	}
	return Ecdsa_Key{secret = secret}, .None
}

// ecdsa_public_key derives the compressed 33-byte public key of key.
@(require_results)
ecdsa_public_key :: proc(key: Ecdsa_Key) -> (Ecdsa_Public_Key, Error) {
	ctx, cerr := secp256k1.context_create(false)
	if cerr != .None {
		return {}, .Crypto_Failed
	}
	defer secp256k1.context_destroy(&ctx)
	secret := key.secret
	defer mem.zero_explicit(raw_data(&secret), size_of(secret))
	pub, perr := secp256k1.public_key_create_compressed(&ctx, secret)
	if perr != .None {
		return {}, .Invalid_Key
	}
	return pub, .None
}

// ecdsa_sign signs keccak256(msg) with key, as Hedera ECDSA requires.
@(require_results)
ecdsa_sign :: proc(key: Ecdsa_Key, msg: []u8) -> (Signature, Error) {
	hash := keccak256_hash(msg)
	return secp_sign(key.secret, hash)
}

// ecdsa_verify reports whether sig is a valid ECDSA secp256k1
// signature by pub over keccak256(msg).
ecdsa_verify :: proc(pub: Ecdsa_Public_Key, msg: []u8, sig: Signature) -> bool {
	ctx, cerr := secp256k1.context_create(false)
	if cerr != .None {
		return false
	}
	defer secp256k1.context_destroy(&ctx)
	s := sig
	p := pub
	return secp256k1.verify(&ctx, keccak256_hash(msg), s, p[:])
}

// Generic Key procs

// key_from_ed25519_seed builds an Ed25519 Key from a 32-byte seed.
key_from_ed25519_seed :: proc(seed: [32]u8) -> Key {
	return Key(Ed25519_Key{secret = seed})
}

// key_from_ecdsa_secret validates and builds an ECDSA Key from a
// 32-byte secret.
@(require_results)
key_from_ecdsa_secret :: proc(secret: [32]u8) -> (Key, Error) {
	key, err := ecdsa_key_from_secret(secret)
	if err != .None {
		return nil, err
	}
	return Key(key), .None
}

// key_kind reports which scheme k belongs to.
key_kind :: proc(k: Key) -> Key_Kind {
	switch v in k {
	case Ed25519_Key:
		_ = v
		return .Ed25519
	case Ecdsa_Key:
		_ = v
		return .Ecdsa_Secp256k1
	}
	return .Ed25519
}

// public_key_kind reports which scheme pub belongs to.
public_key_kind :: proc(pub: Public_Key) -> Key_Kind {
	switch v in pub {
	case Ed25519_Public_Key:
		_ = v
		return .Ed25519
	case Ecdsa_Public_Key:
		_ = v
		return .Ecdsa_Secp256k1
	}
	return .Ed25519
}

// key_public_key derives the public key corresponding to k.
@(require_results)
key_public_key :: proc(k: Key) -> (Public_Key, Error) {
	switch v in k {
	case Ed25519_Key:
		return Public_Key(ed25519_public_key(v)), .None
	case Ecdsa_Key:
		pub, err := ecdsa_public_key(v)
		if err != .None {
			return nil, err
		}
		return Public_Key(pub), .None
	}
	return nil, .Invalid_Key
}

// key_sign signs msg with k: Ed25519 directly, ECDSA over
// keccak256(msg).
@(require_results)
key_sign :: proc(k: Key, msg: []u8) -> (Signature, Error) {
	switch v in k {
	case Ed25519_Key:
		return ed25519_sign(v, msg), .None
	case Ecdsa_Key:
		return ecdsa_sign(v, msg)
	}
	return {}, .Invalid_Key
}

// key_verify reports whether sig verifies under pub over msg, using
// the scheme named by pub's variant.
key_verify :: proc(pub: Public_Key, msg: []u8, sig: Signature) -> bool {
	switch v in pub {
	case Ed25519_Public_Key:
		return ed25519_verify(v, msg, sig)
	case Ecdsa_Public_Key:
		return ecdsa_verify(v, msg, sig)
	}
	return false
}

// public_key_raw_bytes copies the raw public-key bytes of pub
// (32 bytes for Ed25519, 33 for ECDSA) into out and returns how many
// bytes were written (0 when out is too small).
public_key_raw_bytes :: proc(pub: Public_Key, out: []u8) -> int {
	switch v in pub {
	case Ed25519_Public_Key:
		vv := v
		if len(out) < size_of(vv) {
			return 0
		}
		copy(out, vv[:])
		return size_of(vv)
	case Ecdsa_Public_Key:
		vv := v
		if len(out) < size_of(vv) {
			return 0
		}
		copy(out, vv[:])
		return size_of(vv)
	}
	return 0
}

// Hex helpers

hex_nibble :: proc(c: u8) -> (u8, bool) {
	if c >= '0' && c <= '9' {
		return c - '0', true
	}
	if c >= 'a' && c <= 'f' {
		return c - 'a' + 10, true
	}
	if c >= 'A' && c <= 'F' {
		return c - 'A' + 10, true
	}
	return 0, false
}

// decode_hex32 decodes exactly 64 hex chars (optional 0x prefix) into
// out. On any error out is wiped before returning.
@(private = "package", require_results)
decode_hex32 :: proc(s: string, out: ^[32]u8) -> Error {
	body := s
	if len(body) >= 2 && body[0] == '0' && (body[1] == 'x' || body[1] == 'X') {
		body = body[2:]
	}
	if len(body) != 64 {
		mem.zero_explicit(raw_data(out), size_of(out^))
		return .Invalid_Hex
	}
	for i in 0 ..< 32 {
		hi, ok_hi := hex_nibble(body[2 * i])
		lo, ok_lo := hex_nibble(body[2 * i + 1])
		if !ok_hi || !ok_lo {
			mem.zero_explicit(raw_data(out), size_of(out^))
			return .Invalid_Hex
		}
		out[i] = (hi << 4) | lo
	}
	return .None
}

// ed25519_key_from_hex decodes a 32-byte Ed25519 seed from hex (64 hex
// chars, optional 0x prefix).
@(require_results)
ed25519_key_from_hex :: proc(s: string) -> (Ed25519_Key, Error) {
	key: Ed25519_Key
	if err := decode_hex32(s, &key.secret); err != .None {
		return {}, err
	}
	return key, .None
}

// ecdsa_key_from_hex decodes and validates a 32-byte ECDSA secret
// from hex (64 hex chars, optional 0x prefix).
@(require_results)
ecdsa_key_from_hex :: proc(s: string) -> (Ecdsa_Key, Error) {
	key: Ecdsa_Key
	if err := decode_hex32(s, &key.secret); err != .None {
		return {}, err
	}
	validated, verr := ecdsa_key_from_secret(key.secret)
	mem.zero_explicit(rawptr(&key), size_of(key))
	if verr != .None {
		return {}, verr
	}
	return validated, .None
}

// key_to_hex renders the raw secret of k (seed or scalar) as 64
// lowercase hex chars, no prefix. The string is caller-owned. Note
// this prints a secret: expose it only to code that already holds k.
@(require_results)
key_to_hex :: proc(k: Key, allocator := context.allocator) -> (string, Error) {
	secret: [32]u8
	found := true
	switch v in k {
	case Ed25519_Key:
		secret = v.secret
	case Ecdsa_Key:
		secret = v.secret
	case:
		found = false
	}
	if !found {
		return "", .Invalid_Key
	}
	defer mem.zero_explicit(raw_data(&secret), size_of(secret))
	digits := "0123456789abcdef"
	out, oerr := make([]u8, 64, allocator)
	if oerr != nil {
		return "", .Alloc_Failed
	}
	for i in 0 ..< 32 {
		out[2 * i] = digits[secret[i] >> 4]
		out[2 * i + 1] = digits[secret[i] & 0x0F]
	}
	return transmute(string)out, .None
}

// DER encode/parse (fixed-size, no allocation)

// ed25519_der_encode_private encodes key as PKCS#8 DER (48 bytes).
ed25519_der_encode_private :: proc(key: Ed25519_Key) -> [ED25519_DER_PRIVATE_SIZE]u8 {
	out: [ED25519_DER_PRIVATE_SIZE]u8
	prefix := ED25519_DER_PRIVATE_PREFIX
	copy(out[:], prefix[:])
	for i in 0 ..< 32 {
		out[size_of(prefix) + i] = key.secret[i]
	}
	return out
}

// ed25519_der_encode_public encodes pub as SubjectPublicKeyInfo DER
// (44 bytes).
ed25519_der_encode_public :: proc(pub: Ed25519_Public_Key) -> [ED25519_DER_PUBLIC_SIZE]u8 {
	out: [ED25519_DER_PUBLIC_SIZE]u8
	prefix := ED25519_DER_PUBLIC_PREFIX
	copy(out[:], prefix[:])
	pub_local := pub
	copy(out[size_of(prefix):], pub_local[:])
	return out
}

// ecdsa_der_encode_private encodes key as PKCS#8 DER (50 bytes).
ecdsa_der_encode_private :: proc(key: Ecdsa_Key) -> [ECDSA_DER_PRIVATE_SIZE]u8 {
	out: [ECDSA_DER_PRIVATE_SIZE]u8
	prefix := ECDSA_DER_PRIVATE_PREFIX
	copy(out[:], prefix[:])
	for i in 0 ..< 32 {
		out[size_of(prefix) + i] = key.secret[i]
	}
	return out
}

// ecdsa_der_encode_public encodes a compressed public key as DER
// (47 bytes, Hedera truncated SPKI layout).
ecdsa_der_encode_public :: proc(pub: Ecdsa_Public_Key) -> [ECDSA_DER_PUBLIC_SIZE]u8 {
	out: [ECDSA_DER_PUBLIC_SIZE]u8
	prefix := ECDSA_DER_PUBLIC_PREFIX
	copy(out[:], prefix[:])
	pub_local := pub
	copy(out[size_of(prefix):], pub_local[:])
	return out
}

// has_prefix reports whether data starts with prefix.
@(private = "package", require_results)
has_prefix :: proc(data: []u8, prefix: []u8) -> bool {
	if len(data) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		if data[i] != prefix[i] {
			return false
		}
	}
	return true
}

// ed25519_der_parse_private parses a 48-byte Ed25519 PKCS#8 DER key.
@(require_results)
ed25519_der_parse_private :: proc(der: []u8) -> (Ed25519_Key, Error) {
	prefix := ED25519_DER_PRIVATE_PREFIX
	if len(der) != ED25519_DER_PRIVATE_SIZE || !has_prefix(der, prefix[:]) {
		return {}, .Invalid_Der
	}
	key: Ed25519_Key
	copy(key.secret[:], der[size_of(prefix):])
	return key, .None
}

// The 8 canonical small-order Ed25519 encodings (points annihilated
// by 8, including the identity). core:crypto/ed25519 tracks these
// internally but exposes no query, so they are listed here.
ED25519_SMALL_ORDER_ENCODINGS :: [8][32]u8{
	{0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00},
	{0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x80},
	{0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00},
	{0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0, 0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0, 0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39, 0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x05},
	{0x26, 0xe8, 0x95, 0x8f, 0xc2, 0xb2, 0x27, 0xb0, 0x45, 0xc3, 0xf4, 0x89, 0xf2, 0xef, 0x98, 0xf0, 0xd5, 0xdf, 0xac, 0x05, 0xd3, 0xc6, 0x33, 0x39, 0xb1, 0x38, 0x02, 0x88, 0x6d, 0x53, 0xfc, 0x85},
	{0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f, 0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f, 0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6, 0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0x7a},
	{0xc7, 0x17, 0x6a, 0x70, 0x3d, 0x4d, 0xd8, 0x4f, 0xba, 0x3c, 0x0b, 0x76, 0x0d, 0x10, 0x67, 0x0f, 0x2a, 0x20, 0x53, 0xfa, 0x2c, 0x39, 0xcc, 0xc6, 0x4e, 0xc7, 0xfd, 0x77, 0x92, 0xac, 0x03, 0xfa},
	{0xec, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x7f},
}

// ed25519_public_key_valid reports whether pub is a canonical,
// on-curve, non-small-order Ed25519 encoding.
@(private = "package", require_results)
ed25519_public_key_valid :: proc(pub: Ed25519_Public_Key) -> bool {
	pk: ed25519.Public_Key
	defer ed25519.public_key_clear(&pk)
	pub_local := pub
	if !ed25519.public_key_set_bytes(&pk, pub_local[:]) {
		return false
	}
	for cand in ED25519_SMALL_ORDER_ENCODINGS {
		cand_local := cand
		if crypto.compare_constant_time(pub_local[:], cand_local[:]) == 1 {
			return false
		}
	}
	return true
}

// ed25519_der_parse_public parses a 44-byte Ed25519 SPKI DER key and
// validates the encoding (canonical, on-curve, not small-order).
@(require_results)
ed25519_der_parse_public :: proc(der: []u8) -> (Ed25519_Public_Key, Error) {
	prefix := ED25519_DER_PUBLIC_PREFIX
	if len(der) != ED25519_DER_PUBLIC_SIZE || !has_prefix(der, prefix[:]) {
		return {}, .Invalid_Der
	}
	out: Ed25519_Public_Key
	copy(out[:], der[size_of(prefix):])
	if !ed25519_public_key_valid(out) {
		return {}, .Invalid_Der
	}
	return out, .None
}

// ecdsa_der_parse_private parses a 50-byte ECDSA PKCS#8 DER key
// structurally; validate the scalar with ecdsa_key_from_secret (or
// ecdsa_public_key) before trusting it.
@(require_results)
ecdsa_der_parse_private :: proc(der: []u8) -> (Ecdsa_Key, Error) {
	prefix := ECDSA_DER_PRIVATE_PREFIX
	if len(der) != ECDSA_DER_PRIVATE_SIZE || !has_prefix(der, prefix[:]) {
		return {}, .Invalid_Der
	}
	key: Ecdsa_Key
	copy(key.secret[:], der[size_of(prefix):])
	return key, .None
}

// ecdsa_der_parse_public parses a 47-byte ECDSA SPKI DER key and
// validates the compressed point (0x02/0x03 prefix, on-curve).
@(require_results)
ecdsa_der_parse_public :: proc(der: []u8) -> (Ecdsa_Public_Key, Error) {
	prefix := ECDSA_DER_PUBLIC_PREFIX
	if len(der) != ECDSA_DER_PUBLIC_SIZE || !has_prefix(der, prefix[:]) {
		return {}, .Invalid_Der
	}
	out: Ecdsa_Public_Key
	copy(out[:], der[size_of(prefix):])
	if out[0] != 0x02 && out[0] != 0x03 {
		return {}, .Invalid_Der
	}
	ctx, cerr := secp256k1.context_create(false)
	if cerr != .None {
		return {}, .Crypto_Failed
	}
	defer secp256k1.context_destroy(&ctx)
	if !secp256k1.public_key_verify(&ctx, out[:]) {
		return {}, .Invalid_Der
	}
	return out, .None
}

// key_from_der detects an Ed25519 or ECDSA private key by its DER
// prefix and length and parses it. ECDSA scalars are validated.
@(require_results)
key_from_der :: proc(der: []u8) -> (Key, Error) {
	if len(der) == ED25519_DER_PRIVATE_SIZE {
		key, err := ed25519_der_parse_private(der)
		if err != .None {
			return nil, err
		}
		return Key(key), .None
	}
	if len(der) == ECDSA_DER_PRIVATE_SIZE {
		key, err := ecdsa_der_parse_private(der)
		if err != .None {
			return nil, err
		}
		return key_from_ecdsa_secret(key.secret)
	}
	return nil, .Invalid_Der
}

// key_to_der encodes k as DER bytes in a caller-owned slice.
@(require_results)
key_to_der :: proc(k: Key, allocator := context.allocator) -> ([]u8, Error) {
	switch v in k {
	case Ed25519_Key:
		der := ed25519_der_encode_private(v)
		defer mem.zero_explicit(raw_data(&der), size_of(der))
		return dup_bytes(der[:], allocator)
	case Ecdsa_Key:
		der := ecdsa_der_encode_private(v)
		defer mem.zero_explicit(raw_data(&der), size_of(der))
		return dup_bytes(der[:], allocator)
	}
	return nil, .Invalid_Key
}

// public_key_from_der detects an Ed25519 or ECDSA public key by DER
// prefix and length and parses it.
@(require_results)
public_key_from_der :: proc(der: []u8) -> (Public_Key, Error) {
	if len(der) == ED25519_DER_PUBLIC_SIZE {
		pub, err := ed25519_der_parse_public(der)
		if err != .None {
			return nil, err
		}
		return Public_Key(pub), .None
	}
	if len(der) == ECDSA_DER_PUBLIC_SIZE {
		pub, err := ecdsa_der_parse_public(der)
		if err != .None {
			return nil, err
		}
		return Public_Key(pub), .None
	}
	return nil, .Invalid_Der
}

// public_key_to_der encodes pub as DER bytes in a caller-owned slice.
@(require_results)
public_key_to_der :: proc(pub: Public_Key, allocator := context.allocator) -> ([]u8, Error) {
	switch v in pub {
	case Ed25519_Public_Key:
		der := ed25519_der_encode_public(v)
		return dup_bytes(der[:], allocator)
	case Ecdsa_Public_Key:
		der := ecdsa_der_encode_public(v)
		return dup_bytes(der[:], allocator)
	}
	return nil, .Invalid_Key
}

// Mnemonic derivation (SLIP-0010)

// ed25519_key_from_mnemonic derives the standard Hedera Ed25519 key
// at m/44'/3030'/0'/0'/index' (all hardened, SLIP-0010 over the
// BIP-39 seed of mnemonic+passphrase), as
// Mnemonic.toStandardEd25519PrivateKey does in the Java SDK. index
// must fit the non-hardened range (at most 0x7FFF_FFFF). The BIP-39
// seed copy is wiped before returning on every path.
@(require_results)
ed25519_key_from_mnemonic :: proc(mnemonic, passphrase: string, index: u32) -> (Ed25519_Key, Error) {
	if index > 0x7FFF_FFFF {
		return {}, .Invalid_Index
	}
	seed, serr := bip39.to_seed(mnemonic, passphrase)
	defer mem.zero_explicit(raw_data(&seed), size_of(seed))
	if serr != .None {
		return {}, .Invalid_Mnemonic
	}
	master, merr := slip10.master_from_seed(seed[:])
	if merr != .None {
		return {}, .Derivation_Failed
	}
	defer slip10.key_wipe(&master)
	current := master
	steps := [5]u32 {
		44 | slip10.HARDENED,
		3030 | slip10.HARDENED,
		0 | slip10.HARDENED,
		0 | slip10.HARDENED,
		index | slip10.HARDENED,
	}
	for step in steps {
		next, derr := slip10.derive_child(current, step)
		slip10.key_wipe(&current)
		if derr != .None {
			return {}, .Derivation_Failed
		}
		current = next
	}
	key := Ed25519_Key{secret = current.secret}
	slip10.key_wipe(&current)
	return key, .None
}

// key_from_mnemonic is ed25519_key_from_mnemonic returning the Key
// union.
@(require_results)
key_from_mnemonic :: proc(mnemonic, passphrase: string, index: u32) -> (Key, Error) {
	key, err := ed25519_key_from_mnemonic(mnemonic, passphrase, index)
	if err != .None {
		return nil, err
	}
	return Key(key), .None
}
