// Reflection support shared by the marshal and unmarshal tiers:
// `pb:"n[,option...]"` struct-tag parsing, field collection, and
// resolution of a field's wire kind from its Odin type plus tag options.
//
// Tag options: `sint` (zigzag varint), `fixed`/`fixed32`/`fixed64`,
// `sfixed`/`sfixed32`/`sfixed64`, `packed`, `float`, `double`, `int`,
// `uint`. The default kind comes from the type: signed integers are
// int32/int64 varints (sign-extended), unsigned are uint varints, f32
// is float, f64 is double, string is string, []u8 is bytes, struct is
// an embedded message, and any other slice/dynamic array is repeated.
package protobuf

import "base:runtime"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"

// Pb_Mode is the encoding mode named by a `pb` tag option group. Modes
// that disagree with the field type are errors, never silent coercions.
Pb_Mode :: enum {
	Default,
	Uint,
	Int,
	Sint,
	Fixed,
	Sfixed,
	Float,
	Double,
}

// Pb_Kind is the resolved wire kind of one scalar (or element) value.
Pb_Kind :: enum {
	Uint,
	Int,
	Sint,
	Bool,
	Enum,
	Fixed32,
	Sfixed32,
	Fixed64,
	Sfixed64,
	Float,
	Double,
	Bytes,
	String,
	Message,
}

// Pb_Field_Meta is one struct field carrying a `pb` tag, resolved far
// enough for ordering and lookup; pb_resolve derives the wire shape.
Pb_Field_Meta :: struct {
	num:         u32,
	offset:      uintptr,
	ti:          ^runtime.Type_Info,
	mode:        Pb_Mode,
	fixed_width: int,
	packed:      bool,
}

// Pb_Field_Shape is the full wire shape of one field: its kind,
// whether it repeats, and the type info values the marshal/unmarshal
// tiers read and write through.
Pb_Field_Shape :: struct {
	kind:      Pb_Kind,
	repeated:  bool,
	presence:  bool,
	packed:    bool,
	scalar_ti: ^runtime.Type_Info,
	int_info:  ^runtime.Type_Info_Integer,
}

// pb_parse_tag parses one raw `pb` tag value ("-" skips the field).
@(private = "package", require_results)
pb_parse_tag :: proc(val: string, meta: ^Pb_Field_Meta) -> (skip: bool, err: Error) {
	if val == "-" {
		return true, .None
	}
	rest := val
	num_end := strings.index_byte(rest, ',')
	num_str := rest[:num_end] if num_end >= 0 else rest
	rest = rest[num_end + 1:] if num_end >= 0 else ""
	n64, ok := strconv.parse_u64_of_base(num_str, 10)
	if !ok || n64 == 0 || n64 > u64(MAX_FIELD_NUMBER) || is_reserved_field(u32(n64)) {
		return false, .Invalid_Tag
	}
	meta.num = u32(n64)
	for len(rest) > 0 {
		next_c := strings.index_byte(rest, ',')
		opt := rest[:next_c] if next_c >= 0 else rest
		rest = rest[next_c + 1:] if next_c >= 0 else ""
		switch opt {
		case "sint":
			meta.mode = .Sint
		case "fixed":
			meta.mode = .Fixed
		case "fixed32":
			meta.mode = .Fixed
			meta.fixed_width = 32
		case "fixed64":
			meta.mode = .Fixed
			meta.fixed_width = 64
		case "sfixed":
			meta.mode = .Sfixed
		case "sfixed32":
			meta.mode = .Sfixed
			meta.fixed_width = 32
		case "sfixed64":
			meta.mode = .Sfixed
			meta.fixed_width = 64
		case "packed":
			meta.packed = true
		case "unpacked":
			meta.packed = false
		case "float":
			meta.mode = .Float
		case "double":
			meta.mode = .Double
		case "int":
			meta.mode = .Int
		case "uint":
			meta.mode = .Uint
		case "":
			return false, .Invalid_Tag
		case:
			return false, .Invalid_Tag
		}
{}	}
	return false, .None
}

// pb_collect_into appends the tagged fields of the struct type behind
// st to out, flattening `using` struct fields like the codec package
// does. Fields without a `pb` tag (or with `pb:"-"`) are skipped.
@(private = "package", require_results)
pb_collect_into :: proc(st: ^runtime.Type_Info_Struct, base_off: uintptr, out: ^[dynamic]Pb_Field_Meta) -> Error {
	for i in 0 ..< int(st.field_count) {
		ft := st.types[i]
		off := base_off + st.offsets[i]
		if .Using in st.field_flags[i] {
			ft_base := runtime.type_info_base(ft)
			if sub, is_sub := ft_base.variant.(^runtime.Type_Info_Struct); is_sub {
				if err := pb_collect_into(sub, off, out); err != .None {
					return err
				}
				continue
			}
		}
		val, has_tag := reflect.struct_tag_lookup(reflect.Struct_Tag(st.tags[i]), "pb")
		if !has_tag {
			continue
		}
		meta := Pb_Field_Meta{offset = off, ti = ft, mode = .Default}
		skip, perr := pb_parse_tag(val, &meta)
		if perr != .None {
			return perr
		}
		if skip {
			continue
		}
		_, aerr := append(out, meta)
		if aerr != nil {
			return .Alloc_Failed
		}
	}
	return .None
}

// pb_collect_fields resolves the tagged fields of the struct type tid,
// sorted by field number, rejecting duplicate numbers. The result is
// owned by the caller.
@(private = "package", require_results)
pb_collect_fields :: proc(tid: typeid, allocator := context.allocator) -> ([dynamic]Pb_Field_Meta, Error) {
	out: [dynamic]Pb_Field_Meta
	out.allocator = allocator
	ti := runtime.type_info_base(type_info_of(tid))
	st, sok := ti.variant.(^runtime.Type_Info_Struct)
	if !sok {
		return out, .Unsupported_Type
	}
	if err := pb_collect_into(st, 0, &out); err != .None {
		delete(out)
		return {}, err
	}
	for i in 0 ..< len(out) {
		for j := i + 1; j < len(out); j += 1 {
			if out[i].num == out[j].num {
				delete(out)
				return {}, .Invalid_Tag
			}
		}
	}
	if len(out) > 1 {
		slice.sort_by(out[:], proc(a, b: Pb_Field_Meta) -> bool { return a.num < b.num })
	}
	return out, .None
}

// pb_unwrap_presence peels Maybe(T) (a single-variant union with nil)
// and pointer wrappers, reporting whether any wrapper was present.
// Other unions are left in place and rejected by kind resolution.
@(private = "package", require_results)
pb_unwrap_presence :: proc(ti: ^runtime.Type_Info) -> (inner: ^runtime.Type_Info, presence: bool) {
	inner = ti
	for inner != nil {
		base := runtime.type_info_base(inner)
		peeled := false
		#partial switch v in base.variant {
		case ^runtime.Type_Info_Pointer:
			inner = v.elem
			peeled = true
		case ^runtime.Type_Info_Union:
			if !v.no_nil && len(v.variants) == 1 {
				inner = v.variants[0]
				peeled = true
			}
		}
		if !peeled {
			break
		}
		presence = true
	}
	return
}

// pb_is_bytes_type reports whether ti (already based) is []u8,
// [dynamic]u8, or [N]u8: a singular proto3 bytes field.
@(private = "package", require_results)
pb_is_bytes_type :: proc(ti: ^runtime.Type_Info) -> bool {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Slice:
		return v.elem != nil && v.elem.id == typeid_of(u8)
	case ^runtime.Type_Info_Dynamic_Array:
		return v.elem != nil && v.elem.id == typeid_of(u8)
	case ^runtime.Type_Info_Array:
		return v.elem != nil && v.elem.id == typeid_of(u8)
	}
	return false
}

// pb_sequence_elem returns the element type info of a slice, dynamic
// array, or fixed array type, or nil for anything else.
@(private = "package", require_results)
pb_sequence_elem :: proc(ti: ^runtime.Type_Info) -> ^runtime.Type_Info {
	#partial switch v in ti.variant {
	case ^runtime.Type_Info_Slice:
		return v.elem
	case ^runtime.Type_Info_Dynamic_Array:
		return v.elem
	case ^runtime.Type_Info_Array:
		return v.elem
	}
	return nil
}

// pb_fixed_kind maps a mode and integer width/signedness to a fixed
// kind, honouring an explicit 32/64 width when the tag named one.
@(private = "package", require_results)
pb_fixed_kind :: proc(meta: Pb_Field_Meta, size: int, signed: bool) -> (Pb_Kind, Error) {
	width := meta.fixed_width
	if width == 0 {
		width = 32 if size <= 4 else 64
	}
	if width == 32 && size > 4 {
		return .Uint, .Unsupported_Type
	}
	if width == 64 && size <= 4 {
		return .Uint, .Unsupported_Type
	}
	if width == 32 {
		return (.Sfixed32 if signed else .Fixed32), .None
	}
	return (.Sfixed64 if signed else .Fixed64), .None
}

// pb_scalar_kind resolves the wire kind of one non-repeated value of
// type ti (a field type, a presence inner type, or a repeated element
// type) under meta's mode. It also yields the integer type info for
// integer and enum values.
@(private = "package", require_results)
pb_scalar_kind :: proc(ti: ^runtime.Type_Info, meta: Pb_Field_Meta) -> (kind: Pb_Kind, int_info: ^runtime.Type_Info_Integer, err: Error) {
	base := runtime.type_info_base(ti)
	if pb_is_bytes_type(base) {
		if meta.mode != .Default {
			err = .Unsupported_Type
			return
		}
		return .Bytes, nil, .None
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Boolean:
		if meta.mode != .Default {
			err = .Unsupported_Type
			return
		}
		return .Bool, nil, .None
	case ^runtime.Type_Info_Integer:
		switch meta.mode {
		case .Default, .Int:
			return (.Int if v.signed else .Uint), v, .None
		case .Uint:
			return .Uint, v, .None
		case .Sint:
			return .Sint, v, .None
		case .Fixed:
			k, kerr := pb_fixed_kind(meta, base.size, v.signed)
			return k, v, kerr
		case .Sfixed:
			k, kerr := pb_fixed_kind(meta, base.size, true)
			return k, v, kerr
		case .Float, .Double:
			err = .Unsupported_Type
			return
		}
		return .Uint, v, .None
	case ^runtime.Type_Info_Float:
		if base.size == 4 && (meta.mode == .Default || meta.mode == .Float) {
			return .Float, nil, .None
		}
		if base.size == 8 && (meta.mode == .Default || meta.mode == .Double) {
			return .Double, nil, .None
		}
		err = .Unsupported_Type
		return
	case ^runtime.Type_Info_Enum:
		ebase := runtime.type_info_base(v.base)
		iti, bok := ebase.variant.(^runtime.Type_Info_Integer)
		if !bok {
			err = .Unsupported_Type
			return
		}
		switch meta.mode {
		case .Default, .Int, .Uint:
			return .Enum, iti, .None
		case .Fixed:
			k, kerr := pb_fixed_kind(meta, ebase.size, iti.signed)
			if k == .Sfixed32 || k == .Sfixed64 {
				k = .Fixed32 if k == .Sfixed32 else .Fixed64
			}
			return k, iti, kerr
		case .Sfixed:
			k, kerr := pb_fixed_kind(meta, ebase.size, true)
			if k == .Fixed32 {
				k = .Sfixed32
			} else if k == .Fixed64 {
				k = .Sfixed64
			}
			return k, iti, kerr
		case .Sint, .Float, .Double:
			err = .Unsupported_Type
			return
		}
	case ^runtime.Type_Info_String:
		if meta.mode != .Default {
			err = .Unsupported_Type
			return
		}
		return .String, nil, .None
	case ^runtime.Type_Info_Struct:
		if meta.mode != .Default {
			err = .Unsupported_Type
			return
		}
		return .Message, nil, .None
	}
	err = .Unsupported_Type
	return
}

// pb_packable reports whether kind may appear inside a packed payload.
@(private = "package", require_results)
pb_packable :: proc(kind: Pb_Kind) -> bool {
	switch kind {
	case .Uint, .Int, .Sint, .Bool, .Enum, .Fixed32, .Sfixed32, .Fixed64, .Sfixed64, .Float, .Double:
		return true
	case .Bytes, .String, .Message:
		return false
	}
	return false
}

// pb_resolve derives the wire shape of one tagged field.
@(private = "package", require_results)
pb_resolve :: proc(meta: Pb_Field_Meta) -> (Pb_Field_Shape, Error) {
	shape := Pb_Field_Shape{packed = meta.packed}
	inner, presence := pb_unwrap_presence(meta.ti)
	if inner == nil {
		return shape, .Unsupported_Type
	}
	shape.presence = presence
	inner_base := runtime.type_info_base(inner)
	if pb_is_bytes_type(inner_base) {
		if meta.packed || meta.mode != .Default {
			return shape, .Unsupported_Type
		}
		shape.kind = .Bytes
		shape.scalar_ti = inner
		return shape, .None
	}
	if elem := pb_sequence_elem(inner_base); elem != nil {
		elem_inner, elem_presence := pb_unwrap_presence(elem)
		if elem_presence || elem_inner == nil {
			return shape, .Unsupported_Type
		}
		kind, int_info, kerr := pb_scalar_kind(elem, meta)
		if kerr != .None {
			return shape, kerr
		}
		if meta.packed && !pb_packable(kind) {
			return shape, .Unsupported_Type
		}
		shape.kind = kind
		shape.repeated = true
		shape.scalar_ti = elem
		shape.int_info = int_info
		return shape, .None
	}
	kind, int_info, kerr := pb_scalar_kind(inner, meta)
	if kerr != .None {
		return shape, kerr
	}
	if meta.packed {
		return shape, .Unsupported_Type
	}
	shape.kind = kind
	shape.scalar_ti = inner
	shape.int_info = int_info
	return shape, .None
}

// pb_expected_wire returns the wire type a singular (unpacked) value of
// this kind arrives with.
@(private = "package", require_results)
pb_expected_wire :: proc(kind: Pb_Kind) -> Wire_Type {
	switch kind {
	case .Uint, .Int, .Sint, .Bool, .Enum:
		return .Varint
	case .Fixed64, .Sfixed64, .Double:
		return .I64
	case .Fixed32, .Sfixed32, .Float:
		return .I32
	case .Bytes, .String, .Message:
		return .Len
	}
	return .Varint
}
