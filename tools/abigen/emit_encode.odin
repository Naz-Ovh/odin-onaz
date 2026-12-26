package main

import "core:fmt"

// Direct ABI byte writer for functions with dynamic inputs: range checks,
// exact size pass with checked arithmetic, one allocation, then heads/tails.

@(private, require_results)
desc_is_dynamic :: proc(g: ^Generator, id: int) -> bool {
	d := g.descs[id]
	switch d.kind {
	case .Bytes, .String, .Array:
		return true
	case .Fixed_Array:
		if d.fixed_len <= 0 {
			return false
		}
		return desc_is_dynamic(g, d.elem)
	case .Tuple:
		for field in d.fields {
			if desc_is_dynamic(g, field.desc) {
				return true
			}
		}
		return false
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
		return false
	}
	return false
}

@(private, require_results)
desc_head_words :: proc(g: ^Generator, id: int) -> int {
	if desc_is_dynamic(g, id) {
		return 1
	}
	return static_words(g, id)
}

@(private)
mark_enc_reachable :: proc(g: ^Generator, id: int, need: []bool) {
	if !desc_is_dynamic(g, id) || need[id] {
		return
	}
	need[id] = true
	d := g.descs[id]
	switch d.kind {
	case .Array, .Fixed_Array:
		mark_enc_reachable(g, d.elem, need)
	case .Tuple:
		for field in d.fields {
			mark_enc_reachable(g, field.desc, need)
		}
	case .Bytes, .String, .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
	}
}

@(private)
emit_add_size_block :: proc(g: ^Generator, indent: string, size_name, expr: string) {
	inner := concat_name(indent, "\t", g.alloc)
	emitf(g, "%s{", indent)
	emitf(g, "%ssz, serr := %s(%s)", inner, size_name, expr)
	emitf(g, "%sif serr != .None {", inner)
	emitf(g, "%s\treturn 0, serr", inner)
	emitf(g, "%s}", inner)
	emitf(g, "%snext, terr := abi.word_add_len(total, sz)", inner)
	emitf(g, "%sif terr != .None {", inner)
	emitf(g, "%s\treturn 0, terr", inner)
	emitf(g, "%s}", inner)
	emitf(g, "%stotal = next", inner)
	emitf(g, "%s}", indent)
}

@(private)
emit_enc_size_helper :: proc(g: ^Generator, d: Desc) {
	name := helper_name(g, "enc_size", d.id)
	emit(g, "@(private, require_results)")
	emitf(g, "%s :: proc(v: %s) -> (int, abi.Error) {", name, d.odin_type)
	switch d.kind {
	case .Bytes, .String:
		emit(g, "\treturn abi.word_bytes_span(len(v))")
	case .Array:
		emit(g, "\tn := len(v)")
		if desc_is_dynamic(g, d.elem) {
			emit(g, "\tif n > (max(int) - 32) / 32 {")
			emit(g, "\t\treturn 0, abi.Error.Out_Of_Range")
			emit(g, "\t}")
			emit(g, "\ttotal := 32 + n * 32")
			child_size := helper_name(g, "enc_size", d.elem)
			emit(g, "\tfor Loop_0 in 0 ..< n {")
			emit_add_size_block(g, "\t\t", child_size, "v[Loop_0]")
			emit(g, "\t}")
			emit(g, "\treturn total, .None")
		} else {
			elem_bytes := static_words(g, d.elem) * 32
			if elem_bytes > 0 {
				emitf(g, "\tif n > (max(int) - 32) / %d {", elem_bytes)
				emit(g, "\t\treturn 0, abi.Error.Out_Of_Range")
				emit(g, "\t}")
				emitf(g, "\treturn 32 + n * %d, .None", elem_bytes)
			} else {
				emit(g, "\t_ = n")
				emit(g, "\treturn 32, .None")
			}
		}
	case .Fixed_Array:
		emitf(g, "\ttotal := %d", d.fixed_len * 32)
		child_size := helper_name(g, "enc_size", d.elem)
		emitf(g, "\tfor Loop_0 in 0 ..< %d {", d.fixed_len)
		emit_add_size_block(g, "\t\t", child_size, "v[Loop_0]")
		emit(g, "\t}")
		emit(g, "\treturn total, .None")
	case .Tuple:
		head_words := 0
		for field in d.fields {
			head_words += desc_head_words(g, field.desc)
		}
		emitf(g, "\ttotal := %d", head_words * 32)
		for field in d.fields {
			if desc_is_dynamic(g, field.desc) {
				child_size := helper_name(g, "enc_size", field.desc)
				emit_add_size_block(
					g,
					"\t",
					child_size,
					fmt.aprintf("v.%s", field.name, allocator = g.alloc),
				)
			}
		}
		emit(g, "\treturn total, .None")
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
	}
	emit(g, "}")
}

@(private)
emit_enc_write_helper :: proc(g: ^Generator, d: Desc) {
	name := helper_name(g, "enc_write", d.id)
	emit(g, "@(private)")
	emitf(g, "%s :: proc(w: ^abi.Word_Writer, v: %s) {", name, d.odin_type)
	loops := 0
	switch d.kind {
	case .Bytes:
		emit(g, "\tabi.word_put_bytes(w, v)")
	case .String:
		emit(g, "\tabi.word_put_string(w, v)")
	case .Array:
		emit(g, "\tabi.word_put_u64(w, u64(len(v)))")
		if desc_is_dynamic(g, d.elem) {
			child_write := helper_name(g, "enc_write", d.elem)
			emit(g, "\tbase := w.pos")
			emit(g, "\ttail_pos := base + len(v) * 32")
			emit(g, "\tfor Loop_0 in 0 ..< len(v) {")
			emit(g, "\t\tabi.word_put_u64(w, u64(tail_pos - base))")
			emit(g, "\t\tnext_head := w.pos")
			emit(g, "\t\tw.pos = tail_pos")
			emitf(g, "\t\t%s(w, v[Loop_0])", child_write)
			emit(g, "\t\ttail_pos = w.pos")
			emit(g, "\t\tw.pos = next_head")
			emit(g, "\t}")
			emit(g, "\tw.pos = tail_pos")
		} else {
			loop_name := fmt.aprintf("Loop_%d", loops, allocator = g.alloc)
			loops += 1
			emitf(g, "\tfor %s in 0 ..< len(v) {", loop_name)
			loop_expr := fmt.aprintf("v[%s]", loop_name, allocator = g.alloc)
			static_writes(g, d.elem, loop_expr, "\t\t", "w", &loops)
			emit(g, "\t}")
		}
	case .Fixed_Array:
		child_write := helper_name(g, "enc_write", d.elem)
		emit(g, "\tbase := w.pos")
		emitf(g, "\ttail_pos := base + %d", d.fixed_len * 32)
		emitf(g, "\tfor Loop_0 in 0 ..< %d {", d.fixed_len)
		emit(g, "\t\tabi.word_put_u64(w, u64(tail_pos - base))")
		emit(g, "\t\tnext_head := w.pos")
		emit(g, "\t\tw.pos = tail_pos")
		emitf(g, "\t\t%s(w, v[Loop_0])", child_write)
		emit(g, "\t\ttail_pos = w.pos")
		emit(g, "\t\tw.pos = next_head")
		emit(g, "\t}")
		emit(g, "\tw.pos = tail_pos")
	case .Tuple:
		head_words := 0
		for field in d.fields {
			head_words += desc_head_words(g, field.desc)
		}
		emit(g, "\tbase := w.pos")
		emitf(g, "\ttail_pos := base + %d", head_words * 32)
		for field in d.fields {
			if desc_is_dynamic(g, field.desc) {
				child_write := helper_name(g, "enc_write", field.desc)
				emit(g, "\tabi.word_put_u64(w, u64(tail_pos - base))")
				emit(g, "\t{")
				emit(g, "\t\tnext_head := w.pos")
				emit(g, "\t\tw.pos = tail_pos")
				emitf(g, "\t\t%s(w, v.%s)", child_write, field.name)
				emit(g, "\t\ttail_pos = w.pos")
				emit(g, "\t\tw.pos = next_head")
				emit(g, "\t}")
			} else {
				expr := fmt.aprintf("v.%s", field.name, allocator = g.alloc)
				static_writes(g, field.desc, expr, "\t", "w", &loops)
			}
		}
		emit(g, "\tw.pos = tail_pos")
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes:
	}
	emit(g, "}")
}

@(private)
emit_dynamic_encode :: proc(g: ^Generator, fn: G_Fn) {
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
	head_words := 0
	for field in fn.inputs {
		head_words += desc_head_words(g, field.desc)
	}
	emitf(g, "\ttotal := %d", 4 + head_words * 32)
	for field in fn.inputs {
		if !desc_is_dynamic(g, field.desc) {
			continue
		}
		size_name := helper_name(g, "enc_size", field.desc)
		emit(g, "\t{")
		emitf(g, "\t\tsz, serr := %s(%s)", size_name, field.name)
		emit(g, "\t\tif serr != .None {")
		emit(g, "\t\t\treturn nil, serr")
		emit(g, "\t\t}")
		emit(g, "\t\tnext, terr := abi.word_add_len(total, sz)")
		emit(g, "\t\tif terr != .None {")
		emit(g, "\t\t\treturn nil, terr")
		emit(g, "\t\t}")
		emit(g, "\t\ttotal = next")
		emit(g, "\t}")
	}
	// Every head word, payload byte and padded tail byte is written below
	// (word_put_bytes zeroes each final padded word), so no zero fill is needed.
	emit(g, "\tout, oerr := non_zero_make([]u8, total, allocator)")
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn nil, abi.Error.Alloc_Failed")
	emit(g, "\t}")
	emit(g, "\tw, werr := abi.word_writer_init(out, total)")
	emit(g, "\tif werr != .None {")
	emit(g, "\t\tdelete(out, allocator)")
	emit(g, "\t\treturn nil, werr")
	emit(g, "\t}")
	emitf(g, "\tabi.word_put_selector(&w, %s)", fn.selector_con)
	emit(g, "\tbase_pos := w.pos")
	emitf(g, "\ttail_pos := base_pos + %d", head_words * 32)
	for field in fn.inputs {
		if desc_is_dynamic(g, field.desc) {
			write_name := helper_name(g, "enc_write", field.desc)
			emit(g, "\tabi.word_put_u64(&w, u64(tail_pos - base_pos))")
			emit(g, "\t{")
			emit(g, "\t\tnext_head := w.pos")
			emit(g, "\t\tw.pos = tail_pos")
			emitf(g, "\t\t%s(&w, %s)", write_name, field.name)
			emit(g, "\t\ttail_pos = w.pos")
			emit(g, "\t\tw.pos = next_head")
			emit(g, "\t}")
		} else {
			static_writes(g, field.desc, field.name, "\t", "&w", &loops)
		}
	}
	emit(g, "\tw.pos = tail_pos")
	emit(g, "\t_, derr := abi.word_writer_done(&w)")
	emit(g, "\tif derr != .None {")
	emit(g, "\t\tdelete(out, allocator)")
	emit(g, "\t\treturn nil, derr")
	emit(g, "\t}")
	emit(g, "\treturn out, .None")
	emit(g, "}")
	emit(g, "")
}
