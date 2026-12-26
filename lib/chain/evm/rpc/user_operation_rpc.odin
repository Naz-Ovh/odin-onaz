package evm_rpc

import "base:runtime"
import njson "onaz:encoding/njson"
import "core:strings"
import types "onaz:chain/evm/types"

// Request methods and bounded result limits for ERC-7769 lookup helpers.
USER_OPERATION_RECEIPT_METHOD :: "eth_getUserOperationReceipt"
USER_OPERATION_BY_HASH_METHOD :: "eth_getUserOperationByHash"
ETH_GET_USER_OPERATION_RECEIPT_METHOD :: USER_OPERATION_RECEIPT_METHOD
ETH_GET_USER_OPERATION_BY_HASH_METHOD :: USER_OPERATION_BY_HASH_METHOD

USER_OPERATION_BY_HASH_MAX_JSON_BYTES :: 64 * 1024
USER_OPERATION_BY_HASH_MAX_JSON_DEPTH :: 32

@(private)
UOBH_MAX_FIELDS :: 64

@(private, rodata)
UOBH_FIELDS := [?]Decode_Field{
	{key = "userOperation", offset = u16(offset_of(User_Operation_By_Hash, user_operation)), kind = .Raw_Object, required = true},
	{key = "entryPoint", offset = u16(offset_of(User_Operation_By_Hash, entry_point)), kind = .Address, required = true},
	{key = "blockNumber", offset = u16(offset_of(User_Operation_By_Hash, block_number)), kind = .Opt_U64},
	{key = "blockHash", offset = u16(offset_of(User_Operation_By_Hash, block_hash)), kind = .Opt_Hash},
	{key = "transactionHash", offset = u16(offset_of(User_Operation_By_Hash, transaction_hash)), kind = .Opt_Hash},
}
#assert(len(UOBH_FIELDS) <= 64)

@(private)
USER_OPERATION_HASH_PARAMS_LEN :: 70

@(private)
USER_OPERATION_REQUEST_CAP :: 256

// User_Operation_By_Hash is one decoded ERC-7769 eth_getUserOperationByHash
// result. user_operation is the owned JSON text of the required userOperation
// object; entry_point and optional block/transaction locators are decoded
// values. Release user_operation with user_operation_by_hash_destroy. A nil
// result means the node reported null (unknown or pending operation).
User_Operation_By_Hash :: struct {
	user_operation:   string,
	entry_point:      types.Address,
	block_number:     Maybe(u64),
	block_hash:       Maybe(types.Hash),
	transaction_hash: Maybe(types.Hash),
}

// user_operation_by_hash_destroy releases the owned userOperation JSON text
// with allocator and zeroes the value. Safe on nil, zero and repeat calls.
user_operation_by_hash_destroy :: proc(
	r: ^User_Operation_By_Hash,
	allocator := context.allocator,
) {
	if r == nil {
		return
	}
	if len(r.user_operation) > 0 {
		delete(r.user_operation, allocator)
	}
	r^ = {}
}

@(private, require_results)
user_operation_hash_params_encode :: proc(h: types.Hash, dst: []u8) -> (string, Error) {
	if len(dst) < USER_OPERATION_HASH_PARAMS_LEN {
		return "", Decode_Error.Overflow
	}
	dst[0] = '['
	dst[1] = '"'
	dst[2] = '0'
	dst[3] = 'x'
	hash_value := h
	if _, herr := types.hex_encode_buf(
		hash_value[:], dst[4:4 + 64],
	); herr != .None {
		return "", Decode_Error.Invalid_Hash
	}
	dst[68] = '"'
	dst[69] = ']'
	return string(dst[:USER_OPERATION_HASH_PARAMS_LEN]), nil
}

// user_operation_hash_params_json encodes the single-hash JSON-RPC params
// array ["0x<64 hex>"]. The returned string is owned by the caller and is
// released with delete(params, allocator).
@(require_results)
user_operation_hash_params_json :: proc(
	h: types.Hash,
	allocator := context.allocator,
) -> (string, Error) {
	out, aerr := make([]u8, USER_OPERATION_HASH_PARAMS_LEN, allocator)
	if aerr != nil {
		return "", Decode_Error.Allocation_Failed
	}
	s, serr := user_operation_hash_params_encode(h, out)
	if serr != nil {
		delete(out, allocator)
		return "", serr
	}
	return s, nil
}

// get_user_operation_receipt_params_json encodes eth_getUserOperationReceipt
// params for one operation hash.
@(require_results)
get_user_operation_receipt_params_json :: proc(
	h: types.Hash,
	allocator := context.allocator,
) -> (string, Error) {
	return user_operation_hash_params_json(h, allocator)
}

// get_user_operation_by_hash_params_json encodes eth_getUserOperationByHash
// params for one operation hash.
@(require_results)
get_user_operation_by_hash_params_json :: proc(
	h: types.Hash,
	allocator := context.allocator,
) -> (string, Error) {
	return user_operation_hash_params_json(h, allocator)
}

@(private, require_results)
user_operation_hash_request :: proc(
	id: u64,
	method: string,
	h: types.Hash,
	dst: []u8,
) -> (string, Error) {
	if len(dst) < USER_OPERATION_REQUEST_CAP {
		return "", Decode_Error.Overflow
	}
	b := strings.builder_from_bytes(dst)
	request_begin(&b, id, method)
	param_hash(&b, h)
	request_end(&b)
	if len(b.buf) == 0 || len(b.buf) >= len(dst) {
		return "", Decode_Error.Overflow
	}
	return string(b.buf[:len(b.buf)]), nil
}

// uobh_scan_object validates every nested object for duplicate decoded keys.
// Each object is capped at UOBH_MAX_FIELDS; key storage is allocator-owned and
// released on every return. Total input size and cursor depth are bounded by
// the caller's cursor and byte checks.
@(private, require_results)
uobh_scan_object :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> Decode_Error {
	if err := njson.cursor_enter_object(c); err.code != .None {
		return decode_syntax_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	key_bytes := [dynamic]u8{}
	key_bytes.allocator = allocator
	defer delete(key_bytes)
	offsets: [UOBH_MAX_FIELDS]int
	lengths: [UOBH_MAX_FIELDS]int
	key_count := 0
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None {
			return decode_syntax_error(ferr)
		}
		if !has_more {
			break
		}
		if key_count >= UOBH_MAX_FIELDS {
			return Decode_Error.Invalid_Json
		}
		for i in 0 ..< key_count {
			prev := string(key_bytes[offsets[i]:offsets[i] + lengths[i]])
			if prev == key {
				return Decode_Error.Invalid_Json
			}
		}
		offset := len(key_bytes)
		if _, aerr := append(&key_bytes, ..transmute([]u8)key); aerr != nil {
			return Decode_Error.Allocation_Failed
		}
		offsets[key_count] = offset
		lengths[key_count] = len(key)
		key_count += 1
		if err := uobh_scan_value(c, allocator); err != .None {
			return err
		}
	}
	return nil
}

@(private, require_results)
uobh_scan_value :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> Decode_Error {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return decode_syntax_error(kerr)
	}
	switch kind {
	case .Object:
		return uobh_scan_object(c, allocator)
	case .Array:
		if err := njson.cursor_enter_array(c); err.code != .None {
			return decode_syntax_error(err)
		}
		first := true
		for {
			has_more, eerr := njson.cursor_next_elem(c, &first)
			if eerr.code != .None {
				return decode_syntax_error(eerr)
			}
			if !has_more {
				break
			}
			if err := uobh_scan_value(c, allocator); err != .None {
				return err
			}
		}
		return nil
	case .Null, .Bool, .Int, .Uint, .Float, .String:
		if err := njson.cursor_skip(c); err.code != .None {
			return decode_syntax_error(err)
		}
		return nil
	}
	return Decode_Error.Invalid_Json
}

// user_operation_by_hash_matches checks the optional expected entry point.
@(private, require_results)
user_operation_by_hash_matches :: proc(
	r: ^User_Operation_By_Hash,
	expected_entry_point: Maybe(types.Address),
) -> bool {
	if expected, has_expected := expected_entry_point.?; has_expected &&
		r.entry_point != expected {
		return false
	}
	return true
}

// decode_result_user_operation_by_hash decodes one raw JSON result value.
// null means unknown/pending and returns nil with no error. Non-null input is
// bounded to 64 KiB and depth 32, rejects duplicate decoded keys at every
// object level, requires userOperation and entryPoint, and optionally decodes
// blockNumber, blockHash and transactionHash. UserOperation object text is
// preserved as an owned copy; release with user_operation_by_hash_destroy.
@(require_results)
decode_result_user_operation_by_hash :: proc(
	raw: string,
	expected_entry_point: Maybe(types.Address) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_By_Hash), Error) {
	if len(raw) > USER_OPERATION_BY_HASH_MAX_JSON_BYTES {
		return nil, Decode_Error.Overflow
	}
	scan := njson.cursor_init_string(
		raw,
		u32(USER_OPERATION_BY_HASH_MAX_JSON_DEPTH),
	)
	kind, kerr := njson.cursor_peek_kind(&scan)
	if kerr.code != .None {
		return nil, decode_syntax_error(kerr)
	}
	if err := uobh_scan_value(&scan, allocator); err != .None {
		return nil, err
	}
	if err := njson.cursor_finish_trailing(&scan); err.code != .None {
		return nil, Decode_Error.Invalid_Json
	}
	p: Decode_Parser
	decode_parser_init(&p, raw, allocator, u32(USER_OPERATION_BY_HASH_MAX_JSON_DEPTH))
	defer delete(p.scratch)
	out, err := decode_stream_uobh_value(&p, kind)
	if err == .None {
		err = decode_result_trailing(&p)
	}
	if err != .None {
		if r, ok := out.?; ok {
			rr := r
			user_operation_by_hash_destroy(&rr, allocator)
		}
		return nil, err
	}
	if r, ok := out.?; ok && !user_operation_by_hash_matches(&r, expected_entry_point) {
		rr := r
		user_operation_by_hash_destroy(&rr, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	return out, nil
}

// get_user_operation_receipt fetches eth_getUserOperationReceipt and decodes
// the result with decode_result_user_operation_receipt, using the requested
// hash as expected_user_op_hash. null returns nil without error. Owned fields
// are released with user_operation_receipt_destroy; RPC errors with
// error_destroy.
@(require_results)
get_user_operation_receipt :: proc(
	c: ^Client,
	user_op_hash: types.Hash,
	expected_entry_point: types.Address,
	expected_sender: Maybe(types.Address) = nil,
	expected_nonce: Maybe(types.U256) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_Receipt), Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	old_next := c.next_id
	id := client_next_id(c)
	request_buf: [USER_OPERATION_REQUEST_CAP]u8
	request, berr := user_operation_hash_request(
		id, USER_OPERATION_RECEIPT_METHOD, user_op_hash, request_buf[:],
	)
	if berr != nil {
		c.next_id = old_next
		return nil, berr
	}
	res, err := client_perform_decoded(
		c, id, nil, request, allocator, nil, USER_OPERATION_RECEIPT_MAX_JSON_BYTES,
		decode_stream_user_operation_receipt, decode_destroy_uor,
	)
	if err != nil {
		return nil, err
	}
	if out, ok := res.?; ok &&
		!user_operation_receipt_matches(&out, user_op_hash, expected_entry_point, expected_sender, expected_nonce) {
		rr := out
		user_operation_receipt_destroy(&rr, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	return res, nil
}

// async_get_user_operation_receipt_begin builds an owned request for one
// operation hash. Request bytes are deleted with allocator after sending;
// complete it with async_get_user_operation_receipt_complete.
@(require_results)
async_get_user_operation_receipt_begin :: proc(
	s: ^Async_Session,
	user_op_hash: types.Hash,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	params_buf: [USER_OPERATION_HASH_PARAMS_LEN]u8
	params, perr := user_operation_hash_params_encode(user_op_hash, params_buf[:])
	if perr != nil {
		return 0, nil, perr
	}
	return async_begin(s, USER_OPERATION_RECEIPT_METHOD, params, allocator)
}

// async_get_user_operation_receipt_complete consumes one pending id, preserves
// owned RPC errors, releases the raw result, and decodes through
// decode_result_user_operation_receipt. null returns nil without error.
@(require_results)
async_get_user_operation_receipt_complete :: proc(
	s: ^Async_Session,
	id: u64,
	response: string,
	expected_user_op_hash: types.Hash,
	expected_entry_point: types.Address,
	expected_sender: Maybe(types.Address) = nil,
	expected_nonce: Maybe(types.U256) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_Receipt), Error) {
	raw, rerr := async_complete(s, id, response, allocator)
	if rerr != nil {
		return nil, rerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return decode_result_user_operation_receipt(
		raw,
		expected_user_op_hash,
		expected_entry_point,
		expected_sender,
		expected_nonce,
		allocator,
	)
}

// get_user_operation_by_hash fetches eth_getUserOperationByHash and decodes
// the result through decode_result_user_operation_by_hash. null returns nil
// without error. Release a present result with user_operation_by_hash_destroy.
@(require_results)
get_user_operation_by_hash :: proc(
	c: ^Client,
	user_op_hash: types.Hash,
	expected_entry_point: Maybe(types.Address) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_By_Hash), Error) {
	if c == nil {
		return nil, Transport_Error.Not_Configured
	}
	old_next := c.next_id
	id := client_next_id(c)
	request_buf: [USER_OPERATION_REQUEST_CAP]u8
	request, berr := user_operation_hash_request(
		id, USER_OPERATION_BY_HASH_METHOD, user_op_hash, request_buf[:],
	)
	if berr != nil {
		c.next_id = old_next
		return nil, berr
	}
	res, err := client_perform_decoded(
		c, id, nil, request, allocator, nil, USER_OPERATION_BY_HASH_MAX_JSON_BYTES,
		decode_stream_user_operation_by_hash, decode_destroy_uobh,
	)
	if err != nil {
		return nil, err
	}
	if out, ok := res.?; ok && !user_operation_by_hash_matches(&out, expected_entry_point) {
		rr := out
		user_operation_by_hash_destroy(&rr, allocator)
		return nil, Decode_Error.Wrong_Type
	}
	return res, nil
}

// async_get_user_operation_by_hash_begin builds an owned request for one
// operation hash. Request bytes are deleted with allocator after sending;
// complete it with async_get_user_operation_by_hash_complete.
@(require_results)
async_get_user_operation_by_hash_begin :: proc(
	s: ^Async_Session,
	user_op_hash: types.Hash,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	params_buf: [USER_OPERATION_HASH_PARAMS_LEN]u8
	params, perr := user_operation_hash_params_encode(user_op_hash, params_buf[:])
	if perr != nil {
		return 0, nil, perr
	}
	return async_begin(s, USER_OPERATION_BY_HASH_METHOD, params, allocator)
}

// async_get_user_operation_by_hash_complete consumes one pending id, preserves
// owned RPC errors, releases the raw result, and decodes through
// decode_result_user_operation_by_hash. null returns nil without error.
@(require_results)
async_get_user_operation_by_hash_complete :: proc(
	s: ^Async_Session,
	id: u64,
	response: string,
	expected_entry_point: Maybe(types.Address) = nil,
	allocator := context.allocator,
) -> (Maybe(User_Operation_By_Hash), Error) {
	raw, rerr := async_complete(s, id, response, allocator)
	if rerr != nil {
		return nil, rerr
	}
	defer if len(raw) > 0 {
		delete(raw, allocator)
	}
	return decode_result_user_operation_by_hash(raw, expected_entry_point, allocator)
}
