package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import abi "onaz:chain/evm/abi"

// Descriptor model and ABI preprocessing for the typed wrapper generator.

Desc_Kind :: enum {
	Uint,
	Int,
	Address,
	Bool,
	Fixed_Bytes,
	Bytes,
	String,
	Fixed_Array,
	Array,
	Tuple,
}

G_Field :: struct {
	name: string,
	desc: int,
}

Desc :: struct {
	id:          int,
	kind:        Desc_Kind,
	key:         string,
	odin_type:   string,
	canonical:   string,
	bits:        u16,
	fixed_len:   int,
	elem:        int,
	fields:      []G_Field,
	struct_name: string,
	dedupe:      bool,
}

G_Fn :: struct {
	sig:          string,
	name:         string,
	encode_proc:  string,
	decode_proc:  string,
	selector:     [4]u8,
	selector_con: string,
	inputs:        []G_Field,
	input_types:   []string,
	input_abi:     []abi.Abi_Type,
	inputs_static: bool,
	outputs:       []G_Field,
	output_types: []string,
	output_abi:   []abi.Abi_Type,
	output_dec:   []int,
	result_desc:  int,
	result_single: bool,
	result_type:  string,
}

G_Dec_Field :: struct {
	name: string,
	node: int,
}

G_Dec_Node :: struct {
	id:         int,
	desc_id:    int,
	kind:       Desc_Kind,
	odin_type:  string,
	canonical:  string,
	bits:       u16,
	fixed_len:  int,
	elem:       int,
	fields:     []G_Dec_Field,
	is_dyn:     bool,
	head_words: int,
}

G_Event :: struct {
	ev:           abi.Abi_Event,
	ada:          string,
	proc_name:    string,
	struct_name:  string,
	struct_desc:  int,
	topic_con:    string,
	topic0:       [32]u8,
	fields:       []G_Field,
	input_types:  []string,
	input_abi:    []abi.Abi_Type,
	input_dec:    []int,
}

G_Error :: struct {
	ada:          string,
	proc_name:    string,
	struct_name:  string,
	struct_desc:  int,
	selector:     [4]u8,
	selector_con: string,
	fields:       []G_Field,
	input_types:  []string,
	input_abi:    []abi.Abi_Type,
	input_dec:    []int,
}

Generator :: struct {
	b:             strings.Builder,
	alloc:         runtime.Allocator,
	package_name:  string,
	prefix:        string,
	helper_prefix: string,
	descs:         [dynamic]Desc,
	decs:          [dynamic]G_Dec_Node,
	fns:           [dynamic]G_Fn,
	events:        [dynamic]G_Event,
	errs:          [dynamic]G_Error,
	used_types:    [dynamic]string,
	used_procs:    [dynamic]string,
	used_consts:   [dynamic]string,
	used_eff_fns:  [dynamic]string,
	used_eff_evs:  [dynamic]string,
	used_eff_errs: [dynamic]string,
	need_types:    bool,
	failed:        bool,
}

@(private)
g_alloc :: proc(g: ^Generator) -> runtime.Allocator {
	return g.alloc
}

@(private)
public_name :: proc(g: ^Generator, name: string) -> string {
	if len(g.prefix) == 0 {
		return name
	}
	return concat_name(concat_name(g.prefix, "_", g.alloc), name, g.alloc)
}

@(private, require_results)
unique_type_name :: proc(g: ^Generator, candidate: string) -> string {
	base := to_ada(candidate, g.alloc)
	if len(base) == 0 {
		base = "Tuple"
	}
	return make_unique_name(public_name(g, base), &g.used_types, g.alloc)
}

@(private, require_results)
add_desc :: proc(g: ^Generator, d: Desc) -> int {
	out := d
	out.id = len(g.descs)
	append(&g.descs, out)
	return out.id
}

@(private, require_results)
find_desc_by_key :: proc(g: ^Generator, key: string) -> int {
	for d in g.descs {
		if d.dedupe && d.key == key {
			return d.id
		}
	}
	return -1
}

@(private, require_results)
desc_type :: proc(g: ^Generator, id: int) -> string {
	return g.descs[id].odin_type
}

@(private, require_results)
make_param_names :: proc(
	g: ^Generator,
	params: []abi.Abi_Param,
	fallback_prefix: string,
	avoid: []string,
	reserve_generated := false,
) -> []string {
	used: [dynamic]string
	used.allocator = g.alloc
	for a in avoid {
		append(&used, a)
	}
	out, oerr := make([]string, len(params), g.alloc)
	if oerr != nil {
		g.failed = true
		return nil
	}
	for i in 0 ..< len(params) {
		fallback := concat_name(fallback_prefix, concat_name("_", fmt_int(i, g.alloc), g.alloc), g.alloc)
		raw := safe_field_name(params[i].name, fallback, g.alloc)
		if len(raw) == 0 {
			raw = fallback
		}
		if !reserve_generated {
			out[i] = make_unique_name(raw, &used, g.alloc)
			continue
		}
		candidate := raw
		suffix := 2
		for name_in_used(&used, candidate) ||
			is_reserved_generator_name(candidate, g.helper_prefix) {
			candidate = concat_name(
				concat_name(raw, "_", g.alloc),
				fmt_int(suffix, g.alloc),
				g.alloc,
			)
			suffix += 1
		}
		append(&used, candidate)
		out[i] = candidate
	}
	return out
}

@(private, require_results)
add_simple_desc :: proc(g: ^Generator, key: string, kind: Desc_Kind, odin_type, canon: string, bits: u16, fixed_len: int) -> (int, abi.Error) {
	if id := find_desc_by_key(g, key); id >= 0 {
		return id, .None
	}
	return add_desc(g, Desc{
		kind = kind,
		key = key,
		odin_type = odin_type,
		canonical = canon,
		bits = bits,
		fixed_len = fixed_len,
		dedupe = true,
	}), .None
}

@(private, require_results)
register_simple_type :: proc(g: ^Generator, t: abi.Abi_Type, canon: string) -> (int, abi.Error) {
	switch tv in t {
	case abi.Type_Uint:
		return add_simple_desc(g, "uint", .Uint, "types.U256", canon, tv.bits, 0)
	case abi.Type_Int:
		return add_simple_desc(g, "int", .Int, "types.I256", canon, tv.bits, 0)
	case abi.Type_Address:
		return add_simple_desc(g, "address", .Address, "types.Address", canon, 0, 0)
	case abi.Type_Bool:
		return add_simple_desc(g, "bool", .Bool, "bool", canon, 0, 0)
	case abi.Type_Fixed_Bytes:
		return add_simple_desc(
			g,
			concat_name("b:", canon, g.alloc),
			.Fixed_Bytes,
			fmt.aprintf("[%d]u8", int(tv.len), allocator = g.alloc),
			canon,
			0,
			int(tv.len),
		)
	case abi.Type_Bytes:
		return add_simple_desc(g, "bytes", .Bytes, "[]u8", canon, 0, 0)
	case abi.Type_String:
		return add_simple_desc(g, "string", .String, "string", canon, 0, 0)
	case abi.Type_Fixed_Array, abi.Type_Array, abi.Type_Tuple:
		return -1, .Invalid_Type
	}
	return -1, .Invalid_Type
}

@(private, require_results)
register_array_type :: proc(
	g: ^Generator,
	elem: ^abi.Abi_Type,
	len: int,
	is_dynamic: bool,
	canon: string,
	hint: string,
) -> (int, abi.Error) {
	if elem == nil {
		return -1, .Invalid_Type
	}
	eid, eerr := register_type(g, elem^, hint)
	if eerr != .None {
		return -1, eerr
	}
	key: string
	odin_type: string
	kind: Desc_Kind
	if is_dynamic {
		key = fmt.aprintf("[]#%d", eid, allocator = g.alloc)
		odin_type = fmt.aprintf("[]%s", desc_type(g, eid), allocator = g.alloc)
		kind = .Array
	} else {
		key = fmt.aprintf("[%d]#%d", len, eid, allocator = g.alloc)
		odin_type = fmt.aprintf("[%d]%s", len, desc_type(g, eid), allocator = g.alloc)
		kind = .Fixed_Array
	}
	if id := find_desc_by_key(g, key); id >= 0 {
		return id, .None
	}
	return add_desc(g, Desc{
		kind = kind,
		key = key,
		odin_type = odin_type,
		canonical = canon,
		fixed_len = len,
		elem = eid,
		dedupe = true,
	}), .None
}

// register_type maps an Abi_Type to a descriptor (creating structs for
// tuples). Identical types share one descriptor and one set of helpers.
@(private, require_results)
register_type :: proc(g: ^Generator, t: abi.Abi_Type, hint: string) -> (int, abi.Error) {
	canon, cerr := abi.type_canonical(t, g.alloc)
	if cerr != .None {
		return -1, cerr
	}
	switch tv in t {
	case abi.Type_Uint:
		return register_simple_type(g, t, canon)
	case abi.Type_Int:
		return register_simple_type(g, t, canon)
	case abi.Type_Address:
		return register_simple_type(g, t, canon)
	case abi.Type_Bool:
		return register_simple_type(g, t, canon)
	case abi.Type_Fixed_Bytes:
		return register_simple_type(g, t, canon)
	case abi.Type_Bytes:
		return register_simple_type(g, t, canon)
	case abi.Type_String:
		return register_simple_type(g, t, canon)
	case abi.Type_Fixed_Array:
		return register_array_type(g, tv.elem, tv.len, false, canon, hint)
	case abi.Type_Array:
		return register_array_type(g, tv.elem, 0, true, canon, hint)
	case abi.Type_Tuple:
		return register_tuple_params(g, tv.components, canon, hint, "field", "", false)
	}
	return -1, .Invalid_Type
}

@(private, require_results)
register_tuple_params :: proc(
	g: ^Generator,
	params: []abi.Abi_Param,
	canonical: string,
	hint: string,
	fallback: string,
	forced_name: string,
	avoid_allocator: bool,
) -> (int, abi.Error) {
	avoid: []string
	if avoid_allocator {
		avoid = []string{"allocator"}
	}
	names := make_param_names(g, params, fallback, avoid)
	if g.failed {
		return -1, .Alloc_Failed
	}
	f2, oerr := make([]G_Field, len(params), g.alloc)
	if oerr != nil {
		return -1, .Alloc_Failed
	}
	key_builder: [dynamic]u8
	key_builder.allocator = g.alloc
	append_str(&key_builder, "T:")
	append_str(&key_builder, canonical)
	append_str(&key_builder, "|")
	for i in 0 ..< len(params) {
		child_hint := hint
		ada_name := to_ada(names[i], g.alloc)
		if len(ada_name) > 0 {
			if len(hint) > 0 {
				child_hint = concat_name(concat_name(hint, "_", g.alloc), ada_name, g.alloc)
			} else {
				child_hint = ada_name
			}
		}
		did, derr := register_type(g, params[i].type, child_hint)
		if derr != .None {
			delete(key_builder)
			return -1, derr
		}
		f2[i] = G_Field{name = names[i], desc = did}
		append_str(&key_builder, names[i])
		append_str(&key_builder, ":")
		append_str(&key_builder, fmt_int(did, g.alloc))
		append_str(&key_builder, ";")
	}
	key, kerr := strings.clone_from_bytes(key_builder[:], g.alloc)
	delete(key_builder)
	if kerr != nil {
		return -1, .Alloc_Failed
	}
	if len(forced_name) == 0 {
		if id := find_desc_by_key(g, key); id >= 0 {
			return id, .None
		}
	}
	candidate := forced_name
	if len(candidate) == 0 {
		if len(hint) > 0 {
			candidate = concat_name(to_ada(hint, g.alloc), "_Tuple", g.alloc)
		} else {
			candidate = "Tuple"
		}
	}
	struct_name := unique_type_name(g, candidate)
	return add_desc(g, Desc{
		kind = .Tuple,
		key = key,
		odin_type = struct_name,
		canonical = canonical,
		fields = f2,
		struct_name = struct_name,
		dedupe = len(forced_name) == 0,
	}), .None
}

// register_named_struct creates a tuple descriptor with an explicit
// struct name from already-registered field descriptors.
@(private, require_results)
register_named_struct :: proc(g: ^Generator, candidate: string, fields: []G_Field) -> int {
	struct_name := unique_type_name(g, candidate)
	copied, oerr := make([]G_Field, len(fields), g.alloc)
	if oerr != nil {
		g.failed = true
		return add_desc(g, Desc{
			kind = .Tuple,
			odin_type = struct_name,
			struct_name = struct_name,
		})
	}
	copy(copied, fields)
	return add_desc(g, Desc{
		kind = .Tuple,
		odin_type = struct_name,
		fields = copied,
		struct_name = struct_name,
		dedupe = false,
	})
}

@(private)
append_str :: proc(b: ^[dynamic]u8, s: string) {
	for i := 0; i < len(s); i += 1 {
		append_byte(b, s[i])
	}
}

@(private, require_results)
register_topic_hash_desc :: proc(g: ^Generator) -> int {
	key := "topic-hash"
	if id := find_desc_by_key(g, key); id >= 0 {
		return id
	}
	return add_desc(g, Desc{
		kind = .Fixed_Bytes,
		key = key,
		odin_type = "[32]u8",
		canonical = "bytes32",
		fixed_len = 32,
		dedupe = true,
	})
}

@(private, require_results)
overload_effective_name :: proc(g: ^Generator, names: []string, sigs: []string, idx: int) -> string {
	group_size := 0
	for j in 0 ..< len(names) {
		if names[j] == names[idx] {
			group_size += 1
		}
	}
	base := to_snake(names[idx], g.alloc)
	if group_size <= 1 {
		return base
	}
	rank := 0
	for j in 0 ..< len(names) {
		if j == idx || names[j] != names[idx] {
			continue
		}
		if sigs[j] < sigs[idx] || (sigs[j] == sigs[idx] && j < idx) {
			rank += 1
		}
	}
	return concat_name(base, concat_name("_", fmt_int(rank, g.alloc), g.alloc), g.alloc)
}

