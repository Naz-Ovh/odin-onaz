// Pure-Odin Protocol Buffers (proto3) wire-format codec with no `.proto`
// compiler. Messages are either hand-built with the low-level
// Encoder/Decoder procs or mapped from Odin structs carrying `pb:"n"`
// tags by the high-level marshal/unmarshal tier.
//
// Wire rules follow the protobuf encoding specification
// (protobuf.dev/programming-guides/encoding). Groups (wire types 3 and 4)
// are deprecated and rejected on decode and encode.
//
// References: protobuf.dev "Encoding"; prost and quick-protobuf crates
// (idea sources only, reimplemented in Odin idiom).
package protobuf

import "core:unicode/utf8"

// MAX_DEPTH bounds nested-message depth accepted by the decoder (through
// sub_decoder) and by the reflection tier. A payload nested exactly
// MAX_DEPTH messages deep is valid; one more is rejected, mirroring the
// 100-level recursion limit used by mainstream protobuf parsers.
MAX_DEPTH :: 100

// MAX_FIELD_NUMBER is the largest legal proto field number, 2^29 - 1.
MAX_FIELD_NUMBER :: u32(536_870_911)

// Wire_Type is a protobuf wire type. Varint, I64, Len and I32 are the
// types proto3 uses; Sgroup and Egroup are the deprecated group markers
// and are always rejected by this package.
Wire_Type :: enum u8 {
	Varint = 0,
	I64    = 1,
	Len    = 2,
	Sgroup = 3,
	Egroup = 4,
	I32    = 5,
}

// Error is the result code of every fallible protobuf operation. None
// (the zero value) means success, so a zero-initialised Error is valid.
Error :: enum {
	None,
	Truncated,
	Overlong_Varint,
	Invalid_Field_Number,
	Invalid_Wire_Type,
	Length_Overflow,
	Max_Depth_Exceeded,
	Wrong_Wire_Type,
	Invalid_Utf8,
	Int_Overflow,
	Invalid_Tag,
	Unsupported_Type,
	Alloc_Failed,
}

// Encoder accumulates protobuf bytes in a single dynamic buffer. The
// zero value is valid and allocates with context.allocator on first use;
// use encoder_init to pin an allocator and capacity, and
// encoder_destroy to release the buffer.
Encoder :: struct {
	buf: [dynamic]u8,
}

// Decoder is a zero-copy cursor over a borrowed byte slice, tracking the
// span of the message it is iterating. pos is the offset of the next
// unread byte; passing next_field leaves pos at the start of the current
// field's value (the get_* procs advance past it). depth is the nested
// message depth of this cursor (0 at the top level, incremented by
// sub_decoder). field, wire and has_field describe the field most
// recently returned by next_field and are consumed by get_* and skip.
//
// strict_varint (default false) selects canonical-only varint decoding:
// when false, non-minimal varint encodings of up to 10 bytes are
// accepted, as the protobuf spec allows parsers to do and protoc/upb/
// prost readers do; when true, a varint written with more bytes than
// its value needs is Overlong_Varint. Encodings longer than 10 bytes
// and 10th bytes above 0x01 are rejected either way. sub_decoder
// inherits the flag; the encoder always writes minimal varints.
Decoder :: struct {
	data:          []u8,
	pos:           int,
	depth:         int,
	field:         u32,
	wire:          Wire_Type,
	has_field:     bool,
	strict_varint: bool,
}

// varint_len returns the number of bytes the unsigned varint encoding of
// v occupies (1 for zero). Negative int32/int64 values are encoded as
// their 64-bit two's-complement pattern, so they always take 10 bytes.
varint_len :: proc(v: u64) -> int {
	n := 1
	x := v
	for x >= 0x80 {
		n += 1
		x >>= 7
	}
	return n
}

// tag_value returns the packed tag word (field_number << 3 | wire_type)
// for a field and wire type. Callers encoding unvalidated numbers should
// prefer put_tag, which range-checks.
tag_value :: proc(field: u32, wire: Wire_Type) -> u64 {
	return (u64(field) << 3) | u64(wire)
}

// tag_len returns the encoded length of a tag for field and wire.
tag_len :: proc(field: u32, wire: Wire_Type) -> int {
	return varint_len(tag_value(field, wire))
}

// len_len returns the encoded length of a length prefix for a
// length-delimited payload of payload_len bytes.
len_len :: proc(payload_len: int) -> int {
	if payload_len < 0 {
		return 0
	}
	return varint_len(u64(payload_len))
}

// zigzag32_encode maps a signed 32-bit value to its zigzag unsigned form:
// (v << 1) ^ (v >> 31), arithmetic shift.
zigzag32_encode :: proc(v: i32) -> u32 {
	return u32(v << 1) ~ u32(v >> 31)
}

// zigzag64_encode maps a signed 64-bit value to its zigzag unsigned form:
// (v << 1) ^ (v >> 63), arithmetic shift.
zigzag64_encode :: proc(v: i64) -> u64 {
	return u64(v << 1) ~ u64(v >> 63)
}

// zigzag32_decode inverts zigzag32_encode.
zigzag32_decode :: proc(v: u32) -> i32 {
	return i32(v >> 1) ~ -i32(v & 1)
}

// zigzag64_decode inverts zigzag64_encode.
zigzag64_decode :: proc(v: u64) -> i64 {
	return i64(v >> 1) ~ -i64(v & 1)
}

// is_reserved_field reports whether field lies in the 19000..19999 range
// the protobuf implementation reserves in .proto definitions. The
// encoder rejects such field numbers; on the wire they are legal field
// numbers, so the decoder accepts them like any other field.
@(private = "package", require_results)
is_reserved_field :: proc(field: u32) -> bool {
	return field >= 19000 && field <= 19999
}

// valid_field_number reports whether field may be encoded: 1 ..
// MAX_FIELD_NUMBER, excluding the .proto-reserved range.
@(private = "package", require_results)
valid_field_number :: proc(field: u32) -> bool {
	if field == 0 || field > MAX_FIELD_NUMBER {
		return false
	}
	return !is_reserved_field(field)
}

// valid_wire_type reports whether wire is one of the four wire types
// proto3 emits. The deprecated group markers are not valid here.
@(private = "package", require_results)
valid_wire_type :: proc(wire: Wire_Type) -> bool {
	switch wire {
	case .Varint, .I64, .Len, .I32:
		return true
	case .Sgroup, .Egroup:
		return false
	}
	return false
}

// valid_utf8 reports whether s is well-formed UTF-8, as proto3 string
// fields require.
@(private = "package", require_results)
valid_utf8 :: proc(s: string) -> bool {
	return utf8.valid_string(s)
}
