// Base58Check: payload plus a 4-byte double-SHA256 checksum, encoded in
// Base58. Used for Bitcoin-style addresses and BIP-32 extended keys.
package base58

import "core:crypto/sha2"
import "core:mem"

// double_sha256 writes SHA256(SHA256(data)) into out.
@(private = "package")
double_sha256 :: proc(data: []u8, out: ^[32]u8) {
	inner: [32]u8
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, data)
	sha2.final(&ctx, inner[:])
	sha2.init_256(&ctx)
	sha2.update(&ctx, inner[:])
	sha2.final(&ctx, out[:])
	mem.zero(raw_data(&inner), size_of(inner))
}

// checksum4 returns the first 4 bytes of the double-SHA256 of data.
@(private = "package", require_results)
checksum4 :: proc(data: []u8) -> [4]u8 {
	full: [32]u8
	double_sha256(data, &full)
	out: [4]u8
	copy(out[:], full[:4])
	return out
}

// check_encode_into writes the Base58Check encoding of payload into dst
// and returns the number of characters written. The combined
// payload-plus-checksum buffer lives in context.temp_allocator and is
// wiped before returning.
@(require_results)
check_encode_into :: proc(dst: []u8, payload: []u8) -> (n: int, err: Error) {
	combined := make([]u8, len(payload) + 4, context.temp_allocator)
	if len(payload) > 0 && len(combined) == 0 {
		return 0, .Alloc_Failed
	}
	defer mem.zero(raw_data(combined), len(combined))
	copy(combined, payload)
	sum := checksum4(payload)
	copy(combined[len(payload):], sum[:])
	return encode_into(dst, combined)
}

// check_encode returns the Base58Check encoding of payload as a newly
// allocated string owned by the caller (free with delete). It returns ""
// on allocation failure.
@(require_results)
check_encode :: proc(payload: []u8, allocator := context.allocator) -> string {
	buf := make([]u8, encoded_len_max(len(payload) + 4), allocator)
	if len(buf) == 0 {
		return ""
	}
	n, err := check_encode_into(buf, payload)
	if err != .None {
		delete(buf, allocator)
		return ""
	}
	return string(buf[:n])
}

// check_decode_into decodes and verifies s, writing the payload (without
// its 4-byte checksum) into dst and returning the payload length.
// Errors: .Invalid_Character for bad characters, .Invalid_Length when the
// decoded form is shorter than the checksum, .Invalid_Checksum when the
// checksum does not match, .Buffer_Too_Small when dst cannot hold the
// payload. The full decoded form is held in a wiped temp buffer.
@(require_results)
check_decode_into :: proc(dst: []u8, s: string) -> (n: int, err: Error) {
	decoded := make([]u8, decoded_len_max(len(s)), context.temp_allocator)
	if len(s) > 0 && len(decoded) == 0 {
		return 0, .Alloc_Failed
	}
	defer mem.zero(raw_data(decoded), len(decoded))
	total, derr := decode_into(decoded, s)
	if derr != .None {
		return 0, derr
	}
	if total < 4 {
		return 0, .Invalid_Length
	}
	payload_len := total - 4
	want := checksum4(decoded[:payload_len])
	diff: u8 = 0
	for i in 0 ..< 4 {
		diff |= decoded[payload_len + i] ~ want[i]
	}
	if diff != 0 {
		return 0, .Invalid_Checksum
	}
	if len(dst) < payload_len {
		return 0, .Buffer_Too_Small
	}
	copy(dst, decoded[:payload_len])
	return payload_len, .None
}

// check_decode is the allocating form of check_decode_into. The returned
// slice is owned by the caller (free with delete).
@(require_results)
check_decode :: proc(s: string, allocator := context.allocator) -> ([]u8, Error) {
	buf := make([]u8, decoded_len_max(len(s)), allocator)
	if len(s) > 0 && len(buf) == 0 {
		return nil, .Alloc_Failed
	}
	n, err := check_decode_into(buf, s)
	if err != .None {
		delete(buf, allocator)
		return nil, err
	}
	return buf[:n], .None
}
