package main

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
emit_fn_encode :: proc(g: ^Generator, fn: G_Fn) {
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
