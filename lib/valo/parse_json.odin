// Single-pass streaming JSON parsing and validation over njson.Cursor.
package valo

import "onaz:encoding/njson"

@(private, require_results)
push_pipe :: proc(ctx: ^Parse_Ctx, link: ^Path_Link, perr: Pipe_Error) -> bool {
	return sink_push(ctx.sink, path_build(ctx.sink, link), perr, ctx.opts)
}

@(private, require_results)
push_syntax :: proc(ctx: ^Parse_Ctx, link: ^Path_Link) -> bool {
	_ = push_pipe(ctx, link, Pipe_Error{code = .Syntax})
	return true
}

@(private, require_results)
handle_field_error :: proc(ctx: ^Parse_Ctx, link: ^Path_Link, perr: Pipe_Error) -> bool {
	stop := push_pipe(ctx, link, perr)
	if perr.code == .Syntax {
		return true
	}
	return stop
}

@(private, require_results)
wrong_type_and_skip :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	link: ^Path_Link,
	type_msg: string,
) -> bool {
	stop := push_pipe(ctx, link, Pipe_Error{code = .Wrong_Type, message = type_msg})
	if stop {
		return true
	}
	if serr := njson.cursor_skip(c); serr.code != .None {
		return push_syntax(ctx, link)
	}
	return false
}

@(private, require_results)
field_precheck :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	link: ^Path_Link,
	f: ^Field,
) -> (kind: njson.Kind, type_msg: string, proceed: bool, stop: bool) {
	_, nullable, _, tmsg := field_presence(f)
	type_msg = tmsg
	k, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return .Null, type_msg, false, push_syntax(ctx, link)
	}
	if k == .Null {
		if nerr := njson.cursor_read_null(c); nerr.code != .None {
			return .Null, type_msg, false, push_syntax(ctx, link)
		}
		if nullable {
			return .Null, type_msg, false, false
		}
		stop = push_pipe(ctx, link, Pipe_Error{code = .Null_Not_Allowed})
		return .Null, type_msg, false, stop
	}
	return k, type_msg, true, false
}

@(private, require_results)
parse_string_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	_, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	spec, ok := f.spec.(Str_Spec)
	if !ok {
		return false
	}
	steps := spec.steps.data[:spec.steps.len]
	raw, escaped, perr := ctx_read_string_value(ctx, c, type_msg)
	if perr.code != .None {
		return handle_field_error(ctx, link, perr)
	}
	out, xerr, transformed := ctx_run_str_pipe(ctx, raw, steps)
	if xerr.code != .None {
		return handle_field_error(ctx, link, xerr)
	}
	if serr := store_string_target(ctx, cast(^string)f.target, out, escaped, transformed); serr.code != .None {
		return handle_field_error(ctx, link, serr)
	}
	return false
}

@(private, require_results)
parse_bool_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	_, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	spec, ok := f.spec.(Bool_Spec)
	if !ok {
		return false
	}
	val, perr := read_bool_value(ctx, c, type_msg)
	if perr.code != .None {
		return handle_field_error(ctx, link, perr)
	}
	err := run_bool_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return handle_field_error(ctx, link, err)
	}
	if f.target != nil {
		(cast(^bool)f.target)^ = val
	}
	return false
}

@(private, require_results)
parse_i64_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	_, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	spec, ok := f.spec.(Int_Spec)
	if !ok {
		return false
	}
	val, perr := read_i64_value(ctx, c, type_msg)
	if perr.code != .None {
		return handle_field_error(ctx, link, perr)
	}
	if !signed_fits_kind(f.kind, val) {
		return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_i64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return handle_field_error(ctx, link, err)
	}
	if f.target != nil {
		if !write_signed_target(f.target, f.kind, val) {
			return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
		}
	}
	return false
}

@(private, require_results)
parse_u64_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	_, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	spec, ok := f.spec.(Uint_Spec)
	if !ok {
		return false
	}
	val, perr := read_u64_value(ctx, c, type_msg)
	if perr.code != .None {
		return handle_field_error(ctx, link, perr)
	}
	if !unsigned_fits_kind(f.kind, val) {
		return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_u64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return handle_field_error(ctx, link, err)
	}
	if f.target != nil {
		if !write_unsigned_target(f.target, f.kind, val) {
			return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
		}
	}
	return false
}

@(private, require_results)
parse_f64_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	_, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	spec, ok := f.spec.(Float_Spec)
	if !ok {
		return false
	}
	val, perr := read_f64_value(ctx, c, type_msg)
	if perr.code != .None {
		return handle_field_error(ctx, link, perr)
	}
	if !float_fits_kind(f.kind, val) {
		return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
	}
	err := run_f64_pipe(val, spec.steps.data[:spec.steps.len])
	if err.code != .None {
		return handle_field_error(ctx, link, err)
	}
	if f.target != nil {
		if !write_float_target(f.target, f.kind, val) {
			return handle_field_error(ctx, link, Pipe_Error{code = .Out_Of_Range})
		}
	}
	return false
}

@(private, require_results)
parse_object_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	kind, type_msg, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	if kind != .Object {
		return wrong_type_and_skip(ctx, c, link, type_msg)
	}
	spec, ok := f.spec.(Object_Spec)
	if !ok {
		return false
	}
	force_strict := false
	steps := spec.steps.data[:spec.steps.len]
	for step in steps {
		if act, ok_action := step.(Object_Action); ok_action && act == .Strict {
			force_strict = true
		}
	}
	return parse_json_object_cursor(ctx, c, spec.children, link, force_strict)
}

@(private, require_results)
find_field_index :: proc(fields: []Field, key: string) -> int {
	klen := len(key)
	for i := 0; i < len(fields); i += 1 {
		if len(fields[i].name) == klen && fields[i].name == key {
			return i
		}
	}
	return -1
}

@(private, require_results)
unknown_path :: proc(ctx: ^Parse_Ctx, parent: ^Path_Link, key: string) -> string {
	if parent == nil && ctx.alloc_mode && len(key) > 0 && string_in_bytes(key, ctx.tmp[:]) {
		bytes, ok := sink_alloc_bytes(ctx.sink, len(key))
		if !ok {
			return ""
		}
		copy(bytes, transmute([]u8)key)
		return string(bytes)
	}
	link := Path_Link{parent = parent, name = key}
	return path_build(ctx.sink, &link)
}

@(private, require_results)
sweep_missing_fields :: proc(
	ctx: ^Parse_Ctx,
	fields: []Field,
	parent: ^Path_Link,
	seen: ^Seen_Bits,
) -> bool {
	for i := 0; i < len(fields); i += 1 {
		if seen_get(seen, i) {
			continue
		}
		f := &fields[i]
		if field_apply_default(f) {
			continue
		}
		required, msg := field_required_status(f)
		if !required {
			continue
		}
		link := Path_Link{parent = parent, name = f.name}
		if push_pipe(ctx, &link, Pipe_Error{code = .Required, message = msg}) {
			return true
		}
	}
	return false
}

@(private, require_results)
parse_json_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	switch f.kind {
	case .String:
		return parse_string_field(ctx, c, f, link)
	case .Bool:
		return parse_bool_field(ctx, c, f, link)
	case .I8, .I16, .I32, .I64, .Int:
		return parse_i64_field(ctx, c, f, link)
	case .U8, .U16, .U32, .U64, .Uint:
		return parse_u64_field(ctx, c, f, link)
	case .F32, .F64:
		return parse_f64_field(ctx, c, f, link)
	case .Slice_String, .Dyn_String, .Fixed_String,
		.Slice_Bool, .Dyn_Bool, .Fixed_Bool,
		.Slice_I8, .Slice_I16, .Slice_I32, .Slice_I64, .Slice_Int,
		.Dyn_I8, .Dyn_I16, .Dyn_I32, .Dyn_I64, .Dyn_Int,
		.Fixed_I8, .Fixed_I16, .Fixed_I32, .Fixed_I64, .Fixed_Int,
		.Slice_U8, .Slice_U16, .Slice_U32, .Slice_U64, .Slice_Uint,
		.Dyn_U8, .Dyn_U16, .Dyn_U32, .Dyn_U64, .Dyn_Uint,
		.Fixed_U8, .Fixed_U16, .Fixed_U32, .Fixed_U64, .Fixed_Uint,
		.Slice_F32, .Slice_F64, .Dyn_F32, .Dyn_F64, .Fixed_F32, .Fixed_F64,
		.Array_Of_Pure:
		return parse_primitive_array_field(ctx, c, f, link)
	case .Object:
		return parse_object_field(ctx, c, f, link)
	case .Array_Of_Slice, .Array_Of_Dyn:
		return parse_array_of_field(ctx, c, f, link)
	case .None:
		return false
	}
	return false
}

// parse_json_object_cursor streams an active object directly from an njson.Cursor.
@(private, require_results)
parse_json_object_cursor :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	fields: []Field,
	parent: ^Path_Link,
	force_strict := false,
) -> bool {
	if enter_err := njson.cursor_enter_object(c); enter_err.code != .None {
		return push_syntax(ctx, parent)
	}
	strict := force_strict || (.Strict in ctx.opts.flags)
	seen: Seen_Bits
	first := true
	for {
		key, has_more, kerr := ctx_next_field(ctx, c, &first)
		if kerr.code != .None {
			perr := njson_error_to_pipe(kerr, ctx.alloc_mode)
			_ = push_pipe(ctx, parent, perr)
			return true
		}
		if !has_more {
			break
		}
		idx := find_field_index(fields, key)
		if idx < 0 {
			if strict {
				path := unknown_path(ctx, parent, key)
				if sink_push(ctx.sink, path, Pipe_Error{code = .Unknown_Field}, ctx.opts) {
					return true
				}
			}
			if serr := njson.cursor_skip(c); serr.code != .None {
				return push_syntax(ctx, parent)
			}
			continue
		}
		seen_set(&seen, idx)
		f := &fields[idx]
		link := Path_Link{parent = parent, name = f.name}
		if parse_json_field(ctx, c, f, &link) {
			return true
		}
	}
	return sweep_missing_fields(ctx, fields, parent, &seen)
}

@(private)
parse_json_root :: proc(ctx: ^Parse_Ctx, src: []u8, fields: []Field) {
	c := njson.cursor_init(src)
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		_ = push_pipe(ctx, nil, Pipe_Error{code = .Syntax})
		return
	}
	if kind != .Object {
		look := c
		if serr := njson.cursor_skip(&look); serr.code != .None {
			_ = push_pipe(ctx, nil, Pipe_Error{code = .Syntax})
			return
		}
		if terr := njson.cursor_finish_trailing(&look); terr.code != .None {
			_ = push_pipe(ctx, nil, Pipe_Error{code = .Syntax})
			return
		}
		_ = push_pipe(ctx, nil, Pipe_Error{code = .Wrong_Type})
		return
	}
	if parse_json_object_cursor(ctx, &c, fields, nil, false) {
		return
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		_ = push_pipe(ctx, nil, Pipe_Error{code = .Syntax})
	}
}

// parse_json_into parses JSON into bound fields with zero heap allocations.
@(require_results)
parse_json_into :: proc(
	src: []u8,
	fields: []Field,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	ctx := parse_ctx_init(&sink, opts)
	defer parse_ctx_destroy(&ctx)
	parse_json_root(&ctx, src, fields)
	return sink_finish(&sink)
}

// parse_json_string_into parses JSON string bytes into bound fields with zero heap allocations.
@(require_results)
parse_json_string_into :: proc(
	src: string,
	fields: []Field,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	return parse_json_into(transmute([]u8)src, fields, issues_buf, scratch, opts)
}

// validate_json_into validates JSON rules with zero heap allocations.
@(require_results)
validate_json_into :: proc(
	src: []u8,
	rules: []Rule,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	sink := sink_init_into(issues_buf, scratch)
	ctx := parse_ctx_init(&sink, opts)
	defer parse_ctx_destroy(&ctx)
	parse_json_root(&ctx, src, rules)
	return sink_finish(&sink)
}

// validate_json_string_into validates JSON string rules with zero heap allocations.
@(require_results)
validate_json_string_into :: proc(
	src: string,
	rules: []Rule,
	issues_buf: []Issue,
	scratch: []u8 = nil,
	opts: Options = {},
) -> Report {
	return validate_json_into(transmute([]u8)src, rules, issues_buf, scratch, opts)
}

// parse_json parses JSON into bound fields with allocator-owned issues and strings.
@(require_results)
parse_json :: proc(
	src: []u8,
	fields: []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	sink := sink_init_alloc(allocator)
	ctx := parse_ctx_init(&sink, opts)
	defer parse_ctx_destroy(&ctx)
	parse_json_root(&ctx, src, fields)
	return sink_finish(&sink)
}

// parse_json_string parses JSON string bytes into bound fields with allocator-owned issues and strings.
@(require_results)
parse_json_string :: proc(
	src: string,
	fields: []Field,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	return parse_json(transmute([]u8)src, fields, opts, allocator)
}

// validate_json validates JSON rules with allocator-owned issue storage.
@(require_results)
validate_json :: proc(
	src: []u8,
	rules: []Rule,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	sink := sink_init_alloc(allocator)
	ctx := parse_ctx_init(&sink, opts)
	defer parse_ctx_destroy(&ctx)
	parse_json_root(&ctx, src, rules)
	return sink_finish(&sink)
}

// validate_json_string validates JSON string bytes against rules with allocator-owned issue storage.
@(require_results)
validate_json_string :: proc(
	src: string,
	rules: []Rule,
	opts: Options = {},
	allocator := context.allocator,
) -> Report {
	return validate_json(transmute([]u8)src, rules, opts, allocator)
}
