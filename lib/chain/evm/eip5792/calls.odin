package eip5792

import "base:runtime"
import "core:strconv"
import "core:strings"
import njson "onaz:encoding/njson"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"
// EIP-5792 v2.0.0 wallet_sendCalls codec, capability/atomicity policy and
// origin-scoped bounded batch registry. Sans-I/O, no temp allocator.

WALLET_SEND_CALLS_METHOD :: "wallet_sendCalls"
EIP5792_VERSION :: "2.0.0"
// Standard EIP-5792 / EIP-1193 error codes.
ERROR_UNAUTHORIZED :: 4100
ERROR_UNSUPPORTED_CAPABILITY :: 5700
ERROR_UNSUPPORTED_CHAIN :: 5710
ERROR_DUPLICATE_ID :: 5720
ERROR_UNKNOWN_BUNDLE_ID :: 5730
ERROR_BUNDLE_TOO_LARGE :: 5740
ERROR_ATOMIC_UPGRADE_REJECTED :: 5750
ERROR_ATOMICITY_UNSUPPORTED :: 5760
ERROR_USER_REJECTED :: 4001

SEND_CALLS_MAX_ID_BYTES :: 4096
SEND_CALLS_MAX_CALLS :: 256
SEND_CALLS_MAX_CAPABILITIES :: 64
SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES :: 64 * 1024
SEND_CALLS_MAX_REQUEST_BYTES :: 1024 * 1024
SEND_CALLS_MAX_RESULT_BYTES :: 64 * 1024
SEND_CALLS_MAX_JSON_DEPTH :: 32
// Error is the single error type of this package. Standard RPC codes are
// exposed through rpc_error_code; local validation failures map to -32602.
Error :: enum u8 {
	None, Invalid_Request, Invalid_Id, Invalid_Origin, Invalid_Address,
	Invalid_Size, Invalid_Status, Unsupported_Version, Invalid_Json,
	Duplicate_Field, Wrong_Type, Missing_Field, Invalid_Quantity,
	Invalid_Hex, Invalid_Hash, Overflow, Alloc_Failed, Unauthorized,
	Unsupported_Capability, Unsupported_Chain, Duplicate_Id,
	Unknown_Bundle_Id, Bundle_Too_Large, Atomic_Upgrade_Rejected,
	Atomicity_Unsupported, User_Rejected,
}
// rpc_error_code maps an Error to its JSON-RPC error code. 0 means no error.
@(require_results)
rpc_error_code :: proc(err: Error) -> int {
	switch err {
	case .None: return 0
	case .Unauthorized: return ERROR_UNAUTHORIZED
	case .User_Rejected: return ERROR_USER_REJECTED
	case .Unsupported_Capability: return ERROR_UNSUPPORTED_CAPABILITY
	case .Unsupported_Chain: return ERROR_UNSUPPORTED_CHAIN
	case .Duplicate_Id: return ERROR_DUPLICATE_ID
	case .Unknown_Bundle_Id: return ERROR_UNKNOWN_BUNDLE_ID
	case .Bundle_Too_Large: return ERROR_BUNDLE_TOO_LARGE
	case .Atomic_Upgrade_Rejected: return ERROR_ATOMIC_UPGRADE_REJECTED
	case .Atomicity_Unsupported: return ERROR_ATOMICITY_UNSUPPORTED
	case .Alloc_Failed: return -32603
	case .Invalid_Request, .Invalid_Id, .Invalid_Origin, .Invalid_Address,
		.Invalid_Size, .Invalid_Status, .Unsupported_Version, .Invalid_Json,
		.Duplicate_Field, .Wrong_Type, .Missing_Field, .Invalid_Quantity,
		.Invalid_Hex, .Invalid_Hash, .Overflow:
		return -32602
	}
	return -32602
}
// Atomic_Capability mirrors wallet_getCapabilities atomic status values.
// Absent never implies atomic or batching support.
Atomic_Capability :: enum u8 { Absent, Supported, Ready, Unsupported }
// Capability_Request names an EIP-5792 capability on a request with optional
// bounded raw JSON object metadata merged into its encoded value.
Capability_Request :: struct {
	name:         string,
	optional:     bool,
	payload_json: Maybe(string),
}
// Capability aliases Capability_Request for existing callers.
Capability :: Capability_Request
// Call is one wallet_sendCalls call entry; slices are borrowed for encoding.
Call :: struct {
	to:           Maybe(types.Address),
	data:         Maybe([]u8),
	value:        Maybe(types.U256),
	capabilities: []Capability,
}
// Send_Calls_Params is the structured wallet_sendCalls request object.
Send_Calls_Params :: struct {
	id:              Maybe(string),
	from:            Maybe(types.Address),
	chain_id:        u64,
	atomic_required: bool,
	calls:           []Call,
	capabilities:    []Capability,
}
// Send_Calls_Result is one decoded wallet_sendCalls result. id and optional
// raw capabilities object are owned; release with send_calls_result_destroy.
Send_Calls_Result :: struct {
	id:           string,
	capabilities: Maybe([]u8),
}
// Wallet_Policy is the capability view used by validate_send_calls_policy.
Wallet_Policy :: struct {
	chain_supported:         bool,
	atomic:                  Atomic_Capability,
	supported_capabilities:  []string,
	atomic_upgrade_approved: bool,
}
@(private, require_results)
calls_map_rpc_error :: proc(err: rpc.Error) -> Error {
	if err == nil { return .None }
	de, ok := err.(rpc.Decode_Error)
	if !ok { return .Invalid_Json }
	switch de {
	case .Invalid_Quantity: return .Invalid_Quantity
	case .Invalid_Hex: return .Invalid_Hex
	case .Invalid_Address: return .Invalid_Address
	case .Invalid_Hash: return .Invalid_Hash
	case .Overflow: return .Overflow
	case .Allocation_Failed: return .Alloc_Failed
	case .None: return .None
	case .Invalid_Json, .Invalid_Envelope, .Missing_Result, .Missing_Error,
		.Invalid_Id, .Missing_Field, .Wrong_Type:
		return .Invalid_Json
	}
	return .Invalid_Json
}
@(private, require_results)
calls_njson_error :: proc(err: njson.Error) -> Error {
	if err.code == .No_Mem { return .Alloc_Failed }
	return .Invalid_Json
}
@(private, require_results)
calls_scan_object :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> Error {
	if err := njson.cursor_enter_object(c); err.code != .None { return calls_njson_error(err) }
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	key_bytes := [dynamic]u8{}
	key_bytes.allocator = allocator
	defer delete(key_bytes)
	offsets: [SEND_CALLS_MAX_CAPABILITIES]int
	lengths: [SEND_CALLS_MAX_CAPABILITIES]int
	key_count := 0
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(c, &first, &scratch)
		if ferr.code != .None { return calls_njson_error(ferr) }
		if !has_more { break }
		if key_count >= len(offsets) { return .Invalid_Json }
		for i in 0 ..< key_count {
			prev := string(key_bytes[offsets[i]:offsets[i] + lengths[i]])
			if prev == key { return .Duplicate_Field }
		}
		offset := len(key_bytes)
		if _, aerr := append(&key_bytes, ..transmute([]u8)key); aerr != nil { return .Alloc_Failed }
		offsets[key_count] = offset
		lengths[key_count] = len(key)
		key_count += 1
		if err := calls_scan_value(c, allocator); err != .None { return err }
	}
	return .None
}
@(private, require_results)
calls_scan_value :: proc(c: ^njson.Cursor, allocator: runtime.Allocator) -> Error {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None { return calls_njson_error(kerr) }
	switch kind {
	case .Object:
		return calls_scan_object(c, allocator)
	case .Array:
		if err := njson.cursor_enter_array(c); err.code != .None { return calls_njson_error(err) }
		first := true
		for {
			has_more, eerr := njson.cursor_next_elem(c, &first)
			if eerr.code != .None { return calls_njson_error(eerr) }
			if !has_more { break }
			if err := calls_scan_value(c, allocator); err != .None { return err }
		}
		return .None
	case .Null, .Bool, .Int, .Uint, .Float, .String:
		if err := njson.cursor_skip(c); err.code != .None { return calls_njson_error(err) }
		return .None
	}
	return .Invalid_Json
}
// calls_validate_json_strict checks syntax, trailing data, depth and duplicate
// decoded keys in every nested object.
@(private, require_results)
calls_validate_json_strict :: proc(
	raw: string,
	max_depth: int,
	allocator: runtime.Allocator,
) -> Error {
	c := njson.cursor_init_string(raw, u32(max_depth))
	if err := calls_scan_value(&c, allocator); err != .None { return err }
	if err := njson.cursor_finish_trailing(&c); err.code != .None { return calls_njson_error(err) }
	return .None
}
@(private, require_results)
calls_json_escaped_len :: proc(s: string) -> (int, Error) {
	n := 0
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '"' || c == '\\' {
			n += 2
		} else if c < 0x20 {
			n += 6
		} else {
			n += 1
		}
		if n < 0 || n > len(s) * 6 { return 0, .Overflow }
	}
	return n, .None
}
// Calls_Writer is a two-pass dry/write encoder over caller data.
Calls_Writer :: struct {
	out: []u8,
	pos: int,
	dry: bool,
}
@(private)
calls_put_byte :: proc(w: ^Calls_Writer, b: u8) {
	if !w.dry { w.out[w.pos] = b }
	w.pos += 1
}
@(private)
calls_put_str :: proc(w: ^Calls_Writer, s: string) {
	if !w.dry { copy(w.out[w.pos:], transmute([]u8)s) }
	w.pos += len(s)
}
@(private)
calls_put_escaped :: proc(w: ^Calls_Writer, s: string) {
	digits := types.HEX_DIGITS_LOWER
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '"' || c == '\\' {
			calls_put_byte(w, '\\')
			calls_put_byte(w, c)
		} else if c < 0x20 {
			calls_put_str(w, `\u00`)
			calls_put_byte(w, digits[c >> 4])
			calls_put_byte(w, digits[c & 0x0f])
		} else {
			calls_put_byte(w, c)
		}
	}
}
@(private)
calls_put_quoted :: proc(w: ^Calls_Writer, s: string) {
	calls_put_byte(w, '"')
	calls_put_escaped(w, s)
	calls_put_byte(w, '"')
}
@(private)
calls_put_address :: proc(w: ^Calls_Writer, addr: types.Address) {
	calls_put_str(w, `"0x`)
	if !w.dry {
		a := addr
		_, _ = types.hex_encode_buf(a[:], w.out[w.pos:w.pos + 40])
	}
	w.pos += 40
	calls_put_byte(w, '"')
}
@(private)
calls_put_bytes :: proc(w: ^Calls_Writer, data: []u8) {
	calls_put_str(w, `"0x`)
	if !w.dry {
		digits := types.HEX_DIGITS_LOWER
		for b, i in data {
			w.out[w.pos + 2 * i] = digits[b >> 4]
			w.out[w.pos + 2 * i + 1] = digits[b & 0x0f]
		}
	}
	w.pos += 2 * len(data)
	calls_put_byte(w, '"')
}
@(private)
calls_put_u256 :: proc(w: ^Calls_Writer, v: types.U256) {
	buf: [68]u8
	s, _ := types.u256_to_quantity_hex_buf(v, buf[:])
	calls_put_quoted(w, s)
}

@(private, require_results)
calls_is_json_ws :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private, require_results)
calls_payload_trimmed :: proc(raw: string) -> string {
	start := 0
	end := len(raw)
	for start < end && calls_is_json_ws(raw[start]) {
		start += 1
	}
	for end > start && calls_is_json_ws(raw[end - 1]) {
		end -= 1
	}
	return raw[start:end]
}


// calls_validate_cap_payload validates bounded raw JSON metadata for a
// capability. It must be a strict JSON object without a reserved top-level
// "optional" key so merging the optional flag stays unambiguous.
@(private, require_results)
calls_validate_cap_payload :: proc(
	raw: string,
	allocator: runtime.Allocator,
) -> Error {
	if len(raw) == 0 || len(raw) > SEND_CALLS_MAX_CAPABILITY_PAYLOAD_BYTES { return .Invalid_Size }
	if err := calls_validate_json_strict(
		raw, SEND_CALLS_MAX_JSON_DEPTH, allocator,
	); err != .None {
		return err
	}
	c := njson.cursor_init_string(raw, u32(SEND_CALLS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None { return calls_njson_error(kerr) }
	if kind != .Object { return .Wrong_Type }
	if err := njson.cursor_enter_object(&c); err.code != .None { return calls_njson_error(err) }
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None { return calls_njson_error(ferr) }
		if !has_more { break }
		if key == "optional" { return .Invalid_Request }
		if serr := njson.cursor_skip(&c); serr.code != .None { return calls_njson_error(serr) }
	}
	return .None
}

@(private, require_results)
calls_validate_caps :: proc(
	caps: []Capability,
	allocator: runtime.Allocator,
) -> Error {
	if len(caps) > SEND_CALLS_MAX_CAPABILITIES { return .Invalid_Request }
	for cap, i in caps {
		if len(cap.name) == 0 || len(cap.name) > SEND_CALLS_MAX_ID_BYTES { return .Invalid_Request }
		for j in 0 ..< i {
			if caps[j].name == cap.name { return .Invalid_Request }
		}
		if payload, has := cap.payload_json.?; has {
			if err := calls_validate_cap_payload(payload, allocator); err != .None { return err }
		}
	}
	return .None
}

@(private, require_results)
calls_validate_params :: proc(
	params: Send_Calls_Params,
	allocator: runtime.Allocator,
) -> Error {
	if id, has_id := params.id.?; has_id {
		if len(id) == 0 || len(id) > SEND_CALLS_MAX_ID_BYTES { return .Invalid_Id }
	}
	if from, has_from := params.from.?; has_from {
		if types.address_is_zero(from) { return .Invalid_Address }
	}
	if params.chain_id == 0 || len(params.calls) == 0 { return .Invalid_Request }
	if len(params.calls) > SEND_CALLS_MAX_CALLS { return .Bundle_Too_Large }
	if err := calls_validate_caps(params.capabilities, allocator); err != .None { return err }
	for call in params.calls {
		if err := calls_validate_caps(call.capabilities, allocator); err != .None { return err }
		if data, ok := call.data.?; ok && len(data) > SEND_CALLS_MAX_REQUEST_BYTES { return .Bundle_Too_Large }
	}
	return .None
}

@(private)
calls_put_cap_value :: proc(w: ^Calls_Writer, cap: Capability) {
	calls_put_byte(w, '{')
	if payload, has := cap.payload_json.?; has {
		trimmed := calls_payload_trimmed(payload)
		inner := calls_payload_trimmed(trimmed[1:len(trimmed) - 1])
		calls_put_str(w, inner)
		if cap.optional {
			if len(inner) > 0 { calls_put_byte(w, ',') }
			calls_put_str(w, `"optional":true`)
		}
	} else if cap.optional {
		calls_put_str(w, `"optional":true`)
	}
	calls_put_byte(w, '}')
}

@(private)
calls_put_caps :: proc(w: ^Calls_Writer, caps: []Capability) {
	calls_put_byte(w, '{')
	for cap, i in caps {
		if i > 0 { calls_put_byte(w, ',') }
		calls_put_quoted(w, cap.name)
		calls_put_byte(w, ':')
		calls_put_cap_value(w, cap)
	}
	calls_put_byte(w, '}')
}

@(private)
calls_put_call :: proc(w: ^Calls_Writer, call: Call) {
	calls_put_byte(w, '{')
	first := true
	if to, ok := call.to.?; ok {
		calls_put_str(w, `"to":`)
		calls_put_address(w, to)
		first = false
	}
	if data, ok := call.data.?; ok {
		if !first { calls_put_byte(w, ',') }
		calls_put_str(w, `"data":`)
		calls_put_bytes(w, data)
		first = false
	}
	if value, ok := call.value.?; ok {
		if !first { calls_put_byte(w, ',') }
		calls_put_str(w, `"value":`)
		calls_put_u256(w, value)
		first = false
	}
	if len(call.capabilities) > 0 {
		if !first { calls_put_byte(w, ',') }
		calls_put_str(w, `"capabilities":`)
		calls_put_caps(w, call.capabilities)
	}
	calls_put_byte(w, '}')
}

@(private)
calls_emit_params :: proc(w: ^Calls_Writer, params: Send_Calls_Params) {
	calls_put_byte(w, '[')
	calls_put_byte(w, '{')
	calls_put_str(w, `"version":"` + EIP5792_VERSION + `"`)
	if id, ok := params.id.?; ok {
		calls_put_str(w, `,"id":`)
		calls_put_quoted(w, id)
	}
	if from, ok := params.from.?; ok {
		calls_put_str(w, `,"from":`)
		calls_put_address(w, from)
	}
	calls_put_str(w, `,"chainId":"0x`)
	hex_buf: [24]u8
	chain_hex, _ := strconv.write_uint(hex_buf[:], params.chain_id, 16)
	calls_put_str(w, string(chain_hex))
	calls_put_byte(w, '"')
	calls_put_str(w, `,"atomicRequired":`)
	if params.atomic_required {
		calls_put_str(w, "true")
	} else {
		calls_put_str(w, "false")
	}
	calls_put_str(w, `,"calls":[`)
	for call, i in params.calls {
		if i > 0 { calls_put_byte(w, ',') }
		calls_put_call(w, call)
	}
	calls_put_byte(w, ']')
	if len(params.capabilities) > 0 {
		calls_put_str(w, `,"capabilities":`)
		calls_put_caps(w, params.capabilities)
	}
	calls_put_byte(w, '}')
	calls_put_byte(w, ']')
}

// wallet_send_calls_params_json validates and encodes EIP-5792 v2.0.0
// wallet_sendCalls params as `[{...}]`. Returned string is caller-owned.
@(require_results)
wallet_send_calls_params_json :: proc(
	params: Send_Calls_Params,
	allocator := context.allocator,
) -> (string, Error) {
	if err := calls_validate_params(params, allocator); err != .None { return "", err }
	dry := Calls_Writer{dry = true}
	calls_emit_params(&dry, params)
	if dry.pos <= 0 || dry.pos > SEND_CALLS_MAX_REQUEST_BYTES { return "", .Bundle_Too_Large }
	out, aerr := make([]u8, dry.pos, allocator)
	if aerr != nil { return "", .Alloc_Failed }
	w := Calls_Writer{out = out}
	calls_emit_params(&w, params)
	if w.pos != dry.pos {
		delete(out, allocator)
		return "", .Invalid_Request
	}
	return string(out), .None
}

@(private, require_results)
calls_policy_has :: proc(policy: Wallet_Policy, name: string) -> bool {
	for existing in policy.supported_capabilities {
		if existing == name { return true }
	}
	return false
}

// validate_send_calls_policy enforces chain, atomicRequired and non-optional
// capability support without downgrading atomicRequired. Ready requires an
// explicit upgrade approval else 5750; unsupported/absent atomicity rejects
// atomicRequired with 5760. Absent atomic also rejects non-atomic batching.
@(require_results)
validate_send_calls_policy :: proc(
	params: Send_Calls_Params,
	policy: Wallet_Policy,
	allocator := context.allocator,
) -> Error {
	if err := calls_validate_params(params, allocator); err != .None { return err }
	if !policy.chain_supported { return .Unsupported_Chain }
	if params.atomic_required {
		switch policy.atomic {
		case .Supported:
		case .Ready:
			if !policy.atomic_upgrade_approved { return .Atomic_Upgrade_Rejected }
		case .Unsupported, .Absent:
			return .Atomicity_Unsupported
		}
	} else {
		switch policy.atomic {
		case .Supported, .Ready, .Unsupported:
		case .Absent:
			return .Atomicity_Unsupported
		}
	}
	for cap in params.capabilities {
		if !cap.optional && !calls_policy_has(policy, cap.name) { return .Unsupported_Capability }
	}
	for call in params.calls {
		for cap in call.capabilities {
			if !cap.optional && !calls_policy_has(policy, cap.name) { return .Unsupported_Capability }
		}
	}
	return .None
}

// send_calls_result_destroy releases id and optional capabilities raw JSON.
send_calls_result_destroy :: proc(
	result: ^Send_Calls_Result,
	allocator := context.allocator,
) {
	if result == nil { return }
	if len(result.id) > 0 { delete(result.id, allocator) }
	if caps, has := result.capabilities.?; has && len(caps) > 0 { delete(caps, allocator) }
	result^ = {}
}

// wallet_send_calls_result strictly decodes a wallet_sendCalls result object
// with required bounded id and optional bounded capabilities object.
@(require_results)
wallet_send_calls_result :: proc(
	raw: string,
	allocator := context.allocator,
) -> (Send_Calls_Result, Error) {
	if len(raw) == 0 || len(raw) > SEND_CALLS_MAX_RESULT_BYTES {
		return {}, .Invalid_Size
	}
	if err := calls_validate_json_strict(raw, SEND_CALLS_MAX_JSON_DEPTH, allocator); err != .None {
		return {}, err
	}
	c := njson.cursor_init_string(raw, u32(SEND_CALLS_MAX_JSON_DEPTH))
	kind, kerr := njson.cursor_peek_kind(&c)
	if kerr.code != .None {
		return {}, calls_njson_error(kerr)
	}
	if kind != .Object {
		return {}, .Wrong_Type
	}
	if err := njson.cursor_enter_object(&c); err.code != .None {
		return {}, calls_njson_error(err)
	}
	scratch := [dynamic]u8{}
	scratch.allocator = allocator
	defer delete(scratch)
	result: Send_Calls_Result
	keep := false
	defer if !keep {
		send_calls_result_destroy(&result, allocator)
	}
	has_id := false
	first := true
	for {
		key, has_more, ferr := njson.cursor_next_field(&c, &first, &scratch)
		if ferr.code != .None {
			return {}, calls_njson_error(ferr)
		}
		if !has_more { break }
		switch key {
		case "id":
			has_id = true
			k, pkerr := njson.cursor_peek_kind(&c)
			if pkerr.code != .None {
				return {}, calls_njson_error(pkerr)
			}
			if k != .String {
				return {}, .Wrong_Type
			}
			id, rerr := njson.cursor_read_string_alloc(&c, allocator, true)
			if rerr.code != .None {
				return {}, calls_njson_error(rerr)
			}
			if len(id) == 0 || len(id) > SEND_CALLS_MAX_ID_BYTES {
				delete(id, allocator)
				return {}, .Invalid_Id
			}
			result.id = id
		case "capabilities":
			k, pkerr := njson.cursor_peek_kind(&c)
			if pkerr.code != .None {
				return {}, calls_njson_error(pkerr)
			}
			if k != .Object {
				return {}, .Wrong_Type
			}
			raw_caps, rerr := njson.cursor_read_raw(&c)
			if rerr.code != .None {
				return {}, calls_njson_error(rerr)
			}
			copy_caps, aerr := make([]u8, len(raw_caps), allocator)
			if aerr != nil {
				return {}, .Alloc_Failed
			}
			copy(copy_caps, raw_caps)
			result.capabilities = copy_caps
		case:
			if serr := njson.cursor_skip(&c); serr.code != .None {
				return {}, calls_njson_error(serr)
			}
		}
	}
	if terr := njson.cursor_finish_trailing(&c); terr.code != .None {
		return {}, calls_njson_error(terr)
	}
	if !has_id {
		return {}, .Missing_Field
	}
	keep = true
	return result, .None
}

// --- Bounded origin-scoped batch registry ---

BATCH_REGISTRY_DEFAULT_CAPACITY :: 64
BATCH_REGISTRY_MAX_CAPACITY :: 4096
BATCH_REGISTRY_MAX_ID_BYTES :: 4096
BATCH_REGISTRY_MAX_ORIGIN_BYTES :: 4096

// Batch_Entry is one registered (origin, from, chain_id, id) binding.
Batch_Entry :: struct {
	origin:   string,
	from:     types.Address,
	chain_id: u64,
	id:       string,
}

// Batch_Registry is a fixed-capacity caller-owned registry.
Batch_Registry :: struct {
	entries: []Batch_Entry,
	length:  int,
}

// batch_registry_init allocates a bounded empty registry.
@(require_results)
batch_registry_init :: proc(
	registry: ^Batch_Registry,
	capacity := BATCH_REGISTRY_DEFAULT_CAPACITY,
	allocator := context.allocator,
) -> Error {
	if registry == nil || capacity <= 0 || capacity > BATCH_REGISTRY_MAX_CAPACITY { return .Invalid_Request }
	entries, aerr := make([]Batch_Entry, capacity, allocator)
	if aerr != nil { return .Alloc_Failed }
	registry^ = Batch_Registry{entries = entries, length = 0}
	return .None
}

// batch_registry_register binds one new batch id; duplicates keyed by
// (origin, from, id) return 5720 and full capacity returns 5740.
@(require_results)
batch_registry_register :: proc(
	registry: ^Batch_Registry,
	origin: string,
	from: types.Address,
	chain_id: u64,
	id: string,
	allocator := context.allocator,
) -> Error {
	if registry == nil || registry.entries == nil ||
		registry.length < 0 || registry.length > len(registry.entries) {
		return .Invalid_Request
	}
	if len(origin) == 0 || len(origin) > BATCH_REGISTRY_MAX_ORIGIN_BYTES { return .Invalid_Origin }
	if len(id) == 0 || len(id) > BATCH_REGISTRY_MAX_ID_BYTES { return .Invalid_Id }
	if types.address_is_zero(from) || chain_id == 0 { return .Invalid_Request }
	for i in 0 ..< registry.length {
		entry := registry.entries[i]
		if entry.origin == origin && entry.from == from && entry.id == id { return .Duplicate_Id }
	}
	if registry.length >= len(registry.entries) { return .Bundle_Too_Large }
	owned_origin, oerr := strings.clone(origin, allocator)
	if oerr != nil { return .Alloc_Failed }
	owned_id, ierr := strings.clone(id, allocator)
	if ierr != nil {
		delete(owned_origin, allocator)
		return .Alloc_Failed
	}
	registry.entries[registry.length] = Batch_Entry{
		origin   = owned_origin,
		from     = from,
		chain_id = chain_id,
		id       = owned_id,
	}
	registry.length += 1
	return .None
}

// batch_registry_lookup enforces exact origin/from/chain binding for id; any
// mismatch returns 5730 (Unknown_Bundle_Id).
@(require_results)
batch_registry_lookup :: proc(
	registry: ^Batch_Registry,
	origin: string,
	from: types.Address,
	chain_id: u64,
	id: string,
) -> (Batch_Entry, Error) {
	if registry == nil || registry.entries == nil ||
		registry.length < 0 || registry.length > len(registry.entries) {
		return {}, .Invalid_Request
	}
	for i in 0 ..< registry.length {
		entry := registry.entries[i]
		if entry.origin == origin && entry.id == id &&
			entry.from == from && entry.chain_id == chain_id {
			return entry, .None
		}
	}
	return {}, .Unknown_Bundle_Id
}

// batch_registry_destroy releases owned strings and backing storage.
batch_registry_destroy :: proc(
	registry: ^Batch_Registry,
	allocator := context.allocator,
) {
	if registry == nil { return }
	if registry.length > 0 && registry.entries != nil {
		count := min(registry.length, len(registry.entries))
		for i in 0 ..< count {
			entry := registry.entries[i]
			if len(entry.origin) > 0 { delete(entry.origin, allocator) }
			if len(entry.id) > 0 { delete(entry.id, allocator) }
		}
	}
	if len(registry.entries) > 0 { delete(registry.entries, allocator) }
	registry^ = {}
}
