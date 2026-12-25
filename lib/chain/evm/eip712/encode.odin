package eip712

import "base:runtime"
import types "onaz:chain/evm/types"

// EIP-712 data encoding: hash_struct, domain_separator,
// signing_hash_with_domain and typed_data_signing_hash.
//
// Encoding follows EIP-712 encodeData: each field becomes one
// 32-byte word (dynamic and struct values become their hash), and
// hashStruct is keccak256(typeHash || encoded fields). An array
// encodes as keccak256 of the concatenation of its elements' encoded
// words, with no length prefix. Recursive struct types reached
// through arrays may terminate (empty array); a struct type repeated
// along a direct (non-array) field chain can never terminate and is
// reported as .Cyclic_Type. Nesting deeper than MAX_DEPTH is
// .Max_Depth_Exceeded.

// encode_base_value encodes one non-array value to its 32-byte
// EIP-712 word. chain_buf/chain_len describe the direct struct-type
// chain leading here, for cycle detection in hash_struct_internal.
@(private, require_results)
encode_base_value_ctx :: proc(
	ctx: ^Hash_Context,
	info: Base_Info,
	base: string,
	value: Value,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	switch info.kind {
	case .Uint:
		uv, ok := value.(Val_Uint)
		if !ok {
			return {}, .Type_Mismatch
		}
		if rerr := check_uint_bits(uv.value, info.bits); rerr != .None {
			return {}, rerr
		}
		return types.u256_to_be_bytes(uv.value), .None
	case .Int:
		iv, ok := value.(Val_Int)
		if !ok {
			return {}, .Type_Mismatch
		}
		if rerr := check_int_bits(iv.value, info.bits); rerr != .None {
			return {}, rerr
		}
		return types.i256_to_be_bytes(iv.value), .None
	case .Address:
		av, ok := value.(Val_Address)
		if !ok {
			return {}, .Type_Mismatch
		}
		out: types.Hash
		copy(out[12:], av.value[:])
		return out, .None
	case .Bool:
		bv, ok := value.(Val_Bool)
		if !ok {
			return {}, .Type_Mismatch
		}
		out: types.Hash
		if bv.value {
			out[31] = 1
		}
		return out, .None
	case .Fixed_Bytes:
		fv, ok := value.(Val_Fixed_Bytes)
		if !ok {
			return {}, .Type_Mismatch
		}
		if int(fv.len) != info.size {
			return {}, .Type_Mismatch
		}
		out: types.Hash
		if info.size > 0 {
			copy(out[:], fv.data[:info.size])
		}
		return out, .None
	case .Bytes:
		bv, ok := value.(Val_Bytes)
		if !ok {
			return {}, .Type_Mismatch
		}
		return types.keccak256(bv.data), .None
	case .String:
		sv, ok := value.(Val_String)
		if !ok {
			return {}, .Type_Mismatch
		}
		return types.keccak256(transmute([]u8)sv.value), .None
	case .Struct:
		sv, ok := value.(Val_Struct)
		if !ok {
			return {}, .Type_Mismatch
		}
		return hash_struct_ctx(ctx, base, sv, allocator, depth, chain_buf, chain_len)
	}
	return {}, .Invalid_Type
}

@(require_results)
encode_base_value :: proc(
	defs: []Struct_Def,
	info: Base_Info,
	base: string,
	value: Value,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	ctx: Hash_Context = ---
	if cerr := hash_context_init(&ctx, defs, allocator); cerr != .None {
		return {}, cerr
	}
	defer hash_context_destroy(&ctx)
	return encode_base_value_ctx(&ctx, info, base, value, allocator, depth, chain_buf, chain_len)
}

// encode_value encodes value under the full type string type_str to
// its 32-byte EIP-712 word, peeling one array suffix at a time.
@(private, require_results)
encode_value_ctx :: proc(
	ctx: ^Hash_Context,
	type_str: string,
	value: Value,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	elem_type, fixed_len, is_array, serr := strip_outer_array(type_str)
	if serr != .None {
		return {}, serr
	}
	if is_array {
		arr, ok := value.(Val_Array)
		if !ok {
			return {}, .Type_Mismatch
		}
		if fixed_len >= 0 && len(arr.items) != fixed_len {
			return {}, .Type_Mismatch
		}
		if len(arr.items) == 0 {
			return types.keccak256({}), .None
		}
		concat, aerr := make([]u8, len(arr.items) * 32, allocator)
		if aerr != nil {
			return {}, .Alloc_Failed
		}
		for i in 0 ..< len(arr.items) {
			enc, eerr := encode_value_ctx(ctx, elem_type, arr.items[i], allocator, depth + 1, nil, 0)
			if eerr != .None {
				delete(concat, allocator)
				return {}, eerr
			}
			copy(concat[i * 32:], enc[:])
		}
		h := types.keccak256(concat)
		delete(concat, allocator)
		return h, .None
	}
	info, cerr := classify_base(type_str)
	if cerr != .None {
		return {}, cerr
	}
	return encode_base_value_ctx(ctx, info, type_str, value, allocator, depth, chain_buf, chain_len)
}

@(require_results)
encode_value :: proc(
	defs: []Struct_Def,
	type_str: string,
	value: Value,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	ctx: Hash_Context = ---
	if cerr := hash_context_init(&ctx, defs, allocator); cerr != .None {
		return {}, cerr
	}
	defer hash_context_destroy(&ctx)
	return encode_value_ctx(&ctx, type_str, value, allocator, depth, chain_buf, chain_len)
}

// hash_struct_internal is hash_struct with explicit nesting depth
// and direct-chain cycle tracking. chain_buf[0..<chain_len] holds
// the struct types on the current direct (non-array) path; array
// element encoding starts a fresh chain without touching that path.
@(private, require_results)
hash_struct_ctx :: proc(
	ctx: ^Hash_Context,
	primary_type: string,
	data: Val_Struct,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if chain_buf == nil {
		local_buf: [MAX_DEPTH]string
		return hash_struct_ctx(ctx, primary_type, data, allocator, depth, &local_buf, 0)
	}
	for i in 0 ..< chain_len {
		if chain_buf[i] == primary_type {
			return {}, .Cyclic_Type
		}
	}
	if chain_len >= MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	def_idx := schema_find_index(&ctx.schema, primary_type)
	if def_idx < 0 {
		return {}, .Unknown_Type
	}
	th, terr := type_hash_cached(ctx, def_idx, allocator)
	if terr != .None {
		return {}, terr
	}
	chain_buf[chain_len] = primary_type
	n_fields := len(ctx.schema.defs[def_idx].fields)
	concat, aerr := make([]u8, 32 * (1 + n_fields), allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	copy(concat[:32], th[:])
	for fi in 0 ..< n_fields {
		field := ctx.schema.defs[def_idx].fields[fi]
		found := -1
		for vi in 0 ..< len(data.fields) {
			if data.fields[vi].name == field.name {
				found = vi
				break
			}
		}
		if found < 0 {
			delete(concat, allocator)
			return {}, .Missing_Field
		}
		enc, eerr := encode_value_ctx(ctx, field.type, data.fields[found].value, allocator, depth + 1, chain_buf, chain_len + 1)
		if eerr != .None {
			delete(concat, allocator)
			return {}, eerr
		}
		copy(concat[32 + fi * 32:], enc[:])
	}
	h := types.keccak256(concat)
	delete(concat, allocator)
	return h, .None
}

@(require_results)
hash_struct_internal :: proc(
	defs: []Struct_Def,
	primary_type: string,
	data: Val_Struct,
	allocator := context.allocator,
	depth := 0,
	chain_buf: ^[MAX_DEPTH]string = nil,
	chain_len := 0,
) -> (types.Hash, Error) {
	ctx: Hash_Context = ---
	if cerr := hash_context_init(&ctx, defs, allocator); cerr != .None {
		return {}, cerr
	}
	defer hash_context_destroy(&ctx)
	return hash_struct_ctx(&ctx, primary_type, data, allocator, depth, chain_buf, chain_len)
}

// hash_struct returns keccak256(typeHash || encodeData(data)) for
// the named struct. Field values are matched to the definition by
// name and encoded in definition order.
@(require_results)
hash_struct :: proc(
	defs: []Struct_Def,
	primary_type: string,
	data: Val_Struct,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	chain_buf: [MAX_DEPTH]string
	ctx: Hash_Context = ---
	if cerr := hash_context_init(&ctx, defs, allocator); cerr != .None {
		return {}, cerr
	}
	defer hash_context_destroy(&ctx)
	return hash_struct_ctx(&ctx, primary_type, data, allocator, 0, &chain_buf, 0)
}

// domain_separator hashes the standard EIP712Domain struct holding
// only the fields set in domain, in canonical order. The temporary
// definition/value slices are freed before returning.
@(require_results)
domain_separator :: proc(domain: Domain, allocator := context.allocator) -> (types.Hash, Error) {
	count := 0
	if _, ok := domain.name.?; ok {
		count += 1
	}
	if _, ok := domain.version.?; ok {
		count += 1
	}
	if _, ok := domain.chain_id.?; ok {
		count += 1
	}
	if _, ok := domain.verifying_contract.?; ok {
		count += 1
	}
	if _, ok := domain.salt.?; ok {
		count += 1
	}
	fields: []Field
	named: []Named_Value
	defs_tmp: []Struct_Def
	{
		darr0, derr0 := make([]Struct_Def, 1, allocator)
		if derr0 != nil {
			return {}, .Alloc_Failed
		}
		defs_tmp = darr0
	}
	if count > 0 {
		farr, ferr := make([]Field, count, allocator)
		if ferr != nil {
			delete(defs_tmp, allocator)
			return {}, .Alloc_Failed
		}
		fields = farr
		narr, nerr := make([]Named_Value, count, allocator)
		if nerr != nil {
			delete(fields, allocator)
			delete(defs_tmp, allocator)
			return {}, .Alloc_Failed
		}
		named = narr
	}
	defs_tmp[0] = Struct_Def{name = "EIP712Domain", fields = fields}
	pos := 0
	if name_v, ok := domain.name.?; ok {
		fields[pos] = Field{name = "name", type = "string"}
		named[pos] = Named_Value{name = "name", value = Val_String{value = name_v}}
		pos += 1
	}
	if version_v, ok := domain.version.?; ok {
		fields[pos] = Field{name = "version", type = "string"}
		named[pos] = Named_Value{name = "version", value = Val_String{value = version_v}}
		pos += 1
	}
	if chain_v, ok := domain.chain_id.?; ok {
		fields[pos] = Field{name = "chainId", type = "uint256"}
		named[pos] = Named_Value{name = "chainId", value = Val_Uint{value = chain_v}}
		pos += 1
	}
	if vc_v, ok := domain.verifying_contract.?; ok {
		fields[pos] = Field{name = "verifyingContract", type = "address"}
		named[pos] = Named_Value{name = "verifyingContract", value = Val_Address{value = vc_v}}
		pos += 1
	}
	if salt_v, ok := domain.salt.?; ok {
		fields[pos] = Field{name = "salt", type = "bytes32"}
		named[pos] = Named_Value{name = "salt", value = Val_Fixed_Bytes{data = salt_v, len = 32}}
		pos += 1
	}
	h, herr := hash_struct(defs_tmp, "EIP712Domain", Val_Struct{fields = named}, allocator)
	if count > 0 {
		delete(fields, allocator)
		delete(named, allocator)
	}
	delete(defs_tmp, allocator)
	return h, herr
}

// signing_hash_with_domain returns
// keccak256(0x19 || 0x01 || domainSeparator || hashStruct(message)).
@(require_results)
signing_hash_with_domain :: proc(
	domain: Domain,
	defs: []Struct_Def,
	primary_type: string,
	message: Val_Struct,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	dh, derr := domain_separator(domain, allocator)
	if derr != .None {
		return {}, derr
	}
	mh, merr := hash_struct(defs, primary_type, message, allocator)
	if merr != .None {
		return {}, merr
	}
	prefix := [2]u8{0x19, 0x01}
	return types.keccak256_multi(prefix[:], dh[:], mh[:]), .None
}

// typed_data_signing_hash hashes td per EIP-712: the domain is
// hashed as the "EIP712Domain" struct from td.types (required;
// .Unknown_Type when absent) and combined as keccak256(0x19 || 0x01
// || domainHash || messageHash). When primary_type is
// "EIP712Domain" the result is keccak256(0x19 || 0x01 ||
// domainHash), following alloy-dyn-abi / MetaMask behaviour.
@(require_results)
typed_data_signing_hash :: proc(td: Typed_Data, allocator := context.allocator) -> (types.Hash, Error) {
	ctx: Hash_Context = ---
	if cerr := hash_context_init(&ctx, td.types, allocator); cerr != .None {
		return {}, cerr
	}
	chain_buf: [MAX_DEPTH]string
	dh, herr := hash_struct_ctx(&ctx, "EIP712Domain", td.domain, allocator, 0, &chain_buf, 0)
	if herr != .None {
		hash_context_destroy(&ctx)
		return {}, herr
	}
	prefix := [2]u8{0x19, 0x01}
	if td.primary_type == "EIP712Domain" {
		res := types.keccak256_multi(prefix[:], dh[:])
		hash_context_destroy(&ctx)
		return res, .None
	}
	mh, merr := hash_struct_ctx(&ctx, td.primary_type, td.message, allocator, 0, &chain_buf, 0)
	hash_context_destroy(&ctx)
	if merr != .None {
		return {}, merr
	}
	return types.keccak256_multi(prefix[:], dh[:], mh[:]), .None
}

@(private)
SMALL_SCHEMA_DEFS :: 4

@(private)
Type_Hash_Entry :: struct {
	computed: bool,
	hash:     types.Hash,
}

// Schema_Context indexes one schema for a top-level call. Small schemas use
// a linear name scan with no heap allocations; large ones index once.
@(private)
Schema_Context :: struct {
	defs:         []Struct_Def,
	allocator:    runtime.Allocator,
	index_mapped: bool,
	index_map:    map[string]int,
	seen_owned:   bool,
	seen_small:   [SMALL_SCHEMA_DEFS]bool,
	seen_flags:   []bool,
}

// Hash_Context shares one schema index and typeHash cache through a hash call.
@(private)
Hash_Context :: struct {
	schema:      Schema_Context,
	allocator:   runtime.Allocator,
	cache_owned: bool,
	cache_small: [SMALL_SCHEMA_DEFS]Type_Hash_Entry,
	cache:       []Type_Hash_Entry,
}

@(private, require_results)
schema_context_init :: proc(
	ctx: ^Schema_Context,
	defs: []Struct_Def,
	allocator: runtime.Allocator,
) -> Error {
	ctx.defs = defs
	ctx.allocator = allocator
	ctx.index_mapped = false
	ctx.index_map = nil
	ctx.seen_owned = false
	ctx.seen_flags = nil
	if len(defs) <= SMALL_SCHEMA_DEFS {
		for i in 0 ..< len(defs) {
			ctx.seen_small[i] = false
		}
		ctx.seen_flags = ctx.seen_small[:len(defs)]
		return .None
	}
	index_map, maerr := make(map[string]int, len(defs), allocator)
	if maerr != nil {
		return .Alloc_Failed
	}
	ctx.index_map = index_map
	for def, i in defs {
		if _, exists := ctx.index_map[def.name]; exists {
			continue
		}
		if _, insert_err := map_insert(&ctx.index_map, def.name, i); insert_err != nil {
			delete(ctx.index_map)
			ctx.index_map = nil
			return .Alloc_Failed
		}
	}
	for def in defs {
		got, found := ctx.index_map[def.name]
		if !found || got < 0 || got >= len(defs) || defs[got].name != def.name {
			delete(ctx.index_map)
			ctx.index_map = nil
			return .Alloc_Failed
		}
	}
	seen_flags, serr := make([]bool, len(defs), allocator)
	if serr != nil {
		delete(ctx.index_map)
		ctx.index_map = nil
		return .Alloc_Failed
	}
	ctx.index_mapped = true
	ctx.seen_owned = true
	ctx.seen_flags = seen_flags
	return .None
}

@(private)
schema_context_destroy :: #force_inline proc(ctx: ^Schema_Context) {
	if ctx.index_mapped {
		delete(ctx.index_map)
		ctx.index_mapped = false
		ctx.index_map = nil
	}
	if ctx.seen_owned {
		delete(ctx.seen_flags, ctx.allocator)
		ctx.seen_owned = false
		ctx.seen_flags = nil
	}
}

@(private, require_results)
schema_find_index :: #force_inline proc(ctx: ^Schema_Context, name: string) -> int {
	if ctx.index_mapped {
		idx, found := ctx.index_map[name]
		if !found {
			return -1
		}
		return idx
	}
	for def, i in ctx.defs {
		if def.name == name {
			return i
		}
	}
	return -1
}

@(private, require_results)
hash_context_init :: #force_inline proc(
	ctx: ^Hash_Context,
	defs: []Struct_Def,
	allocator: runtime.Allocator,
) -> Error {
	ctx.allocator = allocator
	ctx.cache_owned = false
	if len(defs) <= SMALL_SCHEMA_DEFS {
		ctx.schema.defs = defs
		ctx.schema.allocator = allocator
		ctx.schema.index_mapped = false
		ctx.schema.seen_owned = false
		for i in 0 ..< len(defs) {
			ctx.schema.seen_small[i] = false
			ctx.cache_small[i].computed = false
		}
		ctx.schema.seen_flags = ctx.schema.seen_small[:len(defs)]
		ctx.cache = ctx.cache_small[:len(defs)]
		return .None
	}
	ctx.cache = nil
	if serr := schema_context_init(&ctx.schema, defs, allocator); serr != .None {
		return serr
	}
	cache, cerr := make([]Type_Hash_Entry, len(defs), allocator)
	if cerr != nil {
		schema_context_destroy(&ctx.schema)
		return .Alloc_Failed
	}
	ctx.cache = cache
	ctx.cache_owned = true
	return .None
}

@(private)
hash_context_destroy :: #force_inline proc(ctx: ^Hash_Context) {
	if ctx.cache_owned {
		delete(ctx.cache, ctx.allocator)
	}
	schema_context_destroy(&ctx.schema)
}

@(private, require_results)
type_hash_cached :: #force_inline proc(
	ctx: ^Hash_Context,
	def_idx: int,
	allocator: runtime.Allocator,
) -> (types.Hash, Error) {
	entry := &ctx.cache[def_idx]
	if entry.computed {
		return entry.hash, .None
	}
	name := ctx.schema.defs[def_idx].name
	h, err := type_hash_with_schema(&ctx.schema, name, def_idx, allocator)
	if err != .None {
		return {}, err
	}
	entry.hash = h
	entry.computed = true
	return h, .None
}

@(private)
clear_schema_seen :: #force_inline proc(
	ctx: ^Schema_Context,
	primary_idx: int,
	visited: ^[dynamic]string,
) {
	if !ctx.index_mapped {
		for i in 0 ..< len(ctx.seen_flags) {
			ctx.seen_flags[i] = false
		}
		return
	}
	ctx.seen_flags[primary_idx] = false
	// visited[0] is the primary type; only appended deps can mark others.
	for name in visited^[1:] {
		idx := schema_find_index(ctx, name)
		if idx >= 0 {
			ctx.seen_flags[idx] = false
		}
	}
}

@(private, require_results)
collect_deps_indexed :: proc(
	ctx: ^Schema_Context,
	visited: ^[dynamic]string,
	def_idx: int,
	depth: int,
) -> Error {
	if depth > MAX_DEPTH {
		return .Max_Depth_Exceeded
	}
	for field in ctx.defs[def_idx].fields {
		// Exact scalar spellings cannot be struct references or arrays.
		switch field.type {
		case "address", "bool", "string", "bytes", "bytes32",
		     "uint", "uint8", "uint256", "int", "int8", "int256":
			continue
		}
		base, _, serr := split_type(field.type)
		if serr != .None {
			return serr
		}
		info, cerr := classify_base(base)
		if cerr != .None {
			return cerr
		}
		if info.kind != .Struct {
			continue
		}
		idx := schema_find_index(ctx, base)
		if idx < 0 {
			return .Unknown_Type
		}
		if ctx.seen_flags[idx] {
			continue
		}
		_, aerr := append(visited, ctx.defs[idx].name)
		if aerr != nil {
			return .Alloc_Failed
		}
		ctx.seen_flags[idx] = true
		if rerr := collect_deps_indexed(ctx, visited, idx, depth + 1); rerr != .None {
			return rerr
		}
	}
	return .None
}

// collect_deps appends every struct type transitively referenced by
// defs[def_idx] (base types of all fields, arrays stripped) to
// visited, recursing into newly found types. visited is pre-seeded
// with the primary type, so recursive references terminate instead
// of looping. Chain depth beyond MAX_DEPTH is .Max_Depth_Exceeded.
@(require_results)
collect_deps :: proc(
	defs: []Struct_Def,
	def_idx: int,
	visited: ^[dynamic]string,
	depth: int,
	allocator := context.allocator,
) -> Error {
	if def_idx < 0 || def_idx >= len(defs) {
		return .Unknown_Type
	}
	ctx: Schema_Context = ---
	if serr := schema_context_init(&ctx, defs, allocator); serr != .None {
		return serr
	}
	defer schema_context_destroy(&ctx)
	for name in visited^ {
		idx := schema_find_index(&ctx, name)
		if idx >= 0 {
			ctx.seen_flags[idx] = true
		}
	}
	return collect_deps_indexed(&ctx, visited, def_idx, depth)
}
