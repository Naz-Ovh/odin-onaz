// In-memory primitive array validation for slices, dynamic arrays and fixed arrays.
package valo

import "base:runtime"

@(private, require_results)
array_action_error :: proc(action: Array_Action, n: int) -> Pipe_Error {
	switch action {
	case .Required:
		if n == 0 {
			return Pipe_Error{code = .Required}
		}
	case .Non_Empty:
		if n == 0 {
			return Pipe_Error{code = .Too_Few_Items}
		}
	case .Optional, .Nullable, .Unique:
	}
	return {}
}

@(private, require_results)
array_min_error :: proc(n: int, min_value: i64, message: string) -> Pipe_Error {
	if i64(n) < min_value {
		return Pipe_Error{code = .Too_Few_Items, message = message, limit_i64 = min_value}
	}
	return {}
}

@(private, require_results)
array_max_error :: proc(n: int, max_value: i64, message: string) -> Pipe_Error {
	if i64(n) > max_value {
		return Pipe_Error{code = .Too_Many_Items, message = message, limit_i64 = max_value}
	}
	return {}
}

@(private, require_results)
array_range_error :: proc(n: int, low, high: i64, message: string) -> Pipe_Error {
	if i64(n) < low || i64(n) > high {
		return Pipe_Error{
			code         = .Range,
			message      = message,
			limit_i64    = low,
			limit_hi_i64 = high,
		}
	}
	return {}
}

@(private, require_results)
array_exact_error :: proc(n, exact: int, message: string) -> Pipe_Error {
	if n != exact {
		return Pipe_Error{code = .Exact_Len, message = message, limit_i64 = i64(exact)}
	}
	return {}
}

@(private)
array_resolve_next_msg :: proc(steps: []$T, i: int, err: ^Pipe_Error) {
	if i + 1 >= len(steps) {
		return
	}
	if m, ok := steps[i + 1].(Required_Msg); ok && err.code == .Required && len(m.msg) > 0 {
		err.message = m.msg
	}
	if m, ok := steps[i + 1].(Step_Msg); ok && len(m.msg) > 0 {
		err.message = m.msg
	}
}

@(private, require_results)
base_scalar_kind :: proc(kind: Target_Kind) -> Target_Kind {
	k := int(kind)
	base := int(Target_Kind.String)
	if k >= int(Target_Kind.Slice_String) && k <= int(Target_Kind.Slice_F64) {
		return Target_Kind(base + k - int(Target_Kind.Slice_String))
	}
	if k >= int(Target_Kind.Dyn_String) && k <= int(Target_Kind.Dyn_F64) {
		return Target_Kind(base + k - int(Target_Kind.Dyn_String))
	}
	if k >= int(Target_Kind.Fixed_String) && k <= int(Target_Kind.Fixed_F64) {
		return Target_Kind(base + k - int(Target_Kind.Fixed_String))
	}
	return kind
}

@(private, require_results)
array_len_of :: proc(f: ^Field) -> int {
	if f == nil || f.target == nil {
		return 0
	}
	k := int(f.kind)
	if k >= int(Target_Kind.Slice_String) && k <= int(Target_Kind.Slice_F64) {
		return (cast(^runtime.Raw_Slice)f.target)^.len
	}
	if k >= int(Target_Kind.Dyn_String) && k <= int(Target_Kind.Dyn_F64) {
		return (cast(^runtime.Raw_Dynamic_Array)f.target)^.len
	}
	if k >= int(Target_Kind.Fixed_String) && k <= int(Target_Kind.Fixed_F64) {
		return f.fixed_len
	}
	return 0
}

@(private, require_results)
array_data_of :: proc(f: ^Field) -> rawptr {
	if f == nil || f.target == nil {
		return nil
	}
	k := int(f.kind)
	if k >= int(Target_Kind.Slice_String) && k <= int(Target_Kind.Slice_F64) {
		return (cast(^runtime.Raw_Slice)f.target)^.data
	}
	if k >= int(Target_Kind.Dyn_String) && k <= int(Target_Kind.Dyn_F64) {
		return (cast(^runtime.Raw_Dynamic_Array)f.target)^.data
	}
	if k >= int(Target_Kind.Fixed_String) && k <= int(Target_Kind.Fixed_F64) {
		return f.target
	}
	return nil
}

@(private, require_results)
scalar_stride :: proc(base: Target_Kind) -> int {
	#partial switch base {
	case .String:
		return size_of(string)
	case .Bool:
		return size_of(bool)
	case .I8:
		return size_of(i8)
	case .I16:
		return size_of(i16)
	case .I32:
		return size_of(i32)
	case .I64:
		return size_of(i64)
	case .Int:
		return size_of(int)
	case .U8:
		return size_of(u8)
	case .U16:
		return size_of(u16)
	case .U32:
		return size_of(u32)
	case .U64:
		return size_of(u64)
	case .Uint:
		return size_of(uint)
	case .F32:
		return size_of(f32)
	case .F64:
		return size_of(f64)
	case:
		return 0
	}
}

@(private, require_results)
array_elem_ptr :: proc(data: rawptr, base: Target_Kind, index: int) -> rawptr {
	if data == nil {
		return nil
	}
	// Callers keep index in [0, n), so the offset stays within the backing array.
	stride := scalar_stride(base)
	return rawptr(uintptr(data) + uintptr(index) * uintptr(stride))
}

@(private, require_results)
array_elems_equal :: proc(data: rawptr, base: Target_Kind, a, b: int) -> bool {
	#partial switch base {
	case .String:
		sa := (cast(^string)array_elem_ptr(data, base, a))^
		sb := (cast(^string)array_elem_ptr(data, base, b))^
		return sa == sb
	case .Bool:
		return (cast(^bool)array_elem_ptr(data, base, a))^ == (cast(^bool)array_elem_ptr(data, base, b))^
	case .I8, .I16, .I32, .I64, .Int:
		va, ok_a := read_signed_target(array_elem_ptr(data, base, a), base)
		vb, ok_b := read_signed_target(array_elem_ptr(data, base, b), base)
		return ok_a && ok_b && va == vb
	case .U8, .U16, .U32, .U64, .Uint:
		va, ok_a := read_unsigned_target(array_elem_ptr(data, base, a), base)
		vb, ok_b := read_unsigned_target(array_elem_ptr(data, base, b), base)
		return ok_a && ok_b && va == vb
	case .F32, .F64:
		va, ok_a := read_float_target(array_elem_ptr(data, base, a), base)
		vb, ok_b := read_float_target(array_elem_ptr(data, base, b), base)
		return ok_a && ok_b && va == vb
	case:
		return false
	}
}

@(private, require_results)
array_has_duplicate :: proc(data: rawptr, base: Target_Kind, n: int) -> bool {
	if data == nil || n <= 1 {
		return false
	}
	for i := 0; i < n; i += 1 {
		for j := i + 1; j < n; j += 1 {
			if array_elems_equal(data, base, i, j) {
				return true
			}
		}
	}
	return false
}

@(private)
validate_each_str :: proc(sink: ^Issue_Sink, each: Each_Str, data: rawptr, base: Target_Kind, n: int, parent: ^Path_Link, opts: Options) -> bool {
	copy := each
	steps := copy.steps.data[:copy.steps.len]
	for idx := 0; idx < n; idx += 1 {
		elem_link := Path_Link{parent = parent, index = idx, is_index = true}
		dst := cast(^string)array_elem_ptr(data, base, idx)
		if validate_string_value(sink, dst, &elem_link, steps, opts) {
			return true
		}
	}
	return false
}

@(private)
validate_each_int :: proc(sink: ^Issue_Sink, each: Each_Int, data: rawptr, base: Target_Kind, n: int, parent: ^Path_Link, opts: Options) -> bool {
	copy := each
	steps := copy.steps.data[:copy.steps.len]
	for idx := 0; idx < n; idx += 1 {
		elem_link := Path_Link{parent = parent, index = idx, is_index = true}
		val, ok := read_signed_target(array_elem_ptr(data, base, idx), base)
		if !ok {
			if sink_push(sink, path_build(sink, &elem_link), Pipe_Error{code = .Wrong_Type}, opts) {
				return true
			}
			continue
		}
		err := run_i64_pipe(val, steps)
		if err.code != .None {
			if sink_push(sink, path_build(sink, &elem_link), err, opts) {
				return true
			}
		}
	}
	return false
}

@(private)
validate_each_uint :: proc(sink: ^Issue_Sink, each: Each_Uint, data: rawptr, base: Target_Kind, n: int, parent: ^Path_Link, opts: Options) -> bool {
	copy := each
	steps := copy.steps.data[:copy.steps.len]
	for idx := 0; idx < n; idx += 1 {
		elem_link := Path_Link{parent = parent, index = idx, is_index = true}
		val, ok := read_unsigned_target(array_elem_ptr(data, base, idx), base)
		if !ok {
			if sink_push(sink, path_build(sink, &elem_link), Pipe_Error{code = .Wrong_Type}, opts) {
				return true
			}
			continue
		}
		err := run_u64_pipe(val, steps)
		if err.code != .None {
			if sink_push(sink, path_build(sink, &elem_link), err, opts) {
				return true
			}
		}
	}
	return false
}

@(private)
validate_each_float :: proc(sink: ^Issue_Sink, each: Each_Float, data: rawptr, base: Target_Kind, n: int, parent: ^Path_Link, opts: Options) -> bool {
	copy := each
	steps := copy.steps.data[:copy.steps.len]
	for idx := 0; idx < n; idx += 1 {
		elem_link := Path_Link{parent = parent, index = idx, is_index = true}
		val, ok := read_float_target(array_elem_ptr(data, base, idx), base)
		if !ok {
			if sink_push(sink, path_build(sink, &elem_link), Pipe_Error{code = .Wrong_Type}, opts) {
				return true
			}
			continue
		}
		err := run_f64_pipe(val, steps)
		if err.code != .None {
			if sink_push(sink, path_build(sink, &elem_link), err, opts) {
				return true
			}
		}
	}
	return false
}

@(private)
validate_each_bool :: proc(sink: ^Issue_Sink, each: Each_Bool, data: rawptr, base: Target_Kind, n: int, parent: ^Path_Link, opts: Options) -> bool {
	copy := each
	steps := copy.steps.data[:copy.steps.len]
	for idx := 0; idx < n; idx += 1 {
		elem_link := Path_Link{parent = parent, index = idx, is_index = true}
		ptr := array_elem_ptr(data, base, idx)
		if ptr == nil {
			if sink_push(sink, path_build(sink, &elem_link), Pipe_Error{code = .Wrong_Type}, opts) {
				return true
			}
			continue
		}
		err := run_bool_pipe((cast(^bool)ptr)^, steps)
		if err.code != .None {
			if sink_push(sink, path_build(sink, &elem_link), err, opts) {
				return true
			}
		}
	}
	return false
}

@(private)
validate_str_array :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	spec, ok := &f.spec.(Str_Array_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := array_len_of(f)
	data := array_data_of(f)
	base := base_scalar_kind(f.kind)
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_has_duplicate(data, base, n) {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		case Each_Str:
			if validate_each_str(sink, s, data, base, n, link, opts) {
				return true
			}
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	return false
}

@(private)
validate_int_array :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	spec, ok := &f.spec.(Int_Array_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := array_len_of(f)
	data := array_data_of(f)
	base := base_scalar_kind(f.kind)
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_has_duplicate(data, base, n) {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		case Each_Int:
			if validate_each_int(sink, s, data, base, n, link, opts) {
				return true
			}
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	return false
}

@(private)
validate_uint_array :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	spec, ok := &f.spec.(Uint_Array_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := array_len_of(f)
	data := array_data_of(f)
	base := base_scalar_kind(f.kind)
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_has_duplicate(data, base, n) {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		case Each_Uint:
			if validate_each_uint(sink, s, data, base, n, link, opts) {
				return true
			}
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	return false
}

@(private)
validate_float_array :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	spec, ok := &f.spec.(Float_Array_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := array_len_of(f)
	data := array_data_of(f)
	base := base_scalar_kind(f.kind)
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_has_duplicate(data, base, n) {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		case Each_Float:
			if validate_each_float(sink, s, data, base, n, link, opts) {
				return true
			}
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	return false
}

@(private)
validate_bool_array :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	spec, ok := &f.spec.(Bool_Array_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := array_len_of(f)
	data := array_data_of(f)
	base := base_scalar_kind(f.kind)
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_has_duplicate(data, base, n) {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Step_Msg, Type_Msg, Required_Msg:
			continue
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		case Each_Bool:
			if validate_each_bool(sink, s, data, base, n, link, opts) {
				return true
			}
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	return false
}
