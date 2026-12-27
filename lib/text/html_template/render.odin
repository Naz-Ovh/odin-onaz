// Render runtime: one flat op loop with no allocation and no name lookup.
package html_template

import "base:runtime"

Loop_Frame :: struct {
	data:      rawptr,
	elem_size: int,
	len:       int,
	index:     int,
}

@(private, require_results)
load_u64 :: #force_inline proc(p: rawptr, size: u8) -> u64 {
	switch size {
	case 1:
		return u64((^u8)(p)^)
	case 2:
		return u64((^u16)(p)^)
	case 4:
		return u64((^u32)(p)^)
	case 8:
		return (^u64)(p)^
	}
	return 0
}

@(private, require_results)
load_i64 :: #force_inline proc(p: rawptr, size: u8) -> i64 {
	switch size {
	case 1:
		return i64((^i8)(p)^)
	case 2:
		return i64((^i16)(p)^)
	case 4:
		return i64((^i32)(p)^)
	case 8:
		return (^i64)(p)^
	}
	return 0
}

@(private, require_results)
load_float64 :: #force_inline proc(p: rawptr, size: u8) -> f64 {
	if size == 4 {
		return f64((^f32)(p)^)
	}
	return (^f64)(p)^
}

@(private, require_results)
resolve_path :: #force_inline proc(
	paths: []Path_Info,
	steps: []Path_Step,
	path_idx: u32,
	data: rawptr,
	frames: ^[MAX_NESTING]Loop_Frame,
) -> (base: rawptr, ok: bool) #no_bounds_check {
	// Bounds: path_idx, step_start and step_count come from the compiler.
	// Lifetime: frames stays alive for the whole render call.
	// Alignment: all offsets target natural fields in the compiler's types.
	p := &paths[path_idx]
	switch p.root {
	case .Data:
		base = data
	case .Item:
		f := &frames[p.depth]
		base = rawptr(uintptr(f.data) + uintptr(f.index * f.elem_size))
	case .Index:
		base = rawptr(&frames[p.depth].index)
	}
	start := int(p.step_start)
	for i in 0 ..< int(p.step_count) {
		st := steps[start + i]
		switch st.kind {
		case .Deref:
			ptr := (^uintptr)(rawptr(uintptr(base) + st.offset))^
			if ptr == 0 {
				return nil, false
			}
			base = rawptr(ptr)
		case .Maybe:
			slot := uintptr(base) + st.offset
			if st.pure {
				ptr := (^uintptr)(rawptr(slot))^
				if ptr == 0 {
					return nil, false
				}
				base = rawptr(slot)
			} else {
				tag := load_u64(rawptr(slot + st.tag_offset), st.tag_size)
				if tag == 0 {
					return nil, false
				}
				base = rawptr(slot)
			}
		}
	}
	base = rawptr(uintptr(base) + p.final_offset)
	return base, true
}

@(private, require_results)
resolve_list :: proc(
	paths: []Path_Info,
	steps: []Path_Step,
	path_idx: u32,
	data: rawptr,
	frames: ^[MAX_NESTING]Loop_Frame,
) -> (list_data: rawptr, elem_size: int, count: int, ok: bool) {
	base, pok := resolve_path(paths, steps, path_idx, data, frames)
	if !pok {
		return nil, 0, 0, false
	}
	p := &paths[path_idx]
	switch p.list_kind {
	case .Slice, .Dynamic:
		rs := (^runtime.Raw_Slice)(base)^
		return rs.data, p.elem_size, rs.len, true
	case .Array:
		return base, p.elem_size, p.fixed_len, true
	}
	return nil, 0, 0, false
}

@(private, require_results)
eval_condition :: proc(paths: []Path_Info, path_idx: u32, base: rawptr) -> bool {
	p := &paths[path_idx]
	switch p.cond {
	case .Bool:
		return (^bool)(base)^
	case .Int:
		if p.leaf_signed {
			return load_i64(base, p.leaf_size) != 0
		}
		return load_u64(base, p.leaf_size) != 0
	case .Float:
		return load_float64(base, p.leaf_size) != 0
	case .String:
		rs := (^runtime.Raw_String)(base)^
		return rs.len > 0
	case .List:
		switch p.list_kind {
		case .Slice, .Dynamic:
			rs := (^runtime.Raw_Slice)(base)^
			return rs.len > 0
		case .Array:
			return p.fixed_len > 0
		}
		return false
	case .Pointer:
		return (^uintptr)(base)^ != 0
	case .Present:
		return true
	}
	return false
}

@(private, require_results)
enum_lookup :: proc(info: ^runtime.Type_Info_Enum, signed: bool, raw_u: u64, raw_i: i64) -> (string, bool) {
	if info == nil {
		return "", false
	}
	for i in 0 ..< len(info.names) {
		v := info.values[i]
		if signed {
			if i64(v) == raw_i {
				return info.names[i], true
			}
		} else {
			if u64(v) == raw_u {
				return info.names[i], true
			}
		}
	}
	return "", false
}

@(private, require_results)
render_string_mode :: proc(dst: ^[dynamic]u8, s: string, mode: Value_Mode) -> bool {
	switch mode {
	case .Text, .Attr, .Url_Path:
		return html_escape(dst, s)
	case .Url_Start:
		return out_url_start(dst, s)
	case .Url_Query:
		return out_percent_encoded(dst, s)
	case .Url_Scheme_Open:
		return html_escape_url_scheme(dst, s)
	case .Url_Slash_Prefix:
		return out_url_slash_prefix(dst, s)
	case .Json:
		return false
	}
	return false
}

@(private, require_results)
render_value :: proc(v: ^View($T), path_idx: u32, base: rawptr, mode: Value_Mode, dst: ^[dynamic]u8) -> bool {
	p := &v.paths[path_idx]
	if mode == .Json {
		return write_json_value(dst, p.json_type, base, 0)
	}
	switch p.leaf {
	case .String:
		s := (^string)(base)^
		return render_string_mode(dst, s, mode)
	case .Safe_Html:
		s := (^string)(base)^
		return out_string(dst, s)
	case .Bool:
		b := (^bool)(base)^
		return out_string(dst, "true" if b else "false")
	case .Int:
		if p.leaf_signed {
			return out_int(dst, load_i64(base, p.leaf_size))
		}
		return out_uint(dst, load_u64(base, p.leaf_size))
	case .Float:
		f := load_float64(base, p.leaf_size)
		return out_float(dst, f, int(p.float_bits))
	case .Enum:
		raw_u := load_u64(base, p.leaf_size)
		raw_i := load_i64(base, p.leaf_size)
		if name, found := enum_lookup(p.enum_info, p.leaf_signed, raw_u, raw_i); found {
			return out_string(dst, name)
		}
		if p.leaf_signed {
			return out_int(dst, raw_i)
		}
		return out_uint(dst, raw_u)
	}
	return false
}

@(private, require_results)
is_json_finite :: #force_inline proc(f: f64) -> bool {
	return f == f && (f - f) == 0
}

@(private, require_results)
write_json_string_value :: proc(dst: ^[dynamic]u8, p: rawptr) -> bool {
	s := (^string)(p)^
	return out_json_string(dst, s)
}

@(private, require_results)
write_json_struct :: proc(dst: ^[dynamic]u8, si: ^runtime.Type_Info_Struct, p: rawptr, depth: int) -> bool {
	if !out_byte(dst, '{') {
		return false
	}
	for fi in 0 ..< int(si.field_count) {
		if fi > 0 && !out_byte(dst, ',') {
			return false
		}
		if !out_json_string(dst, si.names[fi]) || !out_byte(dst, ':') {
			return false
		}
		fp := rawptr(uintptr(p) + si.offsets[fi])
		if !write_json_value(dst, si.types[fi], fp, depth + 1) {
			return false
		}
	}
	return out_byte(dst, '}')
}

@(private, require_results)
write_json_sequence :: proc(
	dst: ^[dynamic]u8,
	elem_ti: ^runtime.Type_Info,
	elem_size: int,
	data: rawptr,
	count: int,
	depth: int,
) -> bool {
	if !out_byte(dst, '[') {
		return false
	}
	for i in 0 ..< count {
		if i > 0 && !out_byte(dst, ',') {
			return false
		}
		ep := rawptr(uintptr(data) + uintptr(i * elem_size))
		if !write_json_value(dst, elem_ti, ep, depth + 1) {
			return false
		}
	}
	return out_byte(dst, ']')
}

@(private, require_results)
write_json_enum :: proc(dst: ^[dynamic]u8, v: ^runtime.Type_Info_Enum, p: rawptr, size: u8, signed: bool) -> bool {
	raw_u := load_u64(p, size)
	raw_i := load_i64(p, size)
	if name, found := enum_lookup(v, signed, raw_u, raw_i); found {
		return out_json_string(dst, name)
	}
	if signed {
		return out_int(dst, raw_i)
	}
	return out_uint(dst, raw_u)
}

@(private, require_results)
write_json_value :: proc(dst: ^[dynamic]u8, ti: ^runtime.Type_Info, p: rawptr, depth: int) -> bool {
	if depth > 256 {
		return out_string(dst, "null")
	}
	if m, ok := maybe_parts(ti); ok {
		if m.pure {
			ptr := (^uintptr)(p)^
			if ptr == 0 {
				return out_string(dst, "null")
			}
			return write_json_value(dst, m.inner, p, depth + 1)
		}
		tag := load_u64(rawptr(uintptr(p) + m.tag_offset), m.tag_size)
		if tag == 0 {
			return out_string(dst, "null")
		}
		return write_json_value(dst, m.inner, p, depth + 1)
	}
	base := runtime.type_info_base(ti)
	if base == nil {
		return out_string(dst, "null")
	}
	#partial switch v in base.variant {
	case ^runtime.Type_Info_Pointer:
		ptr := (^uintptr)(p)^
		if ptr == 0 {
			return out_string(dst, "null")
		}
		return write_json_value(dst, v.elem, rawptr(ptr), depth + 1)
	case ^runtime.Type_Info_String:
		return write_json_string_value(dst, p)
	case ^runtime.Type_Info_Boolean:
		b := (^bool)(p)^
		return out_string(dst, "true" if b else "false")
	case ^runtime.Type_Info_Integer:
		if v.signed {
			return out_int(dst, load_i64(p, u8(ti.size)))
		}
		return out_uint(dst, load_u64(p, u8(ti.size)))
	case ^runtime.Type_Info_Rune:
		return out_int(dst, i64((^i32)(p)^))
	case ^runtime.Type_Info_Float:
		f := load_float64(p, u8(ti.size))
		if !is_json_finite(f) {
			return out_string(dst, "null")
		}
		return out_float(dst, f, ti.size * 8)
	case ^runtime.Type_Info_Enum:
		signed := false
		if basei, iok := runtime.type_info_base(v.base).variant.(^runtime.Type_Info_Integer); iok {
			signed = basei.signed
		}
		return write_json_enum(dst, v, p, u8(ti.size), signed)
	case ^runtime.Type_Info_Struct:
		return write_json_struct(dst, v, p, depth)
	case ^runtime.Type_Info_Slice:
		rs := (^runtime.Raw_Slice)(p)^
		if rs.len <= 0 || rs.data == nil {
			return out_string(dst, "[]")
		}
		return write_json_sequence(dst, v.elem, v.elem_size, rs.data, rs.len, depth)
	case ^runtime.Type_Info_Dynamic_Array:
		rs := (^runtime.Raw_Slice)(p)^
		if rs.len <= 0 || rs.data == nil {
			return out_string(dst, "[]")
		}
		return write_json_sequence(dst, v.elem, v.elem_size, rs.data, rs.len, depth)
	case ^runtime.Type_Info_Array:
		return write_json_sequence(dst, v.elem, v.elem_size, p, v.count, depth)
	case ^runtime.Type_Info_Enumerated_Array:
		return write_json_sequence(dst, v.elem, v.elem_size, p, v.count, depth)
	}
	return out_string(dst, "null")
}

// render appends the template output for data to dst.
render :: proc(v: ^View($T), data: ^T, dst: ^[dynamic]u8) -> bool {
	if v == nil || dst == nil {
		return false
	}
	if cap(dst^) == 0 && v.estimate > 0 {
		if rerr := runtime.non_zero_reserve(dst, len(dst^) + v.estimate); rerr != nil {
			return false
		}
	}
	frames: [MAX_NESTING]Loop_Frame
	depth := 0
	data_ptr := rawptr(data)
	op_idx := 0
	for op_idx < len(v.ops) {
		// Bounds: op_idx walks compiler-built op indices; loop depth matches frames.
		op := v.ops[op_idx]
		switch op.kind {
		case .Text:
			off := int(op.text_off)
			if !out_bytes(dst, v.text[off:off + int(op.text_len)]) {
				return false
			}
			op_idx += 1
		case .Value:
			base, pok := resolve_path(v.paths[:], v.steps[:], op.path, data_ptr, &frames)
			if pok {
				if !render_value(v, op.path, base, op.mode, dst) {
					return false
				}
			}
			op_idx += 1
		case .Jump:
			op_idx = int(op.target)
		case .Cond_Jump:
			truth := false
			base, pok := resolve_path(v.paths[:], v.steps[:], op.path, data_ptr, &frames)
			if pok {
				truth = eval_condition(v.paths[:], op.path, base)
			}
			if (op.flags & 1) != 0 {
				truth = !truth
			}
			if !truth {
				op_idx = int(op.target)
			} else {
				op_idx += 1
			}
		case .Each_Begin:
			list_data, elem_size, count, lok := resolve_list(v.paths[:], v.steps[:], op.path, data_ptr, &frames)
			if !lok {
				list_data = nil
				elem_size = 0
				count = 0
			}
			frames[depth] = Loop_Frame{data = list_data, elem_size = elem_size, len = count, index = 0}
			depth += 1
			if count == 0 {
				op_idx = int(op.target)
			} else {
				op_idx += 1
			}
		case .Each_Next:
			f := &frames[depth - 1]
			f.index += 1
			if f.index < f.len {
				op_idx = int(op.target)
			} else {
				op_idx = int(op.target2)
			}
		case .Each_End:
			depth -= 1
			op_idx += 1
		}
	}
	return true
}
