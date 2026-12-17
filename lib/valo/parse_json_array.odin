// Streaming primitive-array decoding and element validation helpers.
package valo

import "core:mem"
import "onaz:encoding/njson"


@(private, require_results)
kind_is_slice_or_dyn :: proc(kind: Target_Kind) -> bool {
	k := int(kind)
	if k >= int(Target_Kind.Slice_String) && k <= int(Target_Kind.Slice_F64) {
		return true
	}
	return k >= int(Target_Kind.Dyn_String) && k <= int(Target_Kind.Dyn_F64)
}


@(private, require_results)
array_elem_base :: proc(f: ^Field) -> Target_Kind {
	if f.kind != .Array_Of_Pure {
		return base_scalar_kind(f.kind)
	}
	#partial switch &spec in f.spec {
	case Str_Array_Spec:
		return .String
	case Int_Array_Spec:
		return .I64
	case Uint_Array_Spec:
		return .U64
	case Float_Array_Spec:
		return .F64
	case Bool_Array_Spec:
		return .Bool
	}
	return .None
}


@(private, require_results)
array_elem_str :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	slot: rawptr,
	steps: []Str_Array_Step,
) -> Pipe_Error {
	raw, escaped, perr := ctx_read_string_value(ctx, c, nil)
	if perr.code != .None {
		return perr
	}
	out := raw
	transformed := false
	for step in steps {
		#partial switch s in step {
		case Each_Str:
			e := s
			next, xerr, t := ctx_run_str_pipe(ctx, out, e.steps.data[:e.steps.len])
			if xerr.code != .None {
				return xerr
			}
			out = next
			if t {
				transformed = true
			}
		}
	}
	if slot != nil {
		return store_string_target(ctx, cast(^string)slot, out, escaped, transformed)
	}
	return {}
}

@(private, require_results)
array_elem_int :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	base: Target_Kind,
	slot: rawptr,
	steps: []Int_Array_Step,
) -> Pipe_Error {
	val, perr := read_i64_value(ctx, c, nil)
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Int:
			e := s
			err := run_i64_pipe(val, e.steps.data[:e.steps.len])
			if err.code != .None {
				return err
			}
		}
	}
	if !signed_fits_kind(base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	if slot != nil && !write_signed_target(slot, base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	return {}
}

@(private, require_results)
array_elem_uint :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	base: Target_Kind,
	slot: rawptr,
	steps: []Uint_Array_Step,
) -> Pipe_Error {
	val, perr := read_u64_value(ctx, c, nil)
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Uint:
			e := s
			err := run_u64_pipe(val, e.steps.data[:e.steps.len])
			if err.code != .None {
				return err
			}
		}
	}
	if !unsigned_fits_kind(base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	if slot != nil && !write_unsigned_target(slot, base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	return {}
}

@(private, require_results)
array_elem_float :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	base: Target_Kind,
	slot: rawptr,
	steps: []Float_Array_Step,
) -> Pipe_Error {
	val, perr := read_f64_value(ctx, c, nil)
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Float:
			e := s
			err := run_f64_pipe(val, e.steps.data[:e.steps.len])
			if err.code != .None {
				return err
			}
		}
	}
	if !float_fits_kind(base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	if slot != nil && !write_float_target(slot, base, val) {
		return Pipe_Error{code = .Out_Of_Range}
	}
	return {}
}

@(private, require_results)
array_elem_bool :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	slot: rawptr,
	steps: []Bool_Array_Step,
) -> Pipe_Error {
	val, perr := read_bool_value(ctx, c, nil)
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Bool:
			e := s
			err := run_bool_pipe(val, e.steps.data[:e.steps.len])
			if err.code != .None {
				return err
			}
		}
	}
	if slot != nil {
		(cast(^bool)slot)^ = val
	}
	return {}
}

@(private, require_results)
array_prepare_slot :: proc(
	ctx: ^Parse_Ctx,
	link: ^Path_Link,
	stage: ^Array_Stage,
	index, stride: int,
	overflow_reported: ^bool,
) -> (slot: rawptr, stop: bool, failed: bool) {
	if stage.kind == .Ops {
		ptr, ok := stage.ops.push_item(&stage.buf, ctx.sink.allocator)
		if !ok {
			_ = push_pipe(ctx, link, Pipe_Error{code = .Out_Of_Memory})
			return nil, true, true
		}
		return ptr, false, false
	}
	if stage.kind != .Raw {
		return nil, false, false
	}
	if index < stage.raw_max {
		return rawptr(uintptr(stage.raw_ptr) + uintptr(index * stride)), false, false
	}
	if overflow_reported^ {
		return nil, false, true
	}
	overflow_reported^ = true
	if stage.is_fixed {
		stop = push_pipe(ctx, link, Pipe_Error{code = .Fixed_Len_Mismatch})
	} else {
		stop = push_pipe(ctx, link, Pipe_Error{code = .Scratch_Too_Small})
	}
	return nil, stop, true
}

@(private, require_results)
array_parse_elem :: proc(
	$CAT: int,
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	base: Target_Kind,
	slot: rawptr,
	steps: []$T,
) -> Pipe_Error {
	when CAT == 0 {
		return array_elem_str(ctx, c, slot, steps)
	} else when CAT == 1 {
		return array_elem_int(ctx, c, base, slot, steps)
	} else when CAT == 2 {
		return array_elem_uint(ctx, c, base, slot, steps)
	} else when CAT == 3 {
		return array_elem_float(ctx, c, base, slot, steps)
	} else {
		return array_elem_bool(ctx, c, slot, steps)
	}
}

@(private, require_results)
array_stage_duplicate :: proc(stage: ^Array_Stage, base: Target_Kind, count: int) -> bool {
	n := count
	data_ptr: rawptr
	if stage.kind == .Ops {
		data_ptr = stage.buf.data
		if n > stage.buf.len {
			n = stage.buf.len
		}
	} else if stage.kind == .Raw {
		data_ptr = stage.raw_ptr
		if n > stage.raw_max {
			n = stage.raw_max
		}
	}
	if data_ptr == nil {
		return false
	}
	return array_has_duplicate(data_ptr, base, n)
}

@(private, require_results)
array_check_fixed_len :: proc(
	ctx: ^Parse_Ctx,
	link: ^Path_Link,
	steps: []$T,
	rule_failed: bool,
) -> bool {
	has_exact, _ := array_steps_exact_len(steps)
	if !(has_exact && rule_failed) {
		return push_pipe(ctx, link, Pipe_Error{code = .Fixed_Len_Mismatch})
	}
	return false
}

@(private)
array_commit_stage :: proc(stage: ^Array_Stage, f: ^Field, count, stride: int) {
	if stage.kind == .Ops {
		stage.ops.commit_buf(f.target, &stage.buf)
	} else if stage.kind == .Raw && f.target != nil {
		if count > 0 {
			mem.copy(f.target, stage.raw_ptr, count * stride)
		}
		if f.fixed_len > count {
			rest := uintptr(f.target) + uintptr(count * stride)
			mem.zero(rawptr(rest), (f.fixed_len - count) * stride)
		}
	}
	array_stage_free_raw(stage)
}

@(private, require_results)
parse_array_core :: proc(
	$CAT: int,
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
	steps: []$T,
) -> bool {
	base := array_elem_base(f)
	stride := scalar_stride(base)
	need_unique := array_steps_need_unique(steps)
	stack_words: [1024]u64
	stage, stage_err := array_stage_init(
		ctx, f, base, stride, need_unique, rawptr(&stack_words), size_of(stack_words),
	)
	if stage_err.code != .None {
		if push_pipe(ctx, link, stage_err) {
			return true
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			return push_syntax(ctx, link)
		}
		return false
	}
	if enter_err := njson.cursor_enter_array(c); enter_err.code != .None {
		array_stage_abort(&stage)
		return push_syntax(ctx, link)
	}
	first := true
	count := 0
	array_failed := false
	overflow_reported := false
	for {
		more, eerr := njson.cursor_next_elem(c, &first)
		if eerr.code != .None {
			array_stage_abort(&stage)
			return push_syntax(ctx, link)
		}
		if !more {
			break
		}
		elem_link := Path_Link{parent = link, index = count, is_index = true}
		slot, slot_stop, slot_failed := array_prepare_slot(
			ctx, link, &stage, count, stride, &overflow_reported,
		)
		if slot_failed {
			array_failed = true
		}
		if slot_stop {
			array_stage_abort(&stage)
			return true
		}
		perr := array_parse_elem(CAT, ctx, c, base, slot, steps)
		if perr.code != .None {
			array_failed = true
			stop_err := push_pipe(ctx, &elem_link, perr)
			if perr.code == .Syntax || stop_err {
				array_stage_abort(&stage)
				return true
			}
		}
		count += 1
	}
	duplicate := false
	rule_stop, rule_failed := false, false
	if !overflow_reported {
		if need_unique && !array_failed {
			duplicate = array_stage_duplicate(&stage, base, count)
		}
		rule_stop, rule_failed = apply_array_rules(ctx, steps, link, count, duplicate)
	}
	if rule_failed {
		array_failed = true
	}
	if rule_stop {
		array_stage_abort(&stage)
		return true
	}
	if stage.is_fixed && !overflow_reported && count != f.fixed_len {
		if array_check_fixed_len(ctx, link, steps, rule_failed) {
			array_stage_abort(&stage)
			return true
		}
		array_failed = true
	}
	if array_failed {
		array_stage_abort(&stage)
		return false
	}
	array_commit_stage(&stage, f, count, stride)
	return false
}

@(private, require_results)
parse_primitive_array_field :: proc(
	ctx: ^Parse_Ctx,
	c: ^njson.Cursor,
	f: ^Field,
	link: ^Path_Link,
) -> bool {
	kind, proceed, stop := field_precheck(ctx, c, link, f)
	if !proceed {
		return stop
	}
	if kind != .Array {
		return wrong_type_and_skip(ctx, c, link, field_type_msg(f))
	}
	if !ctx.alloc_mode && f.target != nil && kind_is_slice_or_dyn(f.kind) {
		if push_pipe(ctx, link, Pipe_Error{code = .Out_Of_Memory}) {
			return true
		}
		if serr := njson.cursor_skip(c); serr.code != .None {
			return push_syntax(ctx, link)
		}
		return false
	}
	#partial switch &spec in f.spec {
	case Str_Array_Spec:
		return parse_array_core(0, ctx, c, f, link, spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		return parse_array_core(1, ctx, c, f, link, spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		return parse_array_core(2, ctx, c, f, link, spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		return parse_array_core(3, ctx, c, f, link, spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		return parse_array_core(4, ctx, c, f, link, spec.steps.data[:spec.steps.len])
	}
	return false
}
