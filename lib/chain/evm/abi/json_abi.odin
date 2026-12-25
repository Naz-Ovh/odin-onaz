package abi

import json "core:encoding/json"

// Solidity JSON ABI parsing (the array-of-objects format emitted by
// solc/Foundry) into Contract_Abi, plus lookup and destroy helpers.
// The parsed JSON tree is destroyed before returning; every string
// and type stored in the result is cloned into allocator.

@(private, require_results)
as_object :: proc(v: json.Value) -> (json.Object, bool) {
	switch val in v {
	case json.Object:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Array:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
as_array :: proc(v: json.Value) -> (json.Array, bool) {
	switch val in v {
	case json.Array:
		return val, true
	case json.Null, json.Integer, json.Float, json.Boolean, json.String, json.Object:
		return nil, false
	}
	return nil, false
}

@(private, require_results)
as_string :: proc(v: json.Value) -> (string, bool) {
	switch val in v {
	case json.String:
		return string(val), true
	case json.Null, json.Integer, json.Float, json.Boolean, json.Array, json.Object:
		return "", false
	}
	return "", false
}

@(private, require_results)
as_bool :: proc(v: json.Value) -> (bool, bool) {
	switch val in v {
	case json.Boolean:
		return bool(val), true
	case json.Null, json.Integer, json.Float, json.String, json.Array, json.Object:
		return false, false
	}
	return false, false
}

@(private)
destroy_params_slice :: proc(params: []Abi_Param, allocator := context.allocator) {
	for i in 0 ..< len(params) {
		param_destroy(&params[i], allocator)
	}
	if len(params) > 0 {
		delete(params, allocator)
	}
}

@(private, require_results)
map_json_type_error :: proc(err: Error) -> Error {
	#partial switch err {
	case .Alloc_Failed, .Max_Depth_Exceeded:
		return err
	case:
		return .Invalid_Json
	}
}

// parse_json_type builds an Abi_Type from a JSON "type" string and
// its owning object (for tuple components). type_depth is the
// nesting depth of this type for MAX_DEPTH enforcement.
@(require_results)
parse_json_type :: proc(type_str: string, obj: json.Object, allocator := context.allocator, type_depth := 0) -> (Abi_Type, Error) {
	if type_depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if len(type_str) >= 5 && type_str[:5] == "tuple" {
		comp_val, has_comp := obj["components"]
		if !has_comp {
			return {}, .Invalid_Json
		}
		rest := type_str[5:]
		wraps := count_suffix_wraps(rest, 0)
		if wraps > MAX_DEPTH - type_depth {
			return {}, .Max_Depth_Exceeded
		}
		comps, cerr := parse_component_params(comp_val, allocator, type_depth + wraps + 1)
		if cerr != .None {
			return {}, cerr
		}
		base := Abi_Type(Type_Tuple{components = comps})
		pos := 0
		wrapped, werr := apply_type_suffixes(rest, &pos, type_depth, base, allocator)
		if werr != .None {
			type_destroy(&wrapped, allocator)
			return {}, map_json_type_error(werr)
		}
		if pos != len(rest) {
			type_destroy(&wrapped, allocator)
			return {}, .Invalid_Json
		}
		return wrapped, .None
	}
	pos := 0
	t, perr := parse_type_at(type_str, &pos, type_depth, allocator)
	if perr != .None {
		return {}, map_json_type_error(perr)
	}
	skip_spaces(type_str, &pos)
	if pos != len(type_str) {
		type_destroy(&t, allocator)
		return {}, .Invalid_Json
	}
	return t, .None
}

// parse_one_param parses one {name,type,components,indexed} object
// at the given type depth.
@(require_results)
parse_one_param :: proc(elem: json.Value, allocator := context.allocator, type_depth := 0) -> (Abi_Param, Error) {
	obj, ok := as_object(elem)
	if !ok {
		return {}, .Invalid_Json
	}
	name_val, has_name := obj["name"]
	pname := ""
	if has_name {
		s, sok := as_string(name_val)
		if !sok {
			return {}, .Invalid_Json
		}
		pname = s
	}
	type_val, has_type := obj["type"]
	if !has_type {
		return {}, .Invalid_Json
	}
	type_str, tok := as_string(type_val)
	if !tok {
		return {}, .Invalid_Json
	}
	indexed := false
	if idx_val, has_idx := obj["indexed"]; has_idx {
		bv, bok := as_bool(idx_val)
		if !bok {
			return {}, .Invalid_Json
		}
		indexed = bv
	}
	ptype, terr := parse_json_type(type_str, obj, allocator, type_depth)
	if terr != .None {
		return {}, terr
	}
	cloned_name, nerr := clone_string(pname, allocator)
	if nerr != .None {
		type_destroy(&ptype, allocator)
		return {}, nerr
	}
	return Abi_Param{name = cloned_name, type = ptype, indexed = indexed}, .None
}

@(require_results)
parse_param_array :: proc(arr_val: json.Value, allocator := context.allocator, type_depth := 0) -> ([]Abi_Param, Error) {
	arr, ok := as_array(arr_val)
	if !ok {
		return nil, .Invalid_Json
	}
	if len(arr) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Param, len(arr), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	for i in 0 ..< len(arr) {
		param, perr := parse_one_param(arr[i], allocator, type_depth)
		if perr != .None {
			for k in 0 ..< i {
				param_destroy(&out[k], allocator)
			}
			delete(out, allocator)
			return nil, perr
		}
		out[i] = param
	}
	return out, .None
}

@(require_results)
parse_component_params :: proc(arr_val: json.Value, allocator := context.allocator, type_depth := 0) -> ([]Abi_Param, Error) {
	return parse_param_array(arr_val, allocator, type_depth)
}

@(require_results)
clone_required_name :: proc(obj: json.Object, allocator := context.allocator) -> (string, Error) {
	name_val, has_name := obj["name"]
	if !has_name {
		return "", .Invalid_Json
	}
	s, ok := as_string(name_val)
	if !ok {
		return "", .Invalid_Json
	}
	return clone_string(s, allocator)
}

@(require_results)
parse_mutability :: proc(obj: json.Object) -> (State_Mutability, Error) {
	mv, has := obj["stateMutability"]
	if !has {
		return .Non_Payable, .None
	}
	s, ok := as_string(mv)
	if !ok {
		return .Non_Payable, .Invalid_Json
	}
	switch s {
	case "pure":
		return .Pure, .None
	case "view":
		return .View, .None
	case "payable":
		return .Payable, .None
	case "nonpayable":
		return .Non_Payable, .None
	case:
		return .Non_Payable, .Invalid_Json
	}
}

@(require_results)
parse_inputs_field :: proc(obj: json.Object, allocator := context.allocator) -> ([]Abi_Param, Error) {
	iv, has := obj["inputs"]
	if !has {
		return nil, .None
	}
	return parse_param_array(iv, allocator, 0)
}

@(require_results)
build_json_function :: proc(obj: json.Object, is_constructor: bool, allocator := context.allocator) -> (Abi_Function, Error) {
	out: Abi_Function
	if !is_constructor {
		name, nerr := clone_required_name(obj, allocator)
		if nerr != .None {
			return {}, nerr
		}
		out.name = name
	}
	inputs, ierr := parse_inputs_field(obj, allocator)
	if ierr != .None {
		if len(out.name) > 0 {
			delete(out.name, allocator)
		}
		return {}, ierr
	}
	out.inputs = inputs
	if !is_constructor {
		if ov, has_out := obj["outputs"]; has_out {
			outputs, oerr := parse_param_array(ov, allocator, 0)
			if oerr != .None {
				destroy_params_slice(out.inputs, allocator)
				if len(out.name) > 0 {
					delete(out.name, allocator)
				}
				return {}, oerr
			}
			out.outputs = outputs
		}
	}
	mut, merr := parse_mutability(obj)
	if merr != .None {
		destroy_params_slice(out.inputs, allocator)
		destroy_params_slice(out.outputs, allocator)
		if len(out.name) > 0 {
			delete(out.name, allocator)
		}
		return {}, merr
	}
	out.state_mutability = mut
	return out, .None
}

@(require_results)
build_json_event :: proc(obj: json.Object, allocator := context.allocator) -> (Abi_Event, Error) {
	name, nerr := clone_required_name(obj, allocator)
	if nerr != .None {
		return {}, nerr
	}
	inputs, ierr := parse_inputs_field(obj, allocator)
	if ierr != .None {
		if len(name) > 0 {
			delete(name, allocator)
		}
		return {}, ierr
	}
	anonymous := false
	if av, has_anon := obj["anonymous"]; has_anon {
		bv, bok := as_bool(av)
		if !bok {
			destroy_params_slice(inputs, allocator)
			if len(name) > 0 {
				delete(name, allocator)
			}
			return {}, .Invalid_Json
		}
		anonymous = bv
	}
	return Abi_Event{name = name, inputs = inputs, anonymous = anonymous}, .None
}

@(require_results)
build_json_error :: proc(obj: json.Object, allocator := context.allocator) -> (Abi_Error, Error) {
	name, nerr := clone_required_name(obj, allocator)
	if nerr != .None {
		return {}, nerr
	}
	inputs, ierr := parse_inputs_field(obj, allocator)
	if ierr != .None {
		if len(name) > 0 {
			delete(name, allocator)
		}
		return {}, ierr
	}
	return Abi_Error{name = name, inputs = inputs}, .None
}

@(private)
destroy_function_parts :: proc(fn: ^Abi_Function, allocator := context.allocator) {
	if fn == nil {
		return
	}
	if len(fn.name) > 0 {
		delete(fn.name, allocator)
	}
	destroy_params_slice(fn.inputs, allocator)
	destroy_params_slice(fn.outputs, allocator)
	fn.name = ""
	fn.inputs = nil
	fn.outputs = nil
	fn.state_mutability = .Non_Payable
}

@(private)
destroy_event_parts :: proc(ev: ^Abi_Event, allocator := context.allocator) {
	if ev == nil {
		return
	}
	if len(ev.name) > 0 {
		delete(ev.name, allocator)
	}
	destroy_params_slice(ev.inputs, allocator)
	ev.name = ""
	ev.inputs = nil
	ev.anonymous = false
}

@(private)
destroy_error_parts :: proc(er: ^Abi_Error, allocator := context.allocator) {
	if er == nil {
		return
	}
	if len(er.name) > 0 {
		delete(er.name, allocator)
	}
	destroy_params_slice(er.inputs, allocator)
	er.name = ""
	er.inputs = nil
}

@(private)
destroy_function_slice :: proc(items: []Abi_Function, allocator := context.allocator) {
	for i in 0 ..< len(items) {
		destroy_function_parts(&items[i], allocator)
	}
}

@(private)
destroy_event_slice :: proc(items: []Abi_Event, allocator := context.allocator) {
	for i in 0 ..< len(items) {
		destroy_event_parts(&items[i], allocator)
	}
}

@(private)
destroy_partial_contract :: proc(
	c: ^Contract_Abi,
	functions: [dynamic]Abi_Function,
	events: [dynamic]Abi_Event,
	errors: [dynamic]Abi_Error,
	allocator := context.allocator,
) {
	if c != nil {
		if cons, ok := c.constructor.?; ok {
			cons_copy := cons
			destroy_function_parts(&cons_copy, allocator)
		}
	}
	for i in 0 ..< len(functions) {
		destroy_function_parts(&functions[i], allocator)
	}
	for i in 0 ..< len(events) {
		destroy_event_parts(&events[i], allocator)
	}
	for i in 0 ..< len(errors) {
		destroy_error_parts(&errors[i], allocator)
	}
	delete(functions)
	delete(events)
	delete(errors)
}

// append_json_entry validates one JSON ABI entry and appends it to
// the matching collection owned by parse_json_abi. On error the
// caller destroys the partial contract.
@(require_results)
append_json_entry :: proc(entry: json.Value, out: ^Contract_Abi, functions: ^[dynamic]Abi_Function, events: ^[dynamic]Abi_Event, errors: ^[dynamic]Abi_Error, has_constructor: ^bool, allocator := context.allocator) -> Error {
	obj, o_ok := as_object(entry)
	if !o_ok {
		return .Invalid_Json
	}
	type_val, has_type := obj["type"]
	if !has_type {
		return .Invalid_Json
	}
	kind, k_ok := as_string(type_val)
	if !k_ok {
		return .Invalid_Json
	}
	switch kind {
	case "function":
		fn, ferr := build_json_function(obj, false, allocator)
		if ferr != .None {
			return ferr
		}
		_, aerr := append(functions, fn)
		if aerr != nil {
			destroy_function_parts(&fn, allocator)
			return .Alloc_Failed
		}
	case "constructor":
		if has_constructor^ {
			return .Invalid_Json
		}
		fn, ferr := build_json_function(obj, true, allocator)
		if ferr != .None {
			return ferr
		}
		out.constructor = fn
		has_constructor^ = true
	case "event":
		ev, eerr := build_json_event(obj, allocator)
		if eerr != .None {
			return eerr
		}
		_, aerr := append(events, ev)
		if aerr != nil {
			destroy_event_parts(&ev, allocator)
			return .Alloc_Failed
		}
	case "error":
		er, eerr := build_json_error(obj, allocator)
		if eerr != .None {
			return eerr
		}
		_, aerr := append(errors, er)
		if aerr != nil {
			destroy_error_parts(&er, allocator)
			return .Alloc_Failed
		}
	case "fallback", "receive":
	case:
		return .Invalid_Json
	}
	return .None
}

// parse_json_abi parses a standard Solidity .abi.json array into a
// Contract_Abi. Supported entry types are "function", "event",
// "error" and "constructor"; "fallback" and "receive" entries are
// skipped. Tuple types arrive as "tuple", "tuple[]", "tuple[k]"
// with a "components" array. The result owns cloned copies of every
// name and type; release it with contract_abi_destroy.
@(require_results)
parse_json_abi :: proc(json_bytes: []u8, allocator := context.allocator) -> (Contract_Abi, Error) {
	root, jerr := json.parse_bytes(json_bytes, .JSON, false, allocator)
	if jerr != .None {
		if jerr == .Out_Of_Memory {
			return {}, .Alloc_Failed
		}
		return {}, .Invalid_Json
	}
	defer json.destroy_value(root, allocator)
	arr, ok := as_array(root)
	if !ok {
		return {}, .Invalid_Json
	}
	out: Contract_Abi
	functions: [dynamic]Abi_Function
	functions.allocator = allocator
	events: [dynamic]Abi_Event
	events.allocator = allocator
	errors: [dynamic]Abi_Error
	errors.allocator = allocator
	has_constructor := false
	for entry in arr {
		if err := append_json_entry(entry, &out, &functions, &events, &errors, &has_constructor, allocator); err != .None {
			destroy_partial_contract(&out, functions, events, errors, allocator)
			return {}, err
		}
	}
		fn_slice, ferr := slice_from_dyn(functions, allocator)
	if ferr != .None {
		destroy_partial_contract(&out, functions, events, errors, allocator)
		return {}, ferr
	}
	clear(&functions)
	ev_slice, eerr := slice_from_dyn(events, allocator)
	if eerr != .None {
		destroy_function_slice(fn_slice, allocator)
		delete(fn_slice, allocator)
		destroy_partial_contract(&out, functions, events, errors, allocator)
		return {}, eerr
	}
	clear(&events)
	er_slice, rerr := slice_from_dyn(errors, allocator)
	if rerr != .None {
		destroy_function_slice(fn_slice, allocator)
		delete(fn_slice, allocator)
		destroy_event_slice(ev_slice, allocator)
		delete(ev_slice, allocator)
		destroy_partial_contract(&out, functions, events, errors, allocator)
		return {}, rerr
	}
	clear(&errors)
	delete(functions)
	delete(events)
	delete(errors)
	out.functions = fn_slice
	out.events = ev_slice
	out.errors = er_slice
	return out, .None
}

@(require_results)
slice_from_dyn :: proc{
	slice_from_dyn_functions,
	slice_from_dyn_events,
	slice_from_dyn_errors,
}

@(require_results)
slice_from_dyn_functions :: proc(dyn: [dynamic]Abi_Function, allocator := context.allocator) -> ([]Abi_Function, Error) {
	if len(dyn) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Function, len(dyn), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, dyn[:])
	return out, .None
}

@(require_results)
slice_from_dyn_events :: proc(dyn: [dynamic]Abi_Event, allocator := context.allocator) -> ([]Abi_Event, Error) {
	if len(dyn) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Event, len(dyn), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, dyn[:])
	return out, .None
}

@(require_results)
slice_from_dyn_errors :: proc(dyn: [dynamic]Abi_Error, allocator := context.allocator) -> ([]Abi_Error, Error) {
	if len(dyn) == 0 {
		return nil, .None
	}
	out, oerr := make([]Abi_Error, len(dyn), allocator)
	if oerr != nil {
		return nil, .Alloc_Failed
	}
	copy(out, dyn[:])
	return out, .None
}

// contract_abi_destroy releases every name, parameter slice and
// type owned by c using allocator, then zeroes c. Safe on a zero
// Contract_Abi and on nil.
contract_abi_destroy :: proc(c: ^Contract_Abi, allocator := context.allocator) {
	if c == nil {
		return
	}
	if cons, ok := c.constructor.?; ok {
		cons_copy := cons
		destroy_function_parts(&cons_copy, allocator)
	}
	for i in 0 ..< len(c.functions) {
		destroy_function_parts(&c.functions[i], allocator)
	}
	if len(c.functions) > 0 {
		delete(c.functions, allocator)
	}
	for i in 0 ..< len(c.events) {
		destroy_event_parts(&c.events[i], allocator)
	}
	if len(c.events) > 0 {
		delete(c.events, allocator)
	}
	for i in 0 ..< len(c.errors) {
		destroy_error_parts(&c.errors[i], allocator)
	}
	if len(c.errors) > 0 {
		delete(c.errors, allocator)
	}
	c^ = Contract_Abi{}
}

// contract_abi_find_function returns the first function with the
// given name, or (nil, false).
contract_abi_find_function :: proc(c: ^Contract_Abi, name: string) -> (^Abi_Function, bool) {
	if c == nil {
		return nil, false
	}
	for i in 0 ..< len(c.functions) {
		if c.functions[i].name == name {
			return &c.functions[i], true
		}
	}
	return nil, false
}

// contract_abi_find_event returns the first event with the given
// name, or (nil, false).
contract_abi_find_event :: proc(c: ^Contract_Abi, name: string) -> (^Abi_Event, bool) {
	if c == nil {
		return nil, false
	}
	for i in 0 ..< len(c.events) {
		if c.events[i].name == name {
			return &c.events[i], true
		}
	}
	return nil, false
}

// contract_abi_find_error returns the first error with the given
// name, or (nil, false).
contract_abi_find_error :: proc(c: ^Contract_Abi, name: string) -> (^Abi_Error, bool) {
	if c == nil {
		return nil, false
	}
	for i in 0 ..< len(c.errors) {
		if c.errors[i].name == name {
			return &c.errors[i], true
		}
	}
	return nil, false
}
