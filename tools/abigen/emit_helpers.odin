package main

import "core:fmt"
import abi "onaz:chain/evm/abi"

// Emit the private destroy helpers and encoder/decode helper selection.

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
mark_destroy_reachable :: proc(g: ^Generator, id: int, need: []bool) {
	if need[id] {
		return
	}
	need[id] = true
	d := g.descs[id]
	switch d.kind {
	case .Fixed_Array, .Array:
		mark_destroy_reachable(g, d.elem, need)
	case .Tuple:
		for field in d.fields {
			mark_destroy_reachable(g, field.desc, need)
		}
	case .Uint, .Int, .Address, .Bool, .Fixed_Bytes, .Bytes, .String:
	}
}

@(private, require_results)
emit_all_helpers :: proc(g: ^Generator) -> abi.Error {
	need_enc := make([]bool, len(g.descs), g.alloc)
	need_destroy := make([]bool, len(g.descs), g.alloc)
	for fn in g.fns {
		for field in fn.inputs {
			mark_enc_reachable(g, field.desc, need_enc)
		}
		if len(fn.outputs) == 1 {
			mark_destroy_reachable(g, fn.outputs[0].desc, need_destroy)
		} else if len(fn.outputs) > 1 {
			mark_destroy_reachable(g, fn.result_desc, need_destroy)
		}
	}
	for ev in g.events {
		mark_destroy_reachable(g, ev.struct_desc, need_destroy)
	}
	for er in g.errs {
		mark_destroy_reachable(g, er.struct_desc, need_destroy)
	}
	for d in g.descs {
		if need_enc[d.id] {
			emit_enc_size_helper(g, d)
			emit_enc_write_helper(g, d)
		}
		if need_destroy[d.id] {
			emit_destroy(g, d)
		}
	}
	for node in g.decs {
		emit_dec_helper(g, node)
	}
	if g.failed {
		return .Alloc_Failed
	}
	return .None
}
