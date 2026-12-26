package jsonrpc

import "base:runtime"
import njson "onaz:encoding/njson"

// Response_Reader walks one JSON-RPC response envelope without copying the
// result. open stops at the result value; the caller decodes from cursor and
// marks it with response_result_done; close validates the remaining envelope.
Response_Reader :: struct {
	cursor:          njson.Cursor,
	allocator:       runtime.Allocator,
	expected_id:     u64,
	first_field:     bool,
	has_ver:         bool,
	ver_ok:          bool,
	has_id:          bool,
	id_span:         Json_Span,
	has_err:         bool,
	err_span:        Json_Span,
	has_res:         bool,
	res_span:        Json_Span,
	result_depth:    u32,
	result_consumed: bool,
	envelope_depth:  u32,
}

// response_setup resets r and enters the envelope object.
@(private, require_results)
response_setup :: proc(r: ^Response_Reader, data: string, expected_id: u64, allocator: runtime.Allocator) -> Error {
	r.cursor = njson.cursor_init_string(data)
	r.allocator = allocator
	r.expected_id = expected_id
	r.envelope_depth = r.cursor.max_depth
	r.first_field = true
	// The spans stay unset: each is read only after its has_* flag was set.
	r.has_ver = false
	r.ver_ok = false
	r.has_id = false
	r.has_err = false
	r.has_res = false
	r.result_depth = 0
	r.result_consumed = false
	njson.cursor_skip_ws(&r.cursor)
	if r.cursor.pos >= len(data) {
		return Decode_Error.Invalid_Json
	}
	if data[r.cursor.pos] != '{' {
		if !validate_whole_json(data) {
			return Decode_Error.Invalid_Json
		}
		return Decode_Error.Invalid_Envelope
	}
	if eerr := njson.cursor_enter_object(&r.cursor); eerr.code != .None {
		return Decode_Error.Invalid_Json
	}
	return nil
}

// response_fast_key matches a compact known envelope key at pos, returning its
// decoded literal and value start; unknown or unusual keys fall back to njson.
// #no_bounds_check proof: every src read is guarded by pos+len < n above it.
@(private, require_results)
response_fast_key :: #force_inline proc(src: []u8, pos: int) -> (key: string, vstart: int) #no_bounds_check {
	n := len(src)
	if pos >= n || src[pos] != '"' {
		return "", 0
	}
	if pos + 10 < n && src[pos + 8] == '"' && src[pos + 9] == ':' &&
		src[pos + 10] > ' ' && string(src[pos + 1:pos + 8]) == "jsonrpc" {
		return "jsonrpc", pos + 10
	}
	if pos + 5 < n && src[pos + 1] == 'i' && src[pos + 2] == 'd' &&
		src[pos + 3] == '"' && src[pos + 4] == ':' && src[pos + 5] > ' ' {
		return "id", pos + 5
	}
	if pos + 9 < n && src[pos + 7] == '"' && src[pos + 8] == ':' &&
		src[pos + 9] > ' ' && string(src[pos + 1:pos + 7]) == "result" {
		return "result", pos + 9
	}
	if pos + 8 < n && src[pos + 6] == '"' && src[pos + 7] == ':' &&
		src[pos + 8] > ' ' && string(src[pos + 1:pos + 6]) == "error" {
		return "error", pos + 8
	}
	return "", 0
}

// response_fast_value_done skips compact jsonrpc/id values before njson.
// #no_bounds_check proof: every byte read is guarded by a length check first.
@(private, require_results)
response_fast_value_done :: #force_inline proc(
	r: ^Response_Reader,
	key: string,
	val_start: int,
	fast: bool,
) -> bool #no_bounds_check {
	if !fast {
		return false
	}
	src := r.cursor.src
	if key == "jsonrpc" && val_start + 5 <= len(src) &&
		src[val_start] == '"' && src[val_start + 1] == '2' &&
		src[val_start + 2] == '.' && src[val_start + 3] == '0' &&
		src[val_start + 4] == '"' {
		r.cursor.pos = val_start + 5
		return true
	}
	if key != "id" || val_start >= len(src) {
		return false
	}
	ch := src[val_start]
	if ch == 'n' && val_start + 4 <= len(src) && src[val_start + 1] == 'u' &&
		src[val_start + 2] == 'l' && src[val_start + 3] == 'l' {
		r.cursor.pos = val_start + 4
		return true
	}
	if ch == '0' && (val_start + 1 >= len(src) ||
		src[val_start + 1] <= ' ' || src[val_start + 1] == ',' ||
		src[val_start + 1] == '}' || src[val_start + 1] == ']') {
		r.cursor.pos = val_start + 1
		return true
	}
	if ch >= '1' && ch <= '9' {
		q := val_start + 1
		for q < len(src) && src[q] >= '0' && src[q] <= '9' { q += 1 }
		if q >= len(src) || src[q] <= ' ' || src[q] == ',' ||
			src[q] == '}' || src[q] == ']' {
			r.cursor.pos = q
			return true
		}
	}
	return false
}

// response_scan_fields reads envelope members until result (when stop_at_result)
// or the object and trailing bytes end. Values are skipped before field checks.
@(private, require_results)
response_scan_fields :: proc(r: ^Response_Reader, stop_at_result: bool) -> (found_result: bool, err: Error) {
	scratch: [dynamic]u8
	scratch.allocator = r.allocator
	defer delete(scratch)
	for {
		key: string
		has_more := false
		fast := false
		pos := r.cursor.pos
		src := r.cursor.src
		if pos < len(src) {
			if src[pos] == '}' {
				r.cursor.pos = pos + 1
				if r.cursor.depth > 0 {
					r.cursor.depth -= 1
				}
				if terr := njson.cursor_finish_trailing(&r.cursor); terr.code != .None {
					return false, Decode_Error.Invalid_Json
				}
				return false, nil
			}
			qpos := pos
			sep_ok := true
			if !r.first_field {
				if src[pos] == ',' { qpos = pos + 1 } else { sep_ok = false }
			}
			if sep_ok {
				fk, vstart := response_fast_key(src, qpos)
				if len(fk) > 0 {
					key = fk
					r.first_field = false
					r.cursor.pos = vstart
					has_more = true
					fast = true
				}
			}
		}
		if !fast {
			ferr: njson.Error
			key, has_more, ferr = njson.cursor_next_field(&r.cursor, &r.first_field, &scratch)
			if ferr.code != .None {
				return false, Decode_Error.Invalid_Json
			}
			if !has_more {
				if terr := njson.cursor_finish_trailing(&r.cursor); terr.code != .None {
					return false, Decode_Error.Invalid_Json
				}
				return false, nil
			}
		}
		val_start := r.cursor.pos
		if stop_at_result && key == "result" && !r.has_res {
			r.has_res = true
			r.res_span.start = val_start
			r.result_depth = r.cursor.depth
			r.result_consumed = false
			return true, nil
		}
		if !response_fast_value_done(r, key, val_start, fast) {
			if serr := njson.cursor_skip(&r.cursor); serr.code != .None {
				return false, Decode_Error.Invalid_Json
			}
		}
		val_end := r.cursor.pos
		span := Json_Span{start = val_start, end = val_end}
		switch key {
		case "jsonrpc":
			if r.has_ver {
				return false, Decode_Error.Invalid_Envelope
			}
			r.has_ver = true
			r.ver_ok = false
			ver_src := r.cursor.src
			if val_end - val_start == 5 && ver_src[val_start] == '"' &&
				string(ver_src[val_start:val_end]) == `"2.0"` {
				r.ver_ok = true
			}
		case "id":
			if r.has_id {
				return false, Decode_Error.Invalid_Envelope
			}
			r.has_id = true
			r.id_span = span
		case "error":
			if r.has_err {
				return false, Decode_Error.Invalid_Envelope
			}
			r.has_err = true
			r.err_span = span
		case "result":
			if r.has_res {
				return false, Decode_Error.Invalid_Envelope
			}
			r.has_res = true
			r.res_span = span
		}
	}
}

// response_finalize applies the version, id, result and error rules to the spans.
@(private, require_results)
response_finalize :: proc(r: ^Response_Reader) -> (id: Maybe(u64), rerr: Maybe(Rpc_Error), err: Error) {
	if !r.has_ver || !r.ver_ok || !r.has_id {
		return nil, nil, Decode_Error.Invalid_Envelope
	}
	data := string(r.cursor.src)
	id_raw := data[r.id_span.start:r.id_span.end]
	if id_raw != "null" {
		v, ok := parse_u64_raw(id_raw)
		if !ok {
			return nil, nil, Decode_Error.Invalid_Id
		}
		id = v
	}
	has_error_obj := r.has_err && data[r.err_span.start:r.err_span.end] != "null"
	if has_error_obj && r.has_res {
		return nil, nil, Decode_Error.Invalid_Envelope
	}
	if has_error_obj {
		parsed, perr := parse_error_object(data, r.err_span, r.allocator)
		if perr != .None {
			return nil, nil, perr
		}
		rerr = parsed
		return id, rerr, nil
	}
	if !r.has_res {
		return nil, nil, Decode_Error.Invalid_Envelope
	}
	return id, nil, nil
}

@(private, require_results)
response_expected_error :: #force_inline proc(
	id: Maybe(u64),
	rerr: Maybe(Rpc_Error),
	expected_id: u64,
	allocator: runtime.Allocator,
) -> Error {
	if e, has := rerr.?; has {
		if v, ok := id.?; !ok || v != expected_id {
			err: Error = e
			error_destroy(&err, allocator)
			return Decode_Error.Invalid_Id
		}
		return Error(e)
	}
	return nil
}

// response_open validates the envelope prefix up to the result value and
// leaves cursor at its start. An RPC error response is returned as today's
// owned Error. Call response_close after decoding the result.
@(require_results)
response_open_into :: proc(
	r: ^Response_Reader,
	reply: string,
	expected_id: u64,
	allocator: runtime.Allocator,
) -> Error {
	if serr := response_setup(r, reply, expected_id, allocator); serr != nil {
		return serr
	}
	found, serr := response_scan_fields(r, true)
	if serr != nil {
		return serr
	}
	if found {
		return nil
	}
	id, rerr, ferr := response_finalize(r)
	if ferr != nil {
		return ferr
	}
	if er := response_expected_error(id, rerr, expected_id, allocator); er != nil {
		return er
	}
	return Decode_Error.Invalid_Envelope
}

@(require_results)
response_open :: proc(reply: string, expected_id: u64, allocator := context.allocator) -> (r: Response_Reader, err: Error) {
	local: Response_Reader = ---
	if oerr := response_open_into(&local, reply, expected_id, allocator); oerr != nil {
		return {}, oerr
	}
	return local, nil
}

// response_result_done records that the caller decoded the result and leaves
// cursor at the end of the result value.
response_result_done :: #force_inline proc(r: ^Response_Reader, cursor: njson.Cursor) {
	r.cursor = cursor
	r.cursor.depth = r.result_depth
	r.cursor.max_depth = r.envelope_depth
	r.res_span.end = cursor.pos
	r.result_consumed = true
}

// response_result_length returns the raw result value length after close.
@(require_results)
response_result_length :: #force_inline proc(r: ^Response_Reader) -> int {
	if r.res_span.end < r.res_span.start {
		return 0
	}
	return r.res_span.end - r.res_span.start
}

// response_close validates the rest of the envelope after the result decode
// (or skips and validates the full result when the decode failed).
@(require_results)
response_close :: proc(r: ^Response_Reader) -> Error {
	if r == nil {
		return Decode_Error.Invalid_Envelope
	}
	fast_closed := false
	if !r.result_consumed {
		r.cursor.pos = r.res_span.start
		r.cursor.depth = r.result_depth
		if serr := njson.cursor_skip(&r.cursor); serr.code != .None {
			return Decode_Error.Invalid_Json
		}
		r.res_span.end = r.cursor.pos
		r.result_consumed = true
	} else {
		r.res_span.end = r.cursor.pos
		njson.cursor_skip_ws(&r.cursor)
		if r.cursor.pos < len(r.cursor.src) && r.cursor.src[r.cursor.pos] == '}' {
			r.cursor.pos += 1
			if r.cursor.depth > 0 {
				r.cursor.depth -= 1
			}
			if terr := njson.cursor_finish_trailing(&r.cursor); terr.code != .None {
				return Decode_Error.Invalid_Json
			}
			fast_closed = true
		}
	}
	if !fast_closed {
		if _, serr := response_scan_fields(r, false); serr != nil {
			return serr
		}
	}
	id, rerr, ferr := response_finalize(r)
	if ferr != nil {
		return ferr
	}
	if e, has := rerr.?; has {
		err: Error = e
		error_destroy(&err, r.allocator)
		return Decode_Error.Invalid_Envelope
	}
	if v, ok := id.?; !ok || v != r.expected_id {
		return Decode_Error.Invalid_Id
	}
	return nil
}
