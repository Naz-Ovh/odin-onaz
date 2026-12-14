// High-level reflection-based BCS unmarshaler.
//
// Decoding allocates strings, slices, and dynamic arrays with the caller's
// allocator. Every allocation is logged; if decoding or the trailing-byte
// check fails, all partial allocations are freed and the destination is
// zeroed before returning. On success the caller owns the decoded strings
// and slices and frees them with delete(value, allocator).
package bcs

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:unicode/utf8"

@(private)
Unmarshal_Ctx :: struct {
	dec:   Decoder,
	alloc: runtime.Allocator,
	log:   [dynamic]rawptr,
}

@(private, require_results)
log_add :: proc(ctx: ^Unmarshal_Ctx, ptr: rawptr) -> Error {
	_, aerr := append(&ctx.log, ptr)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(private, require_results)
ctx_alloc_bytes :: proc(ctx: ^Unmarshal_Ctx, size, align: int) -> ([]u8, Error) {
	if size < 0 {
		return nil, .Length_Overflow
	}
	if size == 0 {
		return nil, .None
	}
	buf, aerr := mem.alloc_bytes(size, max(align, 1), ctx.alloc)
	if aerr != nil {
		return nil, .Alloc_Failed
	}
	ptr := rawptr(raw_data(buf))
	if err := log_add(ctx, ptr); err != .None {
		mem.free(ptr, ctx.alloc)
		return nil, err
	}
	return buf, .None
}

@(private, require_results)
unmarshal_integer :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_Integer, size: int) -> Error {
	if info.signed {
		switch size {
		case 1:
			v, err := get_i8(&ctx.dec)
			if err != .None {
				return err
			}
			(^i8)(dst.data)^ = v
			return .None
		case 2:
			v, err := get_i16(&ctx.dec)
			if err != .None {
				return err
			}
			(^i16)(dst.data)^ = v
			return .None
		case 4:
			v, err := get_i32(&ctx.dec)
			if err != .None {
				return err
			}
			(^i32)(dst.data)^ = v
			return .None
		case 8:
			v, err := get_i64(&ctx.dec)
			if err != .None {
				return err
			}
			(^i64)(dst.data)^ = v
			return .None
		case 16:
			v, err := get_i128(&ctx.dec)
			if err != .None {
				return err
			}
			(^i128)(dst.data)^ = v
			return .None
		}
		return .Unsupported_Type
	}
	switch size {
	case 1:
		v, err := get_u8(&ctx.dec)
		if err != .None {
			return err
		}
		(^u8)(dst.data)^ = v
		return .None
	case 2:
		v, err := get_u16(&ctx.dec)
		if err != .None {
			return err
		}
		(^u16)(dst.data)^ = v
		return .None
	case 4:
		v, err := get_u32(&ctx.dec)
		if err != .None {
			return err
		}
		(^u32)(dst.data)^ = v
		return .None
	case 8:
		v, err := get_u64(&ctx.dec)
		if err != .None {
			return err
		}
		(^u64)(dst.data)^ = v
		return .None
	case 16:
		v, err := get_u128(&ctx.dec)
		if err != .None {
			return err
		}
		(^u128)(dst.data)^ = v
		return .None
	}
	return .Unsupported_Type
}

@(private, require_results)
unmarshal_string :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_String) -> Error {
	if info.is_cstring || info.encoding != .UTF_8 {
		return .Unsupported_Type
	}
	s, err := get_string(&ctx.dec)
	if err != .None {
		return err
	}
	if !utf8.valid_string(s) {
		return .Invalid_UTF8
	}
	if len(s) == 0 {
		(^string)(dst.data)^ = ""
		return .None
	}
	buf, aerr := ctx_alloc_bytes(ctx, len(s), align_of(u8))
	if aerr != .None {
		return aerr
	}
	copy(buf, transmute([]u8)s)
	(^string)(dst.data)^ = string(buf)
	return .None
}

@(private, require_results)
unmarshal_array :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_Array) -> Error {
	if is_byte_type(info.elem) {
		raw, err := get_raw(&ctx.dec, info.count)
		if err != .None {
			return err
		}
		copy(mem.byte_slice(dst.data, info.count), raw)
		return .None
	}
	for i in 0 ..< info.count {
		elem_ptr := rawptr(uintptr(dst.data) + uintptr(i * info.elem_size))
		if err := unmarshal_any(ctx, any{elem_ptr, info.elem.id}); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
unmarshal_sequence :: proc(
	ctx: ^Unmarshal_Ctx,
	dst_data: rawptr,
	elem: ^runtime.Type_Info,
	elem_size: int,
) -> Error {
	n, err := get_seq_len(&ctx.dec)
	if err != .None {
		return err
	}
	if elem_size == 0 {
		raw := (^mem.Raw_Slice)(dst_data)
		raw^ = {data = nil, len = n}
		return .None
	}
	if n > max(int) / elem_size {
		return .Length_Overflow
	}
	total := n * elem_size
	var_data: rawptr
	if n > 0 {
		buf, aerr := ctx_alloc_bytes(ctx, total, max(elem.align, 1))
		if aerr != .None {
			return aerr
		}
		var_data = rawptr(raw_data(buf))
	}
	raw := (^mem.Raw_Slice)(dst_data)
	raw^ = {data = var_data, len = n}
	for i in 0 ..< n {
		elem_ptr := rawptr(uintptr(var_data) + uintptr(i * elem_size))
		if derr := unmarshal_any(ctx, any{elem_ptr, elem.id}); derr != .None {
			return derr
		}
	}
	return .None
}

@(private, require_results)
unmarshal_slice :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_Slice) -> Error {
	return unmarshal_sequence(ctx, dst.data, info.elem, info.elem_size)
}

@(private, require_results)
unmarshal_dynamic_array :: proc(
	ctx: ^Unmarshal_Ctx,
	dst: any,
	info: ^runtime.Type_Info_Dynamic_Array,
) -> Error {
	n, err := get_seq_len(&ctx.dec)
	if err != .None {
		return err
	}
	raw_dyn := (^mem.Raw_Dynamic_Array)(dst.data)
	raw_dyn^ = {}
	if info.elem_size == 0 {
		raw_dyn.len = n
		raw_dyn.cap = n
		raw_dyn.allocator = ctx.alloc
		return .None
	}
	if n > max(int) / info.elem_size {
		return .Length_Overflow
	}
	var_data: rawptr
	if n > 0 {
		buf, aerr := ctx_alloc_bytes(ctx, n * info.elem_size, max(info.elem.align, 1))
		if aerr != .None {
			return aerr
		}
		var_data = rawptr(raw_data(buf))
	}
	raw_dyn.data = var_data
	raw_dyn.len = n
	raw_dyn.cap = n
	raw_dyn.allocator = ctx.alloc
	for i in 0 ..< n {
		elem_ptr := rawptr(uintptr(var_data) + uintptr(i * info.elem_size))
		if derr := unmarshal_any(ctx, any{elem_ptr, info.elem.id}); derr != .None {
			return derr
		}
	}
	return .None
}

@(private, require_results)
unmarshal_struct_fields :: proc(ctx: ^Unmarshal_Ctx, base: rawptr, info: ^runtime.Type_Info_Struct) -> Error {
	for i in 0 ..< int(info.field_count) {
		name := info.names[i]
		if name == "_" && .Using not_in info.field_flags[i] {
			continue
		}
		field_ptr := rawptr(uintptr(base) + info.offsets[i])
		if name == "_" && .Using in info.field_flags[i] {
			fbase := runtime.type_info_base(info.types[i])
			if sub, ok := fbase.variant.(^runtime.Type_Info_Struct); ok {
				if err := unmarshal_struct_fields(ctx, field_ptr, sub); err != .None {
					return err
				}
				continue
			}
		}
		if err := unmarshal_any(ctx, any{field_ptr, info.types[i].id}); err != .None {
			return err
		}
	}
	return .None
}

@(private, require_results)
unmarshal_struct :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_Struct) -> Error {
	if .raw_union in info.flags {
		return .Unsupported_Type
	}
	if err := decoder_enter_container(&ctx.dec); err != .None {
		return err
	}
	defer decoder_leave_container(&ctx.dec)
	return unmarshal_struct_fields(ctx, dst.data, info)
}

@(private, require_results)
unmarshal_union :: proc(ctx: ^Unmarshal_Ctx, dst: any, info: ^runtime.Type_Info_Union) -> Error {
	if len(info.variants) == 0 {
		return .Unsupported_Type
	}
	if is_maybe_union(info) {
		present, err := get_option_tag(&ctx.dec)
		if err != .None {
			return err
		}
		if !present {
			mem.zero(dst.data, info.size)
			return .None
		}
		if reflect.type_info_union_is_pure_maybe(info^) {
			return .Unsupported_Type
		}
		inner := info.variants[0]
		mem.zero(dst.data, info.size)
		if derr := unmarshal_any(ctx, any{dst.data, inner.id}); derr != .None {
			return derr
		}
		reflect.set_union_variant_raw_tag(dst, 1)
		return .None
	}
	if err := decoder_enter_container(&ctx.dec); err != .None {
		return err
	}
	defer decoder_leave_container(&ctx.dec)
	index, err := get_variant(&ctx.dec)
	if err != .None {
		return err
	}
	if u64(index) >= u64(len(info.variants)) {
		return .Invalid_Variant
	}
	variant := info.variants[index]
	mem.zero(dst.data, info.size)
	if derr := unmarshal_any(ctx, any{dst.data, variant.id}); derr != .None {
		return derr
	}
	tag := i64(index)
	if !info.no_nil {
		tag += 1
	}
	reflect.set_union_variant_raw_tag(dst, tag)
	return .None
}

@(private, require_results)
unmarshal_any :: proc(ctx: ^Unmarshal_Ctx, dst: any) -> Error {
	if dst == nil || dst.data == nil || dst.id == nil {
		return .Invalid_Target
	}
	ti := runtime.type_info_base(type_info_of(dst.id))
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Boolean:
		b, err := get_bool(&ctx.dec)
		if err != .None {
			return err
		}
		(^bool)(dst.data)^ = b
		return .None
	case ^runtime.Type_Info_Integer:
		return unmarshal_integer(ctx, dst, v, ti.size)
	case ^runtime.Type_Info_String:
		return unmarshal_string(ctx, dst, v)
	case ^runtime.Type_Info_Array:
		return unmarshal_array(ctx, dst, v)
	case ^runtime.Type_Info_Slice:
		return unmarshal_slice(ctx, dst, v)
	case ^runtime.Type_Info_Dynamic_Array:
		return unmarshal_dynamic_array(ctx, dst, v)
	case ^runtime.Type_Info_Struct:
		return unmarshal_struct(ctx, dst, v)
	case ^runtime.Type_Info_Union:
		return unmarshal_union(ctx, dst, v)
	case ^runtime.Type_Info_Enum:
		base := runtime.type_info_base(v.base)
		return unmarshal_any(ctx, any{dst.data, base.id})
	case:
		return .Unsupported_Type
	}
}

@(private)
rollback_allocations :: proc(ctx: ^Unmarshal_Ctx) {
	for ptr in ctx.log {
		mem.free(ptr, ctx.alloc)
	}
}

// unmarshal decodes a BCS value from data into ptr and requires the input to
// be consumed completely (Trailing_Bytes otherwise). On error every partial
// allocation is freed and ptr's storage is zeroed. On success the caller owns
// any decoded strings and slices and frees them with delete(value, allocator).
@(require_results)
unmarshal :: proc(data: []u8, ptr: ^$T, allocator := context.allocator) -> Error {
	if ptr == nil {
		return .Invalid_Target
	}
	ctx: Unmarshal_Ctx
	ctx.dec = decoder_init(data)
	ctx.alloc = allocator
	log: [dynamic]rawptr
	log.allocator = allocator
	ctx.log = log
	defer delete(ctx.log)
	mem.zero(ptr, size_of(T))
	if err := unmarshal_any(&ctx, any{rawptr(ptr), typeid_of(T)}); err != .None {
		rollback_allocations(&ctx)
		mem.zero(ptr, size_of(T))
		return err
	}
	if err := finish(&ctx.dec); err != .None {
		rollback_allocations(&ctx)
		mem.zero(ptr, size_of(T))
		return err
	}
	return .None
}
