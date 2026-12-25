// High-level unmarshaling of proto3 wire bytes into Odin structs
// carrying `pb:"n[,option...]"` tags (see reflect.odin for the tag
// language). Unknown fields are skipped by wire type. Singular fields
// follow proto semantics: the last occurrence wins; embedded messages
// merge into the existing value. Repeated numeric fields accept both
// packed (Len) and unpacked encodings regardless of the tag.
//
// Target contract: pass a pointer to a zero-initialised struct (or one
// previously filled by unmarshal with the same allocator). Strings,
// bytes, slices, dynamic arrays, Maybe inners, and pointer inners that
// unmarshal allocates are owned by the target; replacing a singular
// string/bytes value frees the previous allocation made through the
// same allocator. Deep-freeing a whole message is the caller's job,
// field by field.
package protobuf

import "base:runtime"
import "core:mem"
import "core:reflect"
import "core:strings"
import "onaz:encoding/codec"

// unmarshal decodes data into the struct pointed to by target (pass
// &v). Allocations (strings, bytes, repeated containers, presence
// wrappers) use allocator. Malformed input, wire-type mismatches, and
// out-of-range values are reported as Error; on error the target may
// be partially filled and should be discarded (its allocations remain
// owned by the target fields that were set).
@(require_results)
unmarshal :: proc(data: []u8, target: any, allocator := context.allocator) -> Error {
	if target.data == nil || target.id == nil {
		return .Unsupported_Type
	}
	ti := runtime.type_info_base(type_info_of(target.id))
	struct_data: rawptr
	struct_id: typeid
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Pointer:
		p := (^rawptr)(target.data)^
		if p == nil {
			return .Unsupported_Type
		}
		struct_data = p
		struct_id = v.elem.id
	case:
		return .Unsupported_Type
	}
	d := decoder_init(data)
	return unmarshal_struct(&d, struct_data, struct_id, 0, allocator)
}

// unmarshal_struct decodes fields into struct_data until d is empty.
@(private = "package", require_results)
unmarshal_struct :: proc(d: ^Decoder, struct_data: rawptr, struct_id: typeid, depth: int, alloc: runtime.Allocator) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	fields, cerr := pb_collect_fields(struct_id, alloc)
	if cerr != .None {
		return cerr
	}
	defer delete(fields)
	for !decoder_is_empty(d) {
		field, _, ok, nerr := next_field(d)
		if nerr != .None {
			return nerr
		}
		if !ok {
			return .Truncated
		}
		meta, found := pb_find_field(fields[:], field)
		if !found {
			if serr := skip(d); serr != .None {
				return serr
			}
			continue
		}
		shape, rerr := pb_resolve(meta)
		if rerr != .None {
			return rerr
		}
		dst := rawptr(uintptr(struct_data) + meta.offset)
		if uerr := unmarshal_field(d, meta, shape, dst, depth, alloc); uerr != .None {
			return uerr
		}
	}
	return .None
}

// pb_find_field locates a field meta by number.
@(private = "package", require_results)
pb_find_field :: proc(fields: []Pb_Field_Meta, num: u32) -> (Pb_Field_Meta, bool) {
	for m in fields {
		if m.num == num {
			return m, true
		}
	}
	return {}, false
}

// unmarshal_field decodes one occurrence of a field, peeling presence
// wrappers (Maybe/pointer) when the tag type has them.
@(private = "package", require_results)
unmarshal_field :: proc(d: ^Decoder, meta: Pb_Field_Meta, shape: Pb_Field_Shape, dst: rawptr, depth: int, alloc: runtime.Allocator) -> Error {
	if shape.presence {
		return unmarshal_wrapped(d, meta.ti, shape, dst, depth, alloc)
	}
	return unmarshal_value(d, meta.ti, shape, dst, depth, alloc)
}

// unmarshal_wrapped peels one presence layer at a time: pointers are
// allocated on first use, Maybe variants are set after the inner value
// decodes, and the innermost type reaches unmarshal_value.
@(private = "package", require_results)
unmarshal_wrapped :: proc(d: ^Decoder, cur_ti: ^runtime.Type_Info, shape: Pb_Field_Shape, dst: rawptr, depth: int, alloc: runtime.Allocator) -> Error {
	base := runtime.type_info_base(cur_ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Pointer:
		slot := (^rawptr)(dst)
		if slot^ == nil {
			p, aerr := mem.alloc_bytes(v.elem.size, max(v.elem.align, 1), alloc)
			if aerr != nil || raw_data(p) == nil {
				return .Alloc_Failed
			}
			mem.zero(raw_data(p), v.elem.size)
			slot^ = raw_data(p)
		}
		return unmarshal_wrapped(d, v.elem, shape, slot^, depth, alloc)
	case ^runtime.Type_Info_Union:
		if v.no_nil || len(v.variants) != 1 {
			return .Unsupported_Type
		}
		vt := v.variants[0]
		if err := unmarshal_wrapped(d, vt, shape, dst, depth, alloc); err != .None {
			return err
		}
		reflect.set_union_variant_type_info(any{dst, cur_ti.id}, vt)
		return .None
	}
	return unmarshal_value(d, cur_ti, shape, dst, depth, alloc)
}

// unmarshal_value decodes a value whose type is value_ti (the innermost
// field type, or a repeated element type for element decodes).
@(private = "package", require_results)
unmarshal_value :: proc(d: ^Decoder, value_ti: ^runtime.Type_Info, shape: Pb_Field_Shape, dst: rawptr, depth: int, alloc: runtime.Allocator) -> Error {
	if shape.repeated {
		return unmarshal_repeated(d, value_ti, shape, dst, depth, alloc)
	}
	switch shape.kind {
	case .Bytes:
		return unmarshal_bytes(d, value_ti, dst, alloc)
	case .String:
		return unmarshal_string(d, value_ti, dst, alloc)
	case .Message:
		child, serr := sub_decoder(d)
		if serr != .None {
			return serr
		}
		return unmarshal_struct(&child, dst, shape.scalar_ti.id, depth + 1, alloc)
	case .Uint, .Int, .Sint, .Bool, .Enum, .Fixed32, .Sfixed32, .Fixed64, .Sfixed64, .Float, .Double:
		return unmarshal_scalar(d, shape, dst, false, alloc)
	}
	return .Unsupported_Type
}

// unmarshal_string stores a cloned string (or cstring) into dst.
@(private = "package", require_results)
unmarshal_string :: proc(d: ^Decoder, value_ti: ^runtime.Type_Info, dst: rawptr, alloc: runtime.Allocator) -> Error {
	s, err := get_string(d)
	if err != .None {
		return err
	}
	base := runtime.type_info_base(value_ti)
	if sti, is_str := base.variant.(^runtime.Type_Info_String); is_str && sti.is_cstring {
		cs, cerr := strings.clone_to_cstring(s, alloc)
		if cerr != nil {
			return .Alloc_Failed
		}
		old := (^cstring)(dst)^
		(^cstring)(dst)^ = cs
		if old != nil {
			_ = mem.free(rawptr(old), alloc)
		}
		return .None
	}
	cloned, cerr := strings.clone(s, alloc)
	if cerr != nil {
		return .Alloc_Failed
	}
	old := (^string)(dst)^
	(^string)(dst)^ = cloned
	if len(old) > 0 {
		delete(old, alloc)
	}
	return .None
}

// pb_replace_raw frees a previous backing store (allocated through
// alloc by an earlier unmarshal) when data is non-nil.
@(private = "package")
pb_free_raw :: proc(data: rawptr, alloc: runtime.Allocator) {
	if data != nil {
		_ = mem.free(data, alloc)
	}
}

// unmarshal_bytes stores a copied bytes payload into a slice, dynamic
// array, or fixed byte array at dst.
@(private = "package", require_results)
unmarshal_bytes :: proc(d: ^Decoder, value_ti: ^runtime.Type_Info, dst: rawptr, alloc: runtime.Allocator) -> Error {
	payload, err := get_bytes(d)
	if err != .None {
		return err
	}
	base := runtime.type_info_base(value_ti)
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Slice:
		cp, cerr := pb_clone_bytes(payload, alloc)
		if cerr != .None {
			return cerr
		}
		raw := (^mem.Raw_Slice)(dst)
		old := raw.data
		raw.data = raw_data(cp)
		raw.len = len(cp)
		pb_free_raw(old, alloc)
		return .None
	case ^runtime.Type_Info_Dynamic_Array:
		cp, cerr := pb_clone_bytes(payload, alloc)
		if cerr != .None {
			return cerr
		}
		raw := (^mem.Raw_Dynamic_Array)(dst)
		old := raw.data
		old_alloc := raw.allocator
		raw.data = raw_data(cp)
		raw.len = len(cp)
		raw.cap = len(cp)
		raw.allocator = alloc
		if old != nil {
			if old_alloc.procedure != nil {
				_ = mem.free(old, old_alloc)
			} else {
				pb_free_raw(old, alloc)
			}
		}
		return .None
	case ^runtime.Type_Info_Array:
		if len(payload) != v.count {
			return .Length_Overflow
		}
		copy(transmute([]u8)mem.Raw_Slice{data = dst, len = v.count}, payload)
		return .None
	}
	return .Unsupported_Type
}

// pb_clone_bytes copies payload into a fresh allocation.
@(private = "package", require_results)
pb_clone_bytes :: proc(payload: []u8, alloc: runtime.Allocator) -> ([]u8, Error) {
	if len(payload) == 0 {
		return nil, .None
	}
	out, oerr := make([]u8, len(payload), alloc)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, payload)
	return out, .None
}

// unmarshal_repeated decodes one occurrence: a packed Len payload for
// packable kinds, or a single unpacked element appended to the field.
@(private = "package", require_results)
unmarshal_repeated :: proc(d: ^Decoder, value_ti: ^runtime.Type_Info, shape: Pb_Field_Shape, dst: rawptr, depth: int, alloc: runtime.Allocator) -> Error {
	if d.wire == .Len && pb_packable(shape.kind) {
		child, serr := sub_decoder(d)
		if serr != .None {
			return serr
		}
		for !decoder_is_empty(&child) {
			elem_ptr, aerr := pb_append_element(value_ti, dst, alloc)
			if aerr != .None {
				return aerr
			}
			if err := unmarshal_scalar(&child, shape, elem_ptr, true, alloc); err != .None {
				return err
			}
		}
		return .None
	}
	elem_ptr, aerr := pb_append_element(value_ti, dst, alloc)
	if aerr != .None {
		return aerr
	}
	return unmarshal_value(d, shape.scalar_ti, single_shape(shape), elem_ptr, depth, alloc)
}

// pb_append_element grows a slice/dynamic-array field by one zeroed
// element and returns a pointer to it. Fixed arrays cannot grow and
// are rejected. Growth reallocates, so previously returned element
// pointers must not be held across calls.
@(private = "package", require_results)
pb_append_element :: proc(seq_ti: ^runtime.Type_Info, dst: rawptr, alloc: runtime.Allocator) -> (rawptr, Error) {
	base := runtime.type_info_base(seq_ti)
	elem := pb_sequence_elem(base)
	if elem == nil {
		return nil, .Unsupported_Type
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Slice:
		raw := (^mem.Raw_Slice)(dst)
		new_len := raw.len + 1
		if new_len < 0 || new_len > max(int) / max(elem.size, 1) {
			return nil, .Length_Overflow
		}
		buf, aerr := mem.alloc_bytes(new_len * elem.size, max(elem.align, 1), alloc)
		if aerr != nil || raw_data(buf) == nil {
			return nil, .Alloc_Failed
		}
		if raw.len > 0 && raw.data != nil {
			copy(transmute([]u8)mem.Raw_Slice{data = raw_data(buf), len = new_len * elem.size}, transmute([]u8)mem.Raw_Slice{data = raw.data, len = raw.len * elem.size})
		}
		elem_ptr := rawptr(uintptr(raw_data(buf)) + uintptr(raw.len * elem.size))
		mem.zero(elem_ptr, elem.size)
		old := raw.data
		raw.data = raw_data(buf)
		raw.len = new_len
		pb_free_raw(old, alloc)
		return elem_ptr, .None
	case ^runtime.Type_Info_Dynamic_Array:
		raw := (^mem.Raw_Dynamic_Array)(dst)
		if raw.len >= raw.cap {
			new_cap := raw.cap * 2
			if new_cap < 1 {
				new_cap = 1
			}
			if new_cap < raw.len + 1 {
				new_cap = raw.len + 1
			}
			if new_cap > max(int) / max(elem.size, 1) {
				return nil, .Length_Overflow
			}
			buf, aerr := mem.alloc_bytes(new_cap * elem.size, max(elem.align, 1), alloc)
			if aerr != nil || raw_data(buf) == nil {
				return nil, .Alloc_Failed
			}
			if raw.len > 0 && raw.data != nil {
				copy(transmute([]u8)mem.Raw_Slice{data = raw_data(buf), len = raw.len * elem.size}, transmute([]u8)mem.Raw_Slice{data = raw.data, len = raw.len * elem.size})
			}
			old := raw.data
			old_alloc := raw.allocator
			raw.data = raw_data(buf)
			raw.cap = new_cap
			raw.allocator = alloc
			if old != nil {
				if old_alloc.procedure != nil {
					_ = mem.free(old, old_alloc)
				} else {
					pb_free_raw(old, alloc)
				}
			}
		}
		elem_ptr := rawptr(uintptr(raw.data) + uintptr(raw.len * elem.size))
		raw.len += 1
		mem.zero(elem_ptr, elem.size)
		return elem_ptr, .None
	case ^runtime.Type_Info_Array:
		return nil, .Unsupported_Type
	}
	return nil, .Unsupported_Type
}

// map_codec_err translates a codec integer-store result.
@(private = "package", require_results)
map_codec_err :: proc(k: codec.Unmarshal_Error_Kind) -> Error {
	switch k {
	case .None:
		return .None
	case .Integer_Overflow:
		return .Int_Overflow
	case .Out_Of_Memory:
		return .Alloc_Failed
	case .Unsupported_Type, .Invalid_Target, .Parse_Error, .Io_Error, .Type_Mismatch, .Unknown_Field, .Duplicate_Key:
		return .Unsupported_Type
	}
	return .Unsupported_Type
}

// pb_store_int stores a decoded integer through the codec helper.
@(private = "package", require_results)
pb_store_int :: proc(shape: Pb_Field_Shape, dst: rawptr, ival: i64, uval: u64, unsigned: bool) -> Error {
	if shape.int_info == nil {
		return .Unsupported_Type
	}
	size := runtime.type_info_base(shape.scalar_ti).size
	return map_codec_err(codec.write_int_checked(dst, shape.int_info, size, ival, uval, unsigned))
}

// unmarshal_scalar decodes one numeric/bool/enum/float value. In
// unpacked mode it reads through the tagged get_* procs (wire checked);
// in packed mode it reads bare values from a sub-decoder cursor.
@(private = "package", require_results)
unmarshal_scalar :: proc(d: ^Decoder, shape: Pb_Field_Shape, dst: rawptr, packed: bool, alloc: runtime.Allocator) -> Error {
	_ = alloc
	want := pb_expected_wire(shape.kind)
	if !packed && d.wire != want {
		return .Wrong_Wire_Type
	}
	switch shape.kind {
	case .Uint:
		raw: u64
		raw_err: Error
		if packed {
			raw, raw_err = packed_read_varint(d)
		} else {
			raw, raw_err = get_varint(d)
		}
		if raw_err != .None {
			return raw_err
		}
		return pb_store_int(shape, dst, 0, raw, true)
	case .Int:
		raw: u64
		raw_err: Error
		if packed {
			raw, raw_err = packed_read_varint(d)
		} else {
			raw, raw_err = get_varint(d)
		}
		if raw_err != .None {
			return raw_err
		}
		return pb_store_int(shape, dst, i64(raw), 0, false)
	case .Enum:
		raw: u64
		raw_err: Error
		if packed {
			raw, raw_err = packed_read_varint(d)
		} else {
			raw, raw_err = get_varint(d)
		}
		if raw_err != .None {
			return raw_err
		}
		return pb_store_int(shape, dst, i64(i32(raw)), 0, false)
	case .Sint:
		return unmarshal_sint(d, shape, dst, packed)
	case .Bool:
		raw: u64
		raw_err: Error
		if packed {
			raw, raw_err = packed_read_varint(d)
		} else {
			raw, raw_err = get_varint(d)
		}
		if raw_err != .None {
			return raw_err
		}
		(^bool)(dst)^ = raw != 0
		return .None
	case .Fixed32, .Sfixed32:
		bits: u32
		raw_err: Error
		if packed {
			bits, raw_err = packed_read_fixed32(d)
		} else {
			bits, raw_err = get_fixed32(d)
		}
		if raw_err != .None {
			return raw_err
		}
		if shape.kind == .Sfixed32 {
			return pb_store_int(shape, dst, i64(i32(bits)), 0, false)
		}
		return pb_store_int(shape, dst, 0, u64(bits), true)
	case .Fixed64, .Sfixed64:
		bits: u64
		raw_err: Error
		if packed {
			bits, raw_err = packed_read_fixed64(d)
		} else {
			bits, raw_err = get_fixed64(d)
		}
		if raw_err != .None {
			return raw_err
		}
		if shape.kind == .Sfixed64 {
			return pb_store_int(shape, dst, i64(bits), 0, false)
		}
		return pb_store_int(shape, dst, 0, bits, true)
	case .Float:
		bits: u32
		raw_err: Error
		if packed {
			bits, raw_err = packed_read_fixed32(d)
		} else {
			bits, raw_err = get_fixed32(d)
		}
		if raw_err != .None {
			return raw_err
		}
		(^f32)(dst)^ = transmute(f32)bits
		return .None
	case .Double:
		bits: u64
		raw_err: Error
		if packed {
			bits, raw_err = packed_read_fixed64(d)
		} else {
			bits, raw_err = get_fixed64(d)
		}
		if raw_err != .None {
			return raw_err
		}
		(^f64)(dst)^ = transmute(f64)bits
		return .None
	case .Bytes, .String, .Message:
		return .Unsupported_Type
	}
	return .Unsupported_Type
}

// unmarshal_sint zigzag-decodes a sint value in either mode.
@(private = "package", require_results)
unmarshal_sint :: proc(d: ^Decoder, shape: Pb_Field_Shape, dst: rawptr, packed: bool) -> Error {
	size := runtime.type_info_base(shape.scalar_ti).size
	if packed {
		raw, err := packed_read_varint(d)
		if err != .None {
			return err
		}
		if size <= 4 {
			if raw > u64(max(u32)) {
				return .Int_Overflow
			}
			return pb_store_int(shape, dst, i64(zigzag32_decode(u32(raw))), 0, false)
		}
		return pb_store_int(shape, dst, zigzag64_decode(raw), 0, false)
	}
	if size <= 4 {
		v, err := get_sint32(d)
		if err != .None {
			return err
		}
		return pb_store_int(shape, dst, i64(v), 0, false)
	}
	v, err := get_sint64(d)
	if err != .None {
		return err
	}
	return pb_store_int(shape, dst, v, 0, false)
}
