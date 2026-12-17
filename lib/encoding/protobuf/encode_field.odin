// Proto3 implicit-presence helpers: each put_*_field writes its field
// only when the value differs from the proto3 default (0, false, "",
// empty), and writes nothing at all for a default value. Message fields
// have explicit presence, so put_message_field takes a separate
// present flag and writes even an empty payload when present.
package protobuf

// put_uint64_field writes v unless v is 0.
@(require_results)
put_uint64_field :: proc(e: ^Encoder, field: u32, v: u64) -> Error {
	if v == 0 {
		return .None
	}
	return put_uint64(e, field, v)
}

// put_uint32_field writes v unless v is 0.
@(require_results)
put_uint32_field :: proc(e: ^Encoder, field: u32, v: u32) -> Error {
	if v == 0 {
		return .None
	}
	return put_uint32(e, field, v)
}

// put_int64_field writes v unless v is 0.
@(require_results)
put_int64_field :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	if v == 0 {
		return .None
	}
	return put_int64(e, field, v)
}

// put_int32_field writes v unless v is 0.
@(require_results)
put_int32_field :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	if v == 0 {
		return .None
	}
	return put_int32(e, field, v)
}

// put_sint64_field writes v unless v is 0.
@(require_results)
put_sint64_field :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	if v == 0 {
		return .None
	}
	return put_sint64(e, field, v)
}

// put_sint32_field writes v unless v is 0.
@(require_results)
put_sint32_field :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	if v == 0 {
		return .None
	}
	return put_sint32(e, field, v)
}

// put_bool_field writes v unless v is false.
@(require_results)
put_bool_field :: proc(e: ^Encoder, field: u32, v: bool) -> Error {
	if !v {
		return .None
	}
	return put_bool(e, field, v)
}

// put_enum_field writes v unless v is 0.
@(require_results)
put_enum_field :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	if v == 0 {
		return .None
	}
	return put_enum(e, field, v)
}

// put_fixed64_field writes v unless v is 0.
@(require_results)
put_fixed64_field :: proc(e: ^Encoder, field: u32, v: u64) -> Error {
	if v == 0 {
		return .None
	}
	return put_fixed64(e, field, v)
}

// put_sfixed64_field writes v unless v is 0.
@(require_results)
put_sfixed64_field :: proc(e: ^Encoder, field: u32, v: i64) -> Error {
	if v == 0 {
		return .None
	}
	return put_sfixed64(e, field, v)
}

// put_double_field writes v unless v is 0.0 (negative zero counts as
// zero by equality and is likewise omitted).
@(require_results)
put_double_field :: proc(e: ^Encoder, field: u32, v: f64) -> Error {
	if v == 0 {
		return .None
	}
	return put_double(e, field, v)
}

// put_fixed32_field writes v unless v is 0.
@(require_results)
put_fixed32_field :: proc(e: ^Encoder, field: u32, v: u32) -> Error {
	if v == 0 {
		return .None
	}
	return put_fixed32(e, field, v)
}

// put_sfixed32_field writes v unless v is 0.
@(require_results)
put_sfixed32_field :: proc(e: ^Encoder, field: u32, v: i32) -> Error {
	if v == 0 {
		return .None
	}
	return put_sfixed32(e, field, v)
}

// put_float_field writes v unless v is 0.0.
@(require_results)
put_float_field :: proc(e: ^Encoder, field: u32, v: f32) -> Error {
	if v == 0 {
		return .None
	}
	return put_float(e, field, v)
}

// put_bytes_field writes data unless data is empty.
@(require_results)
put_bytes_field :: proc(e: ^Encoder, field: u32, data: []u8) -> Error {
	if len(data) == 0 {
		return .None
	}
	return put_bytes(e, field, data)
}

// put_string_field writes s unless s is empty.
@(require_results)
put_string_field :: proc(e: ^Encoder, field: u32, s: string) -> Error {
	if len(s) == 0 {
		return .None
	}
	return put_string(e, field, s)
}

// put_message_field writes payload when present is true, including an
// empty payload (which encodes a present-but-empty message). When
// present is false it writes nothing: message fields are the one proto3
// field kind with explicit presence.
@(require_results)
put_message_field :: proc(e: ^Encoder, field: u32, payload: []u8, present: bool) -> Error {
	if !present {
		return .None
	}
	return put_message(e, field, payload)
}

// put_packed_uint64_field writes values unless the slice is empty.
@(require_results)
put_packed_uint64_field :: proc(e: ^Encoder, field: u32, values: []u64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_uint64(e, field, values)
}

// put_packed_uint32_field writes values unless the slice is empty.
@(require_results)
put_packed_uint32_field :: proc(e: ^Encoder, field: u32, values: []u32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_uint32(e, field, values)
}

// put_packed_int32_field writes values unless the slice is empty.
@(require_results)
put_packed_int32_field :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_int32(e, field, values)
}

// put_packed_int64_field writes values unless the slice is empty.
@(require_results)
put_packed_int64_field :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_int64(e, field, values)
}

// put_packed_sint32_field writes values unless the slice is empty.
@(require_results)
put_packed_sint32_field :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_sint32(e, field, values)
}

// put_packed_sint64_field writes values unless the slice is empty.
@(require_results)
put_packed_sint64_field :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_sint64(e, field, values)
}

// put_packed_bool_field writes values unless the slice is empty.
@(require_results)
put_packed_bool_field :: proc(e: ^Encoder, field: u32, values: []bool) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_bool(e, field, values)
}

// put_packed_enum_field writes values unless the slice is empty.
@(require_results)
put_packed_enum_field :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_enum(e, field, values)
}

// put_packed_fixed32_field writes values unless the slice is empty.
@(require_results)
put_packed_fixed32_field :: proc(e: ^Encoder, field: u32, values: []u32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_fixed32(e, field, values)
}

// put_packed_sfixed32_field writes values unless the slice is empty.
@(require_results)
put_packed_sfixed32_field :: proc(e: ^Encoder, field: u32, values: []i32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_sfixed32(e, field, values)
}

// put_packed_float_field writes values unless the slice is empty.
@(require_results)
put_packed_float_field :: proc(e: ^Encoder, field: u32, values: []f32) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_float(e, field, values)
}

// put_packed_fixed64_field writes values unless the slice is empty.
@(require_results)
put_packed_fixed64_field :: proc(e: ^Encoder, field: u32, values: []u64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_fixed64(e, field, values)
}

// put_packed_sfixed64_field writes values unless the slice is empty.
@(require_results)
put_packed_sfixed64_field :: proc(e: ^Encoder, field: u32, values: []i64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_sfixed64(e, field, values)
}

// put_packed_double_field writes values unless the slice is empty.
@(require_results)
put_packed_double_field :: proc(e: ^Encoder, field: u32, values: []f64) -> Error {
	if len(values) == 0 {
		return .None
	}
	return put_packed_double(e, field, values)
}
