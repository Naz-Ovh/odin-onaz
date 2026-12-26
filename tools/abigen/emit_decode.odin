package main

import abi "onaz:chain/evm/abi"

// Direct word-reader decoders for function return values.

@(private, require_results)
register_decode_types :: proc(g: ^Generator) -> abi.Error {
	for idx in 0 ..< len(g.fns) {
		fn := &g.fns[idx]
		fn.output_dec = make([]int, len(fn.outputs), g.alloc)
		for j in 0 ..< len(fn.outputs) {
			nid, nerr := build_dec_node(g, fn.outputs[j].desc, fn.output_abi[j])
			if nerr != .None {
				return nerr
			}
			fn.output_dec[j] = nid
		}
	}
	for idx in 0 ..< len(g.events) {
		ev := &g.events[idx]
		ev.input_dec = make([]int, len(ev.ev.inputs), g.alloc)
		for j in 0 ..< len(ev.ev.inputs) {
			ev.input_dec[j] = -1
			if ev.ev.inputs[j].indexed && is_hashed_topic(ev.input_abi[j]) {
				continue
			}
			nid, nerr := build_dec_node(g, ev.fields[j].desc, ev.input_abi[j])
			if nerr != .None {
				return nerr
			}
			ev.input_dec[j] = nid
		}
	}
	for idx in 0 ..< len(g.errs) {
		er := &g.errs[idx]
		er.input_dec = make([]int, len(er.fields), g.alloc)
		for j in 0 ..< len(er.fields) {
			nid, nerr := build_dec_node(g, er.fields[j].desc, er.input_abi[j])
			if nerr != .None {
				return nerr
			}
			er.input_dec[j] = nid
		}
	}
	return .None
}

@(private, require_results)
build_dec_node :: proc(g: ^Generator, desc_id: int, t: abi.Abi_Type) -> (int, abi.Error) {
	canon, cerr := abi.type_canonical(t, g.alloc)
	if cerr != .None {
		return -1, cerr
	}
	for node in g.decs {
		if node.canonical == canon {
			return node.id, .None
		}
	}
	d := g.descs[desc_id]
	node := G_Dec_Node{
		desc_id = desc_id,
		kind = d.kind,
		odin_type = d.odin_type,
		canonical = canon,
		is_dyn = desc_is_dynamic(g, desc_id),
		head_words = desc_head_words(g, desc_id),
	}
	switch tv in t {
	case abi.Type_Uint:
		node.bits = tv.bits
	case abi.Type_Int:
		node.bits = tv.bits
	case abi.Type_Fixed_Bytes:
		node.fixed_len = int(tv.len)
	case abi.Type_Fixed_Array:
		if tv.elem == nil {
			return -1, .Invalid_Type
		}
		node.fixed_len = tv.len
		eid, eerr := build_dec_node(g, d.elem, tv.elem^)
		if eerr != .None {
			return -1, eerr
		}
		node.elem = eid
	case abi.Type_Array:
		if tv.elem == nil {
			return -1, .Invalid_Type
		}
		eid, eerr := build_dec_node(g, d.elem, tv.elem^)
		if eerr != .None {
			return -1, eerr
		}
		node.elem = eid
	case abi.Type_Tuple:
		if len(tv.components) != len(d.fields) {
			return -1, .Invalid_Type
		}
		fields := make([]G_Dec_Field, len(d.fields), g.alloc)
		for i in 0 ..< len(d.fields) {
			fid, ferr := build_dec_node(g, d.fields[i].desc, tv.components[i].type)
			if ferr != .None {
				return -1, ferr
			}
			fields[i] = G_Dec_Field{name = d.fields[i].name, node = fid}
		}
		node.fields = fields
	case abi.Type_Address:
	case abi.Type_Bool:
	case abi.Type_Bytes:
	case abi.Type_String:
	}
	node.id = len(g.decs)
	append(&g.decs, node)
	return node.id, .None
}

@(private)
emit_dec_cleanup_return :: proc(g: ^Generator, indent, zero, err_name, cleanup: string) {
	emitf(g, "%s%s(&out, allocator)", indent, cleanup)
	emitf(g, "%sreturn %s, %s", indent, zero, err_name)
}

@(private)
emit_dec_helper :: proc(g: ^Generator, node: G_Dec_Node) {
	name := helper_name(g, "dec", node.id)
	zero := zero_expr(g.descs[node.desc_id])
	zero_width := !node.is_dyn && node.head_words == 0
	emit(g, "@(private, require_results)")
	emitf(
		g,
		"%s :: proc(data: []u8, pos: int, budget_values: ^int, budget_zero: ^int, allocator := context.allocator) -> (%s, abi.Error) {",
		name,
		node.odin_type,
	)
	if zero_width {
		emit(g, "\tif budget_values^ >= abi.MAX_DECODE_VALUES || budget_zero^ >= abi.MAX_ZERO_WIDTH_VALUES {")
		emitf(g, "\t\treturn %s, abi.Error.Invalid_Length", zero)
		emit(g, "\t}")
		emit(g, "\tbudget_values^ += 1")
		emit(g, "\tbudget_zero^ += 1")
	} else {
		emit(g, "\tif budget_values^ >= abi.MAX_DECODE_VALUES {")
		emitf(g, "\t\treturn %s, abi.Error.Invalid_Length", zero)
		emit(g, "\t}")
		emit(g, "\tbudget_values^ += 1")
	}
	switch node.kind {
	case .Uint:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emitf(g, "\treturn abi.word_reader_uint(&r, %d)", int(node.bits))
	case .Int:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emitf(g, "\treturn abi.word_reader_int(&r, %d)", int(node.bits))
	case .Address:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emit(g, "\treturn abi.word_reader_address(&r)")
	case .Bool:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emit(g, "\treturn abi.word_reader_bool(&r)")
	case .Fixed_Bytes:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emitf(g, "\treturn abi.word_reader_fixed_bytes(&r, %d)", node.fixed_len)
	case .Bytes:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emit(g, "\tview, verr := abi.word_reader_bytes(&r)")
		emit(g, "\tif verr != .None {")
		emit(g, "\t\treturn nil, verr")
		emit(g, "\t}")
		emit(g, "\tif len(view) == 0 {")
		emit(g, "\t\treturn nil, .None")
		emit(g, "\t}")
		emit(g, "\tout, oerr := make([]u8, len(view), allocator)")
		emit(g, "\tif oerr != nil {")
		emit(g, "\t\treturn nil, abi.Error.Alloc_Failed")
		emit(g, "\t}")
		emit(g, "\tcopy(out, view)")
		emit(g, "\treturn out, .None")
	case .String:
		emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
		emit(g, "\tview, verr := abi.word_reader_bytes(&r)")
		emit(g, "\tif verr != .None {")
		emit(g, "\t\treturn \"\", verr")
		emit(g, "\t}")
		emit(g, "\tif len(view) == 0 {")
		emit(g, "\t\treturn \"\", .None")
		emit(g, "\t}")
		emit(g, "\tout, oerr := make([]u8, len(view), allocator)")
		emit(g, "\tif oerr != nil {")
		emit(g, "\t\treturn \"\", abi.Error.Alloc_Failed")
		emit(g, "\t}")
		emit(g, "\tcopy(out, view)")
		emit(g, "\treturn string(out), .None")
	case .Fixed_Array:
		emit_dec_fixed_array(g, node)
	case .Array:
		emit_dec_array(g, node)
	case .Tuple:
		emit_dec_tuple(g, node)
	}
	emit(g, "}")
}

@(private)
emit_dec_fixed_array :: proc(g: ^Generator, node: G_Dec_Node) {
	child := g.decs[node.elem]
	cleanup := helper_name(g, "destroy", node.desc_id)
	if node.fixed_len <= 0 {
		emit(g, "\treturn {}, .None")
		return
	}
	if !child.is_dyn && child.head_words == 0 {
		emit(g, "\tif pos < 0 || pos > len(data) {")
		emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
		emit(g, "\t}")
		if node.fixed_len > abi.MAX_ZERO_WIDTH_VALUES {
			emit(g, "\treturn {}, abi.Error.Invalid_Length")
			return
		}
		emitf(g, "\tif %d > abi.MAX_DECODE_VALUES - budget_values^ {", node.fixed_len)
		emit(g, "\t\treturn {}, abi.Error.Invalid_Length")
		emit(g, "\t}")
		emitf(g, "\tif %d > abi.MAX_ZERO_WIDTH_VALUES - budget_zero^ {", node.fixed_len)
		emit(g, "\t\treturn {}, abi.Error.Invalid_Length")
		emit(g, "\t}")
		emitf(g, "\tbudget_values^ += %d", node.fixed_len)
		emitf(g, "\tbudget_zero^ += %d", node.fixed_len)
		emit(g, "\treturn {}, .None")
		return
	}
	if child.is_dyn {
		head_bytes := node.fixed_len * 32
		emitf(g, "\tif pos < 0 || pos > len(data) || %d > len(data) - pos {", head_bytes)
		emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
		emit(g, "\t}")
		emitf(g, "\tif %d > abi.MAX_DECODE_VALUES - budget_values^ {", node.fixed_len)
		emit(g, "\t\treturn {}, abi.Error.Invalid_Length")
		emit(g, "\t}")
		emitf(g, "\tout: %s", node.odin_type)
		emitf(g, "\thead_end := pos + %d", head_bytes)
		emit(g, "\tcursor := pos")
		emitf(g, "\tfor Loop_0 in 0 ..< %d {", node.fixed_len)
		emit(g, "\t\tr := abi.word_reader_at(data, pos, cursor)")
		emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r, head_end)")
		emit(g, "\t\tif oerr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "oerr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\titem, derr := %s(data, target, budget_values, budget_zero, allocator)", helper_name(g, "dec", node.elem))
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
		emit(g, "\t\t}")
		emit(g, "\t\tout[Loop_0] = item")
		emit(g, "\t\tcursor += 32")
		emit(g, "\t}")
		emit(g, "\treturn out, .None")
		return
	}
	head_bytes := node.fixed_len * child.head_words * 32
	emitf(g, "\tif pos < 0 || pos > len(data) || %d > len(data) - pos {", head_bytes)
	emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
	emit(g, "\t}")
	emitf(g, "\tif %d > abi.MAX_DECODE_VALUES - budget_values^ {", node.fixed_len)
	emit(g, "\t\treturn {}, abi.Error.Invalid_Length")
	emit(g, "\t}")
	emitf(g, "\tout: %s", node.odin_type)
	emit(g, "\tcursor := pos")
	emitf(g, "\tfor Loop_0 in 0 ..< %d {", node.fixed_len)
	emitf(g, "\t\titem, derr := %s(data, cursor, budget_values, budget_zero, allocator)", helper_name(g, "dec", node.elem))
	emit(g, "\t\tif derr != .None {")
	emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
	emit(g, "\t\t}")
	emit(g, "\t\tout[Loop_0] = item")
	emitf(g, "\t\tcursor += %d", child.head_words * 32)
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
}

@(private)
emit_dec_array :: proc(g: ^Generator, node: G_Dec_Node) {
	child := g.decs[node.elem]
	cleanup := helper_name(g, "destroy", node.desc_id)
	emit(g, "\tr := abi.word_reader_at(data, pos, pos)")
	if child.is_dyn {
		emit(g, "\tcount, lerr := abi.word_reader_array_len(&r, 1, true)")
	} else {
		emitf(g, "\tcount, lerr := abi.word_reader_array_len(&r, %d, false)", child.head_words)
	}
	emit(g, "\tif lerr != .None {")
	emit(g, "\t\treturn nil, lerr")
	emit(g, "\t}")
	emit(g, "\tif count > abi.MAX_DECODE_VALUES - budget_values^ {")
	emit(g, "\t\treturn nil, abi.Error.Invalid_Length")
	emit(g, "\t}")
	if !child.is_dyn && child.head_words == 0 {
		emit(g, "\tif count > abi.MAX_ZERO_WIDTH_VALUES - budget_zero^ {")
		emit(g, "\t\treturn nil, abi.Error.Invalid_Length")
		emit(g, "\t}")
	}
	emit(g, "\tif count == 0 {")
	emit(g, "\t\treturn nil, .None")
	emit(g, "\t}")
	emitf(g, "\tout, oerr := make([]%s, count, allocator)", g.decs[node.elem].odin_type)
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn nil, abi.Error.Alloc_Failed")
	emit(g, "\t}")
	if child.is_dyn {
		emit(g, "\tbase := pos + 32")
		emit(g, "\thead_end := base + count * 32")
		emit(g, "\tcursor := base")
		emit(g, "\tfor Loop_0 in 0 ..< count {")
		emit(g, "\t\tr_off := abi.word_reader_at(data, base, cursor)")
		emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r_off, head_end)")
		emit(g, "\t\tif oerr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "nil", "oerr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\titem, derr := %s(data, target, budget_values, budget_zero, allocator)", helper_name(g, "dec", node.elem))
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "nil", "derr", cleanup)
		emit(g, "\t\t}")
		emit(g, "\t\tout[Loop_0] = item")
		emit(g, "\t\tcursor += 32")
		emit(g, "\t}")
	} else {
		emit(g, "\tcursor := pos + 32")
		emit(g, "\tfor Loop_0 in 0 ..< count {")
		emitf(g, "\t\titem, derr := %s(data, cursor, budget_values, budget_zero, allocator)", helper_name(g, "dec", node.elem))
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "nil", "derr", cleanup)
		emit(g, "\t\t}")
		emit(g, "\t\tout[Loop_0] = item")
		if child.head_words > 0 {
			emitf(g, "\t\tcursor += %d", child.head_words * 32)
		}
		emit(g, "\t}")
	}
	emit(g, "\treturn out, .None")
}

@(private)
emit_dec_tuple :: proc(g: ^Generator, node: G_Dec_Node) {
	cleanup := helper_name(g, "destroy", node.desc_id)
	head_words := 0
	has_dyn := false
	for field in node.fields {
		child := g.decs[field.node]
		head_words += child.head_words
		if child.is_dyn {
			has_dyn = true
		}
	}
	head_bytes := head_words * 32
	emitf(g, "\tif pos < 0 || pos > len(data) || %d > len(data) - pos {", head_bytes)
	emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
	emit(g, "\t}")
	emitf(g, "\tout: %s", node.odin_type)
	if len(node.fields) > 0 {
		emit(g, "\tcursor := pos")
	}
	if has_dyn {
		emitf(g, "\thead_end := pos + %d", head_bytes)
	}
	for field in node.fields {
		child := g.decs[field.node]
		emit(g, "\t{")
		if child.is_dyn {
			emit(g, "\t\tr := abi.word_reader_at(data, pos, cursor)")
			emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r, head_end)")
			emit(g, "\t\tif oerr != .None {")
			emit_dec_cleanup_return(g, "\t\t\t", "{}", "oerr", cleanup)
			emit(g, "\t\t}")
			emitf(g, "\t\titem, derr := %s(data, target, budget_values, budget_zero, allocator)", helper_name(g, "dec", field.node))
		} else {
			emitf(g, "\t\titem, derr := %s(data, cursor, budget_values, budget_zero, allocator)", helper_name(g, "dec", field.node))
		}
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\tout.%s = item", field.name)
		emit(g, "\t}")
		if child.is_dyn {
			emit(g, "\tcursor += 32")
		} else if child.head_words > 0 {
			emitf(g, "\tcursor += %d", child.head_words * 32)
		}
	}
	emit(g, "\treturn out, .None")
}

@(private)
emit_fn_decode :: proc(g: ^Generator, fn: G_Fn) {
	emit(g, "@(require_results)")
	emitf(g, "%s :: proc(data: []u8, allocator := context.allocator) -> (%s, abi.Error) {", fn.decode_proc, fn.result_type)
	if len(fn.outputs) == 0 {
		emit(g, "\treturn {}, .None")
		emit(g, "}")
		emit(g, "")
		return
	}
	if len(fn.outputs) == 1 {
		node := g.decs[fn.output_dec[0]]
		zero := zero_expr(g.descs[node.desc_id])
		head_bytes := node.head_words * 32
		if head_bytes > 0 {
			emitf(g, "\tif %d > len(data) {", head_bytes)
			emitf(g, "\t\treturn %s, abi.Error.Input_Too_Short", zero)
			emit(g, "\t}")
		}
		emit(g, "\tbudget_values := 0")
		emit(g, "\tbudget_zero := 0")
		if node.is_dyn {
			emit(g, "\tr := abi.word_reader_at(data, 0, 0)")
			emitf(g, "\ttarget, oerr := abi.word_reader_offset(&r, %d)", head_bytes)
			emit(g, "\tif oerr != .None {")
			emitf(g, "\t\treturn %s, oerr", zero)
			emit(g, "\t}")
			emitf(g, "\tout, derr := %s(data, target, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		} else {
			emitf(g, "\tout, derr := %s(data, 0, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		}
		emit(g, "\tif derr != .None {")
		emitf(g, "\t\treturn %s, derr", zero)
		emit(g, "\t}")
		emit(g, "\treturn out, .None")
		emit(g, "}")
		emit(g, "")
		return
	}
	head_words := 0
	has_dynamic := false
	for nid in fn.output_dec {
		node := g.decs[nid]
		head_words += node.head_words
		if node.is_dyn {
			has_dynamic = true
		}
	}
	head_bytes := head_words * 32
	if head_bytes > 0 {
		emitf(g, "\tif %d > len(data) {", head_bytes)
		emit(g, "\t\treturn {}, abi.Error.Input_Too_Short")
		emit(g, "\t}")
	}
	emitf(g, "\tout: %s", fn.result_type)
	emit(g, "\tcursor := 0")
	if has_dynamic {
		emitf(g, "\thead_end := %d", head_bytes)
	}
	emit(g, "\tbudget_values := 0")
	emit(g, "\tbudget_zero := 0")
	cleanup := helper_name(g, "destroy", fn.result_desc)
	for i in 0 ..< len(fn.outputs) {
		field := fn.outputs[i]
		node := g.decs[fn.output_dec[i]]
		emit(g, "\t{")
		if node.is_dyn {
			emit(g, "\t\tr := abi.word_reader_at(data, 0, cursor)")
			emit(g, "\t\ttarget, oerr := abi.word_reader_offset(&r, head_end)")
			emit(g, "\t\tif oerr != .None {")
			emit_dec_cleanup_return(g, "\t\t\t", "{}", "oerr", cleanup)
			emit(g, "\t\t}")
			emitf(g, "\t\titem, derr := %s(data, target, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		} else {
			emitf(g, "\t\titem, derr := %s(data, cursor, &budget_values, &budget_zero, allocator)", helper_name(g, "dec", node.id))
		}
		emit(g, "\t\tif derr != .None {")
		emit_dec_cleanup_return(g, "\t\t\t", "{}", "derr", cleanup)
		emit(g, "\t\t}")
		emitf(g, "\t\tout.%s = item", field.name)
		emit(g, "\t}")
		if node.is_dyn {
			emit(g, "\tcursor += 32")
		} else if node.head_words > 0 {
			emitf(g, "\tcursor += %d", node.head_words * 32)
		}
	}
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}
