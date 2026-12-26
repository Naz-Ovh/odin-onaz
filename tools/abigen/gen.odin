package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import vmem "core:mem/virtual"
import abi "onaz:chain/evm/abi"

@(private)
register_functions :: proc(g: ^Generator, contract: ^abi.Contract_Abi) -> abi.Error {
	count := len(contract.functions)
	names := make([]string, count, g.alloc)
	sigs := make([]string, count, g.alloc)
	selectors := make([][4]u8, count, g.alloc)
	for i in 0 ..< count {
		fn := contract.functions[i]
		names[i] = fn.name
		sig, serr := abi.function_canonical_sig(fn, g.alloc)
		if serr != .None {
			return serr
		}
		sigs[i] = sig
		sel, sel_err := abi.function_selector_from_abi(fn, g.alloc)
		if sel_err != .None {
			return sel_err
		}
		selectors[i] = sel
	}
	for i in 0 ..< count {
		fn := contract.functions[i]
		eff_raw := overload_effective_name(g, names, sigs, i)
		eff := make_unique_name(eff_raw, &g.used_eff_fns, g.alloc)
		gf: G_Fn
		gf.sig = sigs[i]
		gf.name = eff
		gf.selector = selectors[i]
		gf.selector_con = make_unique_name(
			concat_name(public_name(g, to_upper_snake(eff, g.alloc)), "_SELECTOR", g.alloc),
			&g.used_consts,
			g.alloc,
		)
		pub := public_name(g, eff)
		gf.encode_proc = make_unique_name(concat_name(pub, "_encode", g.alloc), &g.used_procs, g.alloc)
		gf.decode_proc = make_unique_name(concat_name(pub, "_decode_result", g.alloc), &g.used_procs, g.alloc)
		in_names := make_param_names(g, fn.inputs, "arg", nil, true)
		gf.inputs = make([]G_Field, len(fn.inputs), g.alloc)
		gf.input_types = make([]string, len(fn.inputs), g.alloc)
		gf.input_abi = make([]abi.Abi_Type, len(fn.inputs), g.alloc)
		gf.inputs_static = true
		for j in 0 ..< len(fn.inputs) {
			if abi.type_is_dynamic(fn.inputs[j].type) {
				gf.inputs_static = false
			}
			gf.input_abi[j] = fn.inputs[j].type
			canon, cerr := abi.type_canonical(fn.inputs[j].type, g.alloc)
			if cerr != .None {
				return cerr
			}
			gf.input_types[j] = canon
			hint := concat_name(to_ada(eff, g.alloc), concat_name("_", to_ada(in_names[j], g.alloc), g.alloc), g.alloc)
			did, derr := register_type(g, fn.inputs[j].type, hint)
			if derr != .None {
				return derr
			}
			gf.inputs[j] = G_Field{name = in_names[j], desc = did}
		}
		out_names := make_param_names(g, fn.outputs, "result", nil)
		gf.outputs = make([]G_Field, len(fn.outputs), g.alloc)
		gf.output_types = make([]string, len(fn.outputs), g.alloc)
		gf.output_abi = make([]abi.Abi_Type, len(fn.outputs), g.alloc)
		for j in 0 ..< len(fn.outputs) {
			gf.output_abi[j] = fn.outputs[j].type
			canon, cerr := abi.type_canonical(fn.outputs[j].type, g.alloc)
			if cerr != .None {
				return cerr
			}
			gf.output_types[j] = canon
			hint := concat_name(to_ada(eff, g.alloc), concat_name("_", to_ada(out_names[j], g.alloc), g.alloc), g.alloc)
			did, derr := register_type(g, fn.outputs[j].type, hint)
			if derr != .None {
				return derr
			}
			gf.outputs[j] = G_Field{name = out_names[j], desc = did}
		}
		if len(gf.outputs) == 1 {
			gf.result_single = true
			gf.result_desc = gf.outputs[0].desc
			gf.result_type = desc_type(g, gf.result_desc)
		} else {
			gf.result_single = false
			gf.result_desc = register_named_struct(g, concat_name(to_ada(eff, g.alloc), "_Result", g.alloc), gf.outputs)
			gf.result_type = desc_type(g, gf.result_desc)
		}
		append(&g.fns, gf)
	}
	return .None
}

@(private)
is_hashed_topic :: proc(t: abi.Abi_Type) -> bool {
	if abi.type_is_dynamic(t) {
		return true
	}
	hw := abi.type_head_words(t)
	return hw != 1 && hw != 0
}

@(private)
register_events :: proc(g: ^Generator, contract: ^abi.Contract_Abi) -> abi.Error {
	count := len(contract.events)
	names := make([]string, count, g.alloc)
	sigs := make([]string, count, g.alloc)
	for i in 0 ..< count {
		ev := contract.events[i]
		names[i] = ev.name
		sig, serr := abi.event_canonical_sig(ev, g.alloc)
		if serr != .None {
			return serr
		}
		sigs[i] = sig
	}
	for i in 0 ..< count {
		ev := contract.events[i]
		eff_raw := overload_effective_name(g, names, sigs, i)
		eff := make_unique_name(eff_raw, &g.used_eff_evs, g.alloc)
		ada := to_ada(eff, g.alloc)
		ge: G_Event
		ge.ev = ev
		ge.ada = ada
		ge.proc_name = make_unique_name(
			concat_name(public_name(g, ada), "_decode", g.alloc),
			&g.used_procs,
			g.alloc,
		)
		ge.topic_con = make_unique_name(
			concat_name(public_name(g, to_upper_snake(eff, g.alloc)), "_TOPIC0", g.alloc),
			&g.used_consts,
			g.alloc,
		)
		topic, terr := abi.event_topic_from_abi(ev, g.alloc)
		if terr != .None {
			return terr
		}
		for k in 0 ..< 32 {
			ge.topic0[k] = topic[k]
		}
		field_names := make_param_names(g, ev.inputs, "field", nil)
		ge.fields = make([]G_Field, len(ev.inputs), g.alloc)
		ge.input_types = make([]string, len(ev.inputs), g.alloc)
		for j in 0 ..< len(ev.inputs) {
			input := ev.inputs[j]
			canon, cerr := abi.type_canonical(input.type, g.alloc)
			if cerr != .None {
				return cerr
			}
			ge.input_types[j] = canon
			did: int
			derr: abi.Error
			if input.indexed && is_hashed_topic(input.type) {
				did = register_topic_hash_desc(g)
			} else {
				hint := concat_name(ada, concat_name("_", to_ada(field_names[j], g.alloc), g.alloc), g.alloc)
				did, derr = register_type(g, input.type, hint)
				if derr != .None {
					return derr
				}
			}
			ge.fields[j] = G_Field{name = field_names[j], desc = did}
		}
		ge.struct_desc = register_named_struct(g, concat_name(ada, "_Event", g.alloc), ge.fields)
		ge.struct_name = desc_type(g, ge.struct_desc)
		append(&g.events, ge)
	}
	return .None
}

@(private)
register_errors :: proc(g: ^Generator, contract: ^abi.Contract_Abi) -> abi.Error {
	count := len(contract.errors)
	names := make([]string, count, g.alloc)
	sigs := make([]string, count, g.alloc)
	selectors := make([][4]u8, count, g.alloc)
	for i in 0 ..< count {
		er := contract.errors[i]
		names[i] = er.name
		fn := abi.Abi_Function{name = er.name, inputs = er.inputs}
		sig, serr := abi.function_canonical_sig(fn, g.alloc)
		if serr != .None {
			return serr
		}
		sigs[i] = sig
		sel, sel_err := abi.function_selector_from_abi(fn, g.alloc)
		if sel_err != .None {
			return sel_err
		}
		selectors[i] = sel
	}
	for i in 0 ..< count {
		er := contract.errors[i]
		eff_raw := overload_effective_name(g, names, sigs, i)
		eff := make_unique_name(eff_raw, &g.used_eff_errs, g.alloc)
		ada := to_ada(eff, g.alloc)
		ge: G_Error
		ge.ada = ada
		ge.selector = selectors[i]
		ge.proc_name = make_unique_name(
			concat_name(public_name(g, ada), "_decode", g.alloc),
			&g.used_procs,
			g.alloc,
		)
		ge.selector_con = make_unique_name(
			concat_name(public_name(g, to_upper_snake(eff, g.alloc)), "_SELECTOR", g.alloc),
			&g.used_consts,
			g.alloc,
		)
		field_names := make_param_names(g, er.inputs, "field", nil)
		ge.fields = make([]G_Field, len(er.inputs), g.alloc)
		ge.input_types = make([]string, len(er.inputs), g.alloc)
		for j in 0 ..< len(er.inputs) {
			input := er.inputs[j]
			canon, cerr := abi.type_canonical(input.type, g.alloc)
			if cerr != .None {
				return cerr
			}
			ge.input_types[j] = canon
			hint := concat_name(ada, concat_name("_", to_ada(field_names[j], g.alloc), g.alloc), g.alloc)
			did, derr := register_type(g, input.type, hint)
			if derr != .None {
				return derr
			}
			ge.fields[j] = G_Field{name = field_names[j], desc = did}
		}
		ge.struct_desc = register_named_struct(g, concat_name(ada, "_Error", g.alloc), ge.fields)
		ge.struct_name = desc_type(g, ge.struct_desc)
		append(&g.errs, ge)
	}
	return .None
}

@(private)
compute_imports :: proc(g: ^Generator) {
	g.need_types = len(g.events) > 0
	for d in g.descs {
		if d.kind == .Uint || d.kind == .Int || d.kind == .Address {
			g.need_types = true
		}
	}
}

@(private)
gf :: proc(g: ^Generator, format: string, args: ..any) {
	out: [dynamic]u8
	out.allocator = g.alloc
	defer delete(out)
	for i := 0; i < len(format); i += 1 {
		c := format[i]
		if c == '{' || c == '}' {
			append_byte(&out, c)
		}
		append_byte(&out, c)
	}
	esc, err := strings.clone_from_bytes(out[:], g.alloc)
	if err != nil {
		g.failed = true
		return
	}
	fmt.sbprintf(&g.b, esc, ..args)
}

@(private)
emit :: proc(g: ^Generator, s: string) {
	_, werr := strings.write_string(&g.b, s)
	if werr != nil {
		g.failed = true
	}
	_, lerr := strings.write_byte(&g.b, '\n')
	if lerr != nil {
		g.failed = true
	}
}

@(private)
emitf :: proc(g: ^Generator, format: string, args: ..any) {
	gf(g, format, ..args)
	_, lerr := strings.write_byte(&g.b, '\n')
	if lerr != nil {
		g.failed = true
	}
}

@(private)
quote_string :: proc(g: ^Generator, s: string) -> string {
	out: [dynamic]u8
	out.allocator = g.alloc
	defer delete(out)
	append_byte(&out, '"')
	for i := 0; i < len(s); i += 1 {
		c := s[i]
		switch c {
		case '"':
			append_byte(&out, '\\')
			append_byte(&out, '"')
		case '\\':
			append_byte(&out, '\\')
			append_byte(&out, '\\')
		case '\n':
			append_byte(&out, '\\')
			append_byte(&out, 'n')
		case '\r':
			append_byte(&out, '\\')
			append_byte(&out, 'r')
		case '\t':
			append_byte(&out, '\\')
			append_byte(&out, 't')
		case:
			append_byte(&out, c)
		}
	}
	append_byte(&out, '"')
	res, err := strings.clone_from_bytes(out[:], g.alloc)
	if err != nil {
		g.failed = true
		return "\"\""
	}
	return res
}

@(private)
emit_header :: proc(g: ^Generator) {
	emit(g, "// Code generated by tools/abigen. DO NOT EDIT.")
	emitf(g, "package %s", g.package_name)
	emit(g, "")
	need_abi := len(g.fns) > 0 || len(g.events) > 0 || len(g.errs) > 0
	if need_abi {
		emit(g, `import abi "onaz:chain/evm/abi"`)
	}
	if g.need_types {
		emit(g, `import types "onaz:chain/evm/types"`)
	}
	if need_abi || g.need_types {
		emit(g, "")
	}
}

@(private)
emit_constant_bytes :: proc(g: ^Generator, name: string, bytes: []u8) {
	// [4]u8 / [32]u8 constants are rendered with explicit byte literals.
	type_name := fmt.aprintf("[%d]u8", len(bytes), allocator = g.alloc)
	gf(g, "%s :: %s{", name, type_name)
	for i := 0; i < len(bytes); i += 1 {
		if i % 8 == 0 {
			gf(g, "\n\t")
		} else {
			gf(g, " ")
		}
		gf(g, "0x%02x,", bytes[i])
	}
	_, _ = strings.write_string(&g.b, "\n}")
	_, _ = strings.write_byte(&g.b, '\n')
}

@(private)
emit_constants :: proc(g: ^Generator) {
	wrote := false
	for i in 0 ..< len(g.fns) {
		emit_constant_bytes(g, g.fns[i].selector_con, g.fns[i].selector[:])
		wrote = true
	}
	for ev in g.events {
		// Topic constants use types.Hash so they can be passed directly to
		// decode_event_log callers.
		gf(g, "%s :: types.Hash{", ev.topic_con)
		for i := 0; i < 32; i += 1 {
			if i % 8 == 0 {
				gf(g, "\n\t")
			} else {
				gf(g, " ")
			}
			gf(g, "0x%02x,", ev.topic0[i])
		}
		_, _ = strings.write_string(&g.b, "\n}\n")
		wrote = true
	}
	for i in 0 ..< len(g.errs) {
		emit_constant_bytes(g, g.errs[i].selector_con, g.errs[i].selector[:])
		wrote = true
	}
	if wrote {
		emit(g, "")
	}
}

@(private)
emit_structs :: proc(g: ^Generator) {
	wrote := false
	for d in g.descs {
		if d.kind != .Tuple {
			continue
		}
		gf(g, "%s :: struct {", d.struct_name)
		if len(d.fields) == 0 {
			_, _ = strings.write_string(&g.b, "}\n")
			wrote = true
			continue
		}
		_, _ = strings.write_byte(&g.b, '\n')
		for field in d.fields {
			gf(g, "\t%s: %s,\n", field.name, desc_type(g, field.desc))
		}
		_, _ = strings.write_string(&g.b, "}\n")
		wrote = true
	}
	if wrote {
		emit(g, "")
	}
}

@(private, require_results)
parse_contract_json :: proc(abi_json: []u8, ga: runtime.Allocator) -> (abi.Contract_Abi, abi.Error) {
	root, jerr := json.parse_bytes(abi_json, .JSON, false, ga)
	if jerr != .None {
		if jerr == .Out_Of_Memory {
			return {}, .Alloc_Failed
		}
		return {}, .Invalid_Json
	}
	defer json.destroy_value(root, ga)
	abi_bytes := abi_json
	switch val in root {
	case json.Array:
	case json.Object:
		av, has_abi := val["abi"]
		if !has_abi {
			return {}, .Invalid_Json
		}
		marshaled, merr := json.marshal(av, {}, ga)
		if merr != nil {
			return {}, .Invalid_Json
		}
		abi_bytes = marshaled
	case json.Null, json.Integer, json.Float, json.Boolean, json.String:
		return {}, .Invalid_Json
	}
	contract, perr := abi.parse_json_abi(abi_bytes, ga)
	if perr != .None {
		return {}, perr
	}
	return contract, .None
}

// generate_odin turns an ABI JSON array (or a Foundry/Hardhat artifact
// object with an "abi" array) into a complete Odin source file. The
// returned string is allocated with allocator and owned by the caller.
@(require_results)
generate_odin :: proc(
	abi_json: []u8,
	package_name: string,
	prefix: string,
	allocator := context.allocator,
) -> (string, abi.Error) {
	arena: vmem.Arena
	_ = vmem.arena_init_growing(&arena)
	defer vmem.arena_destroy(&arena)
	ga := vmem.arena_allocator(&arena)

	contract, perr := parse_contract_json(abi_json, ga)
	if perr != .None {
		return "", perr
	}
	defer abi.contract_abi_destroy(&contract, ga)

	g: Generator
	b, b_err := strings.builder_make(ga)
	if b_err != nil {
		return "", .Alloc_Failed
	}
	g.b = b
	g.alloc = ga
	g.package_name = package_name
	g.prefix = prefix
	if len(prefix) > 0 {
		g.helper_prefix = concat_name(to_snake(prefix, ga), "_abigen", ga)
	} else {
		g.helper_prefix = "abigen"
	}
	g.descs.allocator = ga
	g.decs.allocator = ga
	g.fns.allocator = ga
	g.events.allocator = ga
	g.errs.allocator = ga
	g.used_types.allocator = ga
	g.used_procs.allocator = ga
	g.used_consts.allocator = ga
	g.used_eff_fns.allocator = ga
	g.used_eff_evs.allocator = ga
	g.used_eff_errs.allocator = ga

	if err := register_functions(&g, &contract); err != .None {
		return "", err
	}
	if err := register_events(&g, &contract); err != .None {
		return "", err
	}
	if err := register_errors(&g, &contract); err != .None {
		return "", err
	}
	if err := register_decode_types(&g); err != .None {
		return "", err
	}
	compute_imports(&g)

	emit_header(&g)
	emit_constants(&g)
	emit_structs(&g)
	if len(g.fns) > 0 || len(g.events) > 0 || len(g.errs) > 0 {
		if err := emit_all_helpers(&g); err != .None {
			return "", err
		}
		if err := emit_all_wrappers(&g); err != .None {
			return "", err
		}
	}
	if g.failed {
		return "", .Alloc_Failed
	}
	result := strings.to_string(g.b)
	for len(result) > 0 && result[len(result) - 1] == '\n' {
		result = result[:len(result) - 1]
	}
	out_buf, oerr := make([]u8, len(result) + 1, allocator)
	if oerr != nil {
		return "", .Alloc_Failed
	}
	copy(out_buf, transmute([]u8)result)
	out_buf[len(result)] = '\n'
	return string(out_buf), .None
}
