package main

import "core:fmt"
import abi "onaz:chain/evm/abi"

// Emit the public typed encode/decode wrappers.

@(private)
emit_string_array_line :: proc(g: ^Generator, var_name: string, items: []string, indent: string) {
	gf(g, "%s%s := [%d]string{", indent, var_name, len(items))
	for i := 0; i < len(items); i += 1 {
		if i > 0 {
			gf(g, ", ")
		}
		gf(g, "%s", quote_string(g, items[i]))
	}
	gf(g, "}\n")
}

@(private)
result_zero :: proc(g: ^Generator, fn: G_Fn) -> string {
	if fn.result_single {
		return zero_expr(g.descs[fn.outputs[0].desc])
	}
	return "{}"
}

@(private)
static_words :: proc(g: ^Generator, id: int) -> int {
	d := g.descs[id]
	switch d.kind {
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
		return 1
	case .Fixed_Array:
		if d.fixed_len <= 0 {
			return 0
		}
		return d.fixed_len * static_words(g, d.elem)
	case .Tuple:
		total := 0
		for field in d.fields {
			total += static_words(g, field.desc)
		}
		return total
	case .Bytes, .String, .Array:
		return 0
	}
	return 0
}

@(private, require_results)
static_type_has_check :: proc(t: abi.Abi_Type) -> bool {
	switch tv in t {
	case abi.Type_Uint:
		return tv.bits < 256
	case abi.Type_Int:
		return tv.bits < 256
	case abi.Type_Fixed_Array:
		if tv.len <= 0 || tv.elem == nil {
			return false
		}
		return static_type_has_check(tv.elem^)
	case abi.Type_Tuple:
		for comp in tv.components {
			if static_type_has_check(comp.type) {
				return true
			}
		}
		return false
	case abi.Type_Address:
		return false
	case abi.Type_Bool:
		return false
	case abi.Type_Fixed_Bytes:
		return false
	case abi.Type_Bytes:
		return false
	case abi.Type_String:
		return false
	case abi.Type_Array:
		return false
	}
	return false
}

@(private)
static_checks :: proc(
	g: ^Generator,
	d: Desc,
	t: abi.Abi_Type,
	expr: string,
	indent: string,
	loops: ^int,
) {
	if !static_type_has_check(t) {
		return
	}
	switch tv in t {
	case abi.Type_Uint:
		emitf(g, "%sif types.u256_bit_len(%s) > %d {", indent, expr, int(tv.bits))
		emitf(g, "%s\treturn nil, abi.Error.Out_Of_Range", indent)
		emitf(g, "%s}", indent)
	case abi.Type_Int:
		emitf(g, "%sif !abi.int_fits_bits(%s, %d) {", indent, expr, int(tv.bits))
		emitf(g, "%s\treturn nil, abi.Error.Out_Of_Range", indent)
		emitf(g, "%s}", indent)
	case abi.Type_Fixed_Array:
		if tv.len <= 0 || tv.elem == nil {
			return
		}
		name := fmt.aprintf("Loop_%d", loops^, allocator = g.alloc)
		loops^ += 1
		emitf(g, "%sfor %s in 0 ..< %d {", indent, name, tv.len)
		static_checks(
			g,
			g.descs[d.elem],
			tv.elem^,
			fmt.aprintf("%s[%s]", expr, name, allocator = g.alloc),
			concat_name(indent, "\t", g.alloc),
			loops,
		)
		emitf(g, "%s}", indent)
	case abi.Type_Tuple:
		for i in 0 ..< len(tv.components) {
			field := d.fields[i]
			static_checks(
				g,
				g.descs[field.desc],
				tv.components[i].type,
				fmt.aprintf("%s.%s", expr, field.name, allocator = g.alloc),
				indent,
				loops,
			)
		}
	case abi.Type_Address:
	case abi.Type_Bool:
	case abi.Type_Fixed_Bytes:
	case abi.Type_Bytes:
	case abi.Type_String:
	case abi.Type_Array:
	}
}

@(private)
static_writes :: proc(g: ^Generator, id: int, expr: string, indent: string, loops: ^int) {
	d := g.descs[id]
	switch d.kind {
	case .Uint:
		emitf(g, "%sabi.word_put_u256(&w, %s)", indent, expr)
	case .Int:
		emitf(g, "%sabi.word_put_int(&w, %s)", indent, expr)
	case .Address:
		emitf(g, "%sabi.word_put_address(&w, %s)", indent, expr)
	case .Bool:
		emitf(g, "%sabi.word_put_bool(&w, %s)", indent, expr)
	case .Fixed_Bytes:
		emitf(g, "%s{", indent)
		emitf(g, "%s\tfb := %s", indent, expr)
		emitf(g, "%s\tabi.word_put_fixed_bytes(&w, fb[:])", indent)
		emitf(g, "%s}", indent)
	case .Fixed_Array:
		if d.fixed_len <= 0 {
			return
		}
		name := fmt.aprintf("Loop_%d", loops^, allocator = g.alloc)
		loops^ += 1
		emitf(g, "%sfor %s in 0 ..< %d {", indent, name, d.fixed_len)
		static_writes(
			g,
			d.elem,
			fmt.aprintf("%s[%s]", expr, name, allocator = g.alloc),
			concat_name(indent, "\t", g.alloc),
			loops,
		)
		emitf(g, "%s}", indent)
	case .Tuple:
		for field in d.fields {
			static_writes(
				g,
				field.desc,
				fmt.aprintf("%s.%s", expr, field.name, allocator = g.alloc),
				indent,
				loops,
			)
		}
	case .Bytes, .String, .Array:
	}
}

@(private)
emit_static_encode :: proc(g: ^Generator, fn: G_Fn) {
	total := 4
	for field in fn.inputs {
		total += static_words(g, field.desc) * 32
	}
	emit(g, "@(require_results)")
	gf(g, "%s :: proc(", fn.encode_proc)
	for i := 0; i < len(fn.inputs); i += 1 {
		if i > 0 {
			gf(g, ", ")
		}
		field := fn.inputs[i]
		gf(g, "%s: %s", field.name, desc_type(g, field.desc))
	}
	if len(fn.inputs) > 0 {
		gf(g, ", ")
	}
	gf(g, "allocator := context.allocator) -> ([]u8, abi.Error) {\n")
	loops := 0
	for i in 0 ..< len(fn.inputs) {
		field := fn.inputs[i]
		static_checks(g, g.descs[field.desc], fn.input_abi[i], field.name, "\t", &loops)
	}
	emitf(g, "\tout, oerr := make([]u8, %d, allocator)", total)
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn nil, abi.Error.Alloc_Failed")
	emit(g, "\t}")
	emitf(g, "\tw, werr := abi.word_writer_init(out, %d)", total)
	emit(g, "\tif werr != .None {")
	emit(g, "\t\tdelete(out, allocator)")
	emit(g, "\t\treturn nil, werr")
	emit(g, "\t}")
	emitf(g, "\tabi.word_put_selector(&w, %s)", fn.selector_con)
	for field in fn.inputs {
		static_writes(g, field.desc, field.name, "\t", &loops)
	}
	emit(g, "\t_, derr := abi.word_writer_done(&w)")
	emit(g, "\tif derr != .None {")
	emit(g, "\t\tdelete(out, allocator)")
	emit(g, "\t\treturn nil, derr")
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}

@(private)
emit_fn_encode :: proc(g: ^Generator, fn: G_Fn) {
	if fn.inputs_static {
		emit_static_encode(g, fn)
		return
	}
	emit(g, "@(require_results)")
	gf(g, "%s :: proc(", fn.encode_proc)
	for i := 0; i < len(fn.inputs); i += 1 {
		if i > 0 {
			gf(g, ", ")
		}
		field := fn.inputs[i]
		gf(g, "%s: %s", field.name, desc_type(g, field.desc))
	}
	if len(fn.inputs) > 0 {
		gf(g, ", ")
	}
	gf(g, "allocator := context.allocator) -> ([]u8, abi.Error) {\n")
	emit_string_array_line(g, "type_strs", fn.input_types, "\t")
	emitf(g, "\tparam_types, terr := %s_parse_types(type_strs[:], allocator)", g.helper_prefix)
	emit(g, "\tif terr != .None {")
	emit(g, "\t\treturn nil, terr")
	emit(g, "\t}")
	emitf(g, "\tdefer %s_destroy_types(param_types, allocator)", g.helper_prefix)
	emitf(g, "\tvalues := [%d]abi.Abi_Value{}", len(fn.inputs))
	for i := 0; i < len(fn.inputs); i += 1 {
		field := fn.inputs[i]
		to_name := helper_name(g, "to_abi", field.desc)
		emitf(g, "\tval_%d, err_%d := %s(%s, allocator)", i, i, to_name, field.name)
		emitf(g, "\tif err_%d != .None {", i)
		for j := 0; j < i; j += 1 {
			free_name := helper_name(g, "free_borrowed", fn.inputs[j].desc)
			emitf(g, "\t\t%s(&values[%d], allocator)", free_name, j)
		}
		emitf(g, "\t\treturn nil, err_%d", i)
		emit(g, "\t}")
		emitf(g, "\tvalues[%d] = val_%d", i, i)
	}
	if len(fn.inputs) > 0 {
		emit(g, "\tdefer {")
		for i := 0; i < len(fn.inputs); i += 1 {
			free_name := helper_name(g, "free_borrowed", fn.inputs[i].desc)
			emitf(g, "\t\t%s(&values[%d], allocator)", free_name, i)
		}
		emit(g, "\t}")
	}
	emitf(g, "\treturn abi.encode_call(%s, param_types, values[:], allocator)", quote_string(g, fn.sig))
	emit(g, "}")
	emit(g, "")
}

@(private)
emit_fn_decode :: proc(g: ^Generator, fn: G_Fn) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", fn.decode_proc, fn.result_type)
	emit_string_array_line(g, "type_strs", fn.output_types, "\t")
	emitf(g, "\tparam_types, terr := %s_parse_types(type_strs[:], allocator)", g.helper_prefix)
	emit(g, "\tif terr != .None {")
	emitf(g, "\t\treturn %s, terr", result_zero(g, fn))
	emit(g, "\t}")
	emitf(g, "\tdefer %s_destroy_types(param_types, allocator)", g.helper_prefix)
	if len(fn.outputs) == 0 {
		emit(g, "\t_, derr := abi.decode_params(param_types, data, allocator)")
		emit(g, "\tif derr != .None {")
		emitf(g, "\t\treturn %s, derr", result_zero(g, fn))
		emit(g, "\t}")
		emitf(g, "\treturn %s, .None", result_zero(g, fn))
	} else {
		emit(g, "\tvals, derr := abi.decode_params(param_types, data, allocator)")
		emit(g, "\tif derr != .None {")
		emitf(g, "\t\treturn %s, derr", result_zero(g, fn))
		emit(g, "\t}")
		if fn.result_single {
			from_name := helper_name(g, "from_abi", fn.outputs[0].desc)
			emitf(g, "\tout, ferr := %s(&vals[0], allocator)", from_name)
			emit(g, "\tif ferr != .None {")
			emit(g, "\t\tabi.values_destroy(vals, allocator)")
			emitf(g, "\t\treturn %s, ferr", result_zero(g, fn))
			emit(g, "\t}")
			emit(g, "\tabi.values_destroy(vals, allocator)")
			emit(g, "\treturn out, .None")
		} else {
			from_name := helper_name(g, "from_abi", fn.result_desc)
			emit(g, "\ttmp: abi.Abi_Value = abi.Val_Tuple{fields = vals}")
			emitf(g, "\tout, ferr := %s(&tmp, allocator)", from_name)
			emit(g, "\tif ferr != .None {")
			emit(g, "\t\tabi.values_destroy(vals, allocator)")
			emitf(g, "\t\treturn %s, ferr", result_zero(g, fn))
			emit(g, "\t}")
			emit(g, "\treturn out, .None")
		}
	}
	emit(g, "}")
	emit(g, "")
}

@(private)
emit_event_decode :: proc(g: ^Generator, ev: G_Event) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(log_topics: []types.Hash, log_data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", ev.proc_name, ev.struct_name)
	emit_string_array_line(g, "type_strs", ev.input_types, "\t")
	emitf(g, "\tparam_types, terr := %s_parse_types(type_strs[:], allocator)", g.helper_prefix)
	emit(g, "\tif terr != .None {")
	emit(g, "\t\treturn {}, terr")
	emit(g, "\t}")
	emitf(g, "\tdefer %s_destroy_types(param_types, allocator)", g.helper_prefix)
	emitf(g, "\tinputs := [%d]abi.Abi_Param{}", len(ev.fields))
	for i := 0; i < len(ev.fields); i += 1 {
		indexed := "false"
		if ev.ev.inputs[i].indexed {
			indexed = "true"
		}
		emitf(g, "\tinputs[%d] = abi.Abi_Param{name = \"\", type = param_types[%d], indexed = %s}", i, i, indexed)
	}
	anon := "false"
	if ev.ev.anonymous {
		anon = "true"
	}
	emitf(g, "\tevent := abi.Abi_Event{name = %s, inputs = inputs[:], anonymous = %s}", quote_string(g, ev.ev.name), anon)
	emit(g, "\tvals, derr := abi.decode_event_log(event, log_topics, log_data, allocator)")
	emit(g, "\tif derr != .None {")
	emit(g, "\t\treturn {}, derr")
	emit(g, "\t}")
	from_name := helper_name(g, "from_abi", ev.struct_desc)
	emit(g, "\ttmp: abi.Abi_Value = abi.Val_Tuple{fields = vals}")
	emitf(g, "\tout, ferr := %s(&tmp, allocator)", from_name)
	emit(g, "\tif ferr != .None {")
	emit(g, "\t\tabi.values_destroy(vals, allocator)")
	emit(g, "\t\treturn {}, ferr")
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}

@(private)
emit_error_decode :: proc(g: ^Generator, er: G_Error) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", er.proc_name, er.struct_name)
	emit(g, "\tif len(data) < 4 {")
	emit(g, "\t\treturn {}, .Input_Too_Short")
	emit(g, "\t}")
	emit(g, "\tactual: [4]u8")
	emit(g, "\tcopy(actual[:], data[:4])")
	emitf(g, "\tif actual != %s {", er.selector_con)
	emit(g, "\t\treturn {}, .Selector_Mismatch")
	emit(g, "\t}")
	emit_string_array_line(g, "type_strs", er.input_types, "\t")
	emitf(g, "\tparam_types, terr := %s_parse_types(type_strs[:], allocator)", g.helper_prefix)
	emit(g, "\tif terr != .None {")
	emit(g, "\t\treturn {}, terr")
	emit(g, "\t}")
	emitf(g, "\tdefer %s_destroy_types(param_types, allocator)", g.helper_prefix)
	emit(g, "\tvals, derr := abi.decode_params(param_types, data[4:], allocator)")
	emit(g, "\tif derr != .None {")
	emit(g, "\t\treturn {}, derr")
	emit(g, "\t}")
	from_name := helper_name(g, "from_abi", er.struct_desc)
	emit(g, "\ttmp: abi.Abi_Value = abi.Val_Tuple{fields = vals}")
	emitf(g, "\tout, ferr := %s(&tmp, allocator)", from_name)
	emit(g, "\tif ferr != .None {")
	emit(g, "\t\tabi.values_destroy(vals, allocator)")
	emit(g, "\t\treturn {}, ferr")
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}

@(private, require_results)
emit_all_wrappers :: proc(g: ^Generator) -> abi.Error {
	for fn in g.fns {
		emit_fn_encode(g, fn)
		emit_fn_decode(g, fn)
	}
	for ev in g.events {
		emit_event_decode(g, ev)
	}
	for er in g.errs {
		emit_error_decode(g, er)
	}
	if g.failed {
		return .Alloc_Failed
	}
	return .None
}
