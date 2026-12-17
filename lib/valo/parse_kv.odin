// Single-pass key-value and lookup parsing and validation.
package valo

// Pair is one raw key-value input entry.
Pair :: struct {
	key:   string,
	value: string,
}

// Lookup_Proc resolves a field name from an external source.
Lookup_Proc :: #type proc(user_data: rawptr, key: string) -> (value: string, ok: bool)

@(private, require_results)
parse_kv_bool :: proc(s, type_msg: string) -> (bool, Pipe_Error) {
	switch s {
	case "true", "1":
		return true, {}
	case "false", "0":
		return false, {}
	}
	return false, Pipe_Error{code = .Wrong_Type, message = type_msg}
}

@(private, require_results)
kv_parse_string_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	spec, ok := &f.spec.(Str_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	out, xerr, transformed := ctx_run_str_pipe(&st.pctx, value, steps)
	if xerr.code != .None {
		return push_pipe(&st.pctx, link, xerr)
	}
	if f.target != nil {
		serr := store_string_target(&st.pctx, cast(^string)f.target, out, false, transformed)
		if serr.code != .None {
			return push_pipe(&st.pctx, link, serr)
		}
	}
	return false
}

@(private, require_results)
kv_parse_int_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	spec, ok := &f.spec.(Int_Spec)
	if !ok {
		return false
	}
	_, _, _, tmsg := field_presence(f)
	val, perr := parse_dec_i64_str(value, tmsg)
	if perr.code != .None {
		return push_pipe(&st.pctx, link, perr)
	}
	if !signed_fits_kind(f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_i64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return push_pipe(&st.pctx, link, err)
	}
	if f.target != nil && !write_signed_target(f.target, f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	return false
}

@(private, require_results)
kv_parse_uint_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	spec, ok := &f.spec.(Uint_Spec)
	if !ok {
		return false
	}
	_, _, _, tmsg := field_presence(f)
	val, perr := parse_dec_u64_str(value, tmsg)
	if perr.code != .None {
		return push_pipe(&st.pctx, link, perr)
	}
	if !unsigned_fits_kind(f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_u64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return push_pipe(&st.pctx, link, err)
	}
	if f.target != nil && !write_unsigned_target(f.target, f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	return false
}

@(private, require_results)
kv_parse_float_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	spec, ok := &f.spec.(Float_Spec)
	if !ok {
		return false
	}
	_, _, _, tmsg := field_presence(f)
	val, perr := parse_dec_f64_str(value, tmsg)
	if perr.code != .None {
		return push_pipe(&st.pctx, link, perr)
	}
	if !is_finite_f64(val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Not_Finite})
	}
	if !float_fits_kind(f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_f64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return push_pipe(&st.pctx, link, err)
	}
	if f.target != nil && !write_float_target(f.target, f.kind, val) {
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	return false
}

@(private, require_results)
kv_parse_bool_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	spec, ok := &f.spec.(Bool_Spec)
	if !ok {
		return false
	}
	_, _, _, tmsg := field_presence(f)
	val, perr := parse_kv_bool(value, tmsg)
	if perr.code != .None {
		return push_pipe(&st.pctx, link, perr)
	}
	err := run_bool_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return push_pipe(&st.pctx, link, err)
	}
	if f.target != nil {
		(cast(^bool)f.target)^ = val
	}
	return false
}

@(private, require_results)
kv_parse_scalar_field :: proc(
	st: ^KV_State,
	f: ^Field,
	value: string,
	link: ^Path_Link,
) -> bool {
	#partial switch f.kind {
	case .String:
		return kv_parse_string_field(st, f, value, link)
	case .Bool:
		return kv_parse_bool_field(st, f, value, link)
	case .I8, .I16, .I32, .I64, .Int:
		return kv_parse_int_field(st, f, value, link)
	case .U8, .U16, .U32, .U64, .Uint:
		return kv_parse_uint_field(st, f, value, link)
	case .F32, .F64:
		return kv_parse_float_field(st, f, value, link)
	case:
		return false
	}
}

@(private, require_results)
kv_unknown_path :: proc(st: ^KV_State, key: string) -> string {
	if st.pctx.alloc_mode && len(key) > 0 {
		bytes, ok := sink_alloc_bytes(st.pctx.sink, len(key))
		if !ok {
			return ""
		}
		copy(bytes, transmute([]u8)key)
		return string(bytes)
	}
	return key
}

@(private, require_results)
kv_push_unknown :: proc(st: ^KV_State, key: string) -> bool {
	path := kv_unknown_path(st, key)
	return sink_push(st.pctx.sink, path, Pipe_Error{code = .Unknown_Field}, st.pctx.opts)
}

@(private, require_results)
kv_process_value :: proc(
	st: ^KV_State,
	field_idx: int,
	value: string,
	seen: ^Seen_Bits,
) -> bool {
	seen_set(seen, field_idx)
	f := &st.fields[field_idx]
	if kv_field_is_array(f) {
		return kv_append_array_elem(st, f, field_idx, value)
	}
	link := Path_Link{name = f.name}
	return kv_parse_scalar_field(st, f, value, &link)
}

@(private)
kv_parse_pairs :: proc(st: ^KV_State, pairs: []Pair) {
	seen: Seen_Bits
	strict := .Strict in st.pctx.opts.flags
	for i := 0; i < len(pairs); i += 1 {
		p := pairs[i]
		idx := find_field_index(st.fields, p.key)
		if idx < 0 {
			if strict && kv_push_unknown(st, p.key) {
				return
			}
			continue
		}
		if kv_process_value(st, idx, p.value, &seen) {
			return
		}
	}
	if kv_finalize_arrays(st) {
		return
	}
	_ = sweep_missing_fields(&st.pctx, st.fields, nil, &seen)
}

@(private)
kv_parse_lookup :: proc(st: ^KV_State, lookup: Lookup_Proc, user_data: rawptr) {
	seen: Seen_Bits
	if lookup != nil {
		for i := 0; i < len(st.fields); i += 1 {
			f := &st.fields[i]
			value, ok := lookup(user_data, f.name)
			if !ok {
				continue
			}
			if kv_process_value(st, i, value, &seen) {
				return
			}
		}
	}
	if kv_finalize_arrays(st) {
		return
	}
	_ = sweep_missing_fields(&st.pctx, st.fields, nil, &seen)
}

// parse_kv_into parses key-value pairs into bound fields with zero heap allocations.
@(require_results)
parse_kv_into :: proc(
	pairs: []Pair,
	fields: []Field,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, fields, len(pairs))
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_pairs(&st, pairs)
	}
	return sink_finish(&sink)
}

// validate_kv_into validates key-value pairs against pure-data rules with zero heap allocations.
@(require_results)
validate_kv_into :: proc(
	pairs: []Pair,
	rules: []Rule,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, rules, len(pairs))
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_pairs(&st, pairs)
	}
	return sink_finish(&sink)
}

// parse_lookup_into parses values resolved by lookup into bound fields with zero heap allocations.
@(require_results)
parse_lookup_into :: proc(
	lookup: Lookup_Proc,
	user_data: rawptr,
	fields: []Field,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, fields, 1)
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_lookup(&st, lookup, user_data)
	}
	return sink_finish(&sink)
}

// parse_kv parses key-value pairs into bound fields with allocator-owned issues and strings.
@(require_results)
parse_kv :: proc(
	pairs: []Pair,
	fields: []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	sink := sink_init_alloc(allocator)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, fields, len(pairs))
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_pairs(&st, pairs)
	}
	return sink_finish(&sink)
}

// validate_kv validates key-value pairs against pure-data rules with allocator-owned issues.
@(require_results)
validate_kv :: proc(
	pairs: []Pair,
	rules: []Rule,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	sink := sink_init_alloc(allocator)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, rules, len(pairs))
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_pairs(&st, pairs)
	}
	return sink_finish(&sink)
}

// parse_lookup parses values resolved by lookup into bound fields with allocator-owned storage.
@(require_results)
parse_lookup :: proc(
	lookup: Lookup_Proc,
	user_data: rawptr,
	fields: []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	sink := sink_init_alloc(allocator)
	st: KV_State
	ready := kv_state_init(&st, &sink, opts, fields, 1)
	defer kv_state_destroy(&st)
	if ready {
		kv_parse_lookup(&st, lookup, user_data)
	}
	return sink_finish(&sink)
}
