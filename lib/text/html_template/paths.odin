// Compile-time path resolution and type checks for template expressions.
package html_template

import "base:runtime"

Maybe_Parts :: struct {
	inner:      ^runtime.Type_Info,
	pure:       bool,
	tag_offset: uintptr,
	tag_size:   u8,
}

@(private)
maybe_parts :: proc(ti: ^runtime.Type_Info) -> (parts: Maybe_Parts, ok: bool) {
	if ti == nil {
		return {}, false
	}
	named, nok := ti.variant.(^runtime.Type_Info_Named)
	if !nok || named.pkg != "runtime" {
		return {}, false
	}
	name := named.name
	if len(name) < 6 || name[:6] != "Maybe(" {
		return {}, false
	}
	u, uok := runtime.type_info_base(ti).variant.(^runtime.Type_Info_Union)
	if !uok || len(u.variants) != 1 {
		return {}, false
	}
	inner := u.variants[0]
	pure := false
	ibase := runtime.type_info_base(inner)
	if _, pok := ibase.variant.(^runtime.Type_Info_Pointer); pok {
		pure = true
	}
	tag_size: u8 = 1
	if u.tag_type != nil {
		sz := u.tag_type.size
		if sz > 8 {
			sz = 8
		}
		if sz > 0 {
			tag_size = u8(sz)
		}
	}
	return Maybe_Parts{inner = inner, pure = pure, tag_offset = u.tag_offset, tag_size = tag_size}, true
}

@(private)
struct_info :: proc(ti: ^runtime.Type_Info) -> (si: ^runtime.Type_Info_Struct, ok: bool) {
	base := runtime.type_info_base(ti)
	if base == nil {
		return nil, false
	}
	si, ok = base.variant.(^runtime.Type_Info_Struct)
	return si, ok
}

@(private)
pointer_elem :: proc(ti: ^runtime.Type_Info) -> (elem: ^runtime.Type_Info, ok: bool) {
	base := runtime.type_info_base(ti)
	if base == nil {
		return nil, false
	}
	p, pok := base.variant.(^runtime.Type_Info_Pointer)
	if !pok {
		return nil, false
	}
	return p.elem, true
}

@(private)
push_step :: proc(c: ^Compiled, step: Path_Step) -> bool {
	_, aerr := runtime.non_zero_append(&c.steps, step)
	if aerr != nil {
		compiled_fail(c, 0, 0, .Out_Of_Memory, "out of memory")
		return false
	}
	return true
}

@(private)
rollback_steps :: proc(c: ^Compiled, count: int) -> bool {
	if rerr := resize(&c.steps, count); rerr != nil {
		compiled_fail(c, 0, 0, .Out_Of_Memory, "out of memory")
		return false
	}
	return true
}

Path_Builder :: struct {
	c:          ^Compiled,
	ti:         ^runtime.Type_Info,
	pending:    uintptr,
	step_start: u32,
}

@(private)
pb_step :: proc(pb: ^Path_Builder, kind: Path_Step_Kind, offset: uintptr) -> bool {
	return push_step(pb.c, Path_Step{kind = kind, offset = offset})
}

@(private)
pb_maybe_step :: proc(pb: ^Path_Builder, m: Maybe_Parts) -> bool {
	return push_step(pb.c, Path_Step{
		kind = .Maybe,
		pure = m.pure,
		tag_size = m.tag_size,
		offset = pb.pending,
		tag_offset = m.tag_offset,
	})
}

// pb_unwrap_wrappers removes Maybe and pointer wrappers from pb.ti.
@(private)
pb_unwrap_wrappers :: proc(pb: ^Path_Builder) -> bool {
	for {
		if m, ok := maybe_parts(pb.ti); ok {
			if !pb_maybe_step(pb, m) {
				return false
			}
			pb.pending = 0
			pb.ti = m.inner
			continue
		}
		if elem, ok := pointer_elem(pb.ti); ok {
			if elem == nil {
				return false
			}
			if !pb_step(pb, .Deref, pb.pending) {
				return false
			}
			pb.pending = 0
			pb.ti = elem
			continue
		}
		break
	}
	return true
}

// resolve_struct_field finds name in si, including fields promoted by using.
@(private)
resolve_struct_field :: proc(
	pb: ^Path_Builder,
	si: ^runtime.Type_Info_Struct,
	name: string,
	tmpl: u32,
	pos: int,
	using_depth: int,
) -> bool {
	for fi in 0 ..< int(si.field_count) {
		if si.names[fi] == name {
			pb.pending += si.offsets[fi]
			pb.ti = si.types[fi]
			return true
		}
	}
	if using_depth < 16 {
		for fi in 0 ..< int(si.field_count) {
			if .Using not_in si.field_flags[fi] {
				continue
			}
			saved_pending := pb.pending
			saved_steps := len(pb.c.steps)
			pb.pending += si.offsets[fi]
			pb.ti = si.types[fi]
			if pb_unwrap_wrappers(pb) {
				if inner_si, sok := struct_info(pb.ti); sok {
					if resolve_struct_field(pb, inner_si, name, tmpl, pos, using_depth + 1) {
						return true
					}
					if pb.c.failed {
						return false
					}
				}
			} else if pb.c.failed {
				return false
			}
			pb.pending = saved_pending
			if !rollback_steps(pb.c, saved_steps) {
				return false
			}
		}
	}
	compiled_fail(pb.c, tmpl, pos, .Unknown_Field, "unknown field")
	return false
}

@(private)
pb_enter_field :: proc(pb: ^Path_Builder, name: string, tmpl: u32, pos: int) -> bool {
	if !pb_unwrap_wrappers(pb) {
		return false
	}
	si, ok := struct_info(pb.ti)
	if !ok {
		compiled_fail(pb.c, tmpl, pos, .Wrong_Type, "field access on a non-struct value")
		return false
	}
	return resolve_struct_field(pb, si, name, tmpl, pos, 0)
}

@(private)
pb_find_first :: proc(pb: ^Path_Builder, name: string, tmpl: u32, pos: int) -> (root: Path_Root, depth: u16, ok: bool) {
	for i := len(pb.c.bindings) - 1; i >= 0; i -= 1 {
		b := pb.c.bindings[i]
		if b.name == name {
			pb.ti = b.ti
			pb.pending = 0
			if b.kind == .Item {
				return .Item, b.depth, true
			}
			return .Index, b.depth, true
		}
	}
	si, sok := struct_info(pb.c.root_ti)
	if !sok {
		compiled_fail(pb.c, tmpl, pos, .Wrong_Type, "data type is not a struct")
		return .Data, 0, false
	}
	pb.ti = pb.c.root_ti
	pb.pending = 0
	if !resolve_struct_field(pb, si, name, tmpl, pos, 0) {
		return .Data, 0, false
	}
	return .Data, 0, true
}

@(private)
next_segment :: proc(expr: string, start: int) -> (segment: string, next: int, done: bool) {
	if start >= len(expr) {
		return "", len(expr), true
	}
	i := start
	for i < len(expr) && expr[i] != '.' {
		i += 1
	}
	segment = expr[start:i]
	if i >= len(expr) {
		return segment, len(expr), true
	}
	return segment, i + 1, false
}

// build_base_path resolves every name in expr and leaves pb at the leaf type.
@(private)
build_base_path :: proc(
	c: ^Compiled,
	expr: string,
	tmpl: u32,
	pos: int,
) -> (pb: Path_Builder, root: Path_Root, depth: u16, ok: bool) {
	pb = Path_Builder{c = c, step_start = u32(len(c.steps))}
	if len(expr) == 0 {
		return pb, .Data, 0, false
	}
	dot := 0
	for dot < len(expr) && expr[dot] != '.' {
		dot += 1
	}
	first := expr[:dot]
	root, depth, ok = pb_find_first(&pb, first, tmpl, pos)
	if !ok {
		return pb, root, depth, false
	}
	next := dot
	if dot < len(expr) {
		next = dot + 1
	}
	for next < len(expr) {
		seg, nnext, done := next_segment(expr, next)
		if !pb_enter_field(&pb, seg, tmpl, pos) {
			return pb, root, depth, false
		}
		if done {
			break
		}
		next = nnext
	}
	return pb, root, depth, true
}

@(private)
classify_value_leaf :: proc(
	c: ^Compiled,
	ti: ^runtime.Type_Info,
	tmpl: u32,
	pos: int,
) -> (leaf: Leaf_Kind, size: u8, signed: bool, float_bits: u8, enum_info: ^runtime.Type_Info_Enum, ok: bool) {
	safe := ti != nil && ti.id == typeid_of(Safe_Html)
	base := runtime.type_info_base(ti)
	if base == nil {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported value type")
		return .String, 0, false, 0, nil, false
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_String:
		if v.is_cstring || v.encoding != .UTF_8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported string type")
			return .String, 0, false, 0, nil, false
		}
		if safe {
			return .Safe_Html, 0, false, 0, nil, true
		}
		return .String, 0, false, 0, nil, true
	case ^runtime.Type_Info_Boolean:
		return .Bool, 1, false, 0, nil, true
	case ^runtime.Type_Info_Integer:
		sz := ti.size
		if sz <= 0 || sz > 8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported integer size")
			return .Int, 0, false, 0, nil, false
		}
		return .Int, u8(sz), v.signed, 0, nil, true
	case ^runtime.Type_Info_Rune:
		return .Int, 4, true, 0, nil, true
	case ^runtime.Type_Info_Float:
		sz := ti.size
		if sz != 4 && sz != 8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported float size")
			return .Float, 0, false, 0, nil, false
		}
		return .Float, u8(sz), false, u8(sz * 8), nil, true
	case ^runtime.Type_Info_Enum:
		signed_v := false
		if basei, iok := runtime.type_info_base(v.base).variant.(^runtime.Type_Info_Integer); iok {
			signed_v = basei.signed
		}
		sz := ti.size
		if sz <= 0 || sz > 8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported enum size")
			return .Enum, 0, false, 0, nil, false
		}
		return .Enum, u8(sz), signed_v, 0, v, true
	}
	compiled_fail(c, tmpl, pos, .Wrong_Type, "value cannot be rendered here")
	return .String, 0, false, 0, nil, false
}

@(private)
store_path :: proc(c: ^Compiled, p: Path_Info) -> (idx: u32, ok: bool) {
	if len(c.paths) > int(max(u32)) {
		compiled_fail(c, 0, 0, .Out_Of_Memory, "too many paths")
		return 0, false
	}
	idx = u32(len(c.paths))
	_, aerr := runtime.non_zero_append(&c.paths, p)
	if aerr != nil {
		compiled_fail(c, 0, 0, .Out_Of_Memory, "out of memory")
		return 0, false
	}
	return idx, true
}

// compile_value_path compiles a path whose leaf is rendered as a scalar.
@(private)
compile_value_path :: proc(c: ^Compiled, expr: string, tmpl: u32, pos: int) -> (idx: u32, leaf: Leaf_Kind, ok: bool) {
	pb, root, depth, bok := build_base_path(c, expr, tmpl, pos)
	if !bok {
		return 0, .String, false
	}
	for {
		if m, mok := maybe_parts(pb.ti); mok {
			if !pb_maybe_step(&pb, m) {
				return 0, .String, false
			}
			pb.pending = 0
			pb.ti = m.inner
			continue
		}
		if elem, pok := pointer_elem(pb.ti); pok {
			if elem == nil {
				compiled_fail(c, tmpl, pos, .Wrong_Type, "nil pointer element")
				return 0, .String, false
			}
			if !pb_step(&pb, .Deref, pb.pending) {
				return 0, .String, false
			}
			pb.pending = 0
			pb.ti = elem
			continue
		}
		break
	}
	lk, size, signed, fbits, einfo, vok := classify_value_leaf(c, pb.ti, tmpl, pos)
	if !vok {
		return 0, .String, false
	}
	step_count := len(c.steps) - int(pb.step_start)
	if step_count < 0 || step_count > int(max(u16)) {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "path is too deep")
		return 0, .String, false
	}
	p := Path_Info{
		kind = .Value,
		root = root,
		leaf = lk,
		depth = depth,
		step_start = pb.step_start,
		step_count = u16(step_count),
		leaf_size = size,
		leaf_signed = signed,
		float_bits = fbits,
		final_offset = pb.pending,
		enum_info = einfo,
	}
	pidx, sok := store_path(c, p)
	if !sok {
		return 0, .String, false
	}
	return pidx, lk, true
}


