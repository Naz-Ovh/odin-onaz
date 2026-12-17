// Primitive-array staging buffers, rule checks and element storage helpers.
package valo

import "base:runtime"

@(private, require_results)
scalar_slice_ops :: proc(base: Target_Kind) -> Array_Of_Ops {
	#partial switch base {
	case .String:
		return make_slice_ops(string)
	case .Bool:
		return make_slice_ops(bool)
	case .I8:
		return make_slice_ops(i8)
	case .I16:
		return make_slice_ops(i16)
	case .I32:
		return make_slice_ops(i32)
	case .I64:
		return make_slice_ops(i64)
	case .Int:
		return make_slice_ops(int)
	case .U8:
		return make_slice_ops(u8)
	case .U16:
		return make_slice_ops(u16)
	case .U32:
		return make_slice_ops(u32)
	case .U64:
		return make_slice_ops(u64)
	case .Uint:
		return make_slice_ops(uint)
	case .F32:
		return make_slice_ops(f32)
	case .F64:
		return make_slice_ops(f64)
	}
	return {}
}

@(private, require_results)
scalar_dyn_ops :: proc(base: Target_Kind) -> Array_Of_Ops {
	#partial switch base {
	case .String:
		return make_dyn_ops(string)
	case .Bool:
		return make_dyn_ops(bool)
	case .I8:
		return make_dyn_ops(i8)
	case .I16:
		return make_dyn_ops(i16)
	case .I32:
		return make_dyn_ops(i32)
	case .I64:
		return make_dyn_ops(i64)
	case .Int:
		return make_dyn_ops(int)
	case .U8:
		return make_dyn_ops(u8)
	case .U16:
		return make_dyn_ops(u16)
	case .U32:
		return make_dyn_ops(u32)
	case .U64:
		return make_dyn_ops(u64)
	case .Uint:
		return make_dyn_ops(uint)
	case .F32:
		return make_dyn_ops(f32)
	case .F64:
		return make_dyn_ops(f64)
	}
	return {}
}


@(private, require_results)
kind_is_fixed :: proc(kind: Target_Kind) -> bool {
	k := int(kind)
	return k >= int(Target_Kind.Fixed_String) && k <= int(Target_Kind.Fixed_F64)
}


@(private, require_results)
array_steps_need_unique :: proc(steps: []$T) -> bool {
	for step in steps {
		#partial switch s in step {
		case Array_Action:
			if s == .Unique {
				return true
			}
		}
	}
	return false
}

@(private, require_results)
array_steps_exact_len :: proc(steps: []$T) -> (bool, int) {
	for step in steps {
		#partial switch s in step {
		case Exact_Len:
			return true, s.value
		}
	}
	return false, 0
}

@(private, require_results)
apply_array_rules :: proc(
	ctx: ^Parse_Ctx,
	steps: []$T,
	link: ^Path_Link,
	n: int,
	duplicate: bool,
) -> (stop: bool, failed: bool) {
	for i := 0; i < len(steps); i += 1 {
		err: Pipe_Error
		#partial switch s in steps[i] {
		case Array_Action:
			if s == .Unique {
				if duplicate {
					err.code = .Duplicate_Item
				}
			} else {
				err = array_action_error(s, n)
			}
		case Min_I64:
			err = array_min_error(n, s.value, s.msg)
		case Max_I64:
			err = array_max_error(n, s.value, s.msg)
		case Range_I64:
			err = array_range_error(n, s.min, s.max, s.msg)
		case Exact_Len:
			err = array_exact_error(n, s.value, s.msg)
		}
		if err.code != .None {
			array_resolve_next_msg(steps, i, &err)
			stop = push_pipe(ctx, link, err)
			return stop, true
		}
	}
	return false, false
}


@(private)
Stage_Kind :: enum u8 {
	None,
	Ops,
	Raw,
}

@(private)
Array_Stage :: struct {
	kind:        Stage_Kind,
	ops:         Array_Of_Ops,
	buf:         runtime.Raw_Dynamic_Array,
	raw_ptr:     rawptr,
	raw_max:     int,
	stride:      int,
	is_fixed:    bool,
	has_owned:   bool,
	owned_bytes: []u8,
	owned_alloc: runtime.Allocator,
}

@(private)
array_stage_free_raw :: proc(stage: ^Array_Stage) {
	if stage.has_owned {
		delete(stage.owned_bytes, stage.owned_alloc)
		stage.has_owned = false
	}
}

@(private)
array_stage_abort :: proc(stage: ^Array_Stage) {
	if stage.kind == .Ops {
		stage.ops.destroy_buf(&stage.buf)
	}
	array_stage_free_raw(stage)
}

@(private, require_results)
ctx_bump_scratch :: proc(ctx: ^Parse_Ctx, size, align: int) -> ([]u8, bool) {
	if size < 0 || align <= 0 {
		return nil, false
	}
	scratch := ctx.sink.scratch
	start := ctx.sink.scratch_pos
	if start > len(scratch) {
		return nil, false
	}
	addr := uintptr(raw_data(scratch)) + uintptr(start)
	rem := uintptr(align) - (addr % uintptr(align))
	pad := int(rem % uintptr(align))
	if pad > len(scratch) - start || size > len(scratch) - start - pad {
		return nil, false
	}
	ctx.sink.scratch_pos = start + pad + size
	return scratch[start + pad:start + pad + size], true
}

@(private, require_results)
array_stage_init :: proc(
	ctx: ^Parse_Ctx,
	f: ^Field,
	base: Target_Kind,
	stride: int,
	need_unique: bool,
	stack_ptr: rawptr,
	stack_bytes: int,
) -> (stage: Array_Stage, perr: Pipe_Error) {
	stage.stride = stride
	if stride <= 0 {
		return stage, Pipe_Error{code = .Out_Of_Memory}
	}
	if f.target != nil && kind_is_slice_or_dyn(f.kind) {
		if !ctx.alloc_mode {
			return stage, Pipe_Error{code = .Out_Of_Memory}
		}
		stage.kind = .Ops
		k := int(f.kind)
		if k >= int(Target_Kind.Slice_String) && k <= int(Target_Kind.Slice_F64) {
			stage.ops = scalar_slice_ops(base)
		} else {
			stage.ops = scalar_dyn_ops(base)
		}
		stage.raw_max = -1
		return stage, {}
	}
	if f.target != nil && kind_is_fixed(f.kind) {
		stage.kind = .Raw
		stage.is_fixed = true
		stage.raw_max = f.fixed_len
		needed := f.fixed_len * stride
		if needed <= stack_bytes {
			stage.raw_ptr = stack_ptr
			return stage, {}
		}
		if ctx.alloc_mode {
			bytes, aerr := make([]u8, needed, ctx.sink.allocator)
			if aerr != nil {
				return stage, Pipe_Error{code = .Out_Of_Memory}
			}
			stage.has_owned = true
			stage.owned_bytes = bytes
			stage.owned_alloc = ctx.sink.allocator
			stage.raw_ptr = rawptr(raw_data(bytes))
			return stage, {}
		}
		bytes, ok := ctx_bump_scratch(ctx, needed, 8)
		if !ok {
			return stage, Pipe_Error{code = .Scratch_Too_Small}
		}
		stage.raw_ptr = rawptr(raw_data(bytes))
		return stage, {}
	}
	if need_unique {
		stage.kind = .Raw
		stage.is_fixed = false
		stage.raw_ptr = stack_ptr
		stage.raw_max = stack_bytes / stride
	}
	return stage, {}
}
