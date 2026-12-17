// EBML (Matroska/WebM): variable-length integers, element IDs, a slice
// parser for loaded master elements, a streaming element reader, and
// element writers appending to caller-owned dynamic buffers.

package mux

import "core:encoding/endian"
import "core:math/bits"

// EBML header element IDs.
EBML :: 0x1a45_dfa3
EBML_VERSION :: 0x4286
EBML_READ_VERSION :: 0x42f7
EBML_MAX_ID_LENGTH :: 0x42f2
EBML_MAX_SIZE_LENGTH :: 0x42f3
DOC_TYPE :: 0x4282
DOC_TYPE_VERSION :: 0x4287
DOC_TYPE_READ_VERSION :: 0x4285
VOID :: 0xec

// Segment and top-level children.
SEGMENT :: 0x1853_8067
SEEK_HEAD :: 0x114d_9b74
SEEK :: 0x4dbb
SEEK_ID :: 0x53ab
SEEK_POSITION :: 0x53ac
INFO :: 0x1549_a966
TIMESTAMP_SCALE :: 0x2a_d7b1
DURATION :: 0x4489
MUXING_APP :: 0x4d80
WRITING_APP :: 0x5741
SEGMENT_UID :: 0x73a4
TRACKS :: 0x1654_ae6b
CLUSTER :: 0x1f43_b675
CUES :: 0x1c53_bb6b

// Track entry.
TRACK_ENTRY :: 0xae
TRACK_NUMBER :: 0xd7
TRACK_UID :: 0x73c5
TRACK_TYPE :: 0x83
FLAG_LACING :: 0x9c
LANGUAGE :: 0x22_b59c
LANGUAGE_BCP47 :: 0x22_b59d
NAME :: 0x536e
FLAG_DEFAULT :: 0x88
FLAG_FORCED :: 0x55aa
CODEC_ID :: 0x86
CODEC_PRIVATE :: 0x63a2
DEFAULT_DURATION :: 0x23_e383
CODEC_DELAY :: 0x56aa
SEEK_PRE_ROLL :: 0x56bb
CONTENT_ENCODINGS :: 0x6d80
CONTENT_ENCODING :: 0x6240
CONTENT_ENCRYPTION :: 0x5035
TRACK_OPERATION :: 0xe2
TRACK_TRANSLATE :: 0x6624
TRACK_OVERLAY :: 0x6fab
ATTACHMENT_LINK :: 0x7446
TRACK_TIMESTAMP_SCALE :: 0x23_314f
VIDEO :: 0xe0
PIXEL_WIDTH :: 0xb0
PIXEL_HEIGHT :: 0xba
DISPLAY_WIDTH :: 0x54b0
DISPLAY_HEIGHT :: 0x54ba
COLOUR :: 0x55b0
MATRIX_COEFFICIENTS :: 0x55b1
RANGE :: 0x55b9
TRANSFER_CHARACTERISTICS :: 0x55ba
PRIMARIES :: 0x55bb
AUDIO :: 0xe1
SAMPLING_FREQUENCY :: 0xb5
CHANNELS :: 0x9f
BIT_DEPTH :: 0x6264

// Cluster.
TIMESTAMP :: 0xe7
SIMPLE_BLOCK :: 0xa3
BLOCK_GROUP :: 0xa0
BLOCK :: 0xa1
BLOCK_DURATION :: 0x9b
REFERENCE_BLOCK :: 0xfb

// Cues.
CUE_POINT :: 0xbb
CUE_TIME :: 0xb3
CUE_TRACK_POSITIONS :: 0xb7
CUE_TRACK :: 0xf7
CUE_CLUSTER_POSITION :: 0xf1
CUE_RELATIVE_POSITION :: 0xf0

// Matroska TrackType values.
TRACK_TYPE_VIDEO :: 1
TRACK_TYPE_AUDIO :: 2
TRACK_TYPE_SUBTITLE :: 0x11

// ebml_vint decodes a variable-length integer at the start of data:
// value without the length marker, field length in bytes, and whether all
// value bits are set (unknown size). ok is false on truncated/bad input.
ebml_vint :: proc(data: []byte) -> (value: u64, value_len: int, unknown: bool, ok: bool) {
	if len(data) == 0 {
		return 0, 0, false, false
	}
	first := data[0]
	if first == 0 {
		return 0, 0, false, false
	}
	value_len = int(bits.leading_zeros(first)) + 1
	if value_len > len(data) {
		return 0, 0, false, false
	}
	value = u64(first) & (u64(0xff) >> uint(value_len))
	for i in 1 ..< value_len {
		value = (value << 8) | u64(data[i])
	}
	unknown = value == (u64(1) << uint(7 * value_len)) - 1
	return value, value_len, unknown, true
}

// ebml_element_id decodes an element ID, marker bits kept.
ebml_element_id :: proc(data: []byte) -> (id: u32, id_len: int, ok: bool) {
	if len(data) == 0 {
		return 0, 0, false
	}
	id_len = int(bits.leading_zeros(data[0])) + 1
	if id_len > 4 || id_len > len(data) {
		return 0, 0, false
	}
	id = 0
	for i in 0 ..< id_len {
		id = (id << 8) | u32(data[i])
	}
	return id, id_len, true
}

// Element is one child of a loaded master element; body and raw slice
// into the parsed data.
Element :: struct {
	id:   u32,
	body: []byte,
	raw:  []byte,
}

ebml_children :: proc(data: []byte, allocator := context.allocator) -> (elements: [dynamic]Element, err: Error) {
	out, aerr := make([dynamic]Element, 0, 4, allocator)
	if aerr != nil {
		return {}, aerr
	}
	rest := data
	for len(rest) > 0 {
		id, id_len, id_ok := ebml_element_id(rest)
		if !id_ok {
			delete(out)
			return {}, Mux_Error.Bad_Ebml_Id
		}
		size, size_len, unknown, size_ok := ebml_vint(rest[id_len:])
		if !size_ok {
			delete(out)
			return {}, Mux_Error.Bad_Ebml_Size
		}
		header_len := id_len + size_len
		remaining := len(rest) - header_len
		body_len := remaining
		if !unknown {
			if size > u64(remaining) {
				delete(out)
				return {}, Mux_Error.Element_Overruns_Parent
			}
			body_len = int(size)
		}
		end := header_len + body_len
		elem := Element{
			id = id,
			body = rest[header_len:end],
			raw = rest[:end],
		}
		if aerr2 := safe_append(&out, elem); aerr2 != nil {
			delete(out)
			return {}, aerr2
		}
		rest = rest[end:]
	}
	return out, nil
}

ebml_find :: proc(elements: []Element, id: u32) -> (body: []byte, found: bool) {
	for elem in elements {
		if elem.id == id {
			return elem.body, true
		}
	}
	return nil, false
}

ebml_uint :: proc(body: []byte) -> u64 {
	value: u64 = 0
	count := min(len(body), 8)
	for i in 0 ..< count {
		value = (value << 8) | u64(body[i])
	}
	return value
}

ebml_int :: proc(body: []byte) -> i64 {
	if len(body) == 0 || len(body) > 8 {
		return 0
	}
	sign: byte = 0
	if body[0] & 0x80 != 0 {
		sign = 0xff
	}
	bytes: [8]byte
	for i in 0 ..< 8 {
		bytes[i] = sign
	}
	copy(bytes[8 - len(body):], body)
	value, ok := endian.get_i64(bytes[:], .Big)
	if !ok {
		return 0
	}
	return value
}

ebml_float :: proc(body: []byte) -> (value: f64, ok: bool) {
	switch len(body) {
	case 0:
		return 0, true
	case 4:
		single, single_ok := endian.get_f32(body, .Big)
		if !single_ok {
			return 0, false
		}
		return f64(single), true
	case 8:
		return endian.get_f64(body, .Big)
	case:
		return 0, false
	}
}

// ebml_string_view returns the bytes up to the first NUL as a string
// viewing the input. Element text in Matroska is ASCII in practice.
ebml_string_view :: proc(body: []byte) -> string {
	end := len(body)
	for i in 0 ..< len(body) {
		if body[i] == 0 {
			end = i
			break
		}
	}
	return string(body[:end])
}

ebml_string :: proc(body: []byte, allocator := context.allocator) -> (text: string, err: Error) {
	view := ebml_string_view(body)
	cloned, cerr := strings_clone_view(view, allocator)
	if cerr != nil {
		return "", cerr
	}
	return cloned, nil
}

// Ebml_Header is an element header read from a stream. size is nil for
// unknown-size elements (live streams and DASH init segments).
Ebml_Header :: struct {
	id:       u32,
	start:    u64,
	body_pos: u64,
	size:     Maybe(u64),
}

// Ebml_Stream reads element headers and bodies from a Concat_Reader,
// tracking the position. It owns the reader; close it with
// ebml_stream_close.
Ebml_Stream :: struct {
	reader: Concat_Reader,
	pos:    u64,
	len:    u64,
}

ebml_stream_new :: proc(reader: Concat_Reader, len_total: u64) -> Ebml_Stream {
	return Ebml_Stream{reader = reader, len = len_total}
}

ebml_stream_close :: proc(stream: ^Ebml_Stream) {
	concat_reader_close(&stream.reader)
}

ebml_stream_seek :: proc(stream: ^Ebml_Stream, to: u64) -> Error {
	err := concat_reader_seek(&stream.reader, to)
	if err != nil {
		return err
	}
	stream.pos = to
	return nil
}

ebml_stream_read_exact :: proc(stream: ^Ebml_Stream, buf: []byte) -> Error {
	err := concat_reader_read_exact(&stream.reader, buf)
	if err != nil {
		return err
	}
	next_pos, pos_ok := checked_add_u64(stream.pos, u64(len(buf)))
	if !pos_ok {
		return Mux_Error.Overflow
	}
	stream.pos = next_pos
	return nil
}

ebml_stream_read_vec :: proc(stream: ^Ebml_Stream, size: u64, allocator := context.allocator) -> (data: []byte, err: Error) {
	remaining := saturating_sub_u64(stream.len, stream.pos)
	if size > remaining {
		return nil, Mux_Error.Element_Overruns_Input
	}
	count, ierr := index_from_u64(size)
	if ierr != nil {
		return nil, ierr
	}
	buf, berr := make([]byte, count, allocator)
	if berr != nil {
		return nil, berr
	}
	if rerr := ebml_stream_read_exact(stream, buf); rerr != nil {
		delete(buf, allocator)
		return nil, rerr
	}
	return buf, nil
}

// ebml_stream_header reads the next element header. has is false at the
// end of the input or when fewer than two bytes remain.
ebml_stream_header :: proc(stream: ^Ebml_Stream) -> (header: Ebml_Header, has: bool, err: Error) {
	start := stream.pos
	remaining_u64 := saturating_sub_u64(stream.len, stream.pos)
	avail := 12
	if remaining_u64 < 12 {
		avail = int(remaining_u64)
	}
	if avail < 2 {
		return {}, false, nil
	}
	buf: [12]byte
	if rerr := ebml_stream_read_exact(stream, buf[:1]); rerr != nil {
		return {}, false, rerr
	}
	id_len := int(bits.leading_zeros(buf[0])) + 1
	if id_len > 4 || id_len >= avail {
		return {}, false, Mux_Error.Bad_Ebml_Id
	}
	if rerr := ebml_stream_read_exact(stream, buf[1:id_len + 1]); rerr != nil {
		return {}, false, rerr
	}
	size_len := int(bits.leading_zeros(buf[id_len])) + 1
	if size_len > 8 || id_len + size_len > avail {
		return {}, false, Mux_Error.Bad_Ebml_Size
	}
	if rerr := ebml_stream_read_exact(stream, buf[id_len + 1:id_len + size_len]); rerr != nil {
		return {}, false, rerr
	}
	id, _, id_ok := ebml_element_id(buf[:])
	if !id_ok {
		return {}, false, Mux_Error.Bad_Ebml_Id
	}
	size, _, unknown, size_ok := ebml_vint(buf[id_len:])
	if !size_ok {
		return {}, false, Mux_Error.Bad_Ebml_Size
	}
	body_pos, add_ok := checked_add_u64(start, u64(id_len + size_len))
	if !add_ok {
		return {}, false, Mux_Error.Overflow
	}
	stream.pos = body_pos
	size_maybe: Maybe(u64)
	if !unknown {
		size_maybe = size
	}
	return Ebml_Header{id = id, start = start, body_pos = body_pos, size = size_maybe}, true, nil
}

// ---- writing ----
// Writers append to a caller-made dynamic buffer whose allocator was set
// at creation. A master element is written by building an inner buffer
// and calling ebml_binary with it.

ebml_put_id :: proc(out: ^[dynamic]byte, id: u32) -> Error {
	bytes := [4]byte{byte(id >> 24), byte(id >> 16), byte(id >> 8), byte(id)}
	skip := int(bits.leading_zeros(id)) / 8
	if skip > 3 {
		skip = 3
	}
	return safe_append_slice(out, bytes[skip:])
}

// ebml_size_len is the length of the shortest size field for size. A size
// of all ones means unknown, so 2^(7k) - 1 needs k + 1 bytes. Sizes of
// 2^56 - 1 or more cannot be encoded and are an error.
ebml_size_len :: proc(size: u64) -> (field_len: int, err: Error) {
	for k in 1 ..= 8 {
		limit := (u64(1) << uint(7 * k)) - 1
		if size < limit {
			return k, nil
		}
	}
	return 0, Mux_Error.Does_Not_Fit
}

ebml_put_size_len :: proc(out: ^[dynamic]byte, size: u64, field_len: int) -> Error {
	if field_len < 1 || field_len > 8 {
		return Mux_Error.Does_Not_Fit
	}
	limit := (u64(1) << uint(7 * field_len)) - 1
	if size >= limit {
		return Mux_Error.Does_Not_Fit
	}
	marked := size | (u64(1) << uint(7 * field_len))
	bytes: [8]byte
	be_put_u64(bytes[:], marked)
	return safe_append_slice(out, bytes[8 - field_len:])
}

ebml_put_size :: proc(out: ^[dynamic]byte, size: u64) -> Error {
	field_len, ferr := ebml_size_len(size)
	if ferr != nil {
		return ferr
	}
	return ebml_put_size_len(out, size, field_len)
}

ebml_id_len :: proc(id: u32) -> int {
	if id == 0 {
		return 4
	}
	return 4 - int(bits.leading_zeros(id)) / 8
}

// ebml_element_len is the total bytes an element with a body of body
// bytes takes. The header length and total use checked arithmetic: an
// unencodable body size or an overflowing sum is an error.
ebml_element_len :: proc(id: u32, body: u64) -> (total: u64, err: Error) {
	size_len_value, serr := ebml_size_len(body)
	if serr != nil {
		return 0, serr
	}
	header_size := u64(ebml_id_len(id) + size_len_value)
	sum, ok := checked_add_u64(header_size, body)
	if !ok {
		return 0, Mux_Error.Overflow
	}
	return sum, nil
}

ebml_header :: proc(out: ^[dynamic]byte, id: u32, body_size: u64) -> Error {
	if err := ebml_put_id(out, id); err != nil {
		return err
	}
	return ebml_put_size(out, body_size)
}

ebml_binary :: proc(out: ^[dynamic]byte, id: u32, body: []byte) -> Error {
	if err := ebml_header(out, id, u64(len(body))); err != nil {
		return err
	}
	return safe_append_slice(out, body)
}

ebml_put_uint :: proc(out: ^[dynamic]byte, id: u32, value: u64) -> Error {
	field_len := 1
	if value > 0 {
		field_len = 8 - int(bits.leading_zeros(value)) / 8
	}
	bytes: [8]byte
	be_put_u64(bytes[:], value)
	return ebml_binary(out, id, bytes[8 - field_len:])
}

// ebml_put_uint8 writes an unsigned integer in exactly 8 bytes, for
// fields patched in place later.
ebml_put_uint8 :: proc(out: ^[dynamic]byte, id: u32, value: u64) -> Error {
	bytes: [8]byte
	be_put_u64(bytes[:], value)
	return ebml_binary(out, id, bytes[:])
}

ebml_put_int :: proc(out: ^[dynamic]byte, id: u32, value: i64) -> Error {
	field_len := 8
	for n in 1 ..= 8 {
		shift := uint(64 - 8 * n)
		if (value << shift) >> shift == value {
			field_len = n
			break
		}
	}
	bytes: [8]byte
	be_put_u64(bytes[:], u64(value))
	return ebml_binary(out, id, bytes[8 - field_len:])
}

ebml_put_float :: proc(out: ^[dynamic]byte, id: u32, value: f64) -> Error {
	bytes: [8]byte
	_ = endian.put_u64(bytes[:], .Big, transmute(u64)value)
	return ebml_binary(out, id, bytes[:])
}

ebml_put_string :: proc(out: ^[dynamic]byte, id: u32, value: string) -> Error {
	return ebml_binary(out, id, transmute([]byte)value)
}