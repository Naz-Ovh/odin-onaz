// Shared single-pass JSON parsing context, scalar readers and step helpers.
package valo

import "base:runtime"
import "onaz:encoding/njson"

@(private)
Parse_Ctx :: struct {
	sink:       ^Issue_Sink,
	opts:       Options,
	alloc_mode: bool,
	tmp:        [dynamic]u8,
	xform:      [dynamic]u8,
}

@(private)
parse_ctx_init :: proc(sink: ^Issue_Sink, opts: Options) -> Parse_Ctx {
	out := Parse_Ctx{sink = sink, opts = opts, alloc_mode = sink.alloc_mode}
	if out.alloc_mode {
		out.tmp.allocator = sink.allocator
		out.xform.allocator = sink.allocator
	}
	return out
}

@(private)
parse_ctx_destroy :: proc(ctx: ^Parse_Ctx) {
	if ctx.alloc_mode {
		delete(ctx.tmp)
		delete(ctx.xform)
	}
}

@(private)
no_grow_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	_ = allocator_data
	_ = mode
	_ = size
	_ = alignment
	_ = old_memory
	_ = old_size
	_ = location
	return nil, .Out_Of_Memory
}

@(private)
no_grow_allocator :: proc() -> runtime.Allocator {
	return runtime.Allocator{procedure = no_grow_allocator_proc}
}

@(private, require_results)
njson_error_to_pipe :: proc(err: njson.Error, alloc_mode: bool) -> Pipe_Error {
	if err.code == .No_Mem {
		return Pipe_Error{code = .Out_Of_Memory if alloc_mode else .Scratch_Too_Small}
	}
	return Pipe_Error{code = .Syntax}
}

@(private)
Seen_Bits :: struct {
	bits: [4]u64,
}

@(private)
seen_set :: proc(seen: ^Seen_Bits, index: int) {
	if index >= 0 && index < 256 {
		seen.bits[index >> 6] |= u64(1) << uint(index & 63)
	}
}

@(private, require_results)
seen_get :: proc(seen: ^Seen_Bits, index: int) -> bool {
	if index < 0 || index >= 256 {
		return false
	}
	return (seen.bits[index >> 6] & (u64(1) << uint(index & 63))) != 0
}

@(private, require_results)
sink_issue_total :: proc(sink: ^Issue_Sink) -> int {
	if sink.alloc_mode {
		return len(sink.owned_issues)
	}
	return sink.count
}

@(private, require_results)
ctx_next_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	first: ^bool,
) -> (key: string, has_more: bool, err: njson.Error) {
	if ctx.alloc_mode {
		clear(&ctx.tmp)
		return njson.cursor_next_field(c, first, &ctx.tmp)
	}
	rem := ctx.sink.scratch[ctx.sink.scratch_pos:]
	raw := runtime.Raw_Dynamic_Array{
		data      = rawptr(raw_data(rem)),
		len       = 0,
		cap       = len(rem),
		allocator = no_grow_allocator(),
	}
	dyn := cast(^[dynamic]u8)&raw
	key_out, more, nerr := njson.cursor_next_field(c, first, dyn)
	if nerr.code == .None && raw.len > 0 {
		ctx.sink.scratch_pos += raw.len
	}
	return key_out, more, nerr
}

@(private, require_results)
ctx_read_string_value :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	field: ^Field,
) -> (s: string, escaped: bool, perr: Pipe_Error) {
	kind, kerr := njson.cursor_peek_kind(c)
	if kerr.code != .None {
		return "", false, Pipe_Error{code = .Syntax}
	}
	if kind != .String {
		perr = Pipe_Error{code = .Wrong_Type, message = field_type_msg(field)}
		if .Fail_Fast not_in ctx.opts.flags {
			if serr := njson.cursor_skip(c); serr.code != .None {
				return "", false, Pipe_Error{code = .Syntax}
			}
		}
		return
	}
	if ctx.alloc_mode {
		clear(&ctx.tmp)
		out, was_escaped, nerr := njson.cursor_read_string(c, &ctx.tmp)
		if nerr.code != .None {
			perr = njson_error_to_pipe(nerr, true)
			if nerr.code == .No_Mem && .Fail_Fast not_in ctx.opts.flags {
				if serr := njson.cursor_skip(c); serr.code != .None {
					perr.code = .Syntax
				}
			}
			return "", false, perr
		}
		return out, was_escaped, {}
	}
	rem := ctx.sink.scratch[ctx.sink.scratch_pos:]
	raw := runtime.Raw_Dynamic_Array{
		data      = rawptr(raw_data(rem)),
		len       = 0,
		cap       = len(rem),
		allocator = no_grow_allocator(),
	}
	dyn := cast(^[dynamic]u8)&raw
	out, was_escaped, nerr := njson.cursor_read_string(c, dyn)
	if nerr.code != .None {
		perr = njson_error_to_pipe(nerr, false)
		if nerr.code == .No_Mem && .Fail_Fast not_in ctx.opts.flags {
			if serr := njson.cursor_skip(c); serr.code != .None {
				perr.code = .Syntax
			}
		}
		return "", false, perr
	}
	if was_escaped {
		ctx.sink.scratch_pos += len(out)
	}
	return out, was_escaped, {}
}

@(private, require_results)
ctx_run_str_pipe :: proc(
	ctx: ^Parse_Ctx,
	val: string,
	steps: []Str_Step,
) -> (out: string, perr: Pipe_Error, transformed: bool) {
	if ctx.alloc_mode {
		if aerr := resize(&ctx.xform, len(val)); aerr != .None {
			return val, Pipe_Error{code = .Out_Of_Memory}, false
		}
		scratch := ctx.xform[:]
		o, e := run_str_pipe(val, steps, scratch, ctx.opts.flags)
		if e.code != .None {
			return o, e, false
		}
		return o, e, o != val && string_in_bytes(o, scratch)
	}
	scratch := ctx.sink.scratch[ctx.sink.scratch_pos:]
	o, e := run_str_pipe(val, steps, scratch, ctx.opts.flags)
	if e.code != .None {
		return o, e, false
	}
	if o != val && string_in_bytes(o, scratch) {
		offset := int(uintptr(raw_data(o)) - uintptr(raw_data(scratch)))
		ctx.sink.scratch_pos += offset + len(o)
		return o, e, true
	}
	return o, e, false
}

@(private, require_results)
store_string_target :: proc(
	ctx: ^Parse_Ctx,
	dst: ^string,
	out: string,
	escaped: bool,
	transformed: bool,
) -> Pipe_Error {
	if dst == nil {
		return {}
	}
	if ctx.alloc_mode && (escaped || transformed) {
		bytes, ok := sink_alloc_bytes(ctx.sink, len(out))
		if !ok {
			return Pipe_Error{code = .Out_Of_Memory}
		}
		if len(out) > 0 {
			copy(bytes, transmute([]u8)out)
		}
		dst^ = string(bytes)
		return {}
	}
	dst^ = out
	return {}
}

@(private, require_results)
steps_required_msg :: proc(steps: []$T) -> (found: bool, msg: string) {
	for step in steps {
		#partial switch s in step {
		case Required_Msg:
			found = true
			if len(s.msg) > 0 {
				msg = s.msg
			}
		}
	}
	return
}

@(private, require_results)
field_required_status :: proc(f: ^Field) -> (required: bool, msg: string) {
	req, _, req_msg, _ := field_presence(f)
	has, has_msg := false, ""
	switch &spec in f.spec {
	case Str_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Int_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Uint_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Float_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Bool_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Str_Array_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Object_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	case Array_Of_Spec:
		has, has_msg = steps_required_msg(spec.steps.data[:spec.steps.len])
	}
	if req {
		if len(req_msg) > 0 {
			return true, req_msg
		}
		if has {
			return true, has_msg
		}
		return true, ""
	}
	if has {
		return true, has_msg
	}
	return false, ""
}

@(private)
field_apply_default :: proc(f: ^Field) -> bool {
	#partial switch &spec in f.spec {
	case Str_Spec:
		for step in spec.steps.data[:spec.steps.len] {
			if d, ok := step.(Default_Str); ok {
				if f.target != nil {
					(cast(^string)f.target)^ = d.value
				}
				return true
			}
		}
	case Int_Spec:
		for step in spec.steps.data[:spec.steps.len] {
			if d, ok := step.(Default_I64); ok {
				if f.target != nil {
					_ = write_signed_target(f.target, f.kind, d.value)
				}
				return true
			}
		}
	case Uint_Spec:
		for step in spec.steps.data[:spec.steps.len] {
			if d, ok := step.(Default_U64); ok {
				if f.target != nil {
					_ = write_unsigned_target(f.target, f.kind, d.value)
				}
				return true
			}
			if d, ok := step.(Default_I64); ok {
				if f.target != nil && d.value >= 0 {
					_ = write_unsigned_target(f.target, f.kind, u64(d.value))
				}
				return true
			}
		}
	case Float_Spec:
		for step in spec.steps.data[:spec.steps.len] {
			if d, ok := step.(Default_F64); ok {
				if f.target != nil {
					_ = write_float_target(f.target, f.kind, d.value)
				}
				return true
			}
			if d, ok := step.(Default_I64); ok {
				if f.target != nil {
					_ = write_float_target(f.target, f.kind, f64(d.value))
				}
				return true
			}
		}
	case Bool_Spec:
		for step in spec.steps.data[:spec.steps.len] {
			if d, ok := step.(Default_Bool); ok {
				if f.target != nil {
					(cast(^bool)f.target)^ = d.value
				}
				return true
			}
		}
	}
	return false
}
