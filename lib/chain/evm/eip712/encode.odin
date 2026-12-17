package eip712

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
		return hash_struct_internal(defs, base, sv, allocator, depth, chain_buf, chain_len)
	}
	return {}, .Invalid_Type
}

// encode_value encodes value under the full type string type_str to
// its 32-byte EIP-712 word, peeling one array suffix at a time.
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
			enc, eerr := encode_value(defs, elem_type, arr.items[i], allocator, depth + 1, chain_buf, 0)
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
	return encode_base_value(defs, info, type_str, value, allocator, depth, chain_buf, chain_len)
}

// hash_struct_internal is hash_struct with explicit nesting depth
// and direct-chain cycle tracking. chain_buf[0..<chain_len] holds
// the struct types on the current direct (non-array) path; array
// element encoding restarts the chain at length 0.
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
	if depth > MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	if chain_buf == nil {
		local_buf: [MAX_DEPTH]string
		return hash_struct_internal(defs, primary_type, data, allocator, depth, &local_buf, 0)
	}
	for i in 0 ..< chain_len {
		if chain_buf[i] == primary_type {
			return {}, .Cyclic_Type
		}
	}
	if chain_len >= MAX_DEPTH {
		return {}, .Max_Depth_Exceeded
	}
	def_idx := find_struct_index(defs, primary_type)
	if def_idx < 0 {
		return {}, .Unknown_Type
	}
	th, terr := type_hash(defs, primary_type, allocator)
	if terr != .None {
		return {}, terr
	}
	chain_buf[chain_len] = primary_type
	n_fields := len(defs[def_idx].fields)
	concat, aerr := make([]u8, 32 * (1 + n_fields), allocator)
	if aerr != nil {
		return {}, .Alloc_Failed
	}
	copy(concat[:32], th[:])
	for fi in 0 ..< n_fields {
		field := defs[def_idx].fields[fi]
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
		enc, eerr := encode_value(defs, field.type, data.fields[found].value, allocator, depth + 1, chain_buf, chain_len + 1)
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
	return hash_struct_internal(defs, primary_type, data, allocator, 0, &chain_buf, 0)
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
	if find_struct_index(td.types, "EIP712Domain") < 0 {
		return {}, .Unknown_Type
	}
	dh, herr := hash_struct(td.types, "EIP712Domain", td.domain, allocator)
	if herr != .None {
		return {}, herr
	}
	prefix := [2]u8{0x19, 0x01}
	if td.primary_type == "EIP712Domain" {
		return types.keccak256_multi(prefix[:], dh[:]), .None
	}
	mh, merr := hash_struct(td.types, td.primary_type, td.message, allocator)
	if merr != .None {
		return {}, merr
	}
	return types.keccak256_multi(prefix[:], dh[:], mh[:]), .None
}