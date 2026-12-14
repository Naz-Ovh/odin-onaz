// Decoder for the proto3 wire format over a borrowed byte slice.
//
// Decoding never allocates or copies: bytes, strings, and sub-decoders
// are zero-copy views into the input. The iteration protocol is
// next_field to read a tag, then the matching get_* proc (or skip for
// unknown fields) to consume the value; get_* procs fail with
// Wrong_Wire_Type when the current field's wire type does not match.
// Every failure leaves the cursor position unchanged, so a failed field
// can be inspected or retried.
//
// Interop and strictness: by default the decoder reads what other
// conforming encoders write, so non-minimal varint encodings are
// accepted up to 10 bytes (set Decoder.strict_varint for canonical-only
// decoding); varints longer than 10 bytes, or with a 10th byte above
// 0x01, are always rejected. Field numbers must lie in
// 1..=MAX_FIELD_NUMBER; the .proto-reserved range 19000..19999 is legal
// on the wire and decodes like any other field. The deprecated group
// wire types and wire types 6 and 7 are rejected; a length prefix that
// overruns the input is Truncated (or Length_Overflow when the length
// itself does not fit an int); nested messages deeper than MAX_DEPTH
// are rejected by sub_decoder.
package protobuf

// decoder_init returns a cursor over data at position 0, depth 0. data
// is borrowed, not owned.
decoder_init :: proc(data: []u8) -> Decoder {
	return Decoder{data = data}
}

// decoder_remaining returns the not-yet-consumed suffix of the cursor.
decoder_remaining :: proc(d: ^Decoder) -> []u8 {
	if d == nil {
		return nil
	}
	if d.pos <= 0 {
		return d.data
	}
	if d.pos >= len(d.data) {
		return d.data[len(d.data):]
	}
	return d.data[d.pos:]
}

// decoder_is_empty reports whether the cursor has no remaining bytes.
decoder_is_empty :: proc(d: ^Decoder) -> bool {
	if d == nil {
		return true
	}
	return d.pos >= len(d.data)
}

// read_varint_at decodes the unsigned varint starting at data[pos:],
// returning the value and the bytes consumed. Encodings longer than 10
// bytes are Overlong_Varint in both modes; a 10th byte above 1 sets
// bits beyond 64 and is Int_Overflow; running out of input mid-varint
// is Truncated. When strict is set, a value written with more bytes
// than it needs (a non-minimal encoding) is also Overlong_Varint;
// otherwise such padded encodings are accepted, matching protoc/upb/
// prost readers.
@(private = "package", require_results)
read_varint_at :: proc(data: []u8, pos: int, strict: bool) -> (val: u64, consumed: int, err: Error) {
	for i in 0 ..< 10 {
		if pos + i >= len(data) {
			err = .Truncated
			return
		}
		b := data[pos + i]
		if i == 9 {
			if b & 0x80 != 0 {
				err = .Overlong_Varint
				return
			}
			if b > 1 {
				err = .Int_Overflow
				return
			}
		}
		val |= u64(b & 0x7f) << (uint(i) * 7)
		if b & 0x80 == 0 {
			consumed = i + 1
			if strict && consumed != varint_len(val) {
				val = 0
				consumed = 0
				err = .Overlong_Varint
				return
			}
			return
		}
	}
	err = .Overlong_Varint
	return
}

// read_varint consumes one unsigned varint at the cursor with no tag
// or wire-type check, honouring d.strict_varint. It is the value reader
// for packed repeated payloads (see packed_read_varint) and for callers
// managing tags by hand. On error the cursor is unchanged.
@(require_results)
read_varint :: proc(d: ^Decoder) -> (u64, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	val, consumed, err := read_varint_at(d.data, d.pos, d.strict_varint)
	if err != .None {
		return 0, err
	}
	d.pos += consumed
	d.has_field = false
	return val, .None
}

// next_field reads the tag at the cursor. On success it returns the
// field number and wire type with ok=true and leaves the cursor at the
// field's value, ready for the matching get_* proc or skip. At end of
// input it returns ok=false with err=.None. Malformed tags (truncated
// or overlong tag varint, field number 0, above MAX_FIELD_NUMBER,
// group or otherwise invalid wire type) return ok=false with the
// specific error and leave the cursor unchanged. Field numbers in the
// .proto-reserved range 19000..19999 are legal on the wire and are
// returned like any other field (typically then skipped as unknown).
@(require_results)
next_field :: proc(d: ^Decoder) -> (field: u32, wire: Wire_Type, ok: bool, err: Error) {
	if d == nil {
		err = .Alloc_Failed
		return
	}
	if d.pos >= len(d.data) {
		d.has_field = false
		return
	}
	val, consumed, verr := read_varint_at(d.data, d.pos, d.strict_varint)
	if verr != .None {
		err = verr
		return
	}
	field64 := val >> 3
	wire64 := val & 7
	if field64 == 0 || field64 > u64(MAX_FIELD_NUMBER) {
		err = .Invalid_Field_Number
		return
	}
	if wire64 == 3 || wire64 == 4 || wire64 > 5 {
		err = .Invalid_Wire_Type
		return
	}
	field = u32(field64)
	wire = Wire_Type(u8(wire64))
	d.pos += consumed
	d.field = field
	d.wire = wire
	d.has_field = true
	ok = true
	return
}

// expect_wire reports Wrong_Wire_Type unless a field is current and its
// wire type is want.
@(private = "package", require_results)
expect_wire :: proc(d: ^Decoder, want: Wire_Type) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	if !d.has_field || d.wire != want {
		return .Wrong_Wire_Type
	}
	return .None
}

// peek_len_payload validates the length-delimited value at the cursor
// without advancing it, returning the zero-copy payload and the total
// bytes the value occupies from the cursor (length varint included).
@(private = "package", require_results)
peek_len_payload :: proc(d: ^Decoder) -> (payload: []u8, total: int, err: Error) {
	if werr := expect_wire(d, .Len); werr != .None {
		err = werr
		return
	}
	length, consumed, verr := read_varint_at(d.data, d.pos, d.strict_varint)
	if verr != .None {
		err = verr
		return
	}
	remaining := len(d.data) - (d.pos + consumed)
	if length > u64(max(int)) {
		err = .Length_Overflow
		return
	}
	if length > u64(remaining) {
		err = .Truncated
		return
	}
	total = consumed + int(length)
	payload = d.data[d.pos + consumed:d.pos + total]
	return
}

// commit_value advances the cursor past n payload bytes and clears the
// current field, after a successful get_* or skip.
@(private = "package")
commit_value :: proc(d: ^Decoder, n: int) {
	d.pos += n
	d.has_field = false
}

// get_varint consumes the current Varint field as an unsigned varint.
@(require_results)
get_varint :: proc(d: ^Decoder) -> (u64, Error) {
	if err := expect_wire(d, .Varint); err != .None {
		return 0, err
	}
	return read_varint(d)
}

// get_uint64 consumes the current Varint field as u64.
@(require_results)
get_uint64 :: proc(d: ^Decoder) -> (u64, Error) {
	return get_varint(d)
}

// get_uint32 consumes the current Varint field as u32; values above
// max(u32) are Int_Overflow and leave the cursor unchanged.
@(require_results)
get_uint32 :: proc(d: ^Decoder) -> (u32, Error) {
	start := 0
	if d != nil {
		start = d.pos
	}
	v, err := get_varint(d)
	if err != .None {
		return 0, err
	}
	if v > u64(max(u32)) {
		if d != nil {
			d.pos = start
			d.has_field = true
		}
		return 0, .Int_Overflow
	}
	return u32(v), .None
}

// int32_from_varint converts a raw varint to int32: either a plain
// non-negative fit, or the 64-bit sign-extended pattern of a negative
// int32 (the 10-byte form). Anything else is Int_Overflow.
@(private = "package", require_results)
int32_from_varint :: proc(v: u64) -> (i32, Error) {
	if v <= u64(max(u32)) {
		return i32(u32(v)), .None
	}
	sv := i64(v)
	if sv < 0 && i64(i32(v)) == sv {
		return i32(v), .None
	}
	return 0, .Int_Overflow
}

// get_int64 consumes the current Varint field as i64 (bit pattern).
@(require_results)
get_int64 :: proc(d: ^Decoder) -> (i64, Error) {
	v, err := get_varint(d)
	return i64(v), err
}

// get_int32 consumes the current Varint field as int32, accepting both
// the short form and the 10-byte sign-extended negative form.
@(require_results)
get_int32 :: proc(d: ^Decoder) -> (i32, Error) {
	start := 0
	if d != nil {
		start = d.pos
	}
	v, err := get_varint(d)
	if err != .None {
		return 0, err
	}
	out, cerr := int32_from_varint(v)
	if cerr != .None {
		if d != nil {
			d.pos = start
			d.has_field = true
		}
		return 0, cerr
	}
	return out, .None
}

// get_enum consumes the current Varint field as an int32 enum value,
// applying the same range rule as get_int32.
@(require_results)
get_enum :: proc(d: ^Decoder) -> (i32, Error) {
	return get_int32(d)
}

// get_sint64 consumes the current Varint field, zigzag-decoding it.
@(require_results)
get_sint64 :: proc(d: ^Decoder) -> (i64, Error) {
	v, err := get_varint(d)
	if err != .None {
		return 0, err
	}
	return zigzag64_decode(v), .None
}

// get_sint32 consumes the current Varint field, zigzag-decoding its low
// 32 bits. Raw values above max(u32) are Int_Overflow.
@(require_results)
get_sint32 :: proc(d: ^Decoder) -> (i32, Error) {
	start := 0
	if d != nil {
		start = d.pos
	}
	v, err := get_varint(d)
	if err != .None {
		return 0, err
	}
	if v > u64(max(u32)) {
		if d != nil {
			d.pos = start
			d.has_field = true
		}
		return 0, .Int_Overflow
	}
	return zigzag32_decode(u32(v)), .None
}

// get_bool consumes the current Varint field; any nonzero value is true.
@(require_results)
get_bool :: proc(d: ^Decoder) -> (bool, Error) {
	v, err := get_varint(d)
	return v != 0, err
}

// peek_fixed checks that n fixed-width bytes remain at the cursor.
@(private = "package", require_results)
peek_fixed :: proc(d: ^Decoder, want: Wire_Type, n: int) -> Error {
	if err := expect_wire(d, want); err != .None {
		return err
	}
	if len(d.data) - d.pos < n {
		return .Truncated
	}
	return .None
}

// get_fixed64 consumes the current I64 field as little-endian u64.
@(require_results)
get_fixed64 :: proc(d: ^Decoder) -> (u64, Error) {
	if err := peek_fixed(d, .I64, 8); err != .None {
		return 0, err
	}
	v: u64
	for i in 0 ..< 8 {
		v |= u64(d.data[d.pos + i]) << (uint(i) * 8)
	}
	commit_value(d, 8)
	return v, .None
}

// get_sfixed64 consumes the current I64 field as i64.
@(require_results)
get_sfixed64 :: proc(d: ^Decoder) -> (i64, Error) {
	v, err := get_fixed64(d)
	return i64(v), err
}

// get_double consumes the current I64 field as f64.
@(require_results)
get_double :: proc(d: ^Decoder) -> (f64, Error) {
	v, err := get_fixed64(d)
	return transmute(f64)v, err
}

// get_fixed32 consumes the current I32 field as little-endian u32.
@(require_results)
get_fixed32 :: proc(d: ^Decoder) -> (u32, Error) {
	if err := peek_fixed(d, .I32, 4); err != .None {
		return 0, err
	}
	v: u32
	for i in 0 ..< 4 {
		v |= u32(d.data[d.pos + i]) << (uint(i) * 8)
	}
	commit_value(d, 4)
	return v, .None
}

// get_sfixed32 consumes the current I32 field as i32.
@(require_results)
get_sfixed32 :: proc(d: ^Decoder) -> (i32, Error) {
	v, err := get_fixed32(d)
	return i32(v), err
}

// get_float consumes the current I32 field as f32.
@(require_results)
get_float :: proc(d: ^Decoder) -> (f32, Error) {
	v, err := get_fixed32(d)
	return transmute(f32)v, err
}

// get_bytes consumes the current Len field and returns its payload as a
// zero-copy slice into the decoder input.
@(require_results)
get_bytes :: proc(d: ^Decoder) -> ([]u8, Error) {
	payload, total, err := peek_len_payload(d)
	if err != .None {
		return nil, err
	}
	commit_value(d, total)
	return payload, .None
}

// get_message is get_bytes for embedded-message payloads: the returned
// slice is the nested message's encoded bytes. Most callers want
// sub_decoder instead, which also enforces the depth cap.
@(require_results)
get_message :: proc(d: ^Decoder) -> ([]u8, Error) {
	return get_bytes(d)
}

// get_string consumes the current Len field as a UTF-8 string view into
// the decoder input. Invalid UTF-8 is Invalid_Utf8 and leaves the
// cursor unchanged.
@(require_results)
get_string :: proc(d: ^Decoder) -> (string, Error) {
	payload, total, err := peek_len_payload(d)
	if err != .None {
		return "", err
	}
	s := string(payload)
	if !valid_utf8(s) {
		return "", .Invalid_Utf8
	}
	commit_value(d, total)
	return s, .None
}

// sub_decoder consumes the current Len field and returns a bounded
// child cursor over its payload (depth incremented, strict_varint
// inherited), advancing the parent past the whole field. This is the
// nested-message and packed entry point; nesting beyond MAX_DEPTH is
// Max_Depth_Exceeded and leaves the parent unchanged.
@(require_results)
sub_decoder :: proc(d: ^Decoder) -> (Decoder, Error) {
	if d == nil {
		return {}, .Alloc_Failed
	}
	if d.depth + 1 > MAX_DEPTH {
		if err := expect_wire(d, .Len); err != .None {
			return {}, err
		}
		return {}, .Max_Depth_Exceeded
	}
	payload, total, err := peek_len_payload(d)
	if err != .None {
		return {}, err
	}
	child := Decoder{data = payload, pos = 0, depth = d.depth + 1, strict_varint = d.strict_varint}
	commit_value(d, total)
	return child, .None
}

// skip discards the current field's value according to its wire type,
// which is how unknown fields are tolerated. Truncated fixed-width and
// length-delimited values are errors and leave the cursor unchanged.
@(require_results)
skip :: proc(d: ^Decoder) -> Error {
	if d == nil {
		return .Alloc_Failed
	}
	if !d.has_field {
		return .Wrong_Wire_Type
	}
	switch d.wire {
	case .Varint:
		_, err := read_varint(d)
		return err
	case .I64:
		if err := peek_fixed(d, .I64, 8); err != .None {
			return err
		}
		commit_value(d, 8)
		return .None
	case .I32:
		if err := peek_fixed(d, .I32, 4); err != .None {
			return err
		}
		commit_value(d, 4)
		return .None
	case .Len:
		_, total, err := peek_len_payload(d)
		if err != .None {
			return err
		}
		commit_value(d, total)
		return .None
	case .Sgroup, .Egroup:
		return .Invalid_Wire_Type
	}
	return .Invalid_Wire_Type
}

// packed_read_varint consumes one bare varint from a packed payload
// cursor (a sub_decoder over a Len field). Iterate while the cursor is
// not empty (packed_is_empty, i.e. decoder_is_empty).
@(require_results)
packed_read_varint :: proc(d: ^Decoder) -> (u64, Error) {
	return read_varint(d)
}

// packed_read_fixed32 consumes one bare little-endian word from a
// packed payload cursor.
@(require_results)
packed_read_fixed32 :: proc(d: ^Decoder) -> (u32, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	if len(d.data) - d.pos < 4 {
		return 0, .Truncated
	}
	v: u32
	for i in 0 ..< 4 {
		v |= u32(d.data[d.pos + i]) << (uint(i) * 8)
	}
	d.pos += 4
	d.has_field = false
	return v, .None
}

// packed_read_fixed64 consumes one bare little-endian word from a
// packed payload cursor.
@(require_results)
packed_read_fixed64 :: proc(d: ^Decoder) -> (u64, Error) {
	if d == nil {
		return 0, .Alloc_Failed
	}
	if len(d.data) - d.pos < 8 {
		return 0, .Truncated
	}
	v: u64
	for i in 0 ..< 8 {
		v |= u64(d.data[d.pos + i]) << (uint(i) * 8)
	}
	d.pos += 8
	d.has_field = false
	return v, .None
}

// validate walks a whole message payload, checking every tag and
// skipping every value by wire type. Length-delimited payloads are
// bounds-checked but not recursed into (without a schema they may be
// strings or packed data, not messages). An empty payload is a valid
// empty message.
@(require_results)
validate :: proc(data: []u8) -> Error {
	d := decoder_init(data)
	for !decoder_is_empty(&d) {
		_, _, ok, err := next_field(&d)
		if err != .None {
			return err
		}
		if !ok {
			return .Truncated
		}
		if serr := skip(&d); serr != .None {
			return serr
		}
	}
	return .None
}
