package ws

// RFC 6455 §5 frame codec and the client masking primitive.
// Encoding is caller-buffer based (no allocation); decoding is zero-copy
// and validates reserved bits, opcodes, canonical lengths and control
// frame rules. Masked server frames are rejected by the connection layer,
// not here, so the low-level codec can also encode/decode test vectors.

import "base:intrinsics"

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
// key phase). It processes eight bytes at a time on the hot path, then
// finishes the tail byte by byte.
mask_apply :: proc(data: []u8, key: [4]u8, offset: int = 0) {
	if len(data) == 0 {
		return
	}
	start := offset % 4
	if start < 0 {
		start += 4
	}
	// Build the 8-byte repeating mask in memory order and transmute it to
	// a native u64; this is endian-independent and alignment-free.
	mask_bytes: [8]u8
	for j in 0 ..< 8 {
		mask_bytes[j] = key[(start + j) & 3]
	}
	mask_word := transmute(u64)mask_bytes
	i := 0
	// Bounds: i + 8 <= len(data), so every 8-byte load/store stays inside
	// the caller-owned slice. unaligned_load/store allow any alignment.
	for i + 8 <= len(data) {
		ptr := (^u64)(&data[i])
		word := intrinsics.unaligned_load(ptr)
		word ~= mask_word
		intrinsics.unaligned_store(ptr, word)
		i += 8
	}
	for i < len(data) {
		data[i] ~= key[(start + i) & 3]
		i += 1
	}
}

// frame_header_decode parses one frame header from src. consumed is the
// header length in bytes (2, 4, 10, plus 4 when masked); payload bytes
// start at src[consumed:]. Reserved bits, unknown opcodes, non-canonical
// length forms, a 64-bit length with its high bit set, fragmented control
// frames and control payloads over 125 bytes are Protocol errors. A short
// buffer returns Need_More without consuming anything.
@(require_results)
frame_header_decode :: proc(src: []u8) -> (hdr: Frame_Header, consumed: int, err: Error) {
	if len(src) < 2 {
		return {}, 0, .Need_More
	}
	b0 := src[0]
	b1 := src[1]
	hdr.fin = (b0 & 0x80) != 0
	hdr.rsv1 = (b0 & 0x40) != 0
	hdr.rsv2 = (b0 & 0x20) != 0
	hdr.rsv3 = (b0 & 0x10) != 0
	if hdr.rsv1 || hdr.rsv2 || hdr.rsv3 {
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

// encode_frame_header writes only the RFC 6455 frame header and returns
// its length. It is the shared prelude of frame_encode and the streaming
// frame writer, which masks payload chunks as it sends them.
@(require_results)
encode_frame_header :: proc(
	dst: []u8,
	opcode: Opcode,
	payload_len: int,
	mask_key: [4]u8,
	fin: bool,
	masked: bool,
) -> (n: int, err: Error) {
	if !opcode_is_valid(opcode) {
		return 0, .Protocol
	}
	if opcode_is_control(opcode) {
		if !fin || payload_len > MAX_CONTROL_PAYLOAD {
			return 0, .Protocol
		}
	}
	if payload_len < 0 {
		return 0, .Protocol
	}
	header_len := 2
	switch {
	case payload_len <= 125:
	case payload_len <= 0xffff:
		header_len = 4
	case:
		header_len = 10
	}
	if masked {
		header_len += 4
	}
	if len(dst) < header_len {
		return 0, .Buffer_Too_Small
	}
	b0 := u8(opcode)
	if fin {
		b0 |= 0x80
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
	pos := 2
	if payload_len >= 126 {
		pos = header_len - (masked ? 4 : 0)
	}
	if masked {
		b1 |= 0x80
		dst[1] = b1
		for i in 0 ..< 4 {
			dst[pos + i] = mask_key[i]
		}
	} else {
		dst[1] = b1
	}
	return header_len, .None
}

// frame_encode writes one complete frame into dst and returns its byte
// length. Client frames are masked by default; pass masked = false to
// encode the RFC 6455 §5.7 unmasked server-side test vectors. The mask key
// must be unpredictable (random) for real client traffic. The opcode,
// control-frame size/fin rule, and dst capacity are checked before writing.
@(require_results)
frame_encode :: proc(
	dst: []u8,
	opcode: Opcode,
	payload: []u8,
	mask_key: [4]u8,
	fin: bool,
	masked := true,
) -> (n: int, err: Error) {
	if !opcode_is_valid(opcode) {
		return 0, .Protocol
	}
	if opcode_is_control(opcode) && (!fin || len(payload) > MAX_CONTROL_PAYLOAD) {
		return 0, .Protocol
	}
	payload_len := len(payload)
	header_len := 2
	if payload_len > 125 {
		header_len = payload_len <= 0xffff ? 4 : 10
	}
	if masked {
		header_len += 4
	}
	if payload_len > max(int) - header_len {
		return 0, .Too_Large
	}
	total := header_len + payload_len
	if len(dst) < total {
		return 0, .Buffer_Too_Small
	}
	written, herr := encode_frame_header(dst, opcode, payload_len, mask_key, fin, masked)
	if herr != .None {
		return 0, herr
	}
	pos := written
	if payload_len > 0 {
		copy(dst[pos:pos + payload_len], payload)
		if masked {
			mask_apply(dst[pos:pos + payload_len], mask_key, 0)
		}
	}
	return total, .None
}
