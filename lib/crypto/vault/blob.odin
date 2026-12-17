package vault

import "core:crypto"
import "core:crypto/argon2id"
import "core:crypto/chacha20poly1305"
import "core:encoding/endian"
import "core:mem"

// Params contains Argon2id costs in KiB, passes and lanes, and the salt.
Params :: struct {
	memory_kib: u32,
	passes: u32,
	parallelism: u32,
	salt: [16]u8,
}

BLOB_HEADER_SIZE :: 58
BLOB_TAG_SIZE :: 16
MAX_ARGON_MEMORY_KIB :: 256 * 1024
MAX_ARGON_PASSES :: 10
MAX_ARGON_PARALLELISM :: 16

// Header describes the authenticated version 1 binary header.
Header :: struct {
	params: Params,
	nonce: [24]u8,
}

@(private, require_results)
valid_params :: proc(p: Params) -> bool {
	return p.parallelism > 0 && p.parallelism <= MAX_ARGON_PARALLELISM &&
		p.passes > 0 && p.passes <= MAX_ARGON_PASSES &&
		p.memory_kib >= 8 * p.parallelism && p.memory_kib <= MAX_ARGON_MEMORY_KIB
}

// header_encode writes the canonical version 1 header into out.
@(require_results)
header_encode :: proc(header: Header, out: []u8) -> Error {
	if len(out) != BLOB_HEADER_SIZE || !valid_params(header.params) {
		return .Invalid_Params
	}
	copy(out[:4], "ONZV")
	out[4] = 1
	endian.unchecked_put_u32le(out[5:9], header.params.memory_kib)
	endian.unchecked_put_u32le(out[9:13], header.params.passes)
	endian.unchecked_put_u32le(out[13:17], header.params.parallelism)
	salt := header.params.salt
	copy(out[17:33], salt[:])
	out[33] = 1
	nonce := header.nonce
	copy(out[34:58], nonce[:])
	return .None
}

// header_parse validates and reads the authenticated header without deriving a key.
@(require_results)
header_parse :: proc(blob: []u8) -> (Header, Error) {
	h: Header
	if len(blob) < BLOB_HEADER_SIZE + BLOB_TAG_SIZE || string(blob[:4]) != "ONZV" {
		return h, .Invalid_Format
	}
	if blob[4] != 1 {
		return h, .Unsupported_Version
	}
	if blob[33] != 1 {
		return h, .Unsupported_Cipher
	}
	h.params.memory_kib = endian.unchecked_get_u32le(blob[5:9])
	h.params.passes = endian.unchecked_get_u32le(blob[9:13])
	h.params.parallelism = endian.unchecked_get_u32le(blob[13:17])
	copy(h.params.salt[:], blob[17:33])
	copy(h.nonce[:], blob[34:58])
	if !valid_params(h.params) {
		return Header{}, .Invalid_Params
	}
	return h, .None
}

// derive_key derives a key; the caller must explicitly wipe the returned key.
@(require_results)
derive_key :: proc(password: string, params: Params, allocator := context.allocator) -> (key: [32]u8, err: Error) {
	if !valid_params(params) || u64(len(password)) > argon2id.MAX_INPUT_SIZE {
		return {}, .Invalid_Params
	}
	p := argon2id.Parameters{params.memory_kib, params.passes, params.parallelism}
	salt := params.salt
	alloc_err := argon2id.derive(&p, transmute([]u8)password, salt[:], key[:], allocator = allocator)
	if alloc_err != nil {
		mem.zero_explicit(&key, size_of(key))
		return {}, .Out_Of_Memory
	}
	return key, .None
}

// seal encrypts a secret with fresh salt and nonce. The caller owns the blob.
@(require_results)
seal :: proc(secret: []u8, password: string, params: Params, allocator := context.allocator) -> ([]u8, Error) {
	if !valid_params(params) || u64(len(secret)) > 64 * u64(0xffffffff) || len(secret) > max(int) - BLOB_HEADER_SIZE - BLOB_TAG_SIZE {
		return nil, .Invalid_Params
	}
	when !crypto.HAS_RAND_BYTES {
		return nil, .Random_Failed
	}
	h := Header{params = params}
	crypto.rand_bytes(h.params.salt[:])
	crypto.rand_bytes(h.nonce[:])
	key, err := derive_key(password, h.params, allocator)
	defer mem.zero_explicit(&key, size_of(key))
	if err != .None {
		return nil, err
	}
	blob, alloc_err := mem.alloc_bytes(BLOB_HEADER_SIZE + len(secret) + BLOB_TAG_SIZE, allocator = allocator)
	if alloc_err != nil {
		return nil, .Out_Of_Memory
	}
	header_err := header_encode(h, blob[:BLOB_HEADER_SIZE])
	if header_err != .None {
		delete(blob, allocator)
		return nil, header_err
	}
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	defer chacha20poly1305.reset(&ctx)
	chacha20poly1305.seal(&ctx, blob[BLOB_HEADER_SIZE:][:len(secret)], blob[BLOB_HEADER_SIZE + len(secret):], h.nonce[:], blob[:BLOB_HEADER_SIZE], secret)
	return blob, .None
}

// open authenticates and decrypts a blob. The caller owns and must wipe the result.
@(require_results)
open :: proc(blob: []u8, password: string, allocator := context.allocator) -> ([]u8, Error) {
	h, err := header_parse(blob)
	if err != .None {
		return nil, err
	}
	text_len := len(blob) - BLOB_HEADER_SIZE - BLOB_TAG_SIZE
	if u64(text_len) > 64 * u64(0xffffffff) {
		return nil, .Invalid_Format
	}
	key, key_err := derive_key(password, h.params, allocator)
	defer mem.zero_explicit(&key, size_of(key))
	if key_err != .None {
		return nil, key_err
	}
	plaintext, alloc_err := mem.alloc_bytes(text_len, allocator = allocator)
	if alloc_err != nil {
		return nil, .Out_Of_Memory
	}
	ctx: chacha20poly1305.Context
	chacha20poly1305.init_xchacha(&ctx, key[:])
	defer chacha20poly1305.reset(&ctx)
	if !chacha20poly1305.open(&ctx, plaintext, h.nonce[:], blob[:BLOB_HEADER_SIZE], blob[BLOB_HEADER_SIZE:][:text_len], blob[BLOB_HEADER_SIZE + text_len:]) {
		mem.zero_explicit(raw_data(plaintext), len(plaintext))
		delete(plaintext, allocator)
		return nil, .Invalid_Mac
	}
	return plaintext, .None
}
