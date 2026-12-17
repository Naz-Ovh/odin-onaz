// Key-value repeated-key primitive-array staging, element pipes and finalization.
package valo

import "core:mem"

@(private)
KV_Array_Slot :: struct {
	stage:             Array_Stage,
	count:             int,
	failed:            bool,
	overflow_reported: bool,
	started:           bool,
	skipped:           bool,
}

@(private)
KV_Array_Entry :: struct {
	field_idx: int,
	slot:      KV_Array_Slot,
}

@(private)
KV_State :: struct {
	pctx:            Parse_Ctx,
	fields:          []Field,
	max_items:       int,
	entries:         []KV_Array_Entry,
	local_entries:   [8]KV_Array_Entry,
	meta_owned:      bool,
	stage_stack:     [1024]u64,
	stage_stack_pos: int,
}

@(private, require_results)
kv_field_is_array :: proc(f: ^Field) -> bool {
	#partial switch f.kind {
	case .Slice_String, .Dyn_String, .Fixed_String,
		.Slice_Bool, .Dyn_Bool, .Fixed_Bool,
		.Slice_I8, .Slice_I16, .Slice_I32, .Slice_I64, .Slice_Int,
		.Dyn_I8, .Dyn_I16, .Dyn_I32, .Dyn_I64, .Dyn_Int,
		.Fixed_I8, .Fixed_I16, .Fixed_I32, .Fixed_I64, .Fixed_Int,
		.Slice_U8, .Slice_U16, .Slice_U32, .Slice_U64, .Slice_Uint,
		.Dyn_U8, .Dyn_U16, .Dyn_U32, .Dyn_U64, .Dyn_Uint,
		.Fixed_U8, .Fixed_U16, .Fixed_U32, .Fixed_U64, .Fixed_Uint,
		.Slice_F32, .Slice_F64, .Dyn_F32, .Dyn_F64, .Fixed_F32, .Fixed_F64,
		.Array_Of_Pure:
		return true
	case:
		return false
	}
}

@(private, require_results)
kv_field_need_unique :: proc(f: ^Field) -> bool {
	#partial switch &spec in f.spec {
	case Str_Array_Spec:
		return array_steps_need_unique(spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		return array_steps_need_unique(spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		return array_steps_need_unique(spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		return array_steps_need_unique(spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		return array_steps_need_unique(spec.steps.data[:spec.steps.len])
	}
	return false
}

@(private, require_results)
kv_state_init :: proc(
	st: ^KV_State,
	sink: ^Issue_Sink,
	opts: Options,
	fields: []Field,
	max_items: int,
) -> bool {
	st.pctx = parse_ctx_init(sink, opts)
	st.fields = fields
	st.max_items = max_items
	count := 0
	for i := 0; i < len(fields); i += 1 {
		if kv_field_is_array(&fields[i]) {
			count += 1
		}
	}
	if count == 0 {
		return true
	}
	if count <= len(st.local_entries) {
		for i := 0; i < count; i += 1 {
			st.local_entries[i] = {}
		}
		st.entries = st.local_entries[:count]
	} else if st.pctx.alloc_mode {
		arr, aerr := make([]KV_Array_Entry, count, sink.allocator)
		if aerr != nil {
			_ = sink_push(sink, "", Pipe_Error{code = .Out_Of_Memory}, opts)
			return false
		}
		st.entries = arr
		st.meta_owned = true
	} else {
		needed := count * size_of(KV_Array_Entry)
		bytes, ok := ctx_bump_scratch(&st.pctx, needed, align_of(KV_Array_Entry))
		if !ok {
			_ = sink_push(sink, "", Pipe_Error{code = .Scratch_Too_Small}, opts)
			return false
		}
		mem.zero(raw_data(bytes), len(bytes))
		// ctx_bump_scratch aligned to align_of(KV_Array_Entry) and sized count entries.
		entries := cast([^]KV_Array_Entry)raw_data(bytes)
		st.entries = entries[:count]
	}
	ei := 0
	for i := 0; i < len(fields); i += 1 {
		if kv_field_is_array(&fields[i]) {
			st.entries[ei].field_idx = i
			ei += 1
		}
	}
	return true
}

@(private)
kv_state_destroy :: proc(st: ^KV_State) {
	for i := 0; i < len(st.entries); i += 1 {
		if st.entries[i].slot.started && !st.entries[i].slot.skipped {
			array_stage_abort(&st.entries[i].slot.stage)
		}
		st.entries[i].slot.started = false
		st.entries[i].slot.stage.kind = .None
	}
	if st.meta_owned {
		delete(st.entries, st.pctx.sink.allocator)
		st.entries = nil
		st.meta_owned = false
	}
	parse_ctx_destroy(&st.pctx)
}

@(private, require_results)
kv_find_entry :: proc(st: ^KV_State, field_idx: int) -> ^KV_Array_Entry {
	for i := 0; i < len(st.entries); i += 1 {
		if st.entries[i].field_idx == field_idx {
			return &st.entries[i]
		}
	}
	return nil
}

@(private, require_results)
kv_stage_bump :: proc(st: ^KV_State, size, align: int) -> ([]u8, bool) {
	if size <= 0 {
		return nil, true
	}
	if align <= 0 {
		return nil, false
	}
	raw := mem.Raw_Slice{data = rawptr(&st.stage_stack[0]), len = size_of(st.stage_stack)}
	bytes := transmute([]u8)raw
	start := st.stage_stack_pos
	addr := uintptr(raw_data(bytes)) + uintptr(start)
	pad := int((uintptr(align) - (addr % uintptr(align))) % uintptr(align))
	if pad > len(bytes) - start || size > len(bytes) - start - pad {
		return nil, false
	}
	st.stage_stack_pos = start + pad + size
	return bytes[start + pad:start + pad + size], true
}

@(private)
kv_slot_abort :: proc(slot: ^KV_Array_Slot) {
	if slot.started {
		array_stage_abort(&slot.stage)
	}
	slot.started = false
	slot.stage.kind = .None
}

@(private, require_results)
kv_array_start :: proc(
	st: ^KV_State,
	f: ^Field,
	slot: ^KV_Array_Slot,
	link: ^Path_Link,
) -> bool {
	base := array_elem_base(f)
	stride := scalar_stride(base)
	if base == .None || stride <= 0 {
		slot.skipped = true
		return push_pipe(&st.pctx, link, Pipe_Error{code = .Wrong_Type})
	}
	need_unique := kv_field_need_unique(f)
	stack_ptr: rawptr
	stack_bytes := 0
	owned_buf: []u8
	owned := false
	needed := 0
	if f.target != nil && kind_is_fixed(f.kind) {
		needed = f.fixed_len * stride
	} else if f.target == nil && need_unique {
		needed = st.max_items * stride
	}
	if needed > 0 {
		if bytes, ok := kv_stage_bump(st, needed, 8); ok {
			stack_ptr = rawptr(raw_data(bytes))
			stack_bytes = len(bytes)
		} else if f.target == nil && need_unique {
			if st.pctx.alloc_mode {
				heap_bytes, aerr := make([]u8, needed, st.pctx.sink.allocator)
				if aerr != nil {
					slot.skipped = true
					return push_pipe(&st.pctx, link, Pipe_Error{code = .Out_Of_Memory})
				}
				owned_buf = heap_bytes
				owned = true
				stack_ptr = rawptr(raw_data(heap_bytes))
				stack_bytes = len(heap_bytes)
			} else {
				scratch_bytes, ok_scratch := ctx_bump_scratch(&st.pctx, needed, 8)
				if !ok_scratch {
					slot.skipped = true
					return push_pipe(&st.pctx, link, Pipe_Error{code = .Scratch_Too_Small})
				}
				stack_ptr = rawptr(raw_data(scratch_bytes))
				stack_bytes = len(scratch_bytes)
			}
		}
	}
	stage, perr := array_stage_init(&st.pctx, f, base, stride, need_unique, stack_ptr, stack_bytes)
	if perr.code != .None {
		if owned {
			delete(owned_buf, st.pctx.sink.allocator)
		}
		slot.skipped = true
		return push_pipe(&st.pctx, link, perr)
	}
	if owned {
		stage.has_owned = true
		stage.owned_bytes = owned_buf
		stage.owned_alloc = st.pctx.sink.allocator
	}
	slot.stage = stage
	slot.started = true
	return false
}

@(private, require_results)
kv_elem_str :: proc(
	st: ^KV_State,
	raw: string,
	slot: rawptr,
	steps: []Str_Array_Step,
) -> Pipe_Error {
	out := raw
	transformed := false
	for step in steps {
		#partial switch s in step {
		case Each_Str:
			e := s
			next, xerr, t := ctx_run_str_pipe(&st.pctx, out, e.steps.data[:e.steps.len])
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
		return store_string_target(&st.pctx, cast(^string)slot, out, false, transformed)
	}
	return {}
}

@(private, require_results)
kv_elem_int :: proc(
	raw: string,
	base: Target_Kind,
	slot: rawptr,
	steps: []Int_Array_Step,
) -> Pipe_Error {
	val, perr := parse_dec_i64_str(raw, "")
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Int:
			e := s
			if err := run_i64_pipe(val, e.steps.data[:e.steps.len]); err.code != .None {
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
kv_elem_uint :: proc(
	raw: string,
	base: Target_Kind,
	slot: rawptr,
	steps: []Uint_Array_Step,
) -> Pipe_Error {
	val, perr := parse_dec_u64_str(raw, "")
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Uint:
			e := s
			if err := run_u64_pipe(val, e.steps.data[:e.steps.len]); err.code != .None {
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
kv_elem_float :: proc(
	raw: string,
	base: Target_Kind,
	slot: rawptr,
	steps: []Float_Array_Step,
) -> Pipe_Error {
	val, perr := parse_dec_f64_str(raw, "")
	if perr.code != .None {
		return perr
	}
	if !is_finite_f64(val) {
		return Pipe_Error{code = .Not_Finite}
	}
	for step in steps {
		#partial switch s in step {
		case Each_Float:
			e := s
			if err := run_f64_pipe(val, e.steps.data[:e.steps.len]); err.code != .None {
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
kv_elem_bool :: proc(
	raw: string,
	slot: rawptr,
	steps: []Bool_Array_Step,
) -> Pipe_Error {
	val, perr := parse_kv_bool(raw, "")
	if perr.code != .None {
		return perr
	}
	for step in steps {
		#partial switch s in step {
		case Each_Bool:
			e := s
			if err := run_bool_pipe(val, e.steps.data[:e.steps.len]); err.code != .None {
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
kv_array_parse_value :: proc(
	st: ^KV_State,
	f: ^Field,
	base: Target_Kind,
	value: string,
	slot: rawptr,
) -> Pipe_Error {
	#partial switch &spec in f.spec {
	case Str_Array_Spec:
		return kv_elem_str(st, value, slot, spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		return kv_elem_int(value, base, slot, spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		return kv_elem_uint(value, base, slot, spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		return kv_elem_float(value, base, slot, spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		return kv_elem_bool(value, slot, spec.steps.data[:spec.steps.len])
	}
	return Pipe_Error{code = .Wrong_Type}
}

@(private, require_results)
kv_append_array_elem :: proc(
	st: ^KV_State,
	f: ^Field,
	field_idx: int,
	value: string,
) -> bool {
	entry := kv_find_entry(st, field_idx)
	if entry == nil || entry.slot.skipped {
		return false
	}
	slot := &entry.slot
	field_link := Path_Link{name = f.name}
	if !slot.started {
		if kv_array_start(st, f, slot, &field_link) {
			return true
		}
		if slot.skipped {
			return false
		}
	}
	base := array_elem_base(f)
	stride := scalar_stride(base)
	elem_link := Path_Link{parent = &field_link, index = slot.count, is_index = true}
	slot_ptr, slot_stop, slot_failed := array_prepare_slot(
		&st.pctx, &field_link, &slot.stage, slot.count, stride, &slot.overflow_reported,
	)
	if slot_failed {
		slot.failed = true
	}
	if slot_stop {
		return true
	}
	if perr := kv_array_parse_value(st, f, base, value, slot_ptr); perr.code != .None {
		slot.failed = true
		if push_pipe(&st.pctx, &elem_link, perr) {
			return true
		}
	}
	slot.count += 1
	return false
}

@(private, require_results)
kv_finalize_slot :: proc(
	st: ^KV_State,
	f: ^Field,
	slot: ^KV_Array_Slot,
	link: ^Path_Link,
	steps: []$T,
) -> bool {
	if !slot.started || slot.skipped {
		return false
	}
	base := array_elem_base(f)
	duplicate := false
	rule_stop, rule_failed := false, false
	if !slot.overflow_reported {
		if array_steps_need_unique(steps) && !slot.failed {
			duplicate = array_stage_duplicate(&slot.stage, base, slot.count)
		}
		rule_stop, rule_failed = apply_array_rules(&st.pctx, steps, link, slot.count, duplicate)
	}
	if rule_failed {
		slot.failed = true
	}
	if rule_stop {
		kv_slot_abort(slot)
		return true
	}
	if slot.stage.is_fixed && !slot.overflow_reported && slot.count != f.fixed_len {
		if array_check_fixed_len(&st.pctx, link, steps, rule_failed) {
			kv_slot_abort(slot)
			return true
		}
		slot.failed = true
	}
	if slot.failed {
		kv_slot_abort(slot)
		return false
	}
	stride := scalar_stride(base)
	array_commit_stage(&slot.stage, f, slot.count, stride)
	slot.stage.kind = .None
	slot.started = false
	return false
}

@(private, require_results)
kv_finalize_array :: proc(st: ^KV_State, f: ^Field, field_idx: int) -> bool {
	entry := kv_find_entry(st, field_idx)
	if entry == nil || !entry.slot.started || entry.slot.skipped {
		return false
	}
	link := Path_Link{name = f.name}
	#partial switch &spec in f.spec {
	case Str_Array_Spec:
		return kv_finalize_slot(st, f, &entry.slot, &link, spec.steps.data[:spec.steps.len])
	case Int_Array_Spec:
		return kv_finalize_slot(st, f, &entry.slot, &link, spec.steps.data[:spec.steps.len])
	case Uint_Array_Spec:
		return kv_finalize_slot(st, f, &entry.slot, &link, spec.steps.data[:spec.steps.len])
	case Float_Array_Spec:
		return kv_finalize_slot(st, f, &entry.slot, &link, spec.steps.data[:spec.steps.len])
	case Bool_Array_Spec:
		return kv_finalize_slot(st, f, &entry.slot, &link, spec.steps.data[:spec.steps.len])
	}
	return false
}

@(private, require_results)
kv_finalize_arrays :: proc(st: ^KV_State) -> bool {
	for i := 0; i < len(st.fields); i += 1 {
		if kv_field_is_array(&st.fields[i]) {
			if kv_finalize_array(st, &st.fields[i], i) {
				return true
			}
		}
	}
	return false
}
