// High-level reflection-based BCS marshaler.
//
// Odin structs encode fields in declaration order. Slices and dynamic arrays
// encode as ULEB128 length-prefixed sequences; fixed arrays encode as the
// concatenation of their elements with no prefix. Maybe(T) encodes as a BCS
// Option. A multi-variant Odin union encodes as a BCS enum: the variant index
// is the position of the variant in Type_Info_Union.variants (declaration
// order), written as ULEB128, followed by the variant payload.
package bcs

import "base:runtime"
import "core:mem"
import "core:reflect"

@(private)
Marshal_Ctx :: struct {
	enc:   Encoder,
	depth: int,
}

@(private, require_results)
is_byte_type :: proc(ti: ^runtime.Type_Info) -> bool {
	base := runtime.type_info_base(ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Integer:
		return !v.signed && base.size == 1
	}
	return false
}

@(private, require_results)
is_maybe_union :: proc(info: ^runtime.Type_Info_Union) -> bool {
	return len(info.variants) == 1 && !info.no_nil
}

@(private, require_results)
marshal_integer :: proc(ctx: ^Marshal_Ctx, dst: any, info: ^runtime.Type_Info_Integer, size: int) -> Error {
	if info.signed {
		switch size {
		case 1:
			return put_i8(&ctx.enc, (^i8)(dst.data)^)
		case 2:
			return put_i16(&ctx.enc, (^i16)(dst.data)^)
		case 4:
			return put_i32(&ctx.enc, (^i32)(dst.data)^)
		case 8:
			return put_i64(&ctx.enc, (^i64)(dst.data)^)
		case 16:
			return put_i128(&ctx.enc, (^i128)(dst.data)^)
		}
		return .Unsupported_Type
	}
	switch size {
	case 1:
		return put_u8(&ctx.enc, (^u8)(dst.data)^)
	case 2:
		return put_u16(&ctx.enc, (^u16)(dst.data)^)
	case 4:
		return put_u32(&ctx.enc, (^u32)(dst.data)^)
	case 8:
		return put_u64(&ctx.enc, (^u64)(dst.data)^)
	case 16:
		return put_u128(&ctx.enc, (^u128)(dst.data)^)
	}
	return .Unsupported_Type
}

@(private, require_results)
marshal_string :: proc(ctx: ^Marshal_Ctx, dst: any, info: ^runtime.Type_Info_String) -> Error {
	if info.is_cstring || info.encoding != .UTF_8 {
		return .Unsupported_Type
	}
	return put_string(&ctx.enc, (^string)(dst.data)^)
}

@(private, require_results)
marshal_array :: proc(ctx: ^Marshal_Ctx, dst: any, info: ^runtime.Type_Info_Array) -> Error {
	if is_byte_type(info.elem) {
		return put_raw(&ctx.enc, mem.byte_slice(dst.data, info.count))
	}
	for i in 0 ..< info.count {
		elem_ptr := rawptr(uintptr(dst.data) + uintptr(i * info.elem_size))
		if err := marshal_any(ctx, any{elem_ptr, info.elem.id}); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
marshal_sequence :: proc(
	ctx: ^Marshal_Ctx,
	data: rawptr,
	count: int,
	elem: ^runtime.Type_Info,
	elem_size: int,
) -> Error {
	if err := put_seq_len(&ctx.enc, count); err != .None {
		return err
	}
	if count == 0 {
		return .None
	}
	if is_byte_type(elem) {
		return put_raw(&ctx.enc, mem.byte_slice(data, count))
	}
	for i in 0 ..< count {
		elem_ptr := rawptr(uintptr(data) + uintptr(i * elem_size))
		if err := marshal_any(ctx, any{elem_ptr, elem.id}); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
marshal_struct_fields :: proc(ctx: ^Marshal_Ctx, base: rawptr, info: ^runtime.Type_Info_Struct) -> Error {
	for i in 0 ..< int(info.field_count) {
		name := info.names[i]
		if name == "_" && .Using not_in info.field_flags[i] {
			continue
		}
		field_ptr := rawptr(uintptr(base) + info.offsets[i])
		if name == "_" && .Using in info.field_flags[i] {
			fbase := runtime.type_info_base(info.types[i])
			if sub, ok := fbase.variant.(^runtime.Type_Info_Struct); ok {
				if err := marshal_struct_fields(ctx, field_ptr, sub); err != .None {
					return err
				}
				continue
			}
		}
		if err := marshal_any(ctx, any{field_ptr, info.types[i].id}); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
marshal_struct :: proc(ctx: ^Marshal_Ctx, dst: any, info: ^runtime.Type_Info_Struct) -> Error {
	if .raw_union in info.flags {
		return .Unsupported_Type
	}
	if ctx.depth >= MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	ctx.depth += 1
	defer ctx.depth -= 1
	return marshal_struct_fields(ctx, dst.data, info)
}

@(private, require_results)
marshal_union :: proc(ctx: ^Marshal_Ctx, dst: any, info: ^runtime.Type_Info_Union) -> Error {
	if len(info.variants) == 0 {
		return .Unsupported_Type
	}
	if is_maybe_union(info) {
		if reflect.type_info_union_is_pure_maybe(info^) {
			if (^rawptr)(dst.data)^ == nil {
				return put_option_tag(&ctx.enc, false)
			}
			if err := put_option_tag(&ctx.enc, true); err != .None {
				return err
			}
			return marshal_any(ctx, any{dst.data, info.variants[0].id})
		}
		tag := reflect.get_union_variant_raw_tag(dst)
		if tag == 0 {
			return put_option_tag(&ctx.enc, false)
		}
		if tag != 1 {
			return .Invalid_Variant
		}
		if err := put_option_tag(&ctx.enc, true); err != .None {
			return err
		}
		return marshal_any(ctx, any{dst.data, info.variants[0].id})
	}
	if ctx.depth >= MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	ctx.depth += 1
	defer ctx.depth -= 1
	vid := reflect.union_variant_typeid(dst)
	if vid == nil {
		return .Missing_Value
	}
	index := -1
	for variant, i in info.variants {
		if variant.id == vid {
			index = i
			break
		}
	}
	if index < 0 {
		return .Invalid_Variant
	}
	if err := put_variant(&ctx.enc, u32(index)); err != .None {
		return err
	}
	return marshal_any(ctx, any{dst.data, vid})
}

@(private, require_results)
marshal_any :: proc(ctx: ^Marshal_Ctx, dst: any) -> Error {
	if dst == nil || dst.data == nil || dst.id == nil {
		return .Missing_Value
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Boolean:
		return put_bool(&ctx.enc, (^bool)(dst.data)^)
	case ^runtime.Type_Info_Integer:
		return marshal_integer(ctx, dst, v, ti.size)
	case ^runtime.Type_Info_String:
		return marshal_string(ctx, dst, v)
	case ^runtime.Type_Info_Array:
		return marshal_array(ctx, dst, v)
	case ^runtime.Type_Info_Slice:
		raw := (^mem.Raw_Slice)(dst.data)
		return marshal_sequence(ctx, raw.data, raw.len, v.elem, v.elem_size)
	case ^runtime.Type_Info_Dynamic_Array:
		raw := (^mem.Raw_Dynamic_Array)(dst.data)
		return marshal_sequence(ctx, raw.data, raw.len, v.elem, v.elem_size)
	case ^runtime.Type_Info_Struct:
		return marshal_struct(ctx, dst, v)
	case ^runtime.Type_Info_Union:
		return marshal_union(ctx, dst, v)
	case ^runtime.Type_Info_Enum:
		base := runtime.type_info_base(v.base)
		return marshal_any(ctx, any{dst.data, base.id})
	case:
		return .Unsupported_Type
	}
}

// marshal encodes v into a fresh BCS byte slice owned by the caller, who
// releases it with delete(result, allocator). Structs, slices, dynamic
// arrays, fixed arrays, Maybe(T), unions, strings, booleans, fixed-width
// integers (signed and unsigned), and C-style Odin enums are supported.
// Pointers, maps, floats, runes, and cstrings yield Unsupported_Type.
@(require_results)
marshal :: proc(v: any, allocator := context.allocator) -> ([]u8, Error) {
	if v == nil || v.data == nil || v.id == nil {
		return nil, .Missing_Value
	}
	ctx: Marshal_Ctx
	if err := encoder_init(&ctx.enc, 0, allocator); err != .None {
		return nil, err
	}
	defer encoder_destroy(&ctx.enc)
	if err := marshal_any(&ctx, v); err != .None {
		return nil, err
	}
	return encoder_finish(&ctx.enc, allocator)
}
