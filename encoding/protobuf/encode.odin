// Encoder for the proto3 wire format, backed by a single dynamic buffer.
//
// Nested messages and packed repeated fields are written without a
// second pass or a size pre-computation: message_begin writes the tag
// and reserves a single placeholder byte for the length varint, the
// caller appends the payload, and message_end backfills the real length.
// When the payload needs a wider length varint, the payload is shifted
// right exactly once at close; small payloads pay no shift at all.
package protobuf

// append_byte appends one byte to e, mapping failure to Alloc_Failed.
@(private = "package", require_results)
append_byte :: proc(e: ^Encoder, b: u8) -> Error {
	_, aerr := append(&e.buf, b)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

// append_slice appends all of data to e.
@(private = "package", require_results)
append_slice :: proc(e: ^Encoder, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	_, aerr := append(&e.buf, ..data)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

// append_u32_le appends the little-endian bytes of v.
@(private = "package", require_results)
append_u32_le :: proc(e: ^Encoder, v: u32) -> Error {
	tmp := [4]u8{u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24)}
	return append_slice(e, tmp[:])
}

// append_u64_le appends the little-endian bytes of v.
@(private = "package", require_results)
append_u64_le :: proc(e: ^Encoder, v: u64) -> Error {
	tmp: [8]u8
	for i in 0 ..< 8 {
		tmp[i] = u8(v >> (uint(i) * 8))
	}
	return append_slice(e, tmp[:])
}

// encoder_init prepares e to encode with allocator, reserving cap_hint
// bytes of capacity when cap_hint is positive (negative hints count as
// 0). If e already holds a buffer it is released first. Pair with
// encoder_destroy.
@(require_results)
encoder_init :: proc(e: ^Encoder, cap_hint: int = 0, allocator := context.allocator) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if raw_data(e.buf) != nil {
		delete(e.buf)
	}
	fresh: [dynamic]u8
	fresh.allocator = allocator
	e.buf = fresh
	if cap_hint > 0 {
		if rerr := reserve(&e.buf, cap_hint); rerr != nil {
			return .Alloc_Failed
		}
	}
	return .None
}

// encoder_destroy releases the buffer owned by e and zeroes it.
// Destroying a nil or already-destroyed encoder is a no-op.
encoder_destroy :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	delete(e.buf)
	e.buf = {}
}

// encoder_reset empties e while keeping its capacity and allocator.
encoder_reset :: proc(e: ^Encoder) {
	if e == nil {
		return
	}
	clear(&e.buf)
}

// encoder_bytes returns a non-owning view of the bytes encoded so far.
// The view is invalidated by any later encode, reset, or destroy on e.
encoder_bytes :: proc(e: ^Encoder) -> []u8 {
	if e == nil {
		return nil
	}
	return e.buf[:]
}

// put_varint appends the unsigned varint encoding of v with no tag. It
// is the raw building block for packed repeated payloads and tags;
// prefer the tagged put_* procs for ordinary fields. The encoding is
// always minimal (canonical), even though the decoder also accepts
// padded forms by default.
@(require_results)
put_varint :: proc(e: ^Encoder, v: u64) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	x := v
	for x >= 0x80 {
		if err := append_byte(e, u8(x) | 0x80); err != .None {
			return err
		}
		x >>= 7
	}
	return append_byte(e, u8(x))
}

// put_tag writes the tag varint for field and wire. It rejects field
// numbers outside 1..=MAX_FIELD_NUMBER (including the reserved
// 19000..19999 range) and the deprecated group wire types, writing
// nothing in that case.
@(require_results)
put_tag :: proc(e: ^Encoder, field: u32, wire: Wire_Type) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if !valid_field_number(field) {
		return .Invalid_Field_Number
	}
	if !valid_wire_type(wire) {
		return .Invalid_Wire_Type
	}
	return put_varint(e, tag_value(field, wire))
}

// put_uint64 writes v as a varint field (wire type Varint).
@(require_results)
put_uint64 :: proc(e: ^Encoder, field: u32, v: u64) -> Error {
	if err := put_tag(e, field, .Varint); err != .None {
		return err
	}
	return put_varint(e, v)
}

// put_uint32 writes v as a varint field (wire type Varint).
@(require_results)
put_uint32 :: proc(e: ^Encoder, field: u32, v: u32) -> Error {
	return put_uint64(e, field, u64(v))
}

// put_int64 writes v as a varint field. Negative values encode as the
// 10-byte two's-complement varint, exactly as the spec requires.
@(require_results)
put_int64 :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	return put_uint64(e, field, u64(v))
}

// put_int32 writes v as a varint field, sign-extended to 64 bits first,
// so negative int32 values take the same 10 bytes as int64 negatives.
@(require_results)
put_int32 :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	return put_uint64(e, field, u64(i64(v)))
}

// put_sint64 writes v zigzag-encoded as a varint field.
@(require_results)
put_sint64 :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	return put_uint64(e, field, zigzag64_encode(v))
}

// put_sint32 writes v zigzag-encoded (32-bit form) as a varint field.
@(require_results)
put_sint32 :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	return put_uint64(e, field, u64(zigzag32_encode(v)))
}

// put_bool writes v as a varint field (0 or 1).
@(require_results)
put_bool :: proc(e: ^Encoder, field: u32, v: bool) -> Error {
	return put_uint64(e, field, 1 if v else 0)
}

// put_enum writes an enum value as an int32 varint field, sign-extended
// like put_int32; negative enum values therefore take 10 bytes.
@(require_results)
put_enum :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	return put_int32(e, field, v)
}

// put_fixed64 writes v as a fixed64 field (wire type I64, little-endian).
@(require_results)
put_fixed64 :: proc(e: ^Encoder, field: u32, v: u64) -> Error {
	if err := put_tag(e, field, .I64); err != .None {
		return err
	}
	return append_u64_le(e, v)
}

// put_sfixed64 writes v as an sfixed64 field (wire type I64).
@(require_results)
put_sfixed64 :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	return put_fixed64(e, field, u64(v))
}

// put_double writes v as a double field (wire type I64).
@(require_results)
put_double :: proc(e: ^Encoder, field: u32, v: f64) -> Error {
	return put_fixed64(e, field, transmute(u64)v)
}

// put_fixed32 writes v as a fixed32 field (wire type I32, little-endian).
@(require_results)
put_fixed32 :: proc(e: ^Encoder, field: u32, v: u32) -> Error {
	if err := put_tag(e, field, .I32); err != .None {
		return err
	}
	return append_u32_le(e, v)
}

// put_sfixed32 writes v as an sfixed32 field (wire type I32).
@(require_results)
put_sfixed32 :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	return put_fixed32(e, field, u32(v))
}

// put_float writes v as a float field (wire type I32).
@(require_results)
put_float :: proc(e: ^Encoder, field: u32, v: f32) -> Error {
	return put_fixed32(e, field, transmute(u32)v)
}

// put_bytes writes data as a length-delimited field (wire type Len).
@(require_results)
put_bytes :: proc(e: ^Encoder, field: u32, data: []u8) -> Error {
	if err := put_tag(e, field, .Len); err != .None {
		return err
	}
	if err := put_varint(e, u64(len(data))); err != .None {
		return err
	}
	return append_slice(e, data)
}

// put_string writes s as a length-delimited field. An s that is not
// valid UTF-8 is rejected with Invalid_Utf8 before anything is written.
@(require_results)
put_string :: proc(e: ^Encoder, field: u32, s: string) -> Error {
	if !valid_utf8(s) && e != nil {
		return .Invalid_Utf8
	}
	return put_bytes(e, field, transmute([]u8)s)
}

// put_message writes an already-encoded nested message payload as a
// length-delimited field (wire type Len).
@(require_results)
put_message :: proc(e: ^Encoder, field: u32, payload: []u8) -> Error {
	return put_bytes(e, field, payload)
}

// begin_len_field writes the tag for a length-delimited field plus a
// one-byte placeholder for the length varint, returning the placeholder
// index (the mark) for end_len_field. A mark of -1 means the
// placeholder could not be written and end_len_field will fail.
@(private = "package", require_results)
begin_len_field :: proc(e: ^Encoder, field: u32) -> (int, Error) {
	if err := put_tag(e, field, .Len); err != .None {
		return -1, err
	}
	mark := len(e.buf)
	if err := append_byte(e, 0); err != .None {
		return -1, err
	}
	return mark, .None
}

// end_len_field closes a field opened by begin_len_field at mark: it
// computes the payload length and backfills its varint into the
// reserved slot, shifting the payload right exactly once when the
// length needs more than the one reserved byte. Marks must close in
// last-in-first-out order. An invalid mark yields Length_Overflow.
@(private = "package", require_results)
end_len_field :: proc(e: ^Encoder, mark: int) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	if mark < 0 || mark >= len(e.buf) {
		return .Length_Overflow
	}
	payload_len := len(e.buf) - (mark + 1)
	need := varint_len(u64(payload_len))
	extra := need - 1
	if extra > 0 {
		old_len := len(e.buf)
		if rerr := reserve(&e.buf, old_len + extra); rerr != nil {
			return .Alloc_Failed
		}
		if rerr := resize(&e.buf, old_len + extra); rerr != nil {
			return .Alloc_Failed
		}
		for i := old_len - 1; i >= mark + 1; i -= 1 {
			e.buf[i + extra] = e.buf[i]
		}
	}
	x := u64(payload_len)
	for i in 0 ..< need {
		b := u8(x)
		if i < need - 1 {
			b |= 0x80
		}
		e.buf[mark + i] = b
		x >>= 7
	}
	return .None
}

// message_begin opens a nested message field: it writes the tag and
// reserves the length slot, returning the mark for message_end. Nested
// messages written this way cost no extra pass and no size computation;
// see end_len_field for the backfill rule.
@(require_results)
message_begin :: proc(e: ^Encoder, field: u32) -> (int, Error) {
	return begin_len_field(e, field)
}

// message_end closes the nested message opened at mark, backfilling its
// length prefix.
@(require_results)
message_end :: proc(e: ^Encoder, mark: int) -> Error {
	return end_len_field(e, mark)
}

// packed_begin opens a packed repeated field with the same reserve-and-
// backfill discipline as message_begin. Append bare values (put_varint,
// put_fixed32 payloads via the raw helpers' field-less cores) between
// packed_begin and packed_end. Use the put_packed_* procs to write a
// whole slice in one call instead.
@(require_results)
packed_begin :: proc(e: ^Encoder, field: u32) -> (int, Error) {
	return begin_len_field(e, field)
}

// packed_end closes the packed field opened at mark.
@(require_results)
packed_end :: proc(e: ^Encoder, mark: int) -> Error {
	return end_len_field(e, mark)
}

// put_packed_uint64 writes values as one packed repeated varint field.
// An empty slice still writes the field, with a zero length.
@(require_results)
put_packed_uint64 :: proc(e: ^Encoder, field: u32, values: []u64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, v); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_uint32 writes values as one packed repeated varint field.
@(require_results)
put_packed_uint32 :: proc(e: ^Encoder, field: u32, values: []u32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, u64(v)); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_int32 writes values as one packed repeated varint field,
// sign-extending each value like put_int32.
@(require_results)
put_packed_int32 :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, u64(i64(v))); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_int64 writes values as one packed repeated varint field.
@(require_results)
put_packed_int64 :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, u64(v)); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_sint32 writes values zigzag-encoded as one packed field.
@(require_results)
put_packed_sint32 :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, u64(zigzag32_encode(v))); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_sint64 writes values zigzag-encoded as one packed field.
@(require_results)
put_packed_sint64 :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, zigzag64_encode(v)); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_bool writes values as packed 0/1 varints in one field.
@(require_results)
put_packed_bool :: proc(e: ^Encoder, field: u32, values: []bool) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := put_varint(e, 1 if v else 0); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_enum writes values as packed int32 varints in one field.
@(require_results)
put_packed_enum :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	return put_packed_int32(e, field, values)
}

// put_packed_fixed32 writes values as packed little-endian words.
@(require_results)
put_packed_fixed32 :: proc(e: ^Encoder, field: u32, values: []u32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u32_le(e, v); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_sfixed32 writes values as packed little-endian words.
@(require_results)
put_packed_sfixed32 :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u32_le(e, u32(v)); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_float writes values as packed little-endian float words.
@(require_results)
put_packed_float :: proc(e: ^Encoder, field: u32, values: []f32) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u32_le(e, transmute(u32)v); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_fixed64 writes values as packed little-endian words.
@(require_results)
put_packed_fixed64 :: proc(e: ^Encoder, field: u32, values: []u64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u64_le(e, v); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_sfixed64 writes values as packed little-endian words.
@(require_results)
put_packed_sfixed64 :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u64_le(e, u64(v)); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}

// put_packed_double writes values as packed little-endian words.
@(require_results)
put_packed_double :: proc(e: ^Encoder, field: u32, values: []f64) -> Error {
	mark, berr := packed_begin(e, field)
	if berr != .None {
		return berr
	}
	for v in values {
		if err := append_u64_le(e, transmute(u64)v); err != .None {
			return err
		}
	}
	return packed_end(e, mark)
}
