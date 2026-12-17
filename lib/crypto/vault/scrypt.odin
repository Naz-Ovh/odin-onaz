package vault

import "core:crypto/pbkdf2"
import "core:encoding/endian"
import "core:math/bits"
import "core:mem"

// Error identifies failures without exposing secret material.
Error :: enum {
	None,
	Invalid_Json,
	Unsupported_Kdf,
	Unsupported_Cipher,
	Invalid_Params,
	Invalid_Mac,
	Invalid_Format,
	Unsupported_Version,
	Io_Error,
	Random_Failed,
	Out_Of_Memory,
}

// SCRYPT_MAX_MEMORY bounds the ROMix table
// Working buffers are additional.
SCRYPT_MAX_MEMORY :: 256 * 1024 * 1024

// pbkdf2_sha256 derives bytes with PBKDF2-HMAC-SHA256.
@(require_results)
pbkdf2_sha256 :: proc(password, salt: []u8, iterations: u32, out: []u8) -> Error {
	if iterations == 0 || u64(len(out)) > u64(max(u32)) * 32 {
		return .Invalid_Params
	}
	pbkdf2.derive(.SHA256, password, salt, iterations, out)
	return .None
}

// scrypt computes RFC 7914 scrypt. The caller owns and must wipe out.
@(require_results)
scrypt :: proc(password, salt: []u8, n, r, p: u32, out: []u8, allocator := context.allocator) -> Error {
	if n <= 1 || (n & (n - 1)) != 0 || r == 0 || p == 0 || u64(r) * u64(p) >= (1 << 30) {
		return .Invalid_Params
	}
	// Bound CPU work as well as allocation for untrusted keystores.
	if u64(n) * u64(r) * u64(p) > (1 << 26) {
		return .Invalid_Params
	}
	block_size := u64(r) * 128
	if block_size > SCRYPT_MAX_MEMORY / u64(n) || block_size * u64(p) > SCRYPT_MAX_MEMORY {
		return .Invalid_Params
	}
	if u64(len(out)) > u64(max(u32)) * 32 {
		return .Invalid_Params
	}
	b, err := mem.alloc_bytes(int(block_size * u64(p)), allocator = allocator)
	if err != nil {
		return .Out_Of_Memory
	}
	defer delete(b, allocator)
	defer mem.zero_explicit(raw_data(b), len(b))
	v, err_v := mem.alloc_bytes_non_zeroed(int(block_size * u64(n)), allocator = allocator)
	if err_v != nil {
		return .Out_Of_Memory
	}
	defer delete(v, allocator)
	defer mem.zero_explicit(raw_data(v), len(v))
	y, err_y := mem.alloc_bytes(int(block_size), allocator = allocator)
	if err_y != nil {
		return .Out_Of_Memory
	}
	defer delete(y, allocator)
	defer mem.zero_explicit(raw_data(y), len(y))
	pbkdf2.derive(.SHA256, password, salt, 1, b)
	for i in 0 ..< int(p) {
		romix(b[i * int(block_size):][:int(block_size)], v, y, n, r)
	}
	pbkdf2.derive(.SHA256, password, b, 1, out)
	return .None
}

@(private)
romix :: proc(x, v, y: []u8, n, r: u32) {
	block_size := len(x)
	for i in 0 ..< int(n) {
		copy(v[i * block_size:][:block_size], x)
		block_mix(x, y, r)
	}
	for _ in 0 ..< n {
		j := endian.unchecked_get_u64le(x[block_size - 64:]) & u64(n - 1)
		row := v[int(j) * block_size:][:block_size]
		for k in 0 ..< block_size {
			x[k] ~= row[k]
		}
		block_mix(x, y, r)
	}
}

@(private)
block_mix :: proc(b, y: []u8, r: u32) {
	x: [64]u8
	defer mem.zero_explicit(&x, size_of(x))
	copy(x[:], b[len(b) - 64:])
	for i in 0 ..< int(2 * r) {
		for j in 0 ..< 64 {
			x[j] ~= b[i * 64 + j]
		}
		salsa8(&x)
		copy(y[i * 64:][:64], x[:])
	}
	for i in 0 ..< int(r) {
		copy(b[i * 64:][:64], y[2 * i * 64:][:64])
		copy(b[(i + int(r)) * 64:][:64], y[(2 * i + 1) * 64:][:64])
	}
}

@(private)
salsa8 :: proc(block: ^[64]u8) {
	x, original: [16]u32
	defer mem.zero_explicit(&x, size_of(x))
	defer mem.zero_explicit(&original, size_of(original))
	for i in 0 ..< 16 {
		x[i] = endian.unchecked_get_u32le(block[i * 4:][:4])
	}
	original = x
	for _ in 0 ..< 4 {
		x[4] ~= bits.rotate_left32(x[0] + x[12], 7)
		x[8] ~= bits.rotate_left32(x[4] + x[0], 9)
		x[12] ~= bits.rotate_left32(x[8] + x[4], 13)
		x[0] ~= bits.rotate_left32(x[12] + x[8], 18)
		x[9] ~= bits.rotate_left32(x[5] + x[1], 7)
		x[13] ~= bits.rotate_left32(x[9] + x[5], 9)
		x[1] ~= bits.rotate_left32(x[13] + x[9], 13)
		x[5] ~= bits.rotate_left32(x[1] + x[13], 18)
		x[14] ~= bits.rotate_left32(x[10] + x[6], 7)
		x[2] ~= bits.rotate_left32(x[14] + x[10], 9)
		x[6] ~= bits.rotate_left32(x[2] + x[14], 13)
		x[10] ~= bits.rotate_left32(x[6] + x[2], 18)
		x[3] ~= bits.rotate_left32(x[15] + x[11], 7)
		x[7] ~= bits.rotate_left32(x[3] + x[15], 9)
		x[11] ~= bits.rotate_left32(x[7] + x[3], 13)
		x[15] ~= bits.rotate_left32(x[11] + x[7], 18)
		x[1] ~= bits.rotate_left32(x[0] + x[3], 7)
		x[2] ~= bits.rotate_left32(x[1] + x[0], 9)
		x[3] ~= bits.rotate_left32(x[2] + x[1], 13)
		x[0] ~= bits.rotate_left32(x[3] + x[2], 18)
		x[6] ~= bits.rotate_left32(x[5] + x[4], 7)
		x[7] ~= bits.rotate_left32(x[6] + x[5], 9)
		x[4] ~= bits.rotate_left32(x[7] + x[6], 13)
		x[5] ~= bits.rotate_left32(x[4] + x[7], 18)
		x[11] ~= bits.rotate_left32(x[10] + x[9], 7)
		x[8] ~= bits.rotate_left32(x[11] + x[10], 9)
		x[9] ~= bits.rotate_left32(x[8] + x[11], 13)
		x[10] ~= bits.rotate_left32(x[9] + x[8], 18)
		x[12] ~= bits.rotate_left32(x[15] + x[14], 7)
		x[13] ~= bits.rotate_left32(x[12] + x[15], 9)
		x[14] ~= bits.rotate_left32(x[13] + x[12], 13)
		x[15] ~= bits.rotate_left32(x[14] + x[13], 18)
	}
	for i in 0 ..< 16 {
		endian.unchecked_put_u32le(block[i * 4:][:4], x[i] + original[i])
	}
}
