package ono

import "onaz:valo"

// DEFAULT_MAX_ERRORS is how many issues a valid_* answer carries when Valid_Options.max_errors is zero.
DEFAULT_MAX_ERRORS :: 32

// Invalid_Handler builds the answer for invalid input. It takes ^Request so it works with every Ctx state.
Invalid_Handler :: #type proc(c: ^Request, issues: []valo.Issue) -> Res

// Valid_Options configures valid_json, valid_form, valid_query and valid_params. The zero value is safe.
// Memory: it may live on the handler stack; the answer does not point into it.
Valid_Options :: struct {
	options:    valo.Options, // valo rules. Zero value selects the valo defaults.
	on_invalid: Invalid_Handler, // Builds the answer for invalid input. Nil sends problem+json.
	max_errors: int, // Most issues in the answer. 0 = 32 (DEFAULT_MAX_ERRORS).
}

// valid_max_errors resolves the error limit of a Valid_Options value.
@(private)
valid_max_errors :: proc(opts: Valid_Options) -> int {
	if opts.max_errors > 0 {
		return opts.max_errors
	}
	return DEFAULT_MAX_ERRORS
}

// is_json_content_type tells if a Content-Type value is application/json or application/*+json.
@(private)
is_json_content_type :: proc(content_type: string) -> bool {
	end := len(content_type)
	for i in 0 ..< len(content_type) {
		if content_type[i] == ';' {
			end = i
			break
		}
	}
	mt := content_type[:end]
	start := 0
	finish := len(mt)
	for start < finish && (mt[start] == ' ' || mt[start] == '\t') {
		start += 1
	}
	for finish > start && (mt[finish - 1] == ' ' || mt[finish - 1] == '\t') {
		finish -= 1
	}
	mt = mt[start:finish]
	prefix :: "application/"
	if len(mt) <= len(prefix) || !eq_ci_ascii(mt[:len(prefix)], prefix) {
		return false
	}
	sub := mt[len(prefix):]
	if eq_ci_ascii(sub, "json") {
		return true
	}
	return len(sub) > len("+json") && eq_ci_ascii(sub[len(sub) - len("+json"):], "+json")
}

// fields_need_alloc tells if valo needs allocator-owned storage to fill these fields.
@(private)
fields_need_alloc :: proc(fields: []valo.Field) -> bool {
	for &f in fields {
		switch f.kind {
		case .Slice_String, .Slice_Bool, .Slice_I8, .Slice_I16, .Slice_I32, .Slice_I64, .Slice_Int,
			.Slice_U8, .Slice_U16, .Slice_U32, .Slice_U64, .Slice_Uint, .Slice_F32, .Slice_F64,
			.Dyn_String, .Dyn_Bool, .Dyn_I8, .Dyn_I16, .Dyn_I32, .Dyn_I64, .Dyn_Int,
			.Dyn_U8, .Dyn_U16, .Dyn_U32, .Dyn_U64, .Dyn_Uint, .Dyn_F32, .Dyn_F64,
			.Array_Of_Slice, .Array_Of_Dyn:
			return true
		case .Object:
			if spec, ok := &f.spec.(valo.Object_Spec); ok {
				if fields_need_alloc(spec.children) {
					return true
				}
			}
		case .None, .String, .Bool, .I8, .I16, .I32, .I64, .Int,
			.U8, .U16, .U32, .U64, .Uint, .F32, .F64,
			.Fixed_String, .Fixed_Bool, .Fixed_I8, .Fixed_I16, .Fixed_I32, .Fixed_I64, .Fixed_Int,
			.Fixed_U8, .Fixed_U16, .Fixed_U32, .Fixed_U64, .Fixed_Uint, .Fixed_F32, .Fixed_F64,
			.Array_Of_Pure:
		}
	}
	return false
}

// fields_borrowed passes fields on without the compiler's lifetime check, so rules on the stack of a
// handler give no warning. It is the same slice. Only the report of valo could keep a part of it, and
// that report becomes the bytes of the answer before valid_* returns.
@(private)
fields_borrowed :: #force_inline proc(fields: []valo.Field) -> []valo.Field {
	return ([^]valo.Field)(rawptr(raw_data(fields)))[:len(fields)]
}

// fields_fixed_scratch estimates the scratch bytes that fixed array targets of these fields need.
@(private)
fields_fixed_scratch :: proc(fields: []valo.Field) -> int {
	total := 0
	for &f in fields {
		k := int(f.kind)
		if k >= int(valo.Target_Kind.Fixed_String) && k <= int(valo.Target_Kind.Fixed_F64) && f.fixed_len > 0 {
			total += f.fixed_len * 16
		}
		if f.kind == .Object {
			if spec, ok := &f.spec.(valo.Object_Spec); ok {
				total += fields_fixed_scratch(spec.children)
			}
		}
	}
	return total
}

// valid_json checks the JSON body against fields and fills the bound targets. Nil means valid.
// Fails: 415 for a non-JSON Content-Type, 400 for a nil context or bad JSON, 422 for broken rules, 500 on arena failure.
// Memory: strings in targets point into the body or request arena until the request ends. Built by on_invalid/problem+json.
// Use: ono.valid_json(c, fields) or_return
// See: valid_form, valid_query, valid_params, bind_json
valid_json :: proc(c: ^Ctx($S), fields: []valo.Field, opts := Valid_Options{}) -> Res {
	if c == nil {
		return Http_Error{status = 400, message = "no request"}
	}
	if !is_json_content_type(req_header(c, "Content-Type")) {
		bad := [1]valo.Issue{{code = .Wrong_Type, message = "content type must be application/json"}}
		return valid_issue_answer(c, 415, bad[:], opts, valid_max_errors(opts))
	}
	max_errors := valid_max_errors(opts)
	if fields_need_alloc(fields) {
		report := valo.parse_json(c.body, fields_borrowed(fields), opts.options, c.arena)
		return valid_report_answer(c, report.ok, report.issues, opts, max_errors)
	}
	stack_issues: [DEFAULT_MAX_ERRORS]valo.Issue = --- // valo returns only the entries that it wrote.
	issues_buf: []valo.Issue
	if max_errors <= DEFAULT_MAX_ERRORS {
		issues_buf = stack_issues[:max_errors]
	} else {
		arr, aerr := make([]valo.Issue, max_errors, c.arena)
		if aerr != nil {
			return valid_oom_answer(c, opts, max_errors)
		}
		issues_buf = arr
	}
	scratch, serr := make([]u8, len(c.body) * 2 + 4096 + fields_fixed_scratch(fields), c.arena)
	if serr != nil {
		return valid_oom_answer(c, opts, max_errors)
	}
	report := valo.parse_json_into(c.body, fields, issues_buf, scratch, opts.options)
	return valid_report_answer(c, report.ok, report.issues, opts, max_errors)
}

// valid_kv_pairs parses decoded key-value pairs into fields and builds the answer.
@(private)
valid_kv_pairs :: proc(c: ^Ctx($S), pairs: []valo.Pair, fields: []valo.Field, opts: Valid_Options) -> Res {
	max_errors := valid_max_errors(opts)
	if fields_need_alloc(fields) {
		report := valo.parse_kv(pairs, fields_borrowed(fields), opts.options, c.arena)
		return valid_report_answer(c, report.ok, report.issues, opts, max_errors)
	}
	stack_issues: [DEFAULT_MAX_ERRORS]valo.Issue = --- // valo returns only the entries that it wrote.
	issues_buf: []valo.Issue
	if max_errors <= DEFAULT_MAX_ERRORS {
		issues_buf = stack_issues[:max_errors]
	} else {
		arr, aerr := make([]valo.Issue, max_errors, c.arena)
		if aerr != nil {
			return valid_oom_answer(c, opts, max_errors)
		}
		issues_buf = arr
	}
	total := 0
	for p in pairs {
		total += len(p.key) + len(p.value)
	}
	scratch, serr := make([]u8, total * 2 + 1024 + fields_fixed_scratch(fields), c.arena)
	if serr != nil {
		return valid_oom_answer(c, opts, max_errors)
	}
	report := valo.parse_kv_into(pairs, fields, issues_buf, scratch, opts.options)
	return valid_report_answer(c, report.ok, report.issues, opts, max_errors)
}

// valid_form checks a urlencoded or multipart form against fields and fills the bound targets.
// Fails: the form parse status (400, 413 or 415) for a bad form, 400 for a nil context, 422 for
// broken rules. Memory: target texts live in the body or arena until the request ends.
// Use: ono.valid_form(c, fields) or_return. See: valid_json, form_value
valid_form :: proc(c: ^Ctx($S), fields: []valo.Field, opts := Valid_Options{}) -> Res {
	if c == nil {
		return Http_Error{status = 400, message = "no request"}
	}
	s := form_state(c)
	if s == nil {
		return valid_oom_answer(c, opts, valid_max_errors(opts))
	}
	if s.status != 0 {
		bad := [1]valo.Issue{s.issue}
		return valid_issue_answer(c, s.status, bad[:], opts, valid_max_errors(opts))
	}
	return valid_kv_pairs(c, s.pairs, fields, opts)
}

// valid_query checks the decoded query pairs against fields and fills the bound targets.
// Fails: 400 for a nil context, over MAX_QUERY_PAIRS pairs, or a name over MAX_FIELD_NAME; 422
// for broken rules. Memory: target texts live in the query or arena until the request ends.
// Use: ono.valid_query(c, fields) or_return. See: valid_json, query
valid_query :: proc(c: ^Ctx($S), fields: []valo.Field, opts := Valid_Options{}) -> Res {
	if c == nil {
		return Http_Error{status = 400, message = "no request"}
	}
	pairs: [dynamic]valo.Pair
	pairs.allocator = c.arena
	pos := 0
	count := 0
	for {
		seg, found := query_segment(c.query, &pos)
		if !found {
			break
		}
		if count >= MAX_QUERY_PAIRS {
			bad := [1]valo.Issue{{code = .Too_Many_Items, message = "too many query pairs"}}
			return valid_issue_answer(c, 400, bad[:], opts, valid_max_errors(opts))
		}
		count += 1
		raw_name, raw_value := split_query_pair(seg)
		if len(raw_name) > MAX_FIELD_NAME {
			bad := [1]valo.Issue{{code = .Too_Long, message = "query name is too long"}}
			return valid_issue_answer(c, 400, bad[:], opts, valid_max_errors(opts))
		}
		key := raw_name
		if decoded, dok := url_decode(c, raw_name, true); dok {
			key = decoded
		}
		value := raw_value
		if decoded, dok := url_decode(c, raw_value, true); dok {
			value = decoded
		}
		if _, aerr := append(&pairs, valo.Pair{key = key, value = value}); aerr != nil {
			return valid_oom_answer(c, opts, valid_max_errors(opts))
		}
	}
	return valid_kv_pairs(c, pairs[:], fields, opts)
}

// valid_params checks the decoded route parameters against fields and fills the bound targets.
// Fails: 400 for a nil context, a bad parameter encoding, or a name over MAX_FIELD_NAME; 422 for
// broken rules. Memory: target texts live in the path or arena until the request ends.
// Use: ono.valid_params(c, fields) or_return. See: valid_json, param
valid_params :: proc(c: ^Ctx($S), fields: []valo.Field, opts := Valid_Options{}) -> Res {
	if c == nil {
		return Http_Error{status = 400, message = "no request"}
	}
	pairs: [dynamic]valo.Pair
	pairs.allocator = c.arena
	limit := min(c.param_count, MAX_PARAMS)
	for i in 0 ..< limit {
		p := c.params[i]
		if len(p.key) > MAX_FIELD_NAME {
			bad := [1]valo.Issue{{code = .Too_Long, message = "param name is too long"}}
			return valid_issue_answer(c, 400, bad[:], opts, valid_max_errors(opts))
		}
		value := p.value
		if decoded, dok := url_decode(c, p.value, false); dok {
			value = decoded
		} else {
			bad := [1]valo.Issue{{path = p.key, code = .Syntax, message = "invalid param encoding"}}
			return valid_issue_answer(c, 400, bad[:], opts, valid_max_errors(opts))
		}
		if _, aerr := append(&pairs, valo.Pair{key = p.key, value = value}); aerr != nil {
			return valid_oom_answer(c, opts, valid_max_errors(opts))
		}
	}
	return valid_kv_pairs(c, pairs[:], fields, opts)
}
