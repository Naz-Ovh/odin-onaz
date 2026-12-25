package eip712

import "base:runtime"
import "core:slice"
import "core:strings"
import types "onaz:chain/evm/types"

// Pure-Odin EIP-191 (personal_sign / validator data) and EIP-712
// typed structured data hashing, plus an eth_signTypedData_v4 JSON
// parser. No C dependencies; the only sibling import is
// onaz:chain/evm/types (U256/I256/Address/Hash, keccak256).
//
// Ownership: encode_type returns a string owned by the caller
// (release with delete(s, allocator)). parse_typed_data_json returns
// a Typed_Data whose every string and slice is allocator-owned;
// release it with typed_data_destroy. value_destroy /
// typed_data_destroy assume allocator-owned memory: never pass
// literal-backed strings or slices to them. hash_struct and friends
// borrow defs and data for the call and allocate only short-lived
// temporaries with the supplied allocator.

MAX_DEPTH :: 32
// Platform-stable array length cap: fits signed 32-bit int on both
// 64-bit native and js_wasm32 so fixed arrays behave identically.
MAX_ARRAY_LEN :: u64(max(i32))

Error :: enum {
	None,
	Unknown_Type,
	Invalid_Type,
	Type_Mismatch,
	Missing_Field,
	Out_Of_Range,
	Invalid_Hex,
	Invalid_Decimal,
	Invalid_Json,
	Cyclic_Type,
	Max_Depth_Exceeded,
	Alloc_Failed,
}

Field :: struct {
	name: string,
	type: string,
}

Struct_Def :: struct {
	name:   string,
	fields: []Field,
}

// Standard EIP-712 Domain (only set fields are included in
// EIP712Domain, in canonical order: name, version, chainId,
// verifyingContract, salt).
Domain :: struct {
	name:               Maybe(string),
	version:            Maybe(string),
	chain_id:           Maybe(types.U256),
	verifying_contract: Maybe(types.Address),
	salt:               Maybe(types.Hash),
}

Named_Value :: struct {
	name:  string,
	value: Value,
}

Val_Uint :: struct {
	value: types.U256,
}

Val_Int :: struct {
	value: types.I256,
}

Val_Address :: struct {
	value: types.Address,
}

Val_Bool :: struct {
	value: bool,
}

Val_Fixed_Bytes :: struct {
	data: [32]u8,
	len:  u8,
}

Val_Bytes :: struct {
	data: []u8,
}

Val_String :: struct {
	value: string,
}

Val_Array :: struct {
	items: []Value,
}

Val_Struct :: struct {
	fields: []Named_Value,
}

Value :: union {
	Val_Uint,
	Val_Int,
	Val_Address,
	Val_Bool,
	Val_Fixed_Bytes,
	Val_Bytes,
	Val_String,
	Val_Array,
	Val_Struct,
}

Typed_Data :: struct {
	types:        []Struct_Def,
	primary_type: string,
	domain:       Val_Struct,
	message:      Val_Struct,
}

Type_Kind :: enum {
	Uint,
	Int,
	Address,
	Bool,
	String,
	Bytes,
	Fixed_Bytes,
	Struct,
}

// Base_Info describes a non-array base type. bits holds the width for
// Uint/Int; size holds the byte length for Fixed_Bytes.
Base_Info :: struct {
	kind: Type_Kind,
	bits: int,
	size: int,
}

is_digit_b :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

is_alpha_b :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$'
}

is_alnum_b :: proc "contextless" (c: u8) -> bool {
	return is_alpha_b(c) || is_digit_b(c)
}

valid_identifier :: proc(s: string) -> bool {
	if len(s) == 0 || !is_alpha_b(s[0]) {
		return false
	}
	for i in 1 ..< len(s) {
		if !is_alnum_b(s[i]) {
			return false
		}
	}
	return true
}

// parse_digits_u64 parses a non-empty run of decimal digits,
// reporting false on non-digits or u64 overflow.
@(require_results)
parse_digits_u64 :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	v: u64
	for i in 0 ..< len(s) {
		if !is_digit_b(s[i]) {
			return 0, false
		}
		d := u64(s[i] - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

// parse_canonical_width parses a positive decimal width with no leading
// zeros, so non-canonical spellings such as uint08 and bytes01 reject.
@(require_results)
parse_canonical_width :: proc(digits: string) -> (u64, bool) {
	if len(digits) == 0 || (len(digits) > 1 && digits[0] == '0') {
		return 0, false
	}
	return parse_digits_u64(digits)
}

// classify_base validates a base type (no array suffixes). Known
// primitives return their kind; any other valid identifier is a
// struct reference (existence is checked against the defs); anything
// else is .Invalid_Type.
@(require_results)
classify_base :: proc(base: string) -> (Base_Info, Error) {
	switch base {
	case "address":
		return {kind = .Address}, .None
	case "bool":
		return {kind = .Bool}, .None
	case "string":
		return {kind = .String}, .None
	case "bytes":
		return {kind = .Bytes}, .None
	case "uint", "uint256":
		return {kind = .Uint, bits = 256}, .None
	case "int", "int256":
		return {kind = .Int, bits = 256}, .None
	case "bytes32":
		return {kind = .Fixed_Bytes, size = 32}, .None
	}
	if strings.has_prefix(base, "uint") && len(base) > 4 {
		bits64, ok := parse_canonical_width(base[4:])
		if !ok || bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return {kind = .Uint, bits = int(bits64)}, .None
	}
	if strings.has_prefix(base, "int") && len(base) > 3 {
		bits64, ok := parse_canonical_width(base[3:])
		if !ok || bits64 < 8 || bits64 > 256 || bits64 % 8 != 0 {
			return {}, .Invalid_Type
		}
		return {kind = .Int, bits = int(bits64)}, .None
	}
	if strings.has_prefix(base, "bytes") && len(base) > 5 {
		n64, ok := parse_canonical_width(base[5:])
		if !ok || n64 < 1 || n64 > 32 {
			return {}, .Invalid_Type
		}
		return {kind = .Fixed_Bytes, size = int(n64)}, .None
	}
	if valid_identifier(base) {
		return {kind = .Struct}, .None
	}
	return {}, .Invalid_Type
}

// split_type validates a full type string and returns its base type
// plus the number of trailing array suffixes. More than MAX_DEPTH
// suffixes is .Max_Depth_Exceeded.
@(require_results)
split_type :: proc(type_str: string) -> (base: string, dims: int, err: Error) {
	idx := len(type_str)
	for i in 0 ..< len(type_str) {
		if type_str[i] == '[' {
			idx = i
			break
		}
	}
	base = type_str[:idx]
	if len(base) == 0 {
		return "", 0, .Invalid_Type
	}
	pos := idx
	for pos < len(type_str) {
		if type_str[pos] != '[' {
			return "", 0, .Invalid_Type
		}
		close := -1
		for j in pos + 1 ..< len(type_str) {
			if type_str[j] == ']' {
				close = j
				break
			}
		}
		if close < 0 {
			return "", 0, .Invalid_Type
		}
		inside := type_str[pos + 1:close]
		if len(inside) > 0 {
			n64, ok := parse_digits_u64(inside)
			if !ok {
				return "", 0, .Invalid_Type
			}
			if n64 > MAX_ARRAY_LEN {
				return "", 0, .Out_Of_Range
			}
			if n64 == 0 {
				return "", 0, .Invalid_Type
			}
		}
		dims += 1
		if dims > MAX_DEPTH {
			return "", 0, .Max_Depth_Exceeded
		}
		pos = close + 1
	}
	return base, dims, .None
}

// strip_outer_array peels the outermost (rightmost) array suffix:
// "T[2][]" yields elem "T[2]" with fixed_len -1 (dynamic). Returns
// is_array=false for plain base types. Malformed suffixes are
// .Invalid_Type; the element part is validated by the caller when it
// recurses.
@(require_results)
strip_outer_array :: proc(type_str: string) -> (elem: string, fixed_len: int, is_array: bool, err: Error) {
	last := -1
	for i in 0 ..< len(type_str) {
		if type_str[i] == '[' {
			last = i
		}
	}
	if last < 0 {
		return "", -1, false, .None
	}
	if len(type_str) == 0 || type_str[len(type_str) - 1] != ']' || last == 0 {
		return "", -1, false, .Invalid_Type
	}
	inside := type_str[last + 1:len(type_str) - 1]
	fixed_len = -1
	if len(inside) > 0 {
		n64, ok := parse_digits_u64(inside)
		if !ok {
			return "", -1, false, .Invalid_Type
		}
		if n64 > MAX_ARRAY_LEN {
			return "", -1, false, .Out_Of_Range
		}
		if n64 == 0 {
			return "", -1, false, .Invalid_Type
		}
		fixed_len = int(n64)
	}
	return type_str[:last], fixed_len, true, .None
}

find_struct_index :: proc(defs: []Struct_Def, name: string) -> int {
	for i in 0 ..< len(defs) {
		if defs[i].name == name {
			return i
		}
	}
	return -1
}

contains_string :: proc(list: []string, s: string) -> bool {
	for item in list {
		if item == s {
			return true
		}
	}
	return false
}

// compare_strings orders strings by unsigned byte (ASCII) value.
compare_strings :: proc(a: string, b: string) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	if len(a) == len(b) {
		return 0
	}
	return -1 if len(a) < len(b) else 1
}

@(private)
string_less :: proc(a, b: string) -> bool {
	return compare_strings(a, b) < 0
}

// sort_strings sorts list in ascending byte order, allocation-free.
sort_strings :: proc(list: []string) {
	if len(list) < 2 {
		return
	}
	slice.sort_by(list, string_less)
}

// clone_string_alloc copies s into allocator ("" for empty input).
@(require_results)
clone_string_alloc :: proc(s: string, allocator := context.allocator) -> (string, Error) {
	if len(s) == 0 {
		return "", .None
	}
	cloned, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	return cloned, .None
}

@(require_results)
bwrite_string :: proc(b: ^strings.Builder, s: string) -> Error {
	_, aerr := strings.write_string(b, s)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

@(require_results)
bwrite_byte :: proc(b: ^strings.Builder, c: u8) -> Error {
	_, aerr := strings.write_byte(b, c)
	if aerr != nil {
		return .Alloc_Failed
	}
	return .None
}

// write_struct_encoding writes "Name(type field,type field)" with
// the exact declared type strings preserved.
@(require_results)
write_struct_encoding :: proc(b: ^strings.Builder, def: ^Struct_Def) -> Error {
	if err := bwrite_string(b, def.name); err != .None {
		return err
	}
	if err := bwrite_byte(b, '('); err != .None {
		return err
	}
	for i in 0 ..< len(def.fields) {
		if i > 0 {
			if err := bwrite_byte(b, ','); err != .None {
				return err
			}
		}
		field := def.fields[i]
		if err := bwrite_string(b, field.type); err != .None {
			return err
		}
		if err := bwrite_byte(b, ' '); err != .None {
			return err
		}
		if err := bwrite_string(b, field.name); err != .None {
			return err
		}
	}
	return bwrite_byte(b, ')')
}

// encode_type builds the EIP-712 encodeType string for primary_type:
// its own definition first, then every transitively referenced user
// struct (deduplicated) sorted alphabetically by struct name in
// ASCII byte order. Field type strings are preserved verbatim.
// Unknown referenced types are .Unknown_Type; invalid type strings
// are .Invalid_Type. The result is caller-owned: delete it with
// delete(result, allocator).
@(require_results)
encode_type :: proc(
	defs: []Struct_Def,
	primary_type: string,
	allocator := context.allocator,
) -> (string, Error) {
	p_idx := find_struct_index(defs, primary_type)
	if p_idx < 0 {
		return "", .Unknown_Type
	}
	ctx: Schema_Context = ---
	if serr := schema_context_init(&ctx, defs, allocator); serr != .None {
		return "", serr
	}
	defer schema_context_destroy(&ctx)
	return encode_type_with_schema(&ctx, primary_type, p_idx, allocator)
}

@(private, require_results)
encode_type_with_schema :: proc(
	ctx: ^Schema_Context,
	primary_type: string,
	def_idx: int,
	allocator: runtime.Allocator,
) -> (string, Error) {
	visited: [dynamic]string
	visited.allocator = allocator
	_, aerr := append(&visited, ctx.defs[def_idx].name)
	if aerr != nil {
		return "", .Alloc_Failed
	}
	ctx.seen_flags[def_idx] = true
	cerr := collect_deps_indexed(ctx, &visited, def_idx, 0)
	if cerr != .None {
		clear_schema_seen(ctx, def_idx, &visited)
		delete(visited)
		return "", cerr
	}
	sort_strings(visited[:])
	b, berr := strings.builder_make(allocator)
	if berr != nil {
		clear_schema_seen(ctx, def_idx, &visited)
		delete(visited)
		return "", .Alloc_Failed
	}
	werr := write_struct_encoding(&b, &ctx.defs[def_idx])
	if werr == .None {
		for name in visited {
			if name == primary_type {
				continue
			}
			idx := schema_find_index(ctx, name)
			if idx < 0 {
				werr = .Unknown_Type
				break
			}
			werr = write_struct_encoding(&b, &ctx.defs[idx])
			if werr != .None {
				break
			}
		}
	}
	clear_schema_seen(ctx, def_idx, &visited)
	delete(visited)
	if werr != .None {
		strings.builder_destroy(&b)
		return "", werr
	}
	return strings.to_string(b), .None
}

// type_hash returns keccak256(encode_type(defs, primary_type)).
@(require_results)
type_hash :: proc(
	defs: []Struct_Def,
	primary_type: string,
	allocator := context.allocator,
) -> (types.Hash, Error) {
	p_idx := find_struct_index(defs, primary_type)
	if p_idx < 0 {
		return {}, .Unknown_Type
	}
	ctx: Schema_Context = ---
	if serr := schema_context_init(&ctx, defs, allocator); serr != .None {
		return {}, serr
	}
	defer schema_context_destroy(&ctx)
	return type_hash_with_schema(&ctx, primary_type, p_idx, allocator)
}

@(private, require_results)
type_hash_with_schema :: proc(
	ctx: ^Schema_Context,
	primary_type: string,
	def_idx: int,
	allocator: runtime.Allocator,
) -> (types.Hash, Error) {
	enc, eerr := encode_type_with_schema(ctx, primary_type, def_idx, allocator)
	if eerr != .None {
		return {}, eerr
	}
	h := types.keccak256(transmute([]u8)enc)
	delete(enc, allocator)
	return h, .None
}

// check_uint_bits reports .Out_Of_Range when v needs more than bits
// bits (bits == 256 always passes).
@(require_results)
check_uint_bits :: proc(v: types.U256, bits: int) -> Error {
	if bits >= 256 {
		return .None
	}
	if bits <= 0 {
		return .Invalid_Type
	}
	if types.u256_bit_len(v) > bits {
		return .Out_Of_Range
	}
	return .None
}

// check_int_bits reports .Out_Of_Range when v is outside
// [-2^(bits-1), 2^(bits-1)-1] (bits == 256 always passes).
@(require_results)
check_int_bits :: proc(v: types.I256, bits: int) -> Error {
	if bits >= 256 {
		return .None
	}
	if bits <= 0 {
		return .Invalid_Type
	}
	limit := types.u256_shl(types.u256_from_u64(1), u32(bits - 1))
	mag := types.i256_abs_u256(v)
	if types.i256_is_neg(v) {
		if types.u256_cmp(mag, limit) > 0 {
			return .Out_Of_Range
		}
		return .None
	}
	max_pos := types.u256_wrapping_sub(limit, types.U256{limbs = {1, 0, 0, 0}})
	if types.u256_cmp(mag, max_pos) > 0 {
		return .Out_Of_Range
	}
	return .None
}

// destroy_struct_value releases the field slice, field names and
// nested values of s with allocator, then zeroes s. Allocator-owned
// memory only (see the package comment).
destroy_struct_value :: proc(s: ^Val_Struct, allocator := context.allocator) {
	if s == nil {
		return
	}
	for i in 0 ..< len(s.fields) {
		value_destroy(&s.fields[i].value, allocator)
		if len(s.fields[i].name) > 0 {
			delete(s.fields[i].name, allocator)
		}
		s.fields[i].name = ""
	}
	if len(s.fields) > 0 {
		delete(s.fields, allocator)
	}
	s.fields = nil
}

// destroy_struct_def releases one definition's owned strings/slice.
destroy_struct_def :: proc(d: ^Struct_Def, allocator := context.allocator) {
	if d == nil {
		return
	}
	if len(d.name) > 0 {
		delete(d.name, allocator)
	}
	d.name = ""
	for i in 0 ..< len(d.fields) {
		if len(d.fields[i].name) > 0 {
			delete(d.fields[i].name, allocator)
		}
		if len(d.fields[i].type) > 0 {
			delete(d.fields[i].type, allocator)
		}
		d.fields[i].name = ""
		d.fields[i].type = ""
	}
	if len(d.fields) > 0 {
		delete(d.fields, allocator)
	}
	d.fields = nil
}

// destroy_struct_defs releases every definition in defs plus the
// slice backing itself.
destroy_struct_defs :: proc(defs: []Struct_Def, allocator := context.allocator) {
	for i in 0 ..< len(defs) {
		d := defs[i]
		destroy_struct_def(&d, allocator)
	}
	if len(defs) > 0 {
		delete(defs, allocator)
	}
}

// value_destroy releases every allocation owned by v (bytes/string
// backings, nested item/field slices and struct field names) using
// allocator, then zeroes v. It does not free v itself. Safe on nil
// and on a zero Value. Only pass allocator-owned values (for example
// from parse_typed_data_json); literal-backed values must not be
// destroyed.
value_destroy :: proc(v: ^Value, allocator := context.allocator) {
	if v == nil {
		return
	}
	switch &val in v^ {
	case Val_Bytes:
		if len(val.data) > 0 {
			delete(val.data, allocator)
		}
		val.data = nil
	case Val_String:
		if len(val.value) > 0 {
			delete(val.value, allocator)
		}
		val.value = ""
	case Val_Array:
		for i in 0 ..< len(val.items) {
			value_destroy(&val.items[i], allocator)
		}
		if len(val.items) > 0 {
			delete(val.items, allocator)
		}
		val.items = nil
	case Val_Struct:
		destroy_struct_value(&val, allocator)
	case Val_Uint, Val_Int, Val_Address, Val_Bool, Val_Fixed_Bytes:
	}
	v^ = Val_Uint{}
}

// typed_data_destroy releases every allocation owned by td (type
// definitions, primary_type, domain and message values) and zeroes
// td. Safe on nil and on a zero Typed_Data. Only pass
// allocator-owned values (parse_typed_data_json output).
typed_data_destroy :: proc(td: ^Typed_Data, allocator := context.allocator) {
	if td == nil {
		return
	}
	destroy_struct_defs(td.types, allocator)
	td.types = nil
	if len(td.primary_type) > 0 {
		delete(td.primary_type, allocator)
	}
	td.primary_type = ""
	destroy_struct_value(&td.domain, allocator)
	destroy_struct_value(&td.message, allocator)
	td^ = Typed_Data{}
}