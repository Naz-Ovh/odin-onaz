// Boolean rules and primitive arrays: read the steps, then write the schema.
package schema_export

import "core:container/small_array"
import "onaz:valo"

// Bool_Info collects what the steps of one boolean pipe say.
Bool_Info :: struct {
	must_true:   bool,
	must_false:  bool,
	has_default: bool,
	default:     bool,
	pres:        Presence,
}

// write_bool_field writes a boolean field and returns its key rules.
write_bool_field :: proc(s: ^State, spec: ^valo.Bool_Spec) -> Presence {
	info: Bool_Info
	analyze_bool(s, small_array.slice(&spec.steps), &info)
	render_bool(s, &info, true)
	return Presence{required = info.pres.required && !info.has_default, nullable = info.pres.nullable}
}

// analyze_bool reads boolean steps.
analyze_bool :: proc(s: ^State, steps: []valo.Bool_Step, info: ^Bool_Info) {
	for step in steps {
		switch st in step {
		case valo.Bool_Action:
			switch st {
			case .Required:
				info.pres.required = true
			case .Optional:
			case .Nullable:
				info.pres.nullable = true
			case .Must_Be_True:
				info.must_true = true
			case .Must_Be_False:
				info.must_false = true
			}
		case valo.Step_Msg, valo.Type_Msg:
		case valo.Required_Msg:
			info.pres.required = true
		case valo.Default_Bool:
			if !info.has_default {
				info.has_default = true
				info.default = st.value
			}
		case valo.Check_Bool:
			add_gap(s, GAP_CHECK)
		}
	}
}

// render_bool writes the schema object of a boolean pipe.
// `const` does not allow null, so a nullable field with a fixed value uses `enum`.
render_bool :: proc(s: ^State, info: ^Bool_Info, with_default: bool) {
	first := true
	put_byte(s, '{')
	put_type_kw(s, &first, "boolean", info.pres.nullable)
	fixed := info.must_true || info.must_false
	switch {
	case info.must_true && info.must_false:
		put_key(s, &first, "enum")
		put(s, "[null]" if info.pres.nullable else "[]")
	case fixed && info.pres.nullable:
		put_key(s, &first, "enum")
		put(s, "[true,null]" if info.must_true else "[false,null]")
	case fixed:
		put_key(s, &first, "const")
		put(s, "true" if info.must_true else "false")
	}
	if with_default && info.has_default {
		put_key(s, &first, "default")
		put(s, "true" if info.default else "false")
	}
	put_byte(s, '}')
}

// Arr_Info collects the array-level steps of a primitive array or an `array_of`.
Arr_Info :: struct {
	min_items: i64,
	max_items: i64,
	has_max:   bool,
	unique:    bool,
	required:  bool,
	nullable:  bool,
}

// arr_max lowers the item limit. No count is below zero, so a negative limit passes nothing.
arr_max :: proc(info: ^Arr_Info, v: i64) {
	if v < 0 {
		info.min_items = max(info.min_items, 1)
		info.has_max, info.max_items = true, 0
		return
	}
	info.max_items = min(info.max_items, v) if info.has_max else v
	info.has_max = true
}

// scan_array_steps reads the array-level steps; element steps are read by the caller.
scan_array_steps :: proc(steps: []$T, info: ^Arr_Info) {
	for step in steps {
		#partial switch st in step {
		case valo.Array_Action:
			switch st {
			case .Required:
				info.required = true
				info.min_items = max(info.min_items, 1)
			case .Optional:
			case .Nullable:
				info.nullable = true
			case .Non_Empty:
				info.min_items = max(info.min_items, 1)
			case .Unique:
				info.unique = true
			}
		case valo.Required_Msg:
			info.required = true
		case valo.Min_I64:
			info.min_items = max(info.min_items, st.value)
		case valo.Max_I64:
			arr_max(info, st.value)
		case valo.Range_I64:
			info.min_items = max(info.min_items, st.min)
			arr_max(info, st.max)
		case valo.Exact_Len:
			info.min_items = max(info.min_items, i64(st.value))
			arr_max(info, i64(st.value))
		}
	}
}

// put_array_head writes the array keywords up to `items`; `fixed` is the exact count or -1.
put_array_head :: proc(s: ^State, first: ^bool, info: ^Arr_Info, fixed: int) {
	min_items := info.min_items
	if fixed >= 0 {
		min_items = max(min_items, i64(fixed))
		arr_max(info, i64(fixed))
	}
	put_type_kw(s, first, "array", info.nullable)
	if min_items > 0 {
		put_key(s, first, "minItems")
		put_i128(s, i128(min_items))
	}
	if info.has_max {
		put_key(s, first, "maxItems")
		put_i128(s, i128(info.max_items))
	}
	if info.unique {
		put_key(s, first, "uniqueItems")
		put(s, "true")
	}
}

// array_fixed_count returns the exact count of a fixed array kind, or -1.
array_fixed_count :: proc(f: ^valo.Field) -> int {
	return f.fixed_len if is_fixed_array(f.kind) else -1
}

// array_scalar_kind returns the element kind; `pure` is used by targetless array rules.
array_scalar_kind :: proc(f: ^valo.Field, pure: valo.Target_Kind) -> valo.Target_Kind {
	return pure if f.kind == .Array_Of_Pure else array_elem_kind(f.kind)
}

// write_str_array writes a text array field.
write_str_array :: proc(s: ^State, f: ^valo.Field, spec: ^valo.Str_Array_Spec) -> Presence {
	steps := small_array.slice(&spec.steps)
	info: Arr_Info
	scan_array_steps(steps, &info)
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, array_fixed_count(f))
	put_key(s, &first, "items")
	old := path_items(s)
	item: Str_Info
	for step in steps {
		if each, ok := step.(valo.Each_Str); ok {
			e := each
			analyze_str(s, small_array.slice(&e.steps), &item)
		}
	}
	item.pres = {} // elements cannot be null or required keys
	render_str(s, &item, false)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}

// write_int_array writes a signed integer array field.
write_int_array :: proc(s: ^State, f: ^valo.Field, spec: ^valo.Int_Array_Spec) -> Presence {
	steps := small_array.slice(&spec.steps)
	info: Arr_Info
	scan_array_steps(steps, &info)
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, array_fixed_count(f))
	put_key(s, &first, "items")
	old := path_items(s)
	item := int_info_init(array_scalar_kind(f, .I64))
	for step in steps {
		if each, ok := step.(valo.Each_Int); ok {
			e := each
			analyze_int(s, small_array.slice(&e.steps), &item)
		}
	}
	item.pres = {}
	render_int(s, &item, false)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}

// write_uint_array writes an unsigned integer array field.
write_uint_array :: proc(s: ^State, f: ^valo.Field, spec: ^valo.Uint_Array_Spec) -> Presence {
	steps := small_array.slice(&spec.steps)
	info: Arr_Info
	scan_array_steps(steps, &info)
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, array_fixed_count(f))
	put_key(s, &first, "items")
	old := path_items(s)
	item := int_info_init(array_scalar_kind(f, .U64))
	for step in steps {
		if each, ok := step.(valo.Each_Uint); ok {
			e := each
			analyze_uint(s, small_array.slice(&e.steps), &item)
		}
	}
	item.pres = {}
	render_int(s, &item, false)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}

// write_float_array writes a float array field.
write_float_array :: proc(s: ^State, f: ^valo.Field, spec: ^valo.Float_Array_Spec) -> Presence {
	steps := small_array.slice(&spec.steps)
	info: Arr_Info
	scan_array_steps(steps, &info)
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, array_fixed_count(f))
	put_key(s, &first, "items")
	old := path_items(s)
	item: Float_Info
	for step in steps {
		if each, ok := step.(valo.Each_Float); ok {
			e := each
			analyze_float(s, small_array.slice(&e.steps), &item)
		}
	}
	item.pres = {}
	render_float(s, &item, false)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}

// write_bool_array writes a boolean array field.
write_bool_array :: proc(s: ^State, f: ^valo.Field, spec: ^valo.Bool_Array_Spec) -> Presence {
	steps := small_array.slice(&spec.steps)
	info: Arr_Info
	scan_array_steps(steps, &info)
	first := true
	put_byte(s, '{')
	put_array_head(s, &first, &info, array_fixed_count(f))
	put_key(s, &first, "items")
	old := path_items(s)
	item: Bool_Info
	for step in steps {
		if each, ok := step.(valo.Each_Bool); ok {
			e := each
			analyze_bool(s, small_array.slice(&e.steps), &item)
		}
	}
	item.pres = {}
	render_bool(s, &item, false)
	path_pop(s, old)
	put_byte(s, '}')
	return Presence{required = info.required, nullable = info.nullable}
}
