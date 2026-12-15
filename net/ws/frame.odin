package ws

// Frame codec wrappers over onaz:net/ws/codec. The codec's
// frame_header_decode reports RSV1 (for permessage-deflate); this
// package's historical low-level decoder rejected every RSV bit, and
// that behaviour is preserved here: an RSV1 header is a Protocol
// error from frame_header_decode. The connection layer uses the
// codec directly and accepts RSV1 only when deflate was negotiated.

import wc "onaz:net/ws/codec"

map_codec_error :: proc(err: wc.Error) -> Error {
	switch err {
	case .None:
		return .None
	case .Need_More:
		return .Need_More
	case .Protocol, .Handshake, .Invalid_Argument:
		return .Protocol
	case .Too_Large:
		return .Too_Large
	case .UTF8:
		return .UTF8
	case .Buffer_Too_Small:
		return .Buffer_Too_Small
	case .Out_Of_Memory, .Deflate:
		return .Out_Of_Memory
	}
	return .Protocol
}

// mask_apply XORs data in place with the 4-byte WebSocket mask key
// starting at byte offset (so a payload split across writes keeps
// the key phase).
mask_apply :: proc(data: []u8, key: [4]u8, offset: int = 0) {
	wc.mask_apply(data, key, offset)
}

// frame_header_decode parses one frame header from src. consumed is
// the header length in bytes (2, 4 or 10, plus 4 when masked).
// Reserved bits, unknown opcodes, non-canonical length forms, a
// 64-bit length with the high bit set, fragmented control frames
// and control payloads over 125 bytes are Protocol errors. A short
// buffer returns Need_More without consuming anything.
@(require_results)
frame_header_decode :: proc(src: []u8) -> (hdr: Frame_Header, consumed: int, err: Error) {
	chdr, n, cerr := wc.frame_header_decode(src)
	if cerr != .None {
		return {}, 0, map_codec_error(cerr)
	}
	if chdr.rsv1 {
		return {}, 0, .Protocol
	}
	return chdr, n, .None
}

// frame_encode writes one complete frame to dst. Masking is on by
// default (client frames); pass masked = false for unmasked test or
// server frames.
@(require_results)
frame_encode :: proc(dst: []u8, opcode: Opcode, payload: []u8, mask_key: [4]u8, fin: bool, masked := true) -> (n: int, err: Error) {
	nw, cerr := wc.encode_frame(dst, opcode, payload, fin, masked, mask_key)
	if cerr != .None {
		return 0, map_codec_error(cerr)
	}
	return nw, .None
}

// encode_frame_header writes only the frame header for a payload of
// payload_len bytes; the caller masks and writes the payload.
@(require_results)
encode_frame_header :: proc(dst: []u8, opcode: Opcode, payload_len: int, mask_key: [4]u8, fin: bool, masked := true) -> (n: int, err: Error) {
	nw, cerr := wc.encode_message_header(dst, opcode, payload_len, fin, false, mask_key, masked)
	if cerr != .None {
		return 0, map_codec_error(cerr)
	}
	return nw, .None
}