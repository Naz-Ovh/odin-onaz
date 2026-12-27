// Object schemas: field walk, kind and spec matching, nested objects and `array_of` items.
package schema_export

import "base:runtime"
import "core:container/small_array"
import "core:mem"
import "onaz:valo"

GAP_MISMATCH :: "field kind and rule type do not match; the field is written as any value"
GAP_DUPLICATE :: "field name is used twice; valo only reads the first one"
GAP_ITEM_LAYOUT :: "array_of item layout or bind proc is not valid; the items are written as any value"
GAP_UNIQUE_OBJECTS :: "unique items on objects compares memory in valo, not JSON values; not written"

// Presence is what the steps of a field say about its key.
Presence :: struct {
	required: bool,
	nullable: bool,
}

// Scalar_Class groups the scalar target kinds by the rule type they use.
Scalar_Class :: enum u8 {
	None,
	String,
	Bool,
	Signed,
	Unsigned,
	Float,
}

// scalar_class returns the class of a scalar kind, or .None for other kinds.
scalar_class :: proc(kind: valo.Target_Kind) -> Scalar_Class {
	#partial switch kind {
	case .String:
		return .String
	case .Bool:
		return .Bool
	case .I8, .I16, .I32, .I64, .Int:
		return .Signed
	case .U8, .U16, .U32, .U64, .Uint:
		return .Unsigned
	case .F32, .F64:
		return .Float
	}
	return .None
}

// array_elem_kind returns the scalar kind of the elements of a primitive array kind.
// It relies on `valo` listing Slice_*, Dyn_* and Fixed_* in the same order as the scalars.
array_elem_kind :: proc(kind: valo.Target_Kind) -> valo.Target_Kind {
	k := int(kind)
	base := int(valo.Target_Kind.String)
	if k >= int(valo.Target_Kind.Slice_String) && k <= int(valo.Target_Kind.Slice_F64) {
		return valo.Target_Kind(base + k - int(valo.Target_Kind.Slice_String))
	}
	if k >= int(valo.Target_Kind.Dyn_String) && k <= int(valo.Target_Kind.Dyn_F64) {
		return valo.Target_Kind(base + k - int(valo.Target_Kind.Dyn_String))
	}
	if k >= int(valo.Target_Kind.Fixed_String) && k <= int(valo.Target_Kind.Fixed_F64) {
		return valo.Target_Kind(base + k - int(valo.Target_Kind.Fixed_String))
	}
	return .None
}

// is_fixed_array reports whether the kind is a fixed array.
is_fixed_array :: proc(kind: valo.Target_Kind) -> bool {
	return kind >= .Fixed_String && kind <= .Fixed_F64
}

// write_object writes an object schema; `strict` closes it to unknown names.
write_object :: proc(s: ^State, fields: []valo.Field, strict, nullable: bool) {
	if s.err != .None {
		return
	}
	if s.depth >= MAX_DEPTH {
		fail(s, .Too_Deep)
		return
	}
	s.depth += 1
	defer s.depth -= 1
	first := true
	put_byte(s, '{')
	put_type_kw(s, &first, "object", nullable)
	put_key(s, &first, "properties")
	put_byte(s, '{')
	required: [dynamic]string
	required.allocator = s.alloc
	defer delete(required)
	props_first := true
	for i in 0 ..< len(fields) {
		if s.err != .None {
			return
		}
		f := &fields[i]
		if has_earlier_name(fields, i) {
			old := path_name(s, f.name)
			add_gap(s, GAP_DUPLICATE)
			path_pop(s, old)
			continue
		}
		if !props_first {
			put_byte(s, ',')
		}
		props_first = false
		put_json_string(s, f.name)
		put_byte(s, ':')
		old := path_name(s, f.name)
		pres := write_field(s, f)
		path_pop(s, old)
		if pres.required {
			if _, err := append(&required, f.name); err != nil {
				fail(s, .Out_Of_Memory)
			}
		}
	}
	put_byte(s, '}')
	if len(required) > 0 {
		put_key(s, &first, "required")
		put_byte(s, '[')
		for name, i in required {
			if i > 0 {
				put_byte(s, ',')
			}
			put_json_string(s, name)
		}
		put_byte(s, ']')
	}
	if strict {
		put_key(s, &first, "additionalProperties")
		put(s, "false")
	}
	put_byte(s, '}')
}

// has_earlier_name reports whether an earlier field has the same name.
has_earlier_name :: proc(fields: []valo.Field, index: int) -> bool {
	for j in 0 ..< index {
		if fields[j].name == fields[index].name {
			return true
		}
	}
	return false
}

// write_field writes the schema of one field and returns what it says about its key.
write_field :: proc(s: ^State, f: ^valo.Field) -> Presence {
	switch &spec in f.spec {
	case valo.Str_Spec:
		if f.kind == .String {
			return write_str_field(s, &spec)
		}
	case valo.Int_Spec:
		if scalar_class(f.kind) == .Signed {
			return write_int_field(s, f.kind, &spec)
		}
	case valo.Uint_Spec:
		if scalar_class(f.kind) == .Unsigned {
			return write_uint_field(s, f.kind, &spec)
		}
	case valo.Float_Spec:
		if scalar_class(f.kind) == .Float {
			return write_float_field(s, &spec)
		}
	case valo.Bool_Spec:
		if f.kind == .Bool {
			return write_bool_field(s, &spec)
		}
	case valo.Str_Array_Spec:
		if array_spec_matches(f, .String) {
			return write_str_array(s, f, &spec)
		}
	case valo.Int_Array_Spec:
		if array_spec_matches(f, .Signed) {
			return write_int_array(s, f, &spec)
		}
	case valo.Uint_Array_Spec:
		if array_spec_matches(f, .Unsigned) {
			return write_uint_array(s, f, &spec)
		}
	case valo.Float_Array_Spec:
		if array_spec_matches(f, .Float) {
			return write_float_array(s, f, &spec)
		}
	case valo.Bool_Array_Spec:
		if array_spec_matches(f, .Bool) {
			return write_bool_array(s, f, &spec)
		}
	case valo.Object_Spec:
		if f.kind == .Object {
			return write_object_field(s, &spec)
		}
	case valo.Array_Of_Spec:
		if f.kind == .Array_Of_Slice || f.kind == .Array_Of_Dyn {
			return write_array_of(s, &spec)
		}
	}
	add_gap(s, GAP_MISMATCH)
	put(s, "{}")
	return {}
}

// array_spec_matches checks that a primitive array kind holds elements of the given class.
array_spec_matches :: proc(f: ^valo.Field, class: Scalar_Class) -> bool {
	if f.kind == .Array_Of_Pure {
		return true
	}
	return scalar_class(array_elem_kind(f.kind)) == class
}

// write_object_field writes a nested object field.
write_object_field :: proc(s: ^State, spec: ^valo.Object_Spec) -> Presence {
	p: Presence
	strict := s.opts.strict
	for step in small_array.slice(&spec.steps) {
		switch st in step {
		case valo.Object_Action:
			switch st {
			case .Required:
				p.required = true
			case .Optional:
			case .Nullable:
				p.nullable = true
			case .Strict:
				strict = true
			}
		case valo.Required_Msg:
			p.required = true
		case valo.Step_Msg, valo.Type_Msg:
		}
	}
	write_object(s, spec.children, strict, p.nullable)
	return p
}

// write_array_of writes an array whose items are objects bound by a per-item proc.
write_array_of :: proc(s: ^State, spec: ^valo.Array_Of_Spec) -> Presence {
	info := Arr_Info{}
	scan_array_steps(small_array.slice(&spec.steps), &info)
	if info.unique {
		add_gap(s, GAP_UNIQUE_OBJECTS)
		info.unique = false
	}
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, -1)
	put_key(s, &first, "items")
	old := path_items(s)
	write_item_object(s, spec)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}

// write_item_object gets the item fields through the bind proc and writes them as an object.
write_item_object :: proc(s: ^State, spec: ^valo.Array_Of_Spec) {
	if s.err != .None {
		return
	}
	if s.depth >= MAX_DEPTH {
		fail(s, .Too_Deep)
		return
	}
	align := spec.elem_align
	if spec.bind_trampoline == nil || spec.elem_size < 0 || align <= 0 || (align & (align - 1)) != 0 {
		add_gap(s, GAP_ITEM_LAYOUT)
		put(s, "{}")
		return
	}
	// The item is zeroed and aligned like a real item. The bind proc only takes its field addresses.
	item, aerr := mem.alloc_bytes(max(spec.elem_size, 1), align, s.alloc)
	if aerr != nil {
		fail(s, .Out_Of_Memory)
		return
	}
	defer free_bytes(item, s.alloc)
	buf, berr := make([]valo.Field, ITEM_FIELDS, s.alloc)
	if berr != nil {
		fail(s, .Out_Of_Memory)
		return
	}
	defer delete(buf, s.alloc)
	children := spec.bind_trampoline(raw_data(item), spec.bind_fn, buf)
	write_object(s, children, s.opts.strict, false)
}

// free_bytes frees an item block. Arena allocators refuse single frees, which is fine
// here: the block is only scratch space and the export result does not depend on it.
free_bytes :: proc(item: []byte, allocator: runtime.Allocator) {
	if err := mem.free_bytes(item, allocator); err == .Invalid_Pointer {
		panic("schema_export: freed a block that was not allocated here")
	}
}
