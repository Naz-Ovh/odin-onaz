package evm_rpc

import "base:runtime"
import "core:strconv"
import "core:strings"
import "onaz:net/jsonrpc"

// DEFAULT_ASYNC_SESSION_CAPACITY bounds pending requests when a session is
// created with capacity <= 0 or used as a zero value.
DEFAULT_ASYNC_SESSION_CAPACITY :: 16

// ASYNC_SESSION_MAX_ID is the largest request id issued: the JavaScript
// safe-integer bound (2^53 - 1). Ids are monotonic and never recycled;
// once next_id passes this bound every begin fails with Overflow.
ASYNC_SESSION_MAX_ID :: u64(9007199254740991)

// Async_Session is a bounded sans-I/O table of pending request ids. It
// stores no request or response bytes: async_begin hands owned request
// bytes to the host, and async_complete clones the raw result it returns.
// The zero value is valid and allocates capacity on first use. Pending
// order is unspecified (removal swaps in the last id). Not concurrent-safe.
Async_Session :: struct {
	pending:            []u64,
	count:              int,
	next_id:            u64,
	max_response_bytes: u64,
	allocator:          runtime.Allocator,
}

// Async_Params_Builder writes the params of one request into the builder
// opened inside the params array, using the param_* writers. user is the
// opaque pointer passed to async_begin_builder.
Async_Params_Builder :: proc(user: rawptr, b: ^strings.Builder)

// async_builder_alloc_state tracks whether the builder's backing allocator
// failed. Param writers ignore write errors, so this flag is the only
// reliable way to reject a silently truncated builder result.
@(private)
async_builder_alloc_state :: struct {
	backing: runtime.Allocator,
	failed:  bool,
}

@(private)
async_builder_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^async_builder_alloc_state)(allocator_data)
	data, err := state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, location)
	if err != nil {
		state.failed = true
	}
	return data, err
}

// async_session_allocator returns the allocator owning session storage, or
// the context allocator when the session was never initialized.
async_session_allocator :: proc(s: ^Async_Session) -> runtime.Allocator {
	if s != nil && s.allocator.procedure != nil {
		return s.allocator
	}
	return context.allocator
}

// async_session_capacity_checked reports whether capacity ids fit in an
// allocation on this target. The byte count is checked in u64 against
// max(int) before any allocation, so wasm32 (32-bit int/size_t) rejects
// oversized capacities instead of overflowing inside make.
@(private, require_results)
async_session_capacity_checked :: proc(capacity: int) -> bool {
	if capacity < 0 {
		return false
	}
	return u64(capacity) <= u64(max(int)) / u64(size_of(u64))
}

// async_session_init creates a session holding at most capacity pending
// requests (DEFAULT_ASYNC_SESSION_CAPACITY when capacity <= 0) and
// rejecting responses over max_response_bytes (the default cap when 0).
// Storage is allocated with allocator and freed by async_session_destroy.
// A capacity whose byte size would overflow returns Decode_Error.Overflow.
@(require_results)
async_session_init :: proc(
	capacity: int = DEFAULT_ASYNC_SESSION_CAPACITY,
	allocator := context.allocator,
	max_response_bytes: u64 = DEFAULT_MAX_RESPONSE_BYTES,
) -> (Async_Session, Error) {
	cap := capacity
	if cap <= 0 {
		cap = DEFAULT_ASYNC_SESSION_CAPACITY
	}
	if !async_session_capacity_checked(cap) {
		return {}, Decode_Error.Overflow
	}
	limit := max_response_bytes
	if limit == 0 {
		limit = DEFAULT_MAX_RESPONSE_BYTES
	}
	pending, aerr := make([]u64, cap, allocator)
	if aerr != nil {
		return {}, Decode_Error.Allocation_Failed
	}
	return Async_Session{
		pending            = pending,
		next_id            = 1,
		max_response_bytes = limit,
		allocator          = allocator,
	}, nil
}

// async_session_destroy frees the pending table and zeroes s. Outstanding
// request bytes and results stay owned by their callers and are unaffected.
async_session_destroy :: proc(s: ^Async_Session) {
	if s == nil {
		return
	}
	if len(s.pending) > 0 {
		delete(s.pending, async_session_allocator(s))
	}
	s^ = {}
}

// async_session_len returns the number of pending requests.
async_session_len :: proc(s: ^Async_Session) -> int {
	if s == nil {
		return 0
	}
	return s.count
}

// async_session_capacity returns the maximum number of pending requests,
// or 0 for a zero session that has not allocated storage yet.
async_session_capacity :: proc(s: ^Async_Session) -> int {
	if s == nil {
		return 0
	}
	return len(s.pending)
}

// async_session_contains reports whether id is still pending.
async_session_contains :: proc(s: ^Async_Session, id: u64) -> bool {
	_, found := async_session_find(s, id)
	return found
}

@(private, require_results)
async_session_find :: proc(s: ^Async_Session, id: u64) -> (int, bool) {
	if s == nil {
		return 0, false
	}
	for i in 0 ..< s.count {
		if s.pending[i] == id {
			return i, true
		}
	}
	return 0, false
}

// async_session_remove_at drops pending[idx] in O(1) by swapping in the
// last pending id. The caller guarantees idx < count. Order is not kept.
@(private)
async_session_remove_at :: proc(s: ^Async_Session, idx: int) {
	s.count -= 1
	s.pending[idx] = s.pending[s.count]
	s.pending[s.count] = 0
}

@(private, require_results)
async_session_unregister :: proc(s: ^Async_Session, id: u64) -> bool {
	idx, found := async_session_find(s, id)
	if !found {
		return false
	}
	async_session_remove_at(s, idx)
	return true
}

// async_session_ensure_storage allocates the pending table of a zero
// session (default capacity) using allocator, remembered for destroy. A
// session from async_session_init already has storage and is unchanged.
@(private, require_results)
async_session_ensure_storage :: proc(s: ^Async_Session, allocator: runtime.Allocator) -> Error {
	if len(s.pending) > 0 {
		return nil
	}
	pending, aerr := make([]u64, DEFAULT_ASYNC_SESSION_CAPACITY, allocator)
	if aerr != nil {
		return Decode_Error.Allocation_Failed
	}
	s.pending = pending
	if s.allocator.procedure == nil {
		s.allocator = allocator
	}
	if s.next_id == 0 {
		s.next_id = 1
	}
	if s.max_response_bytes == 0 {
		s.max_response_bytes = DEFAULT_MAX_RESPONSE_BYTES
	}
	return nil
}

// async_session_candidate returns the id the next registration will issue
// (next_id, with 0 read as 1) without consuming it or scanning pending.
@(private, require_results)
async_session_candidate :: proc(s: ^Async_Session) -> u64 {
	if s.next_id == 0 {
		return 1
	}
	return s.next_id
}

// async_session_register records the candidate id pending in O(1): ids are
// monotonic within the JS-safe bound, so no scan is ever needed and ids
// are never recycled. Past ASYNC_SESSION_MAX_ID it fails with Overflow.
@(private, require_results)
async_session_register :: proc(s: ^Async_Session) -> (u64, Error) {
	id := async_session_candidate(s)
	if id > ASYNC_SESSION_MAX_ID {
		return 0, Decode_Error.Overflow
	}
	s.next_id = id + 1
	s.pending[s.count] = id
	s.count += 1
	return id, nil
}

// async_params_inner validates a raw JSON params array and returns its
// inner text. Empty params mean no params; non-array JSON is Wrong_Type.
@(private, require_results)
async_params_inner :: proc(params: string) -> (string, Error) {
	if len(params) == 0 {
		return "", nil
	}
	if !validate_whole_json(params) {
		return "", Decode_Error.Invalid_Json
	}
	start := skip_ws(params, 0)
	end := len(params)
	for end > start && (params[end - 1] == ' ' || params[end - 1] == '\n' || params[end - 1] == '\r' || params[end - 1] == '\t') {
		end -= 1
	}
	if start >= end || params[start] != '[' {
		return "", Decode_Error.Wrong_Type
	}
	return params[start + 1:end - 1], nil
}

@(private, require_results)
async_escape_len :: proc(c: u8) -> u64 {
	switch c {
	case '"', '\\', 0x08, 0x09, 0x0a, 0x0c, 0x0d:
		return 2
	case:
		if c < 0x20 {
			return 6
		}
		return 1
	}
}

// async_escaped_len returns the length of s escaped as a JSON string body
// (no quotes), mirroring jsonrpc's escaping. It fails with false instead
// of truncating when the total would exceed max(int).
@(private, require_results)
async_escaped_len :: proc(s: string) -> (int, bool) {
	total: u64 = 0
	limit := u64(max(int))
	for i in 0 ..< len(s) {
		n := async_escape_len(s[i])
		if n > limit - total {
			return 0, false
		}
		total += n
	}
	return int(total), true
}

// async_checked_total sums non-negative parts, failing with false instead
// of wrapping when the total would exceed max(int) on this target.
@(private, require_results)
async_checked_total :: proc(parts: []int) -> (int, bool) {
	total: u64 = 0
	limit := u64(max(int))
	for part in parts {
		if part < 0 || u64(part) > limit - total {
			return 0, false
		}
		total += u64(part)
	}
	return int(total), true
}

// async_write_escaped writes s escaped as a JSON string body into dst and
// returns the bytes written. The caller sized dst via async_escaped_len,
// so dst must hold at least that many bytes from its start.
@(private)
async_write_escaped :: proc(dst: []u8, s: string) -> int {
	digits := "0123456789abcdef"
	pos := 0
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			dst[pos] = '\\'
			dst[pos + 1] = '"'
			pos += 2
		case '\\':
			dst[pos] = '\\'
			dst[pos + 1] = '\\'
			pos += 2
		case 0x08:
			dst[pos] = '\\'
			dst[pos + 1] = 'b'
			pos += 2
		case 0x09:
			dst[pos] = '\\'
			dst[pos + 1] = 't'
			pos += 2
		case 0x0a:
			dst[pos] = '\\'
			dst[pos + 1] = 'n'
			pos += 2
		case 0x0c:
			dst[pos] = '\\'
			dst[pos + 1] = 'f'
			pos += 2
		case 0x0d:
			dst[pos] = '\\'
			dst[pos + 1] = 'r'
			pos += 2
		case:
			if c < 0x20 {
				dst[pos] = '\\'
				dst[pos + 1] = 'u'
				dst[pos + 2] = '0'
				dst[pos + 3] = '0'
				dst[pos + 4] = digits[c >> 4]
				dst[pos + 5] = digits[c & 0x0f]
				pos += 6
			} else {
				dst[pos] = c
				pos += 1
			}
		}
	}
	return pos
}

// async_begin builds owned JSON request bytes for method with raw JSON
// array params (borrowed for the call only; "" means no params) and
// records the assigned id pending. Params are validated once, the method
// is escaped, and the request is constructed in one checked allocation:
// no builder, no clone, no second validation. At capacity it returns
// Subscription_Queue_Full and burns no id; past the JS-safe id bound it
// returns Overflow. The host sends the bytes, then deletes them.
@(require_results)
async_begin :: proc(
	s: ^Async_Session,
	method: string,
	params_json_raw := "",
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if s == nil {
		return 0, nil, Transport_Error.Not_Configured
	}
	if len(method) == 0 {
		return 0, nil, Decode_Error.Wrong_Type
	}
	inner, perr := async_params_inner(params_json_raw)
	if perr != nil {
		return 0, nil, perr
	}
	escaped_len, eok := async_escaped_len(method)
	if !eok {
		return 0, nil, Decode_Error.Overflow
	}
	if err := async_session_ensure_storage(s, allocator); err != nil {
		return 0, nil, err
	}
	if s.count >= len(s.pending) {
		return 0, nil, Transport_Error.Subscription_Queue_Full
	}
	candidate := async_session_candidate(s)
	if candidate > ASYNC_SESSION_MAX_ID {
		return 0, nil, Decode_Error.Overflow
	}
	id_buf: [24]u8
	id_digits, dok := strconv.write_uint(id_buf[:], candidate, 10)
	if !dok || len(id_digits) == 0 {
		return 0, nil, Decode_Error.Overflow
	}
	prefix := "{\"jsonrpc\":\"2.0\",\"id\":"
	method_mid := ",\"method\":\""
	params_mid := "\",\"params\":["
	suffix := "]}"
	parts := [?]int{len(prefix), len(id_digits), len(method_mid), escaped_len, len(params_mid), len(inner), len(suffix)}
	total, tok := async_checked_total(parts[:])
	if !tok {
		return 0, nil, Decode_Error.Overflow
	}
	out, aerr := make([]u8, total, allocator)
	if aerr != nil {
		return 0, nil, Decode_Error.Allocation_Failed
	}
	pos := 0
	pos += copy(out[pos:], prefix)
	pos += copy(out[pos:], id_digits)
	pos += copy(out[pos:], method_mid)
	pos += async_write_escaped(out[pos:], method)
	pos += copy(out[pos:], params_mid)
	pos += copy(out[pos:], inner)
	pos += copy(out[pos:], suffix)
	// No user code ran since the candidate was read, so registration
	// issues exactly candidate; the Overflow branch cannot trigger.
	id, rerr := async_session_register(s)
	if rerr != nil {
		delete(out, allocator)
		return 0, nil, rerr
	}
	return id, out, nil
}

// async_begin_builder is async_begin with typed params: build writes them
// with the param_* writers inside the params array. user is borrowed for
// the call only and passed through to build. A nil build means no params.
// Builder allocation failure is never silent: the builder's allocator is
// tracked, so any failed grow (even one that leaves valid-looking JSON)
// rejects the request as Allocation_Failed before validation or cloning.
@(require_results)
async_begin_builder :: proc(
	s: ^Async_Session,
	method: string,
	user: rawptr,
	build: Async_Params_Builder,
	allocator := context.allocator,
) -> (u64, []u8, Error) {
	if s == nil {
		return 0, nil, Transport_Error.Not_Configured
	}
	if len(method) == 0 {
		return 0, nil, Decode_Error.Wrong_Type
	}
	if err := async_session_ensure_storage(s, allocator); err != nil {
		return 0, nil, err
	}
	if s.count >= len(s.pending) {
		return 0, nil, Transport_Error.Subscription_Queue_Full
	}
	id, rerr := async_session_register(s)
	if rerr != nil {
		return 0, nil, rerr
	}
	alloc_state := async_builder_alloc_state{backing = allocator}
	tracked := runtime.Allocator{procedure = async_builder_alloc_proc, data = &alloc_state}
	b, berr := strings.builder_make_none(tracked)
	if berr != nil {
		_ = async_session_unregister(s, id)
		return 0, nil, Decode_Error.Allocation_Failed
	}
	defer strings.builder_destroy(&b)
	request_begin(&b, id, method)
	if build != nil {
		build(user, &b)
	}
	request_end(&b)
	if alloc_state.failed {
		_ = async_session_unregister(s, id)
		return 0, nil, Decode_Error.Allocation_Failed
	}
	built := strings.to_string(b)
	if !validate_whole_json(built) {
		_ = async_session_unregister(s, id)
		return 0, nil, Decode_Error.Invalid_Json
	}
	out, aerr := make([]u8, len(built), allocator)
	if aerr != nil {
		_ = async_session_unregister(s, id)
		return 0, nil, Decode_Error.Allocation_Failed
	}
	copy(out, built)
	return id, out, nil
}

// async_complete consumes one pending id with a borrowed raw response. It
// removes the id before parsing, so malformed, oversized, mismatched, and
// RPC-error responses are terminal: a duplicate completion is Not_Found.
// On success the returned raw JSON result is owned by the caller; delete
// it with allocator. An Rpc_Error in err is likewise owned (error_destroy).
@(require_results)
async_complete :: proc(
	s: ^Async_Session,
	id: u64,
	response: string,
	allocator := context.allocator,
) -> (string, Error) {
	if s == nil {
		return "", Transport_Error.Not_Configured
	}
	idx, found := async_session_find(s, id)
	if !found {
		return "", Transport_Error.Not_Found
	}
	async_session_remove_at(s, idx)
	limit := s.max_response_bytes
	if limit == 0 {
		limit = DEFAULT_MAX_RESPONSE_BYTES
	}
	if u64(len(response)) > limit {
		return "", Transport_Error.Response_Too_Large
	}
	result, perr := jsonrpc.parse_single_result(response, id, allocator)
	return result, generic_error(perr)
}

// async_fail consumes one pending id with a host-side transport failure
// (fetch rejection, HTTP status, abort) that produced no JSON response.
// On success err is returned for propagation and its ownership moves to
// the caller; for a stale id it returns Not_Found and err stays the
// caller's. A nil err is reported as Transport_Error.Custom_Failed.
@(require_results)
async_fail :: proc(s: ^Async_Session, id: u64, err: Error) -> Error {
	if s == nil {
		return Transport_Error.Not_Configured
	}
	if !async_session_unregister(s, id) {
		return Transport_Error.Not_Found
	}
	if err == nil {
		return Transport_Error.Custom_Failed
	}
	return err
}

// async_cancel drops one pending id without a result and reports whether
// it was pending. A later completion for the id is rejected as stale.
async_cancel :: proc(s: ^Async_Session, id: u64) -> bool {
	return async_session_unregister(s, id)
}
