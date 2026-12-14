package main

import "core:fmt"
import abi "onaz:chain/evm/abi"

// Emit the private parse/convert/destroy helpers used by the wrappers.

@(private)
helper_name :: proc(g: ^Generator, stem: string, id: int) -> string {
	return fmt.aprintf("%s_%s_%d", g.helper_prefix, stem, id, allocator = g.alloc)
}

@(private)
zero_expr :: proc(d: Desc) -> string {
	switch d.kind {
	case .String:
		return `""`
	case .Bytes, .Array:
		return "nil"
	case .Bool:
		return "false"
	case .Uint, .Int, .Address, .Fixed_Bytes, .Fixed_Array, .Tuple:
		return "{}"
	}
	return "{}"
}

@(private)
emit_parse_helpers :: proc(g: ^Generator) {
	emitf(g, "@(private, require_results)")
	emitf(g, "%s_parse_types :: proc(type_strs: []string, allocator := context.allocator) -> ([]abi.Abi_Type, abi.Error) {", g.helper_prefix)
	emit(g, "\tif len(type_strs) == 0 {")
	emit(g, "\t\treturn nil, .None")
	emit(g, "\t}")
	emit(g, "\tout, oerr := make([]abi.Abi_Type, len(type_strs), allocator)")
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn nil, .Alloc_Failed")
	emit(g, "\t}")
	emit(g, "\tfor i in 0 ..< len(type_strs) {")
	emit(g, "\t\tt, terr := abi.parse_type(type_strs[i], allocator)")
	emit(g, "\t\tif terr != .None {")
	emit(g, "\t\t\tfor k in 0 ..< i {")
	emit(g, "\t\t\t\tabi.type_destroy(&out[k], allocator)")
	emit(g, "\t\t\t}")
	emit(g, "\t\t\tdelete(out, allocator)")
	emit(g, "\t\t\treturn nil, terr")
	emit(g, "\t\t}")
	emit(g, "\t\tout[i] = t")
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "@(private)")
	emitf(g, "%s_destroy_types :: proc(ts: []abi.Abi_Type, allocator := context.allocator) {", g.helper_prefix)
	emit(g, "\tfor i in 0 ..< len(ts) {")
	emit(g, "\t\tabi.type_destroy(&ts[i], allocator)")
	emit(g, "\t}")
	emit(g, "\tif len(ts) > 0 {")
	emit(g, "\t\tdelete(ts, allocator)")
	emit(g, "\t}")
	emit(g, "}")
}

@(private)
emit_to_scalar :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s, allocator := context.allocator) -> (abi.Abi_Value, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	switch d.kind {
	case .Uint:
		emit(g, "\treturn abi.Val_Uint{value = v}, .None")
	case .Int:
		emit(g, "\treturn abi.Val_Int{value = v}, .None")
	case .Address:
		emit(g, "\treturn abi.Val_Address{value = v}, .None")
	case .Bool:
		emit(g, "\treturn abi.Val_Bool{value = v}, .None")
	case .Fixed_Bytes, .Bytes, .String, .Fixed_Array, .Array, .Tuple:
	}
	emit(g, "}")
}

@(private)
emit_to_fixed_bytes :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s, allocator := context.allocator) -> (abi.Abi_Value, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	emit(g, "\tout: [32]u8")
	emitf(g, "\tfor i in 0 ..< %d {", d.fixed_len)
	emit(g, "\t\tout[i] = v[i]")
	emit(g, "\t}")
	emitf(g, "\treturn abi.Val_Fixed_Bytes{data = out, len = %d}, .None", d.fixed_len)
	emit(g, "}")
}

@(private)
emit_to_bytes_or_string :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s, allocator := context.allocator) -> (abi.Abi_Value, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	if d.kind == .Bytes {
		emit(g, "\treturn abi.Val_Bytes{data = v}, .None")
	} else {
		emit(g, "\treturn abi.Val_String{value = v}, .None")
	}
	emit(g, "}")
}

@(private)
emit_to_array :: proc(g: ^Generator, d: Desc, from: string, child_to, child_free: string) {
	len_expr := "len(v)"
	upper := "len(v)"
	if d.kind == .Fixed_Array {
		len_expr = fmt_int(d.fixed_len, g.alloc)
		upper = fmt_int(d.fixed_len, g.alloc)
	}
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s, allocator := context.allocator) -> (abi.Abi_Value, abi.Error) {", from, d.odin_type)
	emitf(g, "\titems, oerr := make([]abi.Abi_Value, %s, allocator)", len_expr)
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn {}, .Alloc_Failed")
	emit(g, "\t}")
	emitf(g, "\tfor i in 0 ..< %s {", upper)
	emitf(g, "\t\titem, ierr := %s(v[i], allocator)", child_to)
	emit(g, "\t\tif ierr != .None {")
	emit(g, "\t\t\tfor k in 0 ..< i {")
	emitf(g, "\t\t\t\t%s(&items[k], allocator)", child_free)
	emit(g, "\t\t\t}")
	emit(g, "\t\t\tdelete(items, allocator)")
	emit(g, "\t\t\treturn {}, ierr")
	emit(g, "\t\t}")
	emit(g, "\t\titems[i] = item")
	emit(g, "\t}")
	emit(g, "\treturn abi.Val_Array{items = items}, .None")
	emit(g, "}")
}

@(private)
emit_to_tuple :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s, allocator := context.allocator) -> (abi.Abi_Value, abi.Error) {", from, d.odin_type)
	emitf(g, "\tfields, oerr := make([]abi.Abi_Value, %d, allocator)", len(d.fields))
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn {}, .Alloc_Failed")
	emit(g, "\t}")
	for i := 0; i < len(d.fields); i += 1 {
		field := d.fields[i]
		child_to := helper_name(g, "to_abi", field.desc)
		emitf(g, "\titem_%d, err_%d := %s(v.%s, allocator)", i, i, child_to, field.name)
		emitf(g, "\tif err_%d != .None {", i)
		for j := 0; j < i; j += 1 {
			prior_free := helper_name(g, "free_borrowed", d.fields[j].desc)
			emitf(g, "\t\t%s(&fields[%d], allocator)", prior_free, j)
		}
		emit(g, "\t\tdelete(fields, allocator)")
		emitf(g, "\t\treturn {}, err_%d", i)
		emit(g, "\t}")
		emitf(g, "\tfields[%d] = item_%d", i, i)
	}
	emit(g, "\treturn abi.Val_Tuple{fields = fields}, .None")
	emit(g, "}")
}

@(private)
emit_to_abi :: proc(g: ^Generator, d: Desc) {
	from := helper_name(g, "to_abi", d.id)
	switch d.kind {
	case .Uint, .Int, .Address, .Bool:
		emit_to_scalar(g, d, from)
	case .Fixed_Bytes:
		emit_to_fixed_bytes(g, d, from)
	case .Bytes, .String:
		emit_to_bytes_or_string(g, d, from)
	case .Fixed_Array, .Array:
		child_to := helper_name(g, "to_abi", d.elem)
		child_free := helper_name(g, "free_borrowed", d.elem)
		emit_to_array(g, d, from, child_to, child_free)
	case .Tuple:
		emit_to_tuple(g, d, from)
	}
}

@(private)
emit_from_scalar :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(src: ^abi.Abi_Value, allocator := context.allocator) -> (%s, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	emit(g, "\tcurrent := src^")
	variant := "abi.Val_Uint"
	switch d.kind {
	case .Uint:
		variant = "abi.Val_Uint"
	case .Int:
		variant = "abi.Val_Int"
	case .Address:
		variant = "abi.Val_Address"
	case .Bool:
		variant = "abi.Val_Bool"
	case .Fixed_Bytes, .Bytes, .String, .Fixed_Array, .Array, .Tuple:
	}
	emitf(g, "\tvv, ok := current.(%s)", variant)
	emit(g, "\tif !ok {")
	emitf(g, "\t\treturn %s, .Type_Mismatch", zero_expr(d))
	emit(g, "\t}")
	emit(g, "\tsrc^ = abi.Val_Uint{}")
	switch d.kind {
	case .Uint, .Address, .Bool:
		emit(g, "\treturn vv.value, .None")
	case .Int:
		emit(g, "\treturn types.I256{limbs = vv.value.limbs}, .None")
	case .Fixed_Bytes, .Bytes, .String, .Fixed_Array, .Array, .Tuple:
	}
	emit(g, "}")
}

@(private)
emit_from_fixed_bytes :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(src: ^abi.Abi_Value, allocator := context.allocator) -> (%s, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	emit(g, "\tcurrent := src^")
	emit(g, "\tvv, ok := current.(abi.Val_Fixed_Bytes)")
	emit(g, "\tif !ok {")
	emit(g, "\t\treturn {}, .Type_Mismatch")
	emit(g, "\t}")
	emitf(g, "\tif int(vv.len) != %d {", d.fixed_len)
	emit(g, "\t\treturn {}, .Invalid_Length")
	emit(g, "\t}")
	emitf(g, "\tout: [%d]u8", d.fixed_len)
	emitf(g, "\tcopy(out[:], vv.data[:%d])", d.fixed_len)
	emit(g, "\tsrc^ = abi.Val_Uint{}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
}

@(private)
emit_from_bytes_or_string :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(src: ^abi.Abi_Value, allocator := context.allocator) -> (%s, abi.Error) {", from, d.odin_type)
	emit(g, "\t_ = allocator")
	emit(g, "\tcurrent := src^")
	if d.kind == .Bytes {
		emit(g, "\tvv, ok := current.(abi.Val_Bytes)")
	} else {
		emit(g, "\tvv, ok := current.(abi.Val_String)")
	}
	emit(g, "\tif !ok {")
	emitf(g, "\t\treturn %s, .Type_Mismatch", zero_expr(d))
	emit(g, "\t}")
	emit(g, "\tsrc^ = abi.Val_Uint{}")
	if d.kind == .Bytes {
		emit(g, "\treturn vv.data, .None")
	} else {
		emit(g, "\treturn vv.value, .None")
	}
	emit(g, "}")
}

@(private)
emit_from_array :: proc(g: ^Generator, d: Desc, from: string, child_from, child_destroy: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(src: ^abi.Abi_Value, allocator := context.allocator) -> (%s, abi.Error) {", from, d.odin_type)
	emit(g, "\tcurrent := src^")
	emit(g, "\tvv, ok := current.(abi.Val_Array)")
	emit(g, "\tif !ok {")
	emitf(g, "\t\treturn %s, .Type_Mismatch", zero_expr(d))
	emit(g, "\t}")
	if d.kind == .Array {
		emitf(g, "\tout, oerr := make([]%s, len(vv.items), allocator)", desc_type(g, d.elem))
		emit(g, "\tif oerr != nil {")
		emit(g, "\t\treturn nil, .Alloc_Failed")
		emit(g, "\t}")
		emit(g, "\tfor i in 0 ..< len(vv.items) {")
		emitf(g, "\t\titem, ierr := %s(&vv.items[i], allocator)", child_from)
		emit(g, "\t\tif ierr != .None {")
		emit(g, "\t\t\tfor k in 0 ..< i {")
		emitf(g, "\t\t\t\t%s(&out[k], allocator)", child_destroy)
		emit(g, "\t\t\t}")
		emit(g, "\t\t\tif len(out) > 0 {")
		emit(g, "\t\t\t\tdelete(out, allocator)")
		emit(g, "\t\t\t}")
		emit(g, "\t\t\treturn nil, ierr")
		emit(g, "\t\t}")
		emit(g, "\t\tout[i] = item")
		emit(g, "\t}")
	} else {
		emitf(g, "\tif len(vv.items) != %d {", d.fixed_len)
		emit(g, "\t\treturn {}, .Type_Mismatch")
		emit(g, "\t}")
		emitf(g, "\tout: [%d]%s", d.fixed_len, desc_type(g, d.elem))
		emitf(g, "\tfor i in 0 ..< %d {", d.fixed_len)
		emitf(g, "\t\titem, ierr := %s(&vv.items[i], allocator)", child_from)
		emit(g, "\t\tif ierr != .None {")
		emit(g, "\t\t\tfor k in 0 ..< i {")
		emitf(g, "\t\t\t\t%s(&out[k], allocator)", child_destroy)
		emit(g, "\t\t\t}")
		emit(g, "\t\t\treturn {}, ierr")
		emit(g, "\t\t}")
		emit(g, "\t\tout[i] = item")
		emit(g, "\t}")
	}
	emit(g, "\tif len(vv.items) > 0 {")
	emit(g, "\t\tdelete(vv.items, allocator)")
	emit(g, "\t}")
	emit(g, "\tsrc^ = abi.Val_Uint{}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
}

@(private)
emit_from_tuple :: proc(g: ^Generator, d: Desc, from: string) {
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(src: ^abi.Abi_Value, allocator := context.allocator) -> (%s, abi.Error) {", from, d.odin_type)
	emit(g, "\tcurrent := src^")
	emit(g, "\tvv, ok := current.(abi.Val_Tuple)")
	emit(g, "\tif !ok {")
	emit(g, "\t\treturn {}, .Type_Mismatch")
	emit(g, "\t}")
	emitf(g, "\tif len(vv.fields) != %d {", len(d.fields))
	emit(g, "\t\treturn {}, .Type_Mismatch")
	emit(g, "\t}")
	emitf(g, "\tout: %s", d.odin_type)
	for i := 0; i < len(d.fields); i += 1 {
		field := d.fields[i]
		child_from := helper_name(g, "from_abi", field.desc)
		emitf(g, "\titem_%d, err_%d := %s(&vv.fields[%d], allocator)", i, i, child_from, i)
		destroy_name := helper_name(g, "destroy", d.id)
		emitf(g, "\tif err_%d != .None {", i)
		emitf(g, "\t\t%s(&out, allocator)", destroy_name)
		emitf(g, "\t\treturn {}, err_%d", i)
		emit(g, "\t}")
		emitf(g, "\tout.%s = item_%d", field.name, i)
	}
	emit(g, "\tif len(vv.fields) > 0 {")
	emit(g, "\t\tdelete(vv.fields, allocator)")
	emit(g, "\t}")
	emit(g, "\tsrc^ = abi.Val_Uint{}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
}

@(private)
emit_from_abi :: proc(g: ^Generator, d: Desc) {
	from := helper_name(g, "from_abi", d.id)
	switch d.kind {
	case .Uint, .Int, .Address, .Bool:
		emit_from_scalar(g, d, from)
	case .Fixed_Bytes:
		emit_from_fixed_bytes(g, d, from)
	case .Bytes, .String:
		emit_from_bytes_or_string(g, d, from)
	case .Fixed_Array, .Array:
		child_from := helper_name(g, "from_abi", d.elem)
		child_destroy := helper_name(g, "destroy", d.elem)
		emit_from_array(g, d, from, child_from, child_destroy)
	case .Tuple:
		emit_from_tuple(g, d, from)
	}
}

@(private)
emit_destroy :: proc(g: ^Generator, d: Desc) {
	name := helper_name(g, "destroy", d.id)
	emit(g, "@(private)")
	emitf(g, "%s :: proc(v: ^%s, allocator := context.allocator) {", name, d.odin_type)
	switch d.kind {
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
		emit(g, "\t_ = v")
		emit(g, "\t_ = allocator")
	case .Bytes:
		emit(g, "\tif len(v^) > 0 {")
		emit(g, "\t\tdelete(v^, allocator)")
		emit(g, "\t}")
		emit(g, "\tv^ = nil")
	case .String:
		emit(g, "\tif len(v^) > 0 {")
		emit(g, "\t\tdelete(v^, allocator)")
		emit(g, "\t}")
		emit(g, "\tv^ = \"\"")
	case .Fixed_Array:
		child_destroy := helper_name(g, "destroy", d.elem)
		emitf(g, "\tfor i in 0 ..< %d {", d.fixed_len)
		emitf(g, "\t\t%s(&v[i], allocator)", child_destroy)
		emit(g, "\t}")
	case .Array:
		child_destroy := helper_name(g, "destroy", d.elem)
		emit(g, "\tfor i in 0 ..< len(v^) {")
		emitf(g, "\t\t%s(&v^[i], allocator)", child_destroy)
		emit(g, "\t}")
		emit(g, "\tif len(v^) > 0 {")
		emit(g, "\t\tdelete(v^, allocator)")
		emit(g, "\t}")
		emit(g, "\tv^ = nil")
	case .Tuple:
		for field in d.fields {
			child_destroy := helper_name(g, "destroy", field.desc)
			emitf(g, "\t%s(&v.%s, allocator)", child_destroy, field.name)
		}
	}
	emit(g, "}")
}

@(private)
emit_free_borrowed :: proc(g: ^Generator, d: Desc) {
	name := helper_name(g, "free_borrowed", d.id)
	emit(g, "@(private)")
	emitf(g, "%s :: proc(v: ^abi.Abi_Value, allocator := context.allocator) {", name)
	switch d.kind {
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes, .Bytes, .String:
		emit(g, "\t_ = v")
		emit(g, "\t_ = allocator")
	case .Fixed_Array, .Array:
		child_free := helper_name(g, "free_borrowed", d.elem)
		emit(g, "\tcurrent := v^")
		emit(g, "\tarr, ok := current.(abi.Val_Array)")
		emit(g, "\tif !ok {")
		emit(g, "\t\treturn")
		emit(g, "\t}")
		emit(g, "\tfor i in 0 ..< len(arr.items) {")
		emitf(g, "\t\t%s(&arr.items[i], allocator)", child_free)
		emit(g, "\t}")
		emit(g, "\tif len(arr.items) > 0 {")
		emit(g, "\t\tdelete(arr.items, allocator)")
		emit(g, "\t}")
		emit(g, "\tv^ = abi.Val_Uint{}")
	case .Tuple:
		emit(g, "\tcurrent := v^")
		emit(g, "\ttup, ok := current.(abi.Val_Tuple)")
		emit(g, "\tif !ok {")
		emit(g, "\t\treturn")
		emit(g, "\t}")
		for i := 0; i < len(d.fields); i += 1 {
			child_free := helper_name(g, "free_borrowed", d.fields[i].desc)
			emitf(g, "\tif len(tup.fields) > %d {", i)
			emitf(g, "\t\t%s(&tup.fields[%d], allocator)", child_free, i)
			emit(g, "\t}")
		}
		emit(g, "\tif len(tup.fields) > 0 {")
		emit(g, "\t\tdelete(tup.fields, allocator)")
		emit(g, "\t}")
		emit(g, "\tv^ = abi.Val_Uint{}")
	}
	emit(g, "}")
}

@(private, require_results)
emit_all_helpers :: proc(g: ^Generator) -> abi.Error {
	emit_parse_helpers(g)
	for d in g.descs {
		emit_to_abi(g, d)
		emit_from_abi(g, d)
		emit_destroy(g, d)
		emit_free_borrowed(g, d)
	}
	if g.failed {
		return .Alloc_Failed
	}
	return .None
}
