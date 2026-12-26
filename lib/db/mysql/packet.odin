package mysql

import "core:compress/deflate"
import zstd "onaz:compress/zstd"

// Error is the result of a sans-I/O MySQL operation.
Error :: enum {
	None,
	Need_More_Data,
	Output_Too_Small,
	Invalid_State,
	Protocol_Error,
	Sequence_Mismatch,
	Auth_Failed,
	Server_Error,
	Unsupported_Auth_Plugin,
	Local_Infile_Disabled,
	Pool_Full,
	Pool_Invalid_Handle,
	Pool_Wait_Timeout,
	IO_Error,
	Invalid_Argument,
	Out_Of_Memory,
	Null_Into_Non_Null,
	Integer_Overflow,
	Type_Mismatch,
	Invalid_UTF8,
	Missing_Column,
	Unknown_Column,
	Invalid_Identifier,
	Null_Byte_In_SQL,
	Tx_Not_Active,
	Tx_Already_Active,
	No_Rows,
	Too_Many_Rows,
	Timeout, // the server stayed silent past timeout_ms; the connection is closed
}

// Compression_Mode selects the wire compression algorithm.
Compression_Mode :: enum u8 {
	None,
	Zlib,
	Zstd,
}

MAX_PACKET_PAYLOAD :: int(0xFFFFFF)
PACKET_HEADER_SIZE :: int(4)
COMPRESSED_HEADER_SIZE :: int(7)

CLIENT_LONG_PASSWORD                  :: u32(0x00000001)
CLIENT_FOUND_ROWS                     :: u32(0x00000002)
CLIENT_LONG_FLAG                      :: u32(0x00000004)
CLIENT_CONNECT_WITH_DB                :: u32(0x00000008)
CLIENT_NO_SCHEMA                      :: u32(0x00000010)
CLIENT_COMPRESS                       :: u32(0x00000020)
CLIENT_ODBC                           :: u32(0x00000040)
CLIENT_LOCAL_FILES                    :: u32(0x00000080)
CLIENT_IGNORE_SPACE                   :: u32(0x00000100)
CLIENT_PROTOCOL_41                    :: u32(0x00000200)
CLIENT_INTERACTIVE                    :: u32(0x00000400)
CLIENT_SSL                            :: u32(0x00000800)
CLIENT_IGNORE_SIGPIPE                 :: u32(0x00001000)
CLIENT_TRANSACTIONS                   :: u32(0x00002000)
CLIENT_RESERVED                       :: u32(0x00004000)
CLIENT_SECURE_CONNECTION              :: u32(0x00008000)
CLIENT_MULTI_STATEMENTS               :: u32(0x00010000)
CLIENT_MULTI_RESULTS                  :: u32(0x00020000)
CLIENT_PS_MULTI_RESULTS               :: u32(0x00040000)
CLIENT_PLUGIN_AUTH                    :: u32(0x00080000)
CLIENT_CONNECT_ATTRS                  :: u32(0x00100000)
CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA :: u32(0x00200000)
CLIENT_SESSION_TRACK                  :: u32(0x00800000)
CLIENT_DEPRECATE_EOF                  :: u32(0x01000000)
CLIENT_ZSTD_COMPRESSION_ALGORITHM     :: u32(0x04000000)

SERVER_STATUS_IN_TRANS             :: u16(0x0001)
SERVER_STATUS_AUTOCOMMIT           :: u16(0x0002)
SERVER_MORE_RESULTS_EXISTS         :: u16(0x0008)
SERVER_STATUS_NO_GOOD_INDEX_USED   :: u16(0x0010)
SERVER_STATUS_NO_INDEX_USED        :: u16(0x0020)
SERVER_STATUS_CURSOR_EXISTS        :: u16(0x0040)
SERVER_STATUS_LAST_ROW_SENT        :: u16(0x0080)
SERVER_STATUS_DB_DROPPED           :: u16(0x0100)
SERVER_STATUS_NO_BACKSLASH_ESCAPES :: u16(0x0200)
SERVER_STATUS_METADATA_CHANGED     :: u16(0x0400)
SERVER_QUERY_WAS_SLOW              :: u16(0x0800)
SERVER_PS_OUT_PARAMS               :: u16(0x1000)
SERVER_SESSION_STATE_CHANGED       :: u16(0x4000)

// Packet header is the 4-byte MySQL classic protocol header.
Packet_Header :: struct {
	length: int,
	seq:    u8,
}

// Compressed_Header is the 7-byte MySQL compressed protocol header.
Compressed_Header :: struct {
	compressed_length:   int,
	seq:                 u8,
	uncompressed_length: int,
}

// read_u16_le reads a checked little-endian u16.
@(require_results)
read_u16_le :: proc(b: []u8) -> (v: u16, ok: bool) {
	if len(b) < 2 {
		return 0, false
	}
	return u16(b[0]) | (u16(b[1]) << 8), true
}

// read_u24_le reads a checked little-endian 24-bit integer.
@(require_results)
read_u24_le :: proc(b: []u8) -> (v: int, ok: bool) {
	if len(b) < 3 {
		return 0, false
	}
	return int(b[0]) | (int(b[1]) << 8) | (int(b[2]) << 16), true
}

// read_u32_le reads a checked little-endian u32.
@(require_results)
read_u32_le :: proc(b: []u8) -> (v: u32, ok: bool) {
	if len(b) < 4 {
		return 0, false
	}
	return u32(b[0]) | (u32(b[1]) << 8) | (u32(b[2]) << 16) | (u32(b[3]) << 24), true
}

// read_u64_le reads a checked little-endian u64.
@(require_results)
read_u64_le :: proc(b: []u8) -> (v: u64, ok: bool) {
	if len(b) < 8 {
		return 0, false
	}
	return u64(b[0]) | (u64(b[1]) << 8) | (u64(b[2]) << 16) | (u64(b[3]) << 24) |
		(u64(b[4]) << 32) | (u64(b[5]) << 40) | (u64(b[6]) << 48) | (u64(b[7]) << 56), true
}

// write_u16_le writes a little-endian u16 into dst.
write_u16_le :: proc(dst: []u8, v: u16) -> bool {
	if len(dst) < 2 {
		return false
	}
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
	return true
}

// write_u24_le writes a little-endian 24-bit integer into dst.
write_u24_le :: proc(dst: []u8, v: int) -> bool {
	if len(dst) < 3 || v < 0 || v > MAX_PACKET_PAYLOAD {
		return false
	}
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
	dst[2] = u8(v >> 16)
	return true
}

// write_u32_le writes a little-endian u32 into dst.
write_u32_le :: proc(dst: []u8, v: u32) -> bool {
	if len(dst) < 4 {
		return false
	}
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
	dst[2] = u8(v >> 16)
	dst[3] = u8(v >> 24)
	return true
}

// write_u64_le writes a little-endian u64 into dst.
write_u64_le :: proc(dst: []u8, v: u64) -> bool {
	if len(dst) < 8 {
		return false
	}
	for i in 0 ..< 8 {
		dst[i] = u8(v >> uint(i * 8))
	}
	return true
}

// lenenc_int_size returns the length-encoded integer size for v.
@(require_results)
lenenc_int_size :: proc(v: u64) -> int {
	if v < 0xfb {
		return 1
	}
	if v <= 0xffff {
		return 3
	}
	if v <= 0xffffff {
		return 4
	}
	return 9
}

// write_lenenc_int writes a length-encoded integer into dst.
@(require_results)
write_lenenc_int :: proc(dst: []u8, v: u64) -> (n: int, ok: bool) {
	if v < 0xfb {
		if len(dst) < 1 {
			return 0, false
		}
		dst[0] = u8(v)
		return 1, true
	}
	if v <= 0xffff {
		if len(dst) < 3 {
			return 0, false
		}
		dst[0] = 0xfc
		dst[1] = u8(v)
		dst[2] = u8(v >> 8)
		return 3, true
	}
	if v <= 0xffffff {
		if len(dst) < 4 {
			return 0, false
		}
		dst[0] = 0xfd
		dst[1] = u8(v)
		dst[2] = u8(v >> 8)
		dst[3] = u8(v >> 16)
		return 4, true
	}
	if len(dst) < 9 {
		return 0, false
	}
	dst[0] = 0xfe
	for i in 0 ..< 8 {
		dst[1 + i] = u8(v >> uint(i * 8))
	}
	return 9, true
}

// read_lenenc_int reads a checked length-encoded integer; the 0xfb NULL marker is rejected.
@(require_results)
read_lenenc_int :: proc(data: []u8) -> (v: u64, n: int, ok: bool) {
	if len(data) == 0 {
		return 0, 0, false
	}
	switch data[0] {
	case 0xfc:
		if len(data) < 3 {
			return 0, 0, false
		}
		return u64(data[1]) | (u64(data[2]) << 8), 3, true
	case 0xfd:
		if len(data) < 4 {
			return 0, 0, false
		}
		return u64(data[1]) | (u64(data[2]) << 8) | (u64(data[3]) << 16), 4, true
	case 0xfe:
		if len(data) < 9 {
			return 0, 0, false
		}
		v = 0
		for i in 0 ..< 8 {
			v |= u64(data[1 + i]) << uint(i * 8)
		}
		return v, 9, true
	case 0xfb, 0xff:
		return 0, 0, false
	case:
		return u64(data[0]), 1, true
	}
}

// write_lenenc_str writes a length-encoded byte string into dst.
@(require_results)
write_lenenc_str :: proc(dst: []u8, s: []u8) -> (n: int, ok: bool) {
	p, pok := write_lenenc_int(dst, u64(len(s)))
	if !pok || len(dst) - p < len(s) {
		return 0, false
	}
	copy(dst[p:p + len(s)], s)
	return p + len(s), true
}

// read_lenenc_str reads a checked length-encoded string slice.
@(require_results)
read_lenenc_str :: proc(data: []u8) -> (s: []u8, n: int, ok: bool) {
	length, p, iok := read_lenenc_int(data)
	if !iok {
		return nil, 0, false
	}
	remaining := u64(len(data) - p)
	if length > remaining || length > u64(max(int)) {
		return nil, 0, false
	}
	ln := int(length)
	return data[p:p + ln], p + ln, true
}

// read_nul_str reads a NUL-terminated string slice.
@(require_results)
read_nul_str :: proc(data: []u8) -> (s: []u8, n: int, ok: bool) {
	for b, i in data {
		if b == 0 {
			return data[:i], i + 1, true
		}
	}
	return nil, 0, false
}

// buf_put_u8 appends one byte to a dynamic buffer.
buf_put_u8 :: proc(buf: ^[dynamic]u8, v: u8) {
	append(buf, v)
}

// buf_put_bytes appends a borrowed byte slice to a dynamic buffer.
buf_put_bytes :: proc(buf: ^[dynamic]u8, data: []u8) {
	append(buf, ..data)
}

// buf_put_u16_le appends a little-endian u16 to a dynamic buffer.
buf_put_u16_le :: proc(buf: ^[dynamic]u8, v: u16) {
	append(buf, u8(v), u8(v >> 8))
}

// buf_put_u24_le appends a little-endian 24-bit integer to a dynamic buffer.
buf_put_u24_le :: proc(buf: ^[dynamic]u8, v: int) {
	append(buf, u8(v), u8(v >> 8), u8(v >> 16))
}

// buf_put_u32_le appends a little-endian u32 to a dynamic buffer.
buf_put_u32_le :: proc(buf: ^[dynamic]u8, v: u32) {
	append(buf, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}

// buf_put_u64_le appends a little-endian u64 to a dynamic buffer.
buf_put_u64_le :: proc(buf: ^[dynamic]u8, v: u64) {
	for i in 0 ..< 8 {
		append(buf, u8(v >> uint(i * 8)))
	}
}

// buf_put_lenenc_int appends a length-encoded integer to a dynamic buffer.
buf_put_lenenc_int :: proc(buf: ^[dynamic]u8, v: u64) {
	if v < 0xfb {
		append(buf, u8(v))
	} else if v <= 0xffff {
		append(buf, 0xfc, u8(v), u8(v >> 8))
	} else if v <= 0xffffff {
		append(buf, 0xfd, u8(v), u8(v >> 8), u8(v >> 16))
	} else {
		append(buf, 0xfe)
		buf_put_u64_le(buf, v)
	}
}

// buf_put_lenenc_str appends a length-encoded byte string to a dynamic buffer.
buf_put_lenenc_str :: proc(buf: ^[dynamic]u8, s: []u8) {
	buf_put_lenenc_int(buf, u64(len(s)))
	buf_put_bytes(buf, s)
}

// buf_put_nul_str appends a NUL-terminated byte string to a dynamic buffer.
buf_put_nul_str :: proc(buf: ^[dynamic]u8, s: []u8) {
	buf_put_bytes(buf, s)
	append(buf, 0)
}

// decode_packet_header parses a 4-byte classic packet header.
@(require_results)
decode_packet_header :: proc(data: []u8) -> (h: Packet_Header, ok: bool) {
	if len(data) < PACKET_HEADER_SIZE {
		return {}, false
	}
	length, lok := read_u24_le(data[:3])
	if !lok {
		return {}, false
	}
	h.length = length
	h.seq = data[3]
	return h, true
}

// encode_packet_header writes a 4-byte classic packet header.
@(require_results)
encode_packet_header :: proc(dst: []u8, payload_len: int, seq: u8) -> bool {
	if len(dst) < PACKET_HEADER_SIZE || payload_len < 0 || payload_len > MAX_PACKET_PAYLOAD {
		return false
	}
	if !write_u24_le(dst[:3], payload_len) {
		return false
	}
	dst[3] = seq
	return true
}

// packet_wire_len returns the total wire size for a payload split into classic packets.
@(require_results)
packet_wire_len :: proc(payload_len: int) -> int {
	if payload_len < 0 {
		return 0
	}
	full := payload_len / MAX_PACKET_PAYLOAD
	rem := payload_len % MAX_PACKET_PAYLOAD
	if rem == 0 {
		return (full + 1) * PACKET_HEADER_SIZE + payload_len
	}
	return (full + 1) * PACKET_HEADER_SIZE + payload_len
}

// packet_write writes one logical payload into classic packets, splitting at 0xFFFFFF.
@(require_results)
packet_write :: proc(dst: []u8, payload: []u8, start_seq: u8) -> (written: int, next_seq: u8, err: Error) {
	total := packet_wire_len(len(payload))
	if len(dst) < total {
		return 0, start_seq, .Output_Too_Small
	}
	pos := 0
	off := 0
	seq := start_seq
	remaining := len(payload)
	for {
		chunk := min(remaining, MAX_PACKET_PAYLOAD)
		if !encode_packet_header(dst[pos:pos + PACKET_HEADER_SIZE], chunk, seq) {
			return 0, start_seq, .Protocol_Error
		}
		pos += PACKET_HEADER_SIZE
		if chunk > 0 {
			copy(dst[pos:pos + chunk], payload[off:off + chunk])
			pos += chunk
			off += chunk
			remaining -= chunk
		}
		seq += 1
		if chunk < MAX_PACKET_PAYLOAD {
			break
		}
	}
	return total, seq, .None
}

// packet_read parses one logical packet, reassembling 0xFFFFFF fragments into scratch.
@(require_results)
packet_read :: proc(
	data: []u8,
	expected_seq: u8,
	scratch: ^[dynamic]u8,
) -> (
	payload: []u8,
	consumed: int,
	next_seq: u8,
	err: Error,
) {
	if len(data) < PACKET_HEADER_SIZE {
		return nil, 0, expected_seq, .Need_More_Data
	}
	h, hok := decode_packet_header(data)
	if !hok {
		return nil, 0, expected_seq, .Need_More_Data
	}
	if h.seq != expected_seq {
		return nil, 0, expected_seq, .Sequence_Mismatch
	}
	if h.length < MAX_PACKET_PAYLOAD {
		need := PACKET_HEADER_SIZE + h.length
		if len(data) < need {
			return nil, 0, expected_seq, .Need_More_Data
		}
		return data[PACKET_HEADER_SIZE:need], need, expected_seq + 1, .None
	}
	pos := 0
	total := 0
	cur_seq := expected_seq
	for {
		if len(data) - pos < PACKET_HEADER_SIZE {
			return nil, 0, expected_seq, .Need_More_Data
		}
		fh, fok := decode_packet_header(data[pos:])
		if !fok {
			return nil, 0, expected_seq, .Need_More_Data
		}
		if fh.seq != cur_seq {
			return nil, 0, expected_seq, .Sequence_Mismatch
		}
		need := PACKET_HEADER_SIZE + fh.length
		if len(data) - pos < need {
			return nil, 0, expected_seq, .Need_More_Data
		}
		if total > max(int) - fh.length {
			return nil, 0, expected_seq, .Protocol_Error
		}
		total += fh.length
		pos += need
		cur_seq += 1
		if fh.length < MAX_PACKET_PAYLOAD {
			break
		}
	}
	clear(scratch)
	if cap(scratch^) < total {
		reserve(scratch, total)
	}
	pos = 0
	for {
		fh, _ := decode_packet_header(data[pos:])
		pos += PACKET_HEADER_SIZE
		if fh.length > 0 {
			append(scratch, ..data[pos:pos + fh.length])
			pos += fh.length
		}
		if fh.length < MAX_PACKET_PAYLOAD {
			break
		}
	}
	return scratch[:], pos, cur_seq, .None
}

// decode_compressed_header parses a 7-byte compressed protocol header.
@(require_results)
decode_compressed_header :: proc(data: []u8) -> (h: Compressed_Header, ok: bool) {
	if len(data) < COMPRESSED_HEADER_SIZE {
		return {}, false
	}
	comp_len, cok := read_u24_le(data[:3])
	if !cok || comp_len > MAX_PACKET_PAYLOAD {
		return {}, false
	}
	uncomp_len, uok := read_u24_le(data[4:7])
	if !uok || uncomp_len > MAX_PACKET_PAYLOAD {
		return {}, false
	}
	h.compressed_length = comp_len
	h.seq = data[3]
	h.uncompressed_length = uncomp_len
	return h, true
}

// encode_compressed_header writes a 7-byte compressed protocol header.
@(require_results)
encode_compressed_header :: proc(dst: []u8, comp_len, uncomp_len: int, seq: u8) -> bool {
	if len(dst) < COMPRESSED_HEADER_SIZE || comp_len < 0 || comp_len > MAX_PACKET_PAYLOAD ||
	   uncomp_len < 0 || uncomp_len > MAX_PACKET_PAYLOAD {
		return false
	}
	if !write_u24_le(dst[:3], comp_len) || !write_u24_le(dst[4:7], uncomp_len) {
		return false
	}
	dst[3] = seq
	return true
}

// compressed_frame_bound returns the destination size needed by compressed_frame_write.
@(require_results)
compressed_frame_bound :: proc(payload_len: int, mode := Compression_Mode.Zlib) -> int {
	if payload_len < 0 {
		return 0
	}
	switch mode {
	case .None:
		return COMPRESSED_HEADER_SIZE + payload_len
	case .Zlib:
		return COMPRESSED_HEADER_SIZE + deflate.compress_zlib_bound(payload_len)
	case .Zstd:
		bound := zstd.compress_bound(payload_len)
		if bound <= 0 {
			return 0
		}
		return COMPRESSED_HEADER_SIZE + bound
	}
	return 0
}

// compressed_frame_write writes one compressed protocol frame and falls back to raw when compression grows data.
@(require_results)
compressed_frame_write :: proc(
	dst: []u8,
	payload: []u8,
	seq: u8,
	mode: Compression_Mode,
	deflater: ^deflate.Deflate,
	zstd_encoder: ^zstd.Encoder = nil,
) -> (
	written: int,
	err: Error,
) {
	if len(payload) > MAX_PACKET_PAYLOAD {
		return 0, .Invalid_Argument
	}
	switch mode {
	case .None:
		need := COMPRESSED_HEADER_SIZE + len(payload)
		if len(dst) < need {
			return 0, .Output_Too_Small
		}
		if !encode_compressed_header(dst, len(payload), 0, seq) {
			return 0, .Protocol_Error
		}
		copy(dst[COMPRESSED_HEADER_SIZE:need], payload)
		return need, .None
	case .Zstd:
		return zstd_frame_write(dst, payload, seq, zstd_encoder)
	case .Zlib:
	}
	if deflater == nil {
		return 0, .Invalid_Argument
	}
	bound := deflate.compress_zlib_bound(len(payload))
	need := COMPRESSED_HEADER_SIZE + bound
	if len(dst) < need {
		return 0, .Output_Too_Small
	}
	cw, cerr := deflate.compress_zlib_to_slice(deflater, dst[COMPRESSED_HEADER_SIZE:need], payload)
	if cerr != nil {
		if cerr == .Output_Too_Short {
			return 0, .Output_Too_Small
		}
		return 0, .Protocol_Error
	}
	if cw > 0 && cw < len(payload) {
		if !encode_compressed_header(dst, cw, len(payload), seq) {
			return 0, .Protocol_Error
		}
		return COMPRESSED_HEADER_SIZE + cw, .None
	}
	raw_need := COMPRESSED_HEADER_SIZE + len(payload)
	if !encode_compressed_header(dst, len(payload), 0, seq) {
		return 0, .Protocol_Error
	}
	copy(dst[COMPRESSED_HEADER_SIZE:raw_need], payload)
	return raw_need, .None
}

// compressed_frame_read reads one compressed frame, appending its plaintext to out.
@(require_results)
compressed_frame_read :: proc(
	data: []u8,
	out: ^[dynamic]u8,
	scratch: ^[dynamic]u8,
	mode: Compression_Mode,
	zstd_decoder: ^zstd.Decoder = nil,
) -> (
	consumed: int,
	seq: u8,
	err: Error,
) {
	h, hok := decode_compressed_header(data)
	if !hok {
		if len(data) < COMPRESSED_HEADER_SIZE {
			return 0, 0, .Need_More_Data
		}
		return 0, 0, .Protocol_Error
	}
	need := COMPRESSED_HEADER_SIZE + h.compressed_length
	if len(data) < need {
		return 0, h.seq, .Need_More_Data
	}
	body := data[COMPRESSED_HEADER_SIZE:need]
	if h.uncompressed_length == 0 {
		append(out, ..body)
		return need, h.seq, .None
	}
	switch mode {
	case .None:
		return need, h.seq, .Protocol_Error
	case .Zlib:
	case .Zstd:
		zerr := zstd_frame_body_read(body, h.uncompressed_length, out, scratch, zstd_decoder)
		return need, h.seq, zerr
	}
	clear(scratch)
	derr := deflate.decompress_zlib_from_bytes(scratch, body, h.uncompressed_length)
	if derr != nil {
		return 0, h.seq, .Protocol_Error
	}
	if len(scratch^) != h.uncompressed_length {
		return 0, h.seq, .Protocol_Error
	}
	append(out, ..scratch^[:])
	return need, h.seq, .None
}
