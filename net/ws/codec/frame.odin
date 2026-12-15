package ws_codec

// RFC 6455 frame codec: header parse/write, whole-frame encode and the
// masking primitive. Encoding is caller-buffer based (no allocation).
// Moved and extended from onaz:net/ws/frame.odin: RSV1 is reported by
// the low-level decoder and policed by the Codec, so compressed frames
// decode here and are accepted or rejected by permessage-deflate state.

import "base:intrinsics"
import "core:crypto"
import "core:simd"

opcode_is_control :: proc "contextless" (opcode: Opcode) -> bool {
	switch opcode {
	case .Close, .Ping, .Pong:
		return true
	case .Continuation, .Text, .Binary:
		return false
	}
	return false
}

opcode_is_valid :: proc "contextless" (opcode: Opcode) -> bool {
	switch opcode {
	case .Continuation, .Text, .Binary, .Close, .Ping, .Pong:
		return true
	}
	return false
}

// mask_apply XORs data in place with the 4-byte WebSocket mask key starting
// at byte offset (so a payload split across writes/fragments keeps the
// key phase). The hot path processes 32 bytes per iteration with two
// 16-byte SIMD lanes, then 16-byte lanes, an 8-byte word tail and a
// scalar tail. Loads/stores are unaligned, so any data alignment and any
// offset are correct; on targets without hardware SIMD the compiler
// emulates the lanes, keeping semantics identical.
mask_apply :: #force_inline proc(data: []u8, key: [4]u8, offset: int = 0) {
	if len(data) == 0 {
		return
	}
	start := offset % 4
	if start < 0 {
		start += 4
	}
	// Rotate the key into the starting phase, then replicate it with
	// word-wide values. A u32 transmuted from the 4 bytes and duplicated
	// into a u64/u128 keeps the same memory byte order on both little-
	// and big-endian targets, so XORing whole words needs no alignment
	// or endianness fixups.
	rotated: [4]u8
	switch start {
	case 0:
		rotated = key
	case 1:
		rotated = {key[1], key[2], key[3], key[0]}
	case 2:
		rotated = {key[2], key[3], key[0], key[1]}
	case 3:
		rotated = {key[3], key[0], key[1], key[2]}
	}
	key32 := transmute(u32)rotated
	mask_word := u64(key32) | (u64(key32) << 32)
	mask_pair := [2]u64{mask_word, mask_word}
	mask_vec := transmute(simd.u8x16)mask_pair
	i := 0
	// Bounds: i + 32 <= len(data) (resp. 16), so every lane load/store
	// stays inside the caller-owned slice at any alignment.
	for i + 32 <= len(data) {
		plo := (^simd.u8x16)(&data[i])
		phi := (^simd.u8x16)(&data[i + 16])
		intrinsics.unaligned_store(plo, simd.bit_xor(intrinsics.unaligned_load(plo), mask_vec))
		intrinsics.unaligned_store(phi, simd.bit_xor(intrinsics.unaligned_load(phi), mask_vec))
		i += 32
	}
	for i + 16 <= len(data) {
		ptr := (^simd.u8x16)(&data[i])
		intrinsics.unaligned_store(ptr, simd.bit_xor(intrinsics.unaligned_load(ptr), mask_vec))
		i += 16
	}
	for i + 8 <= len(data) {
		ptr := (^u64)(&data[i])
		word := intrinsics.unaligned_load(ptr)
		word ~= mask_word
		intrinsics.unaligned_store(ptr, word)
		i += 8
	}
	if i + 4 <= len(data) {
		ptr := (^u32)(&data[i])
		word := intrinsics.unaligned_load(ptr) ~ key32
		intrinsics.unaligned_store(ptr, word)
		i += 4
	}
	// i stays a multiple of 4 through the word loops; map it back to
	// the rotated key phase for the final 1..3 bytes.
	for i < len(data) {
		data[i] ~= rotated[i & 3]
		i += 1
	}
}

// generate_mask_key returns a fresh unpredictable client mask key from
// core:crypto. Any 4 bytes are a valid key, including all zeros; masking
// is controlled by the explicit masked flags on the encode procs.
generate_mask_key :: proc() -> [4]u8 {
	key: [4]u8
	crypto.rand_bytes(key[:])
	return key
}

// frame_header_decode parses one frame header from src. consumed is the
// header length in bytes (2, 4, 10, plus 4 when masked); payload bytes
// start at src[consumed:]. RSV2/RSV3, unknown opcodes, non-canonical
// length forms, a 64-bit length with its high bit set, fragmented control
// frames and control payloads over 125 bytes are Protocol errors. RSV1
// is reported in the header, not rejected here. A short buffer returns
// Need_More without consuming anything.
@(require_results)
frame_header_decode :: #force_inline proc(src: []u8) -> (hdr: Frame_Header, consumed: int, err: Error) {
	if len(src) < 2 {
		return {}, 0, .Need_More
	}
	b0 := src[0]
	b1 := src[1]
	hdr.fin = (b0 & 0x80) != 0
	hdr.rsv1 = (b0 & 0x40) != 0
	hdr.rsv2 = (b0 & 0x20) != 0
	hdr.rsv3 = (b0 & 0x10) != 0
	if hdr.rsv2 || hdr.rsv3 {
		return {}, 0, .Protocol
	}
	raw_opcode := b0 & 0x0f
	opcode: Opcode
	switch raw_opcode {
	case 0x0:
		opcode = .Continuation
	case 0x1:
		opcode = .Text
	case 0x2:
		opcode = .Binary
	case 0x8:
		opcode = .Close
	case 0x9:
		opcode = .Ping
	case 0xa:
		opcode = .Pong
	case:
		return {}, 0, .Protocol
	}
	hdr.opcode = opcode
	hdr.masked = (b1 & 0x80) != 0
	len7 := b1 & 0x7f
	need := 2
	payload_len: u64
	switch {
	case len7 <= 125:
		payload_len = u64(len7)
	case len7 == 126:
		if len(src) < 4 {
			return {}, 0, .Need_More
		}
		payload_len = (u64(src[2]) << 8) | u64(src[3])
		if payload_len < 126 {
			return {}, 0, .Protocol
		}
		need = 4
	case len7 == 127:
		if len(src) < 10 {
			return {}, 0, .Need_More
		}
		value: u64
		for i in 2 ..< 10 {
			value = (value << 8) | u64(src[i])
		}
		if (value & 0x8000000000000000) != 0 {
			return {}, 0, .Protocol
		}
		if value < 65536 {
			return {}, 0, .Protocol
		}
		payload_len = value
		need = 10
	}
	hdr.payload_len = payload_len
	if opcode_is_control(hdr.opcode) {
		if !hdr.fin || payload_len > MAX_CONTROL_PAYLOAD {
			return {}, 0, .Protocol
		}
		if hdr.rsv1 {
			return {}, 0, .Protocol
		}
	}
	if payload_len > u64(max(int)) {
		return {}, 0, .Too_Large
	}
	if hdr.masked {
		if len(src) < need + 4 {
			return {}, 0, .Need_More
		}
		for i in 0 ..< 4 {
			hdr.mask_key[i] = src[need + i]
		}
		need += 4
	}
	return hdr, need, .None
}

// header_len_of returns the frame header size for payload_len and the
// masked flag (2, 4 or 10 bytes, plus 4 when masked).
header_len_of :: proc "contextless" (payload_len: int, masked: bool) -> int {
	n := 2
	if payload_len > 125 {
		n = payload_len <= 0xffff ? 4 : 10
	}
	if masked {
		n += 4
	}
	return n
}

// encode_message_header writes only the RFC 6455 frame header and returns
// its length, for writev-style sending where header and payload are
// written separately. rsv1 marks the first fragment of a compressed
// message and is only valid on Text/Binary. Control frames must be
// unfragmented and at most 125 bytes.
@(require_results)
encode_message_header :: proc(
	dst: []u8,
	opcode: Opcode,
	payload_len: int,
	fin: bool,
	rsv1: bool,
	mask_key: [4]u8,
	masked: bool,
) -> (n: int, err: Error) {
	if !opcode_is_valid(opcode) {
		return 0, .Protocol
	}
	if payload_len < 0 {
		return 0, .Invalid_Argument
	}
	if rsv1 && opcode != .Text && opcode != .Binary {
		return 0, .Protocol
	}
	if opcode_is_control(opcode) {
		if !fin || payload_len > MAX_CONTROL_PAYLOAD || rsv1 {
			return 0, .Protocol
		}
	}
	header_len := header_len_of(payload_len, masked)
	if len(dst) < header_len {
		return 0, .Buffer_Too_Small
	}
	b0 := u8(opcode)
	if fin {
		b0 |= 0x80
	}
	if rsv1 {
		b0 |= 0x40
	}
	dst[0] = b0
	b1: u8
	switch {
	case payload_len <= 125:
		b1 = u8(payload_len)
	case payload_len <= 0xffff:
		b1 = 126
		dst[2] = u8(payload_len >> 8)
		dst[3] = u8(payload_len)
	case:
		b1 = 127
		v := u64(payload_len)
		for i in 0 ..< 8 {
			dst[2 + i] = u8(v >> uint(56 - 8 * i))
		}
	}
	if masked {
		b1 |= 0x80
	}
	dst[1] = b1
	if masked {
		pos := header_len - 4
		for i in 0 ..< 4 {
			dst[pos + i] = mask_key[i]
		}
	}
	return header_len, .None
}

// encode_frame_header is the historical name for encode_message_header.
encode_frame_header :: encode_message_header

// encode_frame_ex writes one complete frame into dst and returns its
// byte length. masked frames XOR the payload with mask_key; the key
// must be unpredictable for real client traffic (generate_mask_key).
@(require_results)
encode_frame_ex :: proc(
	dst: []u8,
	opcode: Opcode,
	payload: []u8,
	fin: bool,
	rsv1: bool,
	mask_key: [4]u8,
	masked: bool,
) -> (n: int, err: Error) {
	if !opcode_is_valid(opcode) {
		return 0, .Protocol
	}
	if opcode_is_control(opcode) && (!fin || len(payload) > MAX_CONTROL_PAYLOAD) {
		return 0, .Protocol
	}
	payload_len := len(payload)
	header_len := header_len_of(payload_len, masked)
	if payload_len > max(int) - header_len {
		return 0, .Too_Large
	}
	total := header_len + payload_len
	if len(dst) < total {
		return 0, .Buffer_Too_Small
	}
	written, herr := encode_message_header(dst, opcode, payload_len, fin, rsv1, mask_key, masked)
	if herr != .None {
		return 0, herr
	}
	if payload_len > 0 {
		copy(dst[written:total], payload)
		if masked {
			mask_apply(dst[written:total], mask_key, 0)
		}
	}
	return total, .None
}

// encode_frame writes one complete unfragmented, uncompressed frame.
// masked selects masking explicitly; mask_key is used only when masked
// is true and may be any 4 bytes including all zeros (a masked frame
// with a zero key carries the payload unchanged, with the mask bit set).
// Use encode_frame_ex for RSV1 (compressed) frames.
@(require_results)
encode_frame :: proc(
	dst: []u8,
	opcode: Opcode,
	payload: []u8,
	fin: bool,
	masked: bool,
	mask_key: [4]u8,
) -> (n: int, err: Error) {
	return encode_frame_ex(dst, opcode, payload, fin, false, mask_key, masked)
}

// encode_close_payload writes a Close frame payload (status code plus
// UTF-8 reason) into dst. code 0 with an empty reason writes nothing
// (the empty Close payload); code 0 with a reason is rejected.
@(require_results)
encode_close_payload :: proc(dst: []u8, code: u16, reason: []u8) -> (n: int, err: Error) {
	if code == 0 {
		if len(reason) != 0 {
			return 0, .Protocol
		}
		return 0, .None
	}
	if !close_code_valid(code) {
		return 0, .Protocol
	}
	if !utf8_validate(reason) {
		return 0, .UTF8
	}
	total := 2 + len(reason)
	if total > MAX_CONTROL_PAYLOAD {
		return 0, .Too_Large
	}
	if len(dst) < total {
		return 0, .Buffer_Too_Small
	}
	dst[0] = u8(code >> 8)
	dst[1] = u8(code)
	copy(dst[2:total], reason)
	return total, .None
}

// encode_close writes one complete Close frame. masked/mask_key follow
// encode_frame: masking is explicit and any key is valid when masked.
// reason must be valid UTF-8 and the payload at most 125 bytes.
@(require_results)
encode_close :: proc(
	dst: []u8,
	code: u16,
	reason: []u8,
	masked: bool = false,
	mask_key: [4]u8 = {},
) -> (n: int, err: Error) {
	payload: [MAX_CONTROL_PAYLOAD]u8
	pn, perr := encode_close_payload(payload[:], code, reason)
	if perr != .None {
		return 0, perr
	}
	return encode_frame_ex(dst, .Close, payload[:pn], true, false, mask_key, masked)
}
