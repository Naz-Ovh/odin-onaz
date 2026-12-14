// High-level marshaling of Odin structs to proto3 wire bytes.
//
// A struct field participates when it carries a `pb:"n[,option...]"`
// tag; untagged fields and `pb:"-"` are skipped. Scalar fields follow
// proto3 implicit presence (zero values are omitted) unless wrapped in
// Maybe(T) or a pointer, which makes presence explicit: a present
// Maybe encodes even a zero value, an absent one encodes nothing.
// Nested struct fields (and present pointers/Maybes to structs) always
// encode, even when empty, because message fields have explicit
// presence in proto3. Repeated numeric fields encode unpacked unless
// the tag says `packed`; the decoder accepts both forms either way.
package protobuf

import "base:runtime"
import "core:mem"
import "onaz:encoding/codec"

// marshal encodes the struct value v (or a pointer to one) into a
// freshly allocated byte slice the caller releases with
// delete(result, allocator). Fields are written in field-number order.
@(require_results)
marshal :: proc(v: any, allocator := context.allocator) -> ([]u8, Error) {
	e: Encoder
	if err := encoder_init(&e, 64, allocator); err != .None {
		return nil, err
	}
	defer encoder_destroy(&e)
	if err := marshal_into(&e, v); err != .None {
		return nil, err
	}
	src := encoder_bytes(&e)
	out, oerr := make([]u8, len(src), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, src)
	return out, .None
}

// marshal_into appends the encoding of struct v to an existing
// encoder, so callers can compose a message into a larger buffer (for
// example a Hedera TransactionBody field inside a SignedTransaction)
// without a temporary copy. On error the encoder may hold partial
// bytes; reset or destroy it before reuse.
@(require_results)
marshal_into :: proc(e: ^Encoder, v: any) -> Error {
	if e == nil {
		return .Alloc_Failed
	}
	unwrapped, is_null := codec.unwrap_nullable(v)
	if is_null {
		return .Unsupported_Type
	}
	ti := runtime.type_info_base(type_info_of(unwrapped.id))
	if _, is_struct := ti.variant.(^runtime.Type_Info_Struct); !is_struct {
		return .Unsupported_Type
	}
	return marshal_struct(e, unwrapped, 0)
}

// marshal_struct writes every tagged field of struct value v.
@(private = "package", require_results)
marshal_struct :: proc(e: ^Encoder, v: any, depth: int) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	fields, cerr := pb_collect_fields(v.id)
	if cerr != .None {
		return cerr
	}
	defer delete(fields)
	for meta in fields {
		shape, rerr := pb_resolve(meta)
		if rerr != .None {
			return rerr
		}
		fv := any{rawptr(uintptr(v.data) + meta.offset), meta.ti.id}
		if err := marshal_field(e, meta, shape, fv, depth); err != .None {
			return err
		}
	}
	return .None
}

// marshal_field handles the presence wrapper (Maybe or pointer) before
// delegating to marshal_value with forced presence when wrapped.
@(private = "package", require_results)
marshal_field :: proc(e: ^Encoder, meta: Pb_Field_Meta, shape: Pb_Field_Shape, fv: any, depth: int) -> Error {
	if shape.presence {
		unwrapped, is_null := codec.unwrap_nullable(fv)
		if is_null {
			return .None
		}
		return marshal_value(e, meta.num, shape, unwrapped, true, depth)
	}
	return marshal_value(e, meta.num, shape, fv, false, depth)
}

// marshal_value writes one field value. force=true (explicit presence)
// disables proto3 default omission for scalars, strings, and bytes.
@(private = "package", require_results)
marshal_value :: proc(e: ^Encoder, field: u32, shape: Pb_Field_Shape, v: any, force: bool, depth: int) -> Error {
	if shape.repeated {
		return marshal_repeated(e, field, shape, v, force, depth)
	}
	switch shape.kind {
	case .Bytes:
		data := pb_bytes_view(v)
		if len(data) == 0 && !force {
			return .None
		}
		return put_bytes(e, field, data)
	case .String:
		s := pb_string_view(v)
		if len(s) == 0 && !force {
			return .None
		}
		return put_string(e, field, s)
	case .Message:
		if depth + 1 > MAX_DEPTH {
			return .Max_Depth_Exceeded
		}
		mark, berr := message_begin(e, field)
		if berr != .None {
			return berr
		}
		if err := marshal_struct(e, v, depth + 1); err != .None {
			return err
		}
		return message_end(e, mark)
	case .Uint, .Int, .Sint, .Bool, .Enum, .Fixed32, .Sfixed32, .Fixed64, .Sfixed64, .Float, .Double:
		if !force && pb_scalar_is_default(shape, v) {
			return .None
		}
		return marshal_scalar_tagged(e, field, shape, v)
	}
	return .None
}

// marshal_repeated writes every element of a slice/dynamic/array
// field, packed into one length-delimited field when the tag asked for
// packed encoding.
@(private = "package", require_results)
marshal_repeated :: proc(e: ^Encoder, field: u32, shape: Pb_Field_Shape, v: any, force: bool, depth: int) -> Error {
	ti := runtime.type_info_base(type_info_of(v.id))
	base, count, elem := codec.sequence_raw_view(v, ti)
	if elem == nil {
		return .Unsupported_Type
	}
	if count == 0 {
		if force && shape.packed {
			mark, berr := packed_begin(e, field)
			if berr != .None {
				return berr
			}
			return packed_end(e, mark)
		}
		return .None
	}
	if shape.packed {
		mark, berr := packed_begin(e, field)
		if berr != .None {
			return berr
		}
		for i in 0 ..< count {
			ev := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
			if err := marshal_scalar_bare(e, shape, ev); err != .None {
				return err
			}
		}
		return packed_end(e, mark)
	}
	for i in 0 ..< count {
		ev := any{rawptr(uintptr(base) + uintptr(i * elem.size)), elem.id}
		if err := marshal_value(e, field, single_shape(shape), ev, true, depth); err != .None {
			return err
		}
	}
	return .None
}

// single_shape strips repetition/packing from a repeated field shape
// so one element encodes exactly like a singular field (with forced
// presence, since repeated elements are always written).
@(private = "package", require_results)
single_shape :: proc(shape: Pb_Field_Shape) -> Pb_Field_Shape {
	out := shape
	out.repeated = false
	out.packed = false
	out.presence = false
	return out
}

// pb_bytes_view exposes a []u8/[dynamic]u8/[N]u8 value as a byte slice.
@(private = "package", require_results)
pb_bytes_view :: proc(v: any) -> []u8 {
	ti := runtime.type_info_base(type_info_of(v.id))
	base, count, _ := codec.sequence_raw_view(v, ti)
	if count == 0 || base == nil {
		return nil
	}
	raw := mem.Raw_Slice{data = base, len = count}
	return transmute([]u8)raw
}

// pb_string_view reads a string (or cstring) value.
@(private = "package", require_results)
pb_string_view :: proc(v: any) -> string {
	ti := runtime.type_info_base(type_info_of(v.id))
	if sti, is_str := ti.variant.(^runtime.Type_Info_String); is_str && sti.is_cstring {
		cs := (^cstring)(v.data)^
		return string(cs) if cs != nil else ""
	}
	return (^string)(v.data)^
}

// pb_scalar_is_default reports whether a scalar value equals its
// proto3 implicit-presence default.
@(private = "package", require_results)
pb_scalar_is_default :: proc(shape: Pb_Field_Shape, v: any) -> bool {
	switch shape.kind {
	case .Bool:
		return !(^bool)(v.data)^
	case .Float:
		return (^f32)(v.data)^ == 0
	case .Double:
		return (^f64)(v.data)^ == 0
	case .Uint, .Int, .Sint, .Enum, .Fixed32, .Sfixed32, .Fixed64, .Sfixed64:
		if shape.int_info == nil {
			return false
		}
		size := runtime.type_info_base(shape.scalar_ti).size
		iv, uv, signed, ok := codec.read_any_int(v.data, shape.int_info, size)
		return ok && ((signed && iv == 0) || (!signed && uv == 0))
	case .Bytes, .String, .Message:
		return false
	}
	return false
}

// pb_scalar_varint_raw extracts the raw unsigned varint payload for a
// varint-family scalar (uint/int/sint/bool/enum).
@(private = "package", require_results)
pb_scalar_varint_raw :: proc(shape: Pb_Field_Shape, v: any) -> (u64, Error) {
	if shape.kind == .Bool {
		return (1 if (^bool)(v.data)^ else 0), .None
	}
	if shape.int_info == nil {
		return 0, .Unsupported_Type
	}
	size := runtime.type_info_base(shape.scalar_ti).size
	iv, uv, signed, ok := codec.read_any_int(v.data, shape.int_info, size)
	if !ok {
		return 0, .Unsupported_Type
	}
	#partial switch shape.kind {
	case .Uint:
		return (u64(iv) if signed else uv), .None
	case .Int, .Enum:
		if signed {
			return u64(iv), .None
		}
		return uv, .None
	case .Sint:
		if !signed {
			return uv, .None
		}
		if size <= 4 {
			return u64(zigzag32_encode(i32(iv))), .None
		}
		return zigzag64_encode(iv), .None
	}
	return 0, .Unsupported_Type
}

// pb_scalar_fixed_bits extracts the raw bits for a fixed-width scalar.
@(private = "package", require_results)
pb_scalar_fixed_bits :: proc(shape: Pb_Field_Shape, v: any, wide: bool) -> (u64, Error) {
	if shape.int_info == nil {
		return 0, .Unsupported_Type
	}
	size := runtime.type_info_base(shape.scalar_ti).size
	iv, uv, signed, ok := codec.read_any_int(v.data, shape.int_info, size)
	if !ok {
		return 0, .Unsupported_Type
	}
	if signed {
		return u64(iv), .None
	}
	return uv, .None
}

// marshal_scalar_tagged writes one scalar with its tag.
@(private = "package", require_results)
marshal_scalar_tagged :: proc(e: ^Encoder, field: u32, shape: Pb_Field_Shape, v: any) -> Error {
	switch shape.kind {
	case .Uint, .Int, .Sint, .Bool, .Enum:
		raw, rerr := pb_scalar_varint_raw(shape, v)
		if rerr != .None {
			return rerr
		}
		return put_uint64(e, field, raw)
	case .Fixed32, .Sfixed32:
		bits, berr := pb_scalar_fixed_bits(shape, v, false)
		if berr != .None {
			return berr
		}
		return put_fixed32(e, field, u32(bits))
	case .Fixed64, .Sfixed64:
		bits, berr := pb_scalar_fixed_bits(shape, v, true)
		if berr != .None {
			return berr
		}
		return put_fixed64(e, field, bits)
	case .Float:
		return put_float(e, field, (^f32)(v.data)^)
	case .Double:
		return put_double(e, field, (^f64)(v.data)^)
	case .Bytes, .String, .Message:
		return .Unsupported_Type
	}
	return .Unsupported_Type
}

// marshal_scalar_bare writes one scalar with no tag, for packed fields.
@(private = "package", require_results)
marshal_scalar_bare :: proc(e: ^Encoder, shape: Pb_Field_Shape, v: any) -> Error {
	switch shape.kind {
	case .Uint, .Int, .Sint, .Bool, .Enum:
		raw, rerr := pb_scalar_varint_raw(shape, v)
		if rerr != .None {
			return rerr
		}
		return put_varint(e, raw)
	case .Fixed32, .Sfixed32:
		bits, berr := pb_scalar_fixed_bits(shape, v, false)
		if berr != .None {
			return berr
		}
		return append_u32_le(e, u32(bits))
	case .Fixed64, .Sfixed64:
		bits, berr := pb_scalar_fixed_bits(shape, v, true)
		if berr != .None {
			return berr
		}
		return append_u64_le(e, bits)
	case .Float:
		return append_u32_le(e, transmute(u32)(^f32)(v.data)^)
	case .Double:
		return append_u64_le(e, transmute(u64)(^f64)(v.data)^)
	case .Bytes, .String, .Message:
		return .Unsupported_Type
	}
	return .Unsupported_Type
}
