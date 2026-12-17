// Package-internal Layer 1 helpers: issue sinks, paths, presence and target access.
package valo

import "base:runtime"

// Issue_Sink collects issues either into a caller buffer or an allocator-owned report.
@(private)
Issue_Sink :: struct {
	alloc_mode:    bool,
	issues_buf:    []Issue,
	scratch:       []u8,
	scratch_pos:   int,
	count:         int,
	overflowed:    bool,
	allocator:     runtime.Allocator,
	owned_issues:  [dynamic]Issue,
	owned_strings: [dynamic]string,
	keep_scratch:  bool,
}

// sink_init_into creates a zero-allocation sink over caller-owned buffers.
@(private)
sink_init_into :: proc(issues_buf: []Issue, scratch: []u8) -> Issue_Sink {
	return Issue_Sink{issues_buf = issues_buf, scratch = scratch, keep_scratch = true}
}

// sink_init_alloc creates an allocator-backed sink with owned issues and paths.
@(private)
sink_init_alloc :: proc(allocator := context.allocator) -> Issue_Sink {
	sink := Issue_Sink{alloc_mode = true, allocator = allocator}
	sink.owned_issues.allocator = allocator
	sink.owned_strings.allocator = allocator
	return sink
}

// sink_alloc_bytes reserves bytes from scratch or allocator-owned storage.
@(private, require_results)
sink_alloc_bytes :: proc(sink: ^Issue_Sink, n: int) -> ([]u8, bool) {
	if n < 0 {
		return nil, false
	}
	if len(sink.scratch) == 0 && n == 0 {
		return nil, true
	}
	if !sink.alloc_mode {
		if n > len(sink.scratch) || sink.scratch_pos > len(sink.scratch) - n {
			sink.overflowed = true
			return nil, false
		}
		buf := sink.scratch[sink.scratch_pos:sink.scratch_pos + n]
		sink.scratch_pos += n
		return buf, true
	}
	bytes, err := make([]u8, n, sink.allocator)
	if err != nil {
		sink.overflowed = true
		return nil, false
	}
	s := string(bytes)
	if _, aerr := append(&sink.owned_strings, s); aerr != nil {
		delete(s, sink.allocator)
		sink.overflowed = true
		return nil, false
	}
	return bytes, true
}

// write_index_fwd writes a decimal index into buf and returns bytes written.
@(private, require_results)
write_index_fwd :: proc(buf: []u8, index: int) -> int {
	pos := 0
	mag: u64
	if index < 0 {
		buf[pos] = '-'
		pos += 1
		mag = u64(-(i64(index) + 1)) + 1
	} else {
		mag = u64(index)
	}
	tmp: [24]u8
	n := 0
	for mag > 0 {
		tmp[n] = u8('0' + mag % 10)
		mag /= 10
		n += 1
	}
	if n == 0 {
		tmp[0] = '0'
		n = 1
	}
	for i := n - 1; i >= 0; i -= 1 {
		buf[pos] = tmp[i]
		pos += 1
	}
	return pos
}

// index_len returns the formatted byte length of a decimal index.
@(private, require_results)
index_len :: proc(index: int) -> int {
	mag: u64
	n := 1
	if index < 0 {
		n += 1
		mag = u64(-(i64(index) + 1)) + 1
	} else {
		mag = u64(index)
	}
	for mag >= 10 {
		mag /= 10
		n += 1
	}
	return n
}

// sink_join_name joins a parent path and a field name, zero-copy at the root.
@(private, require_results)
sink_join_name :: proc(sink: ^Issue_Sink, prefix, name: string) -> string {
	if len(prefix) == 0 {
		return name
	}
	total := len(prefix) + 1 + len(name)
	buf, ok := sink_alloc_bytes(sink, total)
	if !ok {
		return ""
	}
	copy(buf[:len(prefix)], prefix)
	buf[len(prefix)] = '.'
	copy(buf[len(prefix) + 1:], name)
	return string(buf)
}

// sink_join_index joins a parent path and an array index as "prefix[i]".
@(private, require_results)
sink_join_index :: proc(sink: ^Issue_Sink, prefix: string, index: int) -> string {
	digits := index_len(index)
	if len(prefix) == 0 {
		buf, ok := sink_alloc_bytes(sink, digits + 2)
		if !ok {
			return ""
		}
		buf[0] = '['
		_ = write_index_fwd(buf[1:], index)
		buf[digits + 1] = ']'
		return string(buf)
	}
	total := len(prefix) + digits + 2
	buf, ok := sink_alloc_bytes(sink, total)
	if !ok {
		return ""
	}
	copy(buf[:len(prefix)], prefix)
	buf[len(prefix)] = '['
	_ = write_index_fwd(buf[len(prefix) + 1:], index)
	buf[len(prefix) + digits + 1] = ']'
	return string(buf)
}

@(private)
sink_join_path :: proc {
	sink_join_name,
	sink_join_index,
}

// sink_push stores one failure after resolving its message.
@(private)
sink_push :: proc(sink: ^Issue_Sink, path: string, err: Pipe_Error, opts: Options) -> (stop: bool) {
	issue := Issue{
		path         = path,
		code         = err.code,
		limit_i64    = err.limit_i64,
		limit_hi_i64 = err.limit_hi_i64,
		limit_u64    = err.limit_u64,
		limit_hi_u64 = err.limit_hi_u64,
		limit_f64    = err.limit_f64,
		limit_hi_f64 = err.limit_hi_f64,
	}
	msg := err.message
	if len(msg) == 0 && opts.format_msg != nil {
		msg = opts.format_msg(issue, opts.user_data)
	}
	if len(msg) == 0 {
		msg = default_message(err.code)
	}
	issue.message = msg
	if sink.alloc_mode {
		if _, aerr := append(&sink.owned_issues, issue); aerr != nil {
			sink.overflowed = true
		}
	} else if sink.count < len(sink.issues_buf) {
		sink.issues_buf[sink.count] = issue
		sink.count += 1
	} else {
		sink.overflowed = true
	}
	return .Fail_Fast in opts.flags
}

// sink_finish converts sink state into a Report without freeing owned storage.
@(private)
sink_finish :: proc(sink: ^Issue_Sink) -> Report {
	r: Report
	if sink.alloc_mode {
		r.owned_issues = sink.owned_issues
		r.owned_strings = sink.owned_strings
		r.allocator = sink.allocator
		sink.owned_issues = {}
		sink.owned_strings = {}
		r.issues = r.owned_issues[:]
		r.overflowed = sink.overflowed
		r.ok = len(r.issues) == 0 && !r.overflowed
		return r
	}
	r.issues = sink.issues_buf[:sink.count]
	r.overflowed = sink.overflowed
	r.ok = sink.count == 0 && !sink.overflowed
	return r
}

@(private, require_results)
has_prefix_str :: proc "contextless" (s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

@(private, require_results)
has_suffix_str :: proc "contextless" (s, suffix: string) -> bool {
	return len(s) >= len(suffix) && s[len(s) - len(suffix):] == suffix
}

@(private, require_results)
contains_str :: proc "contextless" (s, needle: string) -> bool {
	if len(needle) == 0 {
		return true
	}
	if len(needle) > len(s) {
		return false
	}
	limit := len(s) - len(needle)
	for i := 0; i <= limit; i += 1 {
		if s[i:i + len(needle)] == needle {
			return true
		}
	}
	return false
}

@(private, require_results)
is_finite_f64 :: proc "contextless" (value: f64) -> bool {
	// Value-only 8-byte IEEE-754 bit inspection: NaN and Inf have all-ones exponents.
	bits := transmute(u64)value
	return (bits & 0x7FF0_0000_0000_0000) != 0x7FF0_0000_0000_0000
}

@(private)
str_fail :: proc(steps: []Str_Step, idx: int, step_msg: string, err: ^Pipe_Error) {
	if len(step_msg) > 0 {
		err.message = step_msg
	}
	for j := idx + 1; j < len(steps); j += 1 {
		handled := true
		next := steps[j]
		if m, ok_step := next.(Step_Msg); ok_step {
			if len(m.msg) > 0 {
				err.message = m.msg
			}
		} else if m, ok_req := next.(Required_Msg); ok_req {
			if err.code == .Required && len(m.msg) > 0 {
				err.message = m.msg
			}
		} else if m, ok_type := next.(Type_Msg); ok_type {
			if err.code == .Wrong_Type && len(m.msg) > 0 {
				err.message = m.msg
			}
		} else if m, ok_email := next.(Email_Msg); ok_email {
			if err.code == .Invalid_Email && len(m.msg) > 0 {
				err.message = m.msg
			}
		} else if m, ok_url := next.(Url_Msg); ok_url {
			if err.code == .Invalid_Url && len(m.msg) > 0 {
				err.message = m.msg
			}
		} else if m, ok_uuid := next.(Uuid_Msg); ok_uuid {
			if err.code == .Invalid_Uuid && len(m.msg) > 0 {
				err.message = m.msg
			}
		} else {
			handled = false
		}
		if !handled {
			break
		}
	}
}

@(private)
int_fail :: proc(steps: []Int_Step, idx: int, step_msg: string, err: ^Pipe_Error) {
	if len(step_msg) > 0 {
		err.message = step_msg
	}
	if idx + 1 < len(steps) {
		if m, ok := steps[idx + 1].(Step_Msg); ok && len(m.msg) > 0 {
			err.message = m.msg
		}
	}
}

@(private)
uint_fail :: proc(steps: []Uint_Step, idx: int, step_msg: string, err: ^Pipe_Error) {
	if len(step_msg) > 0 {
		err.message = step_msg
	}
	if idx + 1 < len(steps) {
		if m, ok := steps[idx + 1].(Step_Msg); ok && len(m.msg) > 0 {
			err.message = m.msg
		}
	}
}

@(private)
float_fail :: proc(steps: []Float_Step, idx: int, step_msg: string, err: ^Pipe_Error) {
	if len(step_msg) > 0 {
		err.message = step_msg
	}
	if idx + 1 < len(steps) {
		if m, ok := steps[idx + 1].(Step_Msg); ok && len(m.msg) > 0 {
			err.message = m.msg
		}
	}
}

@(private)
bool_fail :: proc(steps: []Bool_Step, idx: int, step_msg: string, err: ^Pipe_Error) {
	if len(step_msg) > 0 {
		err.message = step_msg
	}
	if idx + 1 < len(steps) {
		if m, ok := steps[idx + 1].(Step_Msg); ok && len(m.msg) > 0 {
			err.message = m.msg
		}
	}
}

@(private, require_results)
uint_action_error :: proc(action: Uint_Action, val: u64) -> Pipe_Error {
	switch action {
	case .Required, .Optional, .Nullable:
	case .Positive:
		if val == 0 {
			return Pipe_Error{code = .Min, limit_u64 = 1}
		}
	}
	return {}
}

@(private, require_results)
float_action_error :: proc(action: Float_Action, val: f64) -> Pipe_Error {
	switch action {
	case .Required, .Optional, .Nullable:
	case .Finite:
		if !is_finite_f64(val) {
			return Pipe_Error{code = .Not_Finite}
		}
	case .Positive:
		if !(val > 0) {
			return Pipe_Error{code = .Gt, limit_f64 = 0}
		}
	case .Non_Negative:
		if !(val >= 0) {
			return Pipe_Error{code = .Min, limit_f64 = 0}
		}
	case .Negative:
		if !(val < 0) {
			return Pipe_Error{code = .Lt, limit_f64 = 0}
		}
	}
	return {}
}

// read_signed_target reads a signed scalar target with width safety.
@(private, require_results)
read_signed_target :: proc(target: rawptr, kind: Target_Kind) -> (i64, bool) {
	if target == nil {
		return 0, false
	}
	#partial switch kind {
	case .I8:
		return i64((cast(^i8)target)^), true
	case .I16:
		return i64((cast(^i16)target)^), true
	case .I32:
		return i64((cast(^i32)target)^), true
	case .I64:
		return (cast(^i64)target)^, true
	case .Int:
		return i64((cast(^int)target)^), true
	case:
		return 0, false
	}
}

// read_unsigned_target reads an unsigned scalar target with width safety.
@(private, require_results)
read_unsigned_target :: proc(target: rawptr, kind: Target_Kind) -> (u64, bool) {
	if target == nil {
		return 0, false
	}
	#partial switch kind {
	case .U8:
		return u64((cast(^u8)target)^), true
	case .U16:
		return u64((cast(^u16)target)^), true
	case .U32:
		return u64((cast(^u32)target)^), true
	case .U64:
		return (cast(^u64)target)^, true
	case .Uint:
		return u64((cast(^uint)target)^), true
	case:
		return 0, false
	}
}

// read_float_target reads a float target as f64.
@(private, require_results)
read_float_target :: proc(target: rawptr, kind: Target_Kind) -> (f64, bool) {
	if target == nil {
		return 0, false
	}
	#partial switch kind {
	case .F32:
		return f64((cast(^f32)target)^), true
	case .F64:
		return (cast(^f64)target)^, true
	case:
		return 0, false
	}
}

// write_signed_target narrows and stores a signed value into a scalar target.
@(private, require_results)
write_signed_target :: proc(target: rawptr, kind: Target_Kind, value: i64) -> bool {
	if target == nil {
		return false
	}
	#partial switch kind {
	case .I8:
		v, ok := narrow_i8(value)
		if !ok {
			return false
		}
		(cast(^i8)target)^ = v
	case .I16:
		v, ok := narrow_i16(value)
		if !ok {
			return false
		}
		(cast(^i16)target)^ = v
	case .I32:
		v, ok := narrow_i32(value)
		if !ok {
			return false
		}
		(cast(^i32)target)^ = v
	case .I64:
		(cast(^i64)target)^ = value
	case .Int:
		v, ok := narrow_int(value)
		if !ok {
			return false
		}
		(cast(^int)target)^ = v
	case:
		return false
	}
	return true
}

// write_unsigned_target narrows and stores an unsigned value into a scalar target.
@(private, require_results)
write_unsigned_target :: proc(target: rawptr, kind: Target_Kind, value: u64) -> bool {
	if target == nil {
		return false
	}
	#partial switch kind {
	case .U8:
		v, ok := narrow_u8(value)
		if !ok {
			return false
		}
		(cast(^u8)target)^ = v
	case .U16:
		v, ok := narrow_u16(value)
		if !ok {
			return false
		}
		(cast(^u16)target)^ = v
	case .U32:
		v, ok := narrow_u32(value)
		if !ok {
			return false
		}
		(cast(^u32)target)^ = v
	case .U64:
		(cast(^u64)target)^ = value
	case .Uint:
		v, ok := narrow_uint(value)
		if !ok {
			return false
		}
		(cast(^uint)target)^ = v
	case:
		return false
	}
	return true
}

// write_float_target narrows finite or infinite values safely and stores them.
@(private, require_results)
write_float_target :: proc(target: rawptr, kind: Target_Kind, value: f64) -> bool {
	if target == nil {
		return false
	}
	#partial switch kind {
	case .F32:
		v, ok := narrow_f32(value)
		if !ok {
			return false
		}
		(cast(^f32)target)^ = v
	case .F64:
		(cast(^f64)target)^ = value
	case:
		return false
	}
	return true
}
