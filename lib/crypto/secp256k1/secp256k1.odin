package secp256k1

import "core:c"
import "core:crypto"

// Odin binding over Bitcoin Core libsecp256k1 v0.8.0 (pinned commit
// 6e2c8bc4ecdc6e71dbe7a368f360d8d453ce435d, MIT) with the recovery and ECDH
// modules, built into lib/libonaz_secp256k1.a (POSIX),
// lib/libonaz_secp256k1.lib (Windows) or lib/libonaz_secp256k1.wasm.o
// (js_wasm32) from vendor/secp256k1-0.8.0 plus c/shim.c. All C FFI is
// isolated in ffi_linux.odin, ffi_windows.odin, ffi_darwin.odin,
// ffi_js.odin and ffi_stub.odin; everything here is flat byte buffers.
// See README.md for build instructions.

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

Context :: struct {
	handle: rawptr,
}

Secret_Key :: [32]u8
Public_Key_Compressed :: [33]u8
Public_Key_Uncompressed :: [65]u8
Public_Key_XY :: [64]u8
Signature :: [64]u8

Recoverable_Signature :: struct {
	r: [32]u8,
	s: [32]u8,
	recovery_id: u8,
}

GENERATE_ATTEMPTS :: 128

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

// Lifecycle

@(require_results)
context_create :: proc(randomize: bool = true) -> (Context, Error) {
	if !SECP256K1_SUPPORTED {
		return {}, .Unsupported_Platform
	}
	handle := onaz_secp256k1_context_create()
	if handle == nil {
		return {}, .Context_Create_Failed
	}
	ctx := Context{handle = handle}
	if randomize {
		seed: [32]u8
		crypto.rand_bytes(seed[:])
		err := context_randomize(&ctx, seed)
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
	if ctx.handle != nil {
		onaz_secp256k1_context_destroy(ctx.handle)
		ctx.handle = nil
	}
}

@(require_results)
context_randomize :: proc(ctx: ^Context, seed: [32]u8) -> Error {
	if !context_valid(ctx) {
		return .Context_Invalid
	}
	s := seed
	defer crypto.zero_explicit(&s, size_of(s))
	if onaz_secp256k1_context_randomize(ctx.handle, raw_data(s[:])) != 1 {
		return .Random_Failed
	}
	return .None
}

// Keys

secret_key_verify :: proc(ctx: ^Context, seckey: Secret_Key) -> bool {
	if !context_valid(ctx) {
		return false
	}
	key := seckey
	defer secret_key_zero(&key)
	return onaz_secp256k1_seckey_verify(ctx.handle, raw_data(key[:])) == 1
}

@(require_results)
secret_key_generate :: proc(ctx: ^Context) -> (Secret_Key, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	key: Secret_Key
	for _ in 0 ..< GENERATE_ATTEMPTS {
		crypto.rand_bytes(key[:])
		if secret_key_verify(ctx, key) {
			return key, .None
		}
	}
	secret_key_zero(&key)
	return {}, .Random_Failed
}

secret_key_zero :: proc(seckey: ^Secret_Key) {
	if seckey == nil {
		return
	}
	crypto.zero_explicit(seckey, size_of(seckey^))
}

@(require_results)
public_key_create_compressed :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_Compressed, Error) {
	bytes, err := pubkey_create_bytes(ctx, seckey, true)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Compressed
	copy(out[:], bytes[:33])
	return out, .None
}

@(require_results)
public_key_create_uncompressed :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_Uncompressed, Error) {
	bytes, err := pubkey_create_bytes(ctx, seckey, false)
	if err != .None {
		return {}, err
	}
	out: Public_Key_Uncompressed
	copy(out[:], bytes[:])
	return out, .None
}

@(require_results)
public_key_create_xy :: proc(ctx: ^Context, seckey: Secret_Key) -> (Public_Key_XY, Error) {
	bytes, err := pubkey_create_bytes(ctx, seckey, false)
	if err != .None {
		return {}, err
	}
	out: Public_Key_XY
	copy(out[:], bytes[1:65])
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
	out: Public_Key_Compressed
	if onaz_secp256k1_pubkey_convert(ctx.handle, raw_data(pub), c.size_t(len(pub)), raw_data(out[:]), 1) != 1 {
		return {}, .Invalid_Public_Key
	}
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
	out: Public_Key_Uncompressed
	if onaz_secp256k1_pubkey_convert(ctx.handle, raw_data(pub), c.size_t(len(pub)), raw_data(out[:]), 0) != 1 {
		return {}, .Invalid_Public_Key
	}
	return out, .None
}

public_key_verify :: proc(ctx: ^Context, pub: []u8) -> bool {
	if !context_valid(ctx) {
		return false
	}
	if len(pub) != 33 && len(pub) != 65 {
		return false
	}
	return onaz_secp256k1_pubkey_verify(ctx.handle, raw_data(pub), c.size_t(len(pub))) == 1
}

// BIP-32 tweaks

@(require_results)
secret_key_tweak_add :: proc(ctx: ^Context, seckey: Secret_Key, tweak: [32]u8) -> (Secret_Key, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !secret_key_verify(ctx, seckey) {
		return {}, .Invalid_Secret_Key
	}
	key := seckey
	tw := tweak
	defer crypto.zero_explicit(&tw, size_of(tw))
	out: Secret_Key
	rc := onaz_secp256k1_seckey_tweak_add(ctx.handle, raw_data(key[:]), raw_data(tw[:]), raw_data(out[:]))
	secret_key_zero(&key)
	if rc != 1 {
		return {}, .Invalid_Tweak
	}
	return out, .None
}

@(require_results)
public_key_tweak_add :: proc(ctx: ^Context, pub: Public_Key_Compressed, tweak: [32]u8) -> (Public_Key_Compressed, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	pub_bytes := pub
	if !public_key_verify(ctx, pub_bytes[:]) {
		return {}, .Invalid_Public_Key
	}
	input := pub
	tw := tweak
	defer crypto.zero_explicit(&tw, size_of(tw))
	out: Public_Key_Compressed
	rc := onaz_secp256k1_pubkey_tweak_add(ctx.handle, raw_data(input[:]), raw_data(tw[:]), raw_data(out[:]))
	if rc != 1 {
		return {}, .Invalid_Tweak
	}
	return out, .None
}

// ECDSA and Ethereum recovery

@(require_results)
sign :: proc(ctx: ^Context, msg_hash: [32]u8, seckey: Secret_Key) -> (Signature, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !secret_key_verify(ctx, seckey) {
		return {}, .Invalid_Secret_Key
	}
	key := seckey
	defer secret_key_zero(&key)
	hash := msg_hash
	out: Signature
	if onaz_secp256k1_sign(ctx.handle, raw_data(hash[:]), raw_data(key[:]), raw_data(out[:])) != 1 {
		return {}, .Sign_Failed
	}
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
	s := sig
	return onaz_secp256k1_verify(ctx.handle, raw_data(hash[:]), raw_data(s[:]), raw_data(pub), c.size_t(len(pub))) == 1
}

@(require_results)
sign_recoverable :: proc(ctx: ^Context, msg_hash: [32]u8, seckey: Secret_Key) -> (Recoverable_Signature, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !secret_key_verify(ctx, seckey) {
		return {}, .Invalid_Secret_Key
	}
	key := seckey
	defer secret_key_zero(&key)
	hash := msg_hash
	out: Signature
	recid: c.int = 0
	if onaz_secp256k1_sign_recoverable(ctx.handle, raw_data(hash[:]), raw_data(key[:]), raw_data(out[:]), &recid) != 1 {
		return {}, .Sign_Failed
	}
	if recid < 0 || recid > 3 {
		return {}, .Sign_Failed
	}
	rs: Recoverable_Signature
	copy(rs.r[:], out[:32])
	copy(rs.s[:], out[32:64])
	rs.recovery_id = u8(recid)
	return rs, .None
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

// ECDH

@(require_results)
ecdh :: proc(ctx: ^Context, pub: []u8, seckey: Secret_Key) -> ([32]u8, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !secret_key_verify(ctx, seckey) {
		return {}, .Invalid_Secret_Key
	}
	if !public_key_verify(ctx, pub) {
		return {}, .Invalid_Public_Key
	}
	key := seckey
	defer secret_key_zero(&key)
	out: [32]u8
	if onaz_secp256k1_ecdh(ctx.handle, raw_data(pub), c.size_t(len(pub)), raw_data(key[:]), raw_data(out[:])) != 1 {
		return {}, .Ecdh_Failed
	}
	return out, .None
}

@(private)
context_valid :: proc(ctx: ^Context) -> bool {
	return ctx != nil && ctx.handle != nil
}

@(private)
pubkey_create_bytes :: proc(ctx: ^Context, seckey: Secret_Key, compressed: bool) -> ([65]u8, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if !secret_key_verify(ctx, seckey) {
		return {}, .Invalid_Secret_Key
	}
	key := seckey
	defer secret_key_zero(&key)
	out: [65]u8
	flag: c.int = 1 if compressed else 0
	if onaz_secp256k1_pubkey_create(ctx.handle, raw_data(key[:]), raw_data(out[:]), flag) != 1 {
		return {}, .Invalid_Secret_Key
	}
	return out, .None
}

@(private)
recover_bytes :: proc(ctx: ^Context, msg_hash: [32]u8, sig: Recoverable_Signature, compressed: bool, allow_high_s: bool) -> ([65]u8, Error) {
	if !context_valid(ctx) {
		return {}, .Context_Invalid
	}
	if sig.recovery_id > 3 {
		return {}, .Invalid_Recovery_Id
	}
	if !allow_high_s && is_high_s(sig.s) {
		return {}, .High_S
	}
	compact: Signature
	r_part := sig.r
	s_part := sig.s
	copy(compact[:32], r_part[:])
	copy(compact[32:64], s_part[:])
	hash := msg_hash
	out: [65]u8
	flag: c.int = 1 if compressed else 0
	if onaz_secp256k1_recover(ctx.handle, raw_data(hash[:]), raw_data(compact[:]), c.int(sig.recovery_id), raw_data(out[:]), flag) != 1 {
		return {}, .Recover_Failed
	}
	return out, .None
}
