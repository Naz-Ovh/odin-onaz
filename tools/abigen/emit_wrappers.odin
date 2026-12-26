package main

import "core:fmt"
import abi "onaz:chain/evm/abi"

// Emit the public typed encode/decode wrappers.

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
	case abi.Type_Array:
		if tv.elem == nil {
			return false
		}
		return static_type_has_check(tv.elem^)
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
	case abi.Type_Array:
		if tv.elem == nil {
			return
		}
		name := fmt.aprintf("Loop_%d", loops^, allocator = g.alloc)
		loops^ += 1
		emitf(g, "%sfor %s in 0 ..< len(%s) {", indent, name, expr)
		static_checks(
			g,
			g.descs[d.elem],
			tv.elem^,
			fmt.aprintf("%s[%s]", expr, name, allocator = g.alloc),
			concat_name(indent, "\t", g.alloc),
			loops,
		)
		emitf(g, "%s}", indent)
	case abi.Type_Address:
	case abi.Type_Bool:
	case abi.Type_Fixed_Bytes:
	case abi.Type_Bytes:
	case abi.Type_String:
	}
}

@(private)
static_writes :: proc(g: ^Generator, id: int, expr: string, indent: string, writer: string, loops: ^int) {
	d := g.descs[id]
	switch d.kind {
	case .Uint:
		emitf(g, "%sabi.word_put_u256(%s, %s)", indent, writer, expr)
	case .Int:
		emitf(g, "%sabi.word_put_int(%s, %s)", indent, writer, expr)
	case .Address:
		emitf(g, "%sabi.word_put_address(%s, %s)", indent, writer, expr)
	case .Bool:
		emitf(g, "%sabi.word_put_bool(%s, %s)", indent, writer, expr)
	case .Fixed_Bytes:
		emitf(g, "%s{", indent)
		emitf(g, "%s\tfb := %s", indent, expr)
		emitf(g, "%s\tabi.word_put_fixed_bytes(%s, fb[:])", indent, writer)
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
			writer,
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
				writer,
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
	// Every byte is written: the selector fills 4 bytes and every word put
	// fills all 32 bytes (fixed-bytes zeroes its word first), so no zero fill
	// is needed and the writer size check is true by construction.
	emitf(g, "\tout, oerr := non_zero_make([]u8, %d, allocator)", total)
	emit(g, "\tif oerr != nil {")
	emit(g, "\t\treturn nil, abi.Error.Alloc_Failed")
	emit(g, "\t}")
	emit(g, "\tw := abi.Word_Writer{dst = out}")
	emitf(g, "\tabi.word_put_selector(&w, %s)", fn.selector_con)
	for field in fn.inputs {
		static_writes(g, field.desc, field.name, "\t", "&w", &loops)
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
	emit_dynamic_encode(g, fn)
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
