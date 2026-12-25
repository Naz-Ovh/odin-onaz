package evm_rpc

import "base:runtime"
import "core:strings"
import njson "onaz:encoding/njson"
import types "onaz:chain/evm/types"

// RPC_MAX_JSON_BYTES bounds one untrusted result before decoding. It matches
// the transport response ceiling so valid large blocks and log batches decode.
RPC_MAX_JSON_BYTES :: DEFAULT_MAX_RESPONSE_BYTES

// RPC_MAX_JSON_DEPTH bounds JSON container nesting while decoding.
RPC_MAX_JSON_DEPTH :: 64

// validate_json_syntax scans the whole text zero-allocation, rejecting
// malformed JSON, trailing data and nesting above max_depth.
@(private, require_results)
validate_json_syntax :: proc(raw: string, max_depth: u32) -> Error {
	c := njson.cursor_init_string(raw, max_depth)
	if err := njson.cursor_skip(&c); err.code != .None {
		return Decode_Error.Invalid_Json
	}
	if err := njson.cursor_finish_trailing(&c); err.code != .None {
		return Decode_Error.Invalid_Json
	}
	return nil
}

// validate_result_json enforces the shared result syntax and depth bounds.
@(private, require_results)
validate_result_json :: proc(raw: string) -> Error {
	return validate_json_syntax(raw, u32(RPC_MAX_JSON_DEPTH))
}

// decode_syntax_error maps a cursor failure to the public decode error.
@(private, require_results)
decode_syntax_error :: proc(err: njson.Error) -> Decode_Error {
	if err.code == .No_Mem {
		return .Allocation_Failed
	}
	return .Invalid_Json
}

// Decode_Parser carries the cursor, allocator and reusable escape scratch for
// one result decode. The scratch allocates only when a key or string escapes.
@(private)
Decode_Parser :: struct {
	cursor:    njson.Cursor,
	allocator: runtime.Allocator,
	scratch:   [dynamic]u8,
}

@(private)
decode_parser_init :: proc(
	p: ^Decode_Parser,
	raw: string,
	allocator: runtime.Allocator,
	max_depth: u32,
) {
	p.cursor = njson.cursor_init_string(raw, max_depth)
	p.allocator = allocator
	p.scratch.allocator = allocator
}

// decode_peek checks the value kind from the cursor byte when the cursor is
// already on a JSON token, falling back to cursor_peek_kind for whitespace,
// EOF and invalid bytes.
@(private, require_results)
decode_peek :: #force_inline proc(p: ^Decode_Parser) -> (njson.Kind, Error) {
	c := p.cursor
	if c.pos < len(c.src) {
		switch c.src[c.pos] {
		case '"':
			return .String, nil
		case 'n':
			return .Null, nil
		case 't', 'f':
			return .Bool, nil
		case '[':
			return .Array, nil
		case '{':
			return .Object, nil
		case '-', '0' ..= '9':
			return .Float, nil
		}
	}
	kind, err := njson.cursor_peek_kind(&p.cursor)
	if err.code != .None {
		return kind, decode_syntax_error(err)
	}
	return kind, nil
}

@(private, require_results)
decode_read_string_token :: #force_inline proc(p: ^Decode_Parser) -> (string, Error) {
	s, _, serr := njson.cursor_read_string(&p.cursor, &p.scratch)
	if serr.code != .None {
		return "", decode_syntax_error(serr)
	}
	return s, nil
}

@(private, require_results)
decode_read_string :: proc(p: ^Decode_Parser) -> (string, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return "", kerr
	}
	if kind != .String {
		return "", Decode_Error.Wrong_Type
	}
	return decode_read_string_token(p)
}

@(private, require_results)
decode_take_null :: proc(p: ^Decode_Parser) -> Error {
	if err := njson.cursor_read_null(&p.cursor); err.code != .None {
		return decode_syntax_error(err)
	}
	return nil
}

// Decode_Number mirrors the cursor number payload without naming njson's
// package-private parsed number type.
@(private)
Decode_Number :: struct {
	kind:  njson.Kind,
	i_val: i64,
	u_val: u64,
	f_val: f64,
}

@(private, require_results)
decode_read_number_raw :: proc(p: ^Decode_Parser) -> (Decode_Number, Error) {
	pv, err := njson.cursor_read_number(&p.cursor)
	if err.code != .None {
		return {}, decode_syntax_error(err)
	}
	return Decode_Number{
		kind  = pv.kind,
		i_val = pv.i_val,
		u_val = pv.u_val,
		f_val = pv.f_val,
	}, nil
}

@(private, require_results)
decode_read_u64_kind :: #force_inline proc(p: ^Decode_Parser, kind: njson.Kind) -> (u64, Error) {
	switch kind {
	case .String:
		s, serr := decode_read_string_token(p)
		if serr != nil {
			return 0, serr
		}
		if len(s) <= 18 {
			v, herr := types.u256_from_quantity_hex(s)
			if herr == .Overflow {
				return 0, Decode_Error.Overflow
			}
			if herr != .None {
				return 0, Decode_Error.Invalid_Quantity
			}
			out, terr := types.u256_to_u64(v)
			if terr != .None {
				return 0, Decode_Error.Overflow
			}
			return out, nil
		}
		return parse_quantity_u64(s)
	case .Float:
		pn, nerr := decode_read_number_raw(p)
		if nerr != nil {
			return 0, nerr
		}
		switch pn.kind {
		case .Int:
			if pn.i_val < 0 {
				return 0, Decode_Error.Invalid_Quantity
			}
			return u64(pn.i_val), nil
		case .Uint:
			return pn.u_val, nil
		case .Float:
			return 0, Decode_Error.Wrong_Type
		case .Null, .Bool, .String, .Array, .Object:
			return 0, Decode_Error.Wrong_Type
		}
		return 0, Decode_Error.Wrong_Type
	case .Null, .Bool, .Int, .Uint, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_read_u64 :: proc(p: ^Decode_Parser) -> (u64, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return 0, kerr
	}
	return decode_read_u64_kind(p, kind)
}

@(private, require_results)
decode_read_u256_kind :: #force_inline proc(p: ^Decode_Parser, kind: njson.Kind) -> (types.U256, Error) {
	switch kind {
	case .String:
		s, serr := decode_read_string_token(p)
		if serr != nil {
			return {}, serr
		}
		if len(s) <= 66 {
			v, herr := types.u256_from_quantity_hex(s)
			if herr == .Overflow {
				return {}, Decode_Error.Overflow
			}
			if herr != .None {
				return {}, Decode_Error.Invalid_Quantity
			}
			return v, nil
		}
		return parse_quantity_u256(s)
	case .Float:
		pn, nerr := decode_read_number_raw(p)
		if nerr != nil {
			return {}, nerr
		}
		switch pn.kind {
		case .Int:
			if pn.i_val < 0 {
				return {}, Decode_Error.Invalid_Quantity
			}
			return types.u256_from_u64(u64(pn.i_val)), nil
		case .Uint:
			return types.u256_from_u64(pn.u_val), nil
		case .Float:
			return {}, Decode_Error.Wrong_Type
		case .Null, .Bool, .String, .Array, .Object:
			return {}, Decode_Error.Wrong_Type
		}
		return {}, Decode_Error.Wrong_Type
	case .Null, .Bool, .Int, .Uint, .Array, .Object:
		return {}, Decode_Error.Wrong_Type
	}
	return {}, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_read_u256 :: proc(p: ^Decode_Parser) -> (types.U256, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return {}, kerr
	}
	return decode_read_u256_kind(p, kind)
}

@(private, require_results)
decode_read_f64 :: proc(p: ^Decode_Parser) -> (f64, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return 0, kerr
	}
	if kind != .Float {
		return 0, Decode_Error.Wrong_Type
	}
	pn, err := decode_read_number_raw(p)
	if err != nil {
		return 0, err
	}
	switch pn.kind {
	case .Int:
		return f64(pn.i_val), nil
	case .Uint:
		return f64(pn.u_val), nil
	case .Float:
		return pn.f_val, nil
	case .Null, .Bool, .String, .Array, .Object:
		return 0, Decode_Error.Wrong_Type
	}
	return 0, Decode_Error.Wrong_Type
}

@(private, require_results)
decode_parse_hash :: #force_inline proc(s: string) -> (types.Hash, Error) {
	if len(s) != 66 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Hash
	}
	h: types.Hash
	if _, herr := types.hex_decode_buf(s[2:], h[:]); herr != .None {
		return {}, Decode_Error.Invalid_Hash
	}
	return h, nil
}

@(private, require_results)
decode_parse_address :: #force_inline proc(s: string) -> (types.Address, Error) {
	if len(s) != 42 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return {}, Decode_Error.Invalid_Address
	}
	a: types.Address
	if _, herr := types.hex_decode_buf(s[2:], a[:]); herr != .None {
		return {}, Decode_Error.Invalid_Address
	}
	return a, nil
}

@(private, require_results)
decode_parse_bytes :: proc(s: string, allocator: runtime.Allocator) -> ([]u8, Error) {
	if len(s) < 2 || s[0] != '0' || (s[1] != 'x' && s[1] != 'X') {
		return nil, Decode_Error.Invalid_Hex
	}
	hexpart := s[2:]
	if len(hexpart) % 2 != 0 {
		return nil, Decode_Error.Invalid_Hex
	}
	if len(hexpart) == 0 {
		return nil, nil
	}
	out, aerr := make([]u8, len(hexpart) / 2, allocator)
	if aerr != nil {
		return nil, Decode_Error.Allocation_Failed
	}
	if _, herr := types.hex_decode_buf(hexpart, out); herr != .None {
		delete(out, allocator)
		return nil, Decode_Error.Invalid_Hex
	}
	return out, nil
}

@(private, require_results)
decode_read_hash_kind :: #force_inline proc(p: ^Decode_Parser, kind: njson.Kind) -> (types.Hash, Error) {
	if kind != .String {
		return {}, Decode_Error.Wrong_Type
	}
	s, serr := decode_read_string_token(p)
	if serr != nil {
		return {}, serr
	}
	return decode_parse_hash(s)
}

@(private, require_results)
decode_read_hash :: proc(p: ^Decode_Parser) -> (types.Hash, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return {}, kerr
	}
	return decode_read_hash_kind(p, kind)
}

@(private, require_results)
decode_read_address_kind :: #force_inline proc(p: ^Decode_Parser, kind: njson.Kind) -> (types.Address, Error) {
	if kind != .String {
		return {}, Decode_Error.Wrong_Type
	}
	s, serr := decode_read_string_token(p)
	if serr != nil {
		return {}, serr
	}
	return decode_parse_address(s)
}

@(private, require_results)
decode_read_address :: proc(p: ^Decode_Parser) -> (types.Address, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return {}, kerr
	}
	return decode_read_address_kind(p, kind)
}

@(private, require_results)
decode_read_bool :: proc(p: ^Decode_Parser) -> (bool, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return false, kerr
	}
	if kind != .Bool {
		return false, Decode_Error.Wrong_Type
	}
	v, err := njson.cursor_read_bool(&p.cursor)
	if err.code != .None {
		return false, decode_syntax_error(err)
	}
	return v, nil
}

@(private, require_results)
decode_read_bytes_kind :: #force_inline proc(p: ^Decode_Parser, kind: njson.Kind) -> ([]u8, Error) {
	if kind != .String {
		return nil, Decode_Error.Wrong_Type
	}
	s, serr := decode_read_string_token(p)
	if serr != nil {
		return nil, serr
	}
	return decode_parse_bytes(s, p.allocator)
}

@(private, require_results)
decode_read_bytes :: proc(p: ^Decode_Parser) -> ([]u8, Error) {
	kind, kerr := decode_peek(p)
	if kerr != nil {
		return nil, kerr
	}
	return decode_read_bytes_kind(p, kind)
}

// decode_object_fields runs the single shared field loop: unknown keys are
// skipped, known duplicates rejected, and missing required fields reported.
@(private, require_results)
decode_object_fields :: proc(
	p: ^Decode_Parser,
	out: rawptr,
	specs: []Decode_Field,
) -> Error {
	if err := njson.cursor_enter_object(&p.cursor); err.code != .None {
		return Decode_Error.Wrong_Type if err.code == .Syntax else decode_syntax_error(err)
	}
	seen: u64
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&p.cursor, &first, &p.scratch)
		if ferr.code != .None {
			return decode_syntax_error(ferr)
		}
		if !has_more {
			break
		}
		index := -1
		if len(key) > 0 {
			first := key[0]
			for spec, i in specs {
				if len(spec.key) != len(key) || spec.key[0] != first {
					continue
				}
				if spec.key == key {
					index = i
					break
				}
			}
		}
		if index < 0 {
			if serr := njson.cursor_skip(&p.cursor); serr.code != .None {
				return decode_syntax_error(serr)
			}
			continue
		}
		bit := u64(1) << uint(index)
		if seen & bit != 0 {
			return Decode_Error.Invalid_Json
		}
		seen |= bit
		spec := specs[index]
		// offset comes from offset_of on the concrete struct named by specs;
		// out is a live pointer to that struct and the offset stays in-bounds.
		dst := rawptr(uintptr(out) + uintptr(spec.offset))
		switch spec.kind {
		case .Opt_Address, .Opt_Hash, .Opt_U64, .Opt_U256, .Opt_Bytes:
			if err := decode_field_optional(p, dst, spec.kind); err != nil {
				return err
			}
		case .Topics, .Logs, .Block_Transactions, .Receipt, .Raw_Object:
			if err := decode_field_nested(p, out, dst, spec.kind); err != nil {
				return err
			}
		case .Address, .Hash, .U64, .U256, .Bool, .Bytes, .F64:
			if err := decode_field_scalar(p, dst, spec.kind); err != nil {
				return err
			}
		}
	}
	for spec, i in specs {
		if spec.required && (seen & (u64(1) << uint(i))) == 0 {
			return Decode_Error.Missing_Field
		}
	}
	return nil
}

// decode_json_result_string decodes one JSON string result. Unescaped strings
// borrow raw; escaped strings return an owned value freed with allocator.
@(require_results)
decode_json_result_string :: proc(
	raw: string,
	allocator := context.allocator,
) -> (value: string, owned: bool, err: Decode_Error) {
	if len(raw) == 0 {
		return "", false, .Invalid_Json
	}
	text := raw
	if raw[0] != '"' {
		text = strings.trim_left(raw, " \t\r\n")
		if len(text) == 0 || text[0] != '"' {
			if validate_json_syntax(raw, njson.DEFAULT_MAX_DEPTH) != nil {
				return "", false, .Invalid_Json
			}
			return "", false, .Wrong_Type
		}
	}
	c := njson.cursor_init_string(text)
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	s, escaped, serr := njson.cursor_read_string(&c, &scratch)
	if serr.code != .None {
		return "", false, decode_syntax_error(serr)
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return "", false, .Invalid_Json
	}
	if !escaped {
		return s, false, nil
	}
	cloned, aerr := strings.clone(s, allocator)
	if aerr != nil {
		return "", false, .Allocation_Failed
	}
	return cloned, true, nil
}
