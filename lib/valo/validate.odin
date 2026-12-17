// In-memory bound-struct validation and cross-field issue helpers.
package valo

// Maximum child fields bound inline for one array_of item.
@(private) MAX_BOUND_FIELDS :: 32

// Path_Link is one field-name or index segment of an issue path.
@(private)
Path_Link :: struct {
	parent:   ^Path_Link,
	name:     string,
	index:    int,
	is_index: bool,
}

// path_build formats a linked path only when an issue actually needs it.
@(private, require_results)
path_build :: proc(sink: ^Issue_Sink, link: ^Path_Link) -> string {
	if link == nil {
		return ""
	}
	if link.parent == nil && !link.is_index {
		return link.name
	}
	total := 0
	cur := link
	for cur != nil {
		if cur.is_index {
			total += 2 + index_len(cur.index)
		} else {
			total += len(cur.name)
			if cur.parent != nil {
				total += 1
			}
		}
		cur = cur.parent
	}
	buf, ok := sink_alloc_bytes(sink, total)
	if !ok {
		return ""
	}
	pos := total
	cur = link
	for cur != nil {
		if cur.is_index {
			pos -= 1
			buf[pos] = ']'
			mag: u64
			if cur.index < 0 {
				mag = u64(-(i64(cur.index) + 1)) + 1
			} else {
				mag = u64(cur.index)
			}
			if mag == 0 {
				pos -= 1
				buf[pos] = '0'
			} else {
				for mag > 0 {
					pos -= 1
					buf[pos] = u8('0' + mag % 10)
					mag /= 10
				}
			}
			if cur.index < 0 {
				pos -= 1
				buf[pos] = '-'
			}
			pos -= 1
			buf[pos] = '['
		} else {
			n := len(cur.name)
			pos -= n
			copy(buf[pos:pos + n], cur.name)
			if cur.parent != nil {
				pos -= 1
				buf[pos] = '.'
			}
		}
		cur = cur.parent
	}
	return string(buf)
}

@(private, require_results)
string_in_bytes :: proc(s: string, region: []u8) -> bool {
	if len(s) == 0 || len(region) == 0 {
		return false
	}
	start := uintptr(raw_data(s))
	base := uintptr(raw_data(region))
	return start >= base && start < base + uintptr(len(region))
}

@(private)
validate_fields_impl :: proc(sink: ^Issue_Sink, fields: []Field, parent: ^Path_Link, opts: Options) -> bool {
	for i := 0; i < len(fields); i += 1 {
		f := &fields[i]
		link := Path_Link{parent = parent, name = f.name}
		if validate_field(sink, f, &link, opts) {
			return true
		}
	}
	return false
}

@(private)
validate_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f == nil {
		return false
	}
	switch f.kind {
	case .String:
		return validate_string_field(sink, f, link, opts)
	case .Bool:
		return validate_bool_field(sink, f, link, opts)
	case .I8, .I16, .I32, .I64, .Int:
		return validate_signed_field(sink, f, link, opts)
	case .U8, .U16, .U32, .U64, .Uint:
		return validate_unsigned_field(sink, f, link, opts)
	case .F32, .F64:
		return validate_float_field(sink, f, link, opts)
	case .Slice_String, .Dyn_String, .Fixed_String:
		return validate_str_array(sink, f, link, opts)
	case .Slice_Bool, .Dyn_Bool, .Fixed_Bool:
		return validate_bool_array(sink, f, link, opts)
	case .Slice_I8, .Slice_I16, .Slice_I32, .Slice_I64, .Slice_Int,
		.Dyn_I8, .Dyn_I16, .Dyn_I32, .Dyn_I64, .Dyn_Int,
		.Fixed_I8, .Fixed_I16, .Fixed_I32, .Fixed_I64, .Fixed_Int:
		return validate_int_array(sink, f, link, opts)
	case .Slice_U8, .Slice_U16, .Slice_U32, .Slice_U64, .Slice_Uint,
		.Dyn_U8, .Dyn_U16, .Dyn_U32, .Dyn_U64, .Dyn_Uint,
		.Fixed_U8, .Fixed_U16, .Fixed_U32, .Fixed_U64, .Fixed_Uint:
		return validate_uint_array(sink, f, link, opts)
	case .Slice_F32, .Slice_F64, .Dyn_F32, .Dyn_F64, .Fixed_F32, .Fixed_F64:
		return validate_float_array(sink, f, link, opts)
	case .Object:
		spec, ok := &f.spec.(Object_Spec)
		if !ok {
			return false
		}
		return validate_fields_impl(sink, spec.children, link, opts)
	case .Array_Of_Slice, .Array_Of_Dyn:
		return validate_array_of_field(sink, f, link, opts)
	case .Array_Of_Pure, .None:
		return false
	}
	return false
}

// validate_string_value runs a string pipe and writes back transformations.
@(private)
validate_string_value :: proc(sink: ^Issue_Sink, dst: ^string, link: ^Path_Link, steps: []Str_Step, opts: Options) -> bool {
	if dst == nil {
		return false
	}
	val := dst^
	scratch := sink.scratch[sink.scratch_pos:]
	out, err := run_str_pipe(val, steps, scratch, opts.flags)
	if err.code != .None {
		return sink_push(sink, path_build(sink, link), err, opts)
	}
	if out != val {
		if string_in_bytes(out, scratch) {
			if sink.keep_scratch {
				offset := int(uintptr(raw_data(out)) - uintptr(raw_data(scratch)))
				sink.scratch_pos += offset + len(out)
				dst^ = out
			}
		} else {
			dst^ = out
		}
	}
	return false
}

@(private)
validate_string_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Str_Spec)
	if !ok {
		return false
	}
	return validate_string_value(sink, cast(^string)f.target, link, spec.steps.data[:spec.steps.len], opts)
}

@(private)
validate_bool_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Bool_Spec)
	if !ok {
		return false
	}
	err := run_bool_pipe((cast(^bool)f.target)^, spec.steps.data[:spec.steps.len])
	if err.code == .None {
		return false
	}
	return sink_push(sink, path_build(sink, link), err, opts)
}

@(private)
validate_signed_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Int_Spec)
	if !ok {
		return false
	}
	val, read_ok := read_signed_target(f.target, f.kind)
	if !read_ok {
		_, _, _, tmsg := field_presence(f)
		return sink_push(sink, path_build(sink, link), Pipe_Error{code = .Wrong_Type, message = tmsg}, opts)
	}
	err := run_i64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code == .None {
		return false
	}
	return sink_push(sink, path_build(sink, link), err, opts)
}

@(private)
validate_unsigned_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Uint_Spec)
	if !ok {
		return false
	}
	val, read_ok := read_unsigned_target(f.target, f.kind)
	if !read_ok {
		_, _, _, tmsg := field_presence(f)
		return sink_push(sink, path_build(sink, link), Pipe_Error{code = .Wrong_Type, message = tmsg}, opts)
	}
	err := run_u64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code == .None {
		return false
	}
	return sink_push(sink, path_build(sink, link), err, opts)
}

@(private)
validate_float_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Float_Spec)
	if !ok {
		return false
	}
	val, read_ok := read_float_target(f.target, f.kind)
	if !read_ok {
		_, _, _, tmsg := field_presence(f)
		return sink_push(sink, path_build(sink, link), Pipe_Error{code = .Wrong_Type, message = tmsg}, opts)
	}
	err := run_f64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code == .None {
		return false
	}
	return sink_push(sink, path_build(sink, link), err, opts)
}

@(private, require_results)
array_of_has_duplicate :: proc(target: rawptr, spec: ^Array_Of_Spec, n: int) -> bool {
	if target == nil || n <= 1 || spec.elem_size <= 0 || spec.slice_ops.elem_ptr == nil {
		return false
	}
	for i := 0; i < n; i += 1 {
		a := spec.slice_ops.elem_ptr(target, i)
		if a == nil {
			continue
		}
		pa := cast([^]u8)a
		for j := i + 1; j < n; j += 1 {
			b := spec.slice_ops.elem_ptr(target, j)
			if b == nil {
				continue
			}
			pb := cast([^]u8)b
			same := true
			// elem_ptr is bounded by get_len and elem_size is the item size.
			for k := 0; k < spec.elem_size; k += 1 {
				if pa[k] != pb[k] {
					same = false
					break
				}
			}
			if same {
				return true
			}
		}
	}
	return false
}

@(private)
validate_array_of_field :: proc(sink: ^Issue_Sink, f: ^Field, link: ^Path_Link, opts: Options) -> bool {
	if f.target == nil {
		return false
	}
	spec, ok := &f.spec.(Array_Of_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	n := 0
	if spec.slice_ops.get_len != nil {
		n = spec.slice_ops.get_len(f.target)
	}
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if array_of_has_duplicate(f.target, spec, n) {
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
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			return sink_push(sink, path_build(sink, link), err, opts)
		}
	}
	if spec.slice_ops.elem_ptr == nil || spec.bind_trampoline == nil {
		return false
	}
	for idx := 0; idx < n; idx += 1 {
		item_ptr := spec.slice_ops.elem_ptr(f.target, idx)
		if item_ptr == nil {
			continue
		}
		buf: [MAX_BOUND_FIELDS]Field
		children := spec.bind_trampoline(item_ptr, spec.bind_fn, buf[:])
		if len(children) == 0 {
			continue
		}
		item_link := Path_Link{parent = link, index = idx, is_index = true}
		if validate_fields_impl(sink, children, &item_link, opts) {
			return true
		}
	}
	return false
}

// validate_into validates bound fields with zero heap allocations.
@(require_results)
validate_into :: proc(fields: []Field, issues_buf: []Issue, scratch: []u8 = nil, opts: Options = {}) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	validate_fields_impl(&sink, fields, nil, opts)
	return sink_finish(&sink)
}

// validate validates bound fields with allocator-owned issue storage.
@(require_results)
validate :: proc(fields: []Field, opts: Options = {}, allocator := context.allocator) -> Report {
	sink := sink_init_alloc(allocator)
	local_scratch: [512]u8
	raw := cast([^]u8)cast(rawptr)&local_scratch[0]
	sink.scratch = raw[:len(local_scratch)]
	validate_fields_impl(&sink, fields, nil, opts)
	return sink_finish(&sink)
}

// check_issue appends a custom cross-field failure, or returns true when cond holds.
check_issue :: proc(
	r: ^Report,
	path: string,
	cond: bool,
	code: Code = .Custom,
	message := "",
	opts: Options = {},
) -> bool {
	if cond {
		return true
	}
	if r == nil {
		return false
	}
	issue := Issue{path = path, code = code}
	text := message
	if len(text) == 0 && opts.format_msg != nil {
		text = opts.format_msg(issue, opts.user_data)
	}
	if len(text) == 0 {
		text = default_message(code)
	}
	issue.message = text
	if r.allocator.procedure != nil {
		if r.owned_issues.allocator.procedure == nil {
			r.owned_issues.allocator = r.allocator
		}
		if _, aerr := append(&r.owned_issues, issue); aerr != nil {
			r.overflowed = true
		}
		r.issues = r.owned_issues[:]
	}
	r.ok = false
	return false
}
