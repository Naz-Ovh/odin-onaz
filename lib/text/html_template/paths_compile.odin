// Compile-time condition, loop-list and JSON path resolution.
package html_template

import "base:runtime"

Cond_Info :: struct {
	cond:      Cond_Kind,
	size:      u8,
	signed:    bool,
	fbits:     u8,
	list_kind: List_Kind,
	elem_size: int,
	fixed_len: int,
}

@(private)
classify_condition :: proc(
	c: ^Compiled,
	ti: ^runtime.Type_Info,
	had_maybe: bool,
	tmpl: u32,
	pos: int,
) -> (info: Cond_Info, ok: bool) {
	base := runtime.type_info_base(ti)
	if base == nil {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported condition type")
		return info, false
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_String:
		if v.is_cstring || v.encoding != .UTF_8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported string type")
			return info, false
		}
		info.cond = .String
	case ^runtime.Type_Info_Boolean:
		info.cond = .Bool
		info.size = 1
	case ^runtime.Type_Info_Integer:
		info.cond = .Int
		info.size = u8(ti.size)
		info.signed = v.signed
	case ^runtime.Type_Info_Rune:
		info.cond = .Int
		info.size = 4
		info.signed = true
	case ^runtime.Type_Info_Enum:
		info.cond = .Int
		info.size = u8(ti.size)
		if basei, iok := runtime.type_info_base(v.base).variant.(^runtime.Type_Info_Integer); iok {
			info.signed = basei.signed
		}
	case ^runtime.Type_Info_Float:
		info.cond = .Float
		info.size = u8(ti.size)
		info.fbits = u8(ti.size * 8)
	case ^runtime.Type_Info_Pointer:
		info.cond = .Pointer
	case ^runtime.Type_Info_Slice:
		info.cond = .List
		info.list_kind = .Slice
		info.elem_size = v.elem_size
	case ^runtime.Type_Info_Dynamic_Array:
		info.cond = .List
		info.list_kind = .Dynamic
		info.elem_size = v.elem_size
	case ^runtime.Type_Info_Array:
		info.cond = .List
		info.list_kind = .Array
		info.elem_size = v.elem_size
		info.fixed_len = v.count
	case ^runtime.Type_Info_Struct:
		if !had_maybe {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "struct is not a condition")
			return info, false
		}
		info.cond = .Present
	case:
		compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported condition type")
		return info, false
	}
	return info, true
}

// compile_condition_path compiles a condition expression and returns negate.
@(private)
compile_condition_path :: proc(c: ^Compiled, raw: string, tmpl: u32, pos: int) -> (idx: u32, negate: bool, ok: bool) {
	rest := trim_ascii(raw)
	count := 0
	for len(rest) > 0 && rest[0] == '!' {
		count += 1
		rest = trim_ascii(rest[1:])
	}
	negate = (count % 2) == 1
	pb, root, depth, bok := build_base_path(c, rest, tmpl, pos)
	if !bok {
		return 0, negate, false
	}
	had_maybe := false
	for {
		if m, mok := maybe_parts(pb.ti); mok {
			if !pb_maybe_step(&pb, m) {
				return 0, negate, false
			}
			pb.pending = 0
			pb.ti = m.inner
			had_maybe = true
			continue
		}
		break
	}
	info, iok := classify_condition(c, pb.ti, had_maybe, tmpl, pos)
	if !iok {
		return 0, negate, false
	}
	step_count := len(c.steps) - int(pb.step_start)
	p := Path_Info{
		kind = .Condition,
		root = root,
		cond = info.cond,
		list_kind = info.list_kind,
		depth = depth,
		step_start = pb.step_start,
		step_count = u16(step_count),
		leaf_size = info.size,
		leaf_signed = info.signed,
		float_bits = info.fbits,
		final_offset = pb.pending,
		elem_size = info.elem_size,
		fixed_len = info.fixed_len,
	}
	pidx, sok := store_path(c, p)
	if !sok {
		return 0, negate, false
	}
	return pidx, negate, true
}

// compile_list_path compiles a loop source and returns its element type.
@(private)
compile_list_path :: proc(c: ^Compiled, expr: string, tmpl: u32, pos: int) -> (idx: u32, elem: ^runtime.Type_Info, ok: bool) {
	pb, root, depth, bok := build_base_path(c, expr, tmpl, pos)
	if !bok {
		return 0, nil, false
	}
	if !pb_unwrap_wrappers(&pb) {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported loop source")
		return 0, nil, false
	}
	base := runtime.type_info_base(pb.ti)
	if base == nil {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "loop source is not a list")
		return 0, nil, false
	}
	list_kind: List_Kind
	elem_size := 0
	fixed_len := 0
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Slice:
		list_kind = .Slice
		elem_size = v.elem_size
		elem = v.elem
	case ^runtime.Type_Info_Dynamic_Array:
		list_kind = .Dynamic
		elem_size = v.elem_size
		elem = v.elem
	case ^runtime.Type_Info_Array:
		list_kind = .Array
		elem_size = v.elem_size
		fixed_len = v.count
		elem = v.elem
	case:
		compiled_fail(c, tmpl, pos, .Wrong_Type, "loop source is not a list")
		return 0, nil, false
	}
	step_count := len(c.steps) - int(pb.step_start)
	p := Path_Info{
		kind = .List,
		root = root,
		list_kind = list_kind,
		depth = depth,
		step_start = pb.step_start,
		step_count = u16(step_count),
		final_offset = pb.pending,
		elem_size = elem_size,
		fixed_len = fixed_len,
		list_elem = elem,
	}
	pidx, sok := store_path(c, p)
	if !sok {
		return 0, nil, false
	}
	return pidx, elem, true
}

JSON_Check :: struct {
	seen:  [64]typeid,
	count: int,
	depth: int,
}

@(private)
validate_json_type :: proc(c: ^Compiled, ti: ^runtime.Type_Info, chk: ^JSON_Check, tmpl: u32, pos: int) -> bool {
	if chk.depth > MAX_NESTING || chk.count >= len(chk.seen) {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "json type is too complex")
		return false
	}
	if m, ok := maybe_parts(ti); ok {
		return validate_json_type(c, m.inner, chk, tmpl, pos)
	}
	base := runtime.type_info_base(ti)
	if base == nil {
		compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported json type")
		return false
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_String:
		if v.is_cstring || v.encoding != .UTF_8 {
			compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported string type")
			return false
		}
		return true
	case ^runtime.Type_Info_Boolean, ^runtime.Type_Info_Integer, ^runtime.Type_Info_Rune,
	     ^runtime.Type_Info_Float, ^runtime.Type_Info_Enum:
		return true
	case ^runtime.Type_Info_Pointer:
		chk.depth += 1
		ok := validate_json_type(c, v.elem, chk, tmpl, pos)
		chk.depth -= 1
		return ok
	case ^runtime.Type_Info_Struct:
		for i in 0 ..< chk.count {
			if chk.seen[i] == ti.id {
				return true
			}
		}
		chk.seen[chk.count] = ti.id
		chk.count += 1
		chk.depth += 1
		for fi in 0 ..< int(v.field_count) {
			if !validate_json_type(c, v.types[fi], chk, tmpl, pos) {
				chk.depth -= 1
				return false
			}
		}
		chk.depth -= 1
		return true
	case ^runtime.Type_Info_Slice:
		chk.depth += 1
		ok := validate_json_type(c, v.elem, chk, tmpl, pos)
		chk.depth -= 1
		return ok
	case ^runtime.Type_Info_Dynamic_Array:
		chk.depth += 1
		ok := validate_json_type(c, v.elem, chk, tmpl, pos)
		chk.depth -= 1
		return ok
	case ^runtime.Type_Info_Array:
		chk.depth += 1
		ok := validate_json_type(c, v.elem, chk, tmpl, pos)
		chk.depth -= 1
		return ok
	case ^runtime.Type_Info_Enumerated_Array:
		chk.depth += 1
		ok := validate_json_type(c, v.elem, chk, tmpl, pos)
		chk.depth -= 1
		return ok
	}
	compiled_fail(c, tmpl, pos, .Wrong_Type, "unsupported json type")
	return false
}

// compile_json_path compiles a {{json path}} expression.
@(private)
compile_json_path :: proc(c: ^Compiled, expr: string, tmpl: u32, pos: int) -> (idx: u32, ok: bool) {
	pb, root, depth, bok := build_base_path(c, expr, tmpl, pos)
	if !bok {
		return 0, false
	}
	chk := JSON_Check{}
	if !validate_json_type(c, pb.ti, &chk, tmpl, pos) {
		return 0, false
	}
	step_count := len(c.steps) - int(pb.step_start)
	p := Path_Info{
		kind = .Json,
		root = root,
		depth = depth,
		step_start = pb.step_start,
		step_count = u16(step_count),
		final_offset = pb.pending,
		json_type = pb.ti,
	}
	pidx, sok := store_path(c, p)
	if !sok {
		return 0, false
	}
	return pidx, true
}
