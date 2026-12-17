// VDBE sorter and aggregate bytecode handlers.
package sqlite

@(private, require_results)
make_exec_mems :: proc(vm: ^VDBE, n: int) -> ([]Mem, Error) {
	if n <= 0 {
		return nil, .None
	}
	if err := arena_ensure(&vm.exec, vm.allocator); err != .None {
		return nil, err
	}
	data, aerr := make([]Mem, n, vm.exec.alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	return data, .None
}

@(private, require_results)
sorter_row_cmp :: proc(spec: Sort_Spec, a, b: Sorter_Row) -> int {
	for i in 0 ..< int(spec.key_count) {
		flags: u8 = 0
		if i < len(spec.dirs) {
			flags = spec.dirs[i]
		}
		ka := a.key[i]
		kb := b.key[i]
		if ka.kind == .Null || kb.kind == .Null {
			if ka.kind == .Null && kb.kind == .Null {
				continue
			}
			nulls_order := (flags >> 1) & 3
			nulls_first := false
			if nulls_order == 1 {
				nulls_first = true
			} else if nulls_order == 2 {
				nulls_first = false
			} else {
				nulls_first = (flags & 1) == 0
			}
			if ka.kind == .Null {
				return -1 if nulls_first else 1
			}
			return 1 if nulls_first else -1
		}
		cmp := sqlite_compare(ka, kb)
		if (flags & 1) != 0 {
			cmp = -cmp
		}
		if cmp != 0 {
			return cmp
		}
	}
	return 0
}

@(private, require_results)
sorter_keys_equal :: proc(spec: Sort_Spec, a, b: Sorter_Row) -> bool {
	for i in 0 ..< int(spec.key_count) {
		if sqlite_compare(a.key[i], b.key[i]) != 0 {
			return false
		}
	}
	return true
}

@(private)
sorter_sort_rows :: proc(so: ^Sorter) {
	rows := so.rows[:]
	for i in 1 ..< len(rows) {
		cur := rows[i]
		j := i - 1
		for j >= 0 && sorter_row_cmp(so.spec, cur, rows[j]) < 0 {
			rows[j + 1] = rows[j]
			j -= 1
		}
		rows[j + 1] = cur
	}
}

@(private, require_results)
sorter_dedup :: proc(so: ^Sorter) -> Error {
	if !so.spec.dedup || len(so.rows) <= 1 {
		return .None
	}
	write := 1
	for i in 1 ..< len(so.rows) {
		if !sorter_keys_equal(so.spec, so.rows[write - 1], so.rows[i]) {
			so.rows[write] = so.rows[i]
			write += 1
		}
	}
	if write != len(so.rows) {
		if err := resize(&so.rows, write); err != nil {
			return .Out_Of_Memory
		}
	}
	return .None
}

@(private, require_results)
exec_sorter :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	slot := int(instr.p1)
	if slot < 0 || slot >= len(vm.sorters) {
		return .Invalid_Argument
	}
	so := &vm.sorters[slot]
	#partial switch instr.op {
	case .Sorter_Open:
		spec_idx, ok := p4_as_i64(instr.p4)
		if !ok || spec_idx < 0 || int(spec_idx) >= len(st.program.sort_specs) {
			return .Invalid_Argument
		}
		if err := arena_ensure(&vm.exec, vm.allocator); err != .None {
			return err
		}
		so^ = Sorter{has_spec = true}
		so.spec = st.program.sort_specs[int(spec_idx)]
		so.rows.allocator = vm.exec.alloc
	case .Sorter_Insert:
		if !so.has_spec {
			return .Invalid_Argument
		}
		keys, kerr := make_exec_mems(vm, int(so.spec.key_count))
		if kerr != .None {
			return kerr
		}
		data, derr := make_exec_mems(vm, int(so.spec.data_count))
		if derr != .None {
			return derr
		}
		for i in 0 ..< len(keys) {
			reg := int(so.spec.key_start) + i
			if reg < 0 || reg >= len(vm.regs) {
				return .Invalid_Argument
			}
			copied, cerr := mem_as_owned_deep(vm, vm.regs[reg])
			if cerr != .None {
				return cerr
			}
			keys[i] = copied
		}
		for i in 0 ..< len(data) {
			reg := int(so.spec.data_start) + i
			if reg < 0 || reg >= len(vm.regs) {
				return .Invalid_Argument
			}
			copied, cerr := mem_as_owned_deep(vm, vm.regs[reg])
			if cerr != .None {
				return cerr
			}
			data[i] = copied
		}
		if _, aerr := append(&so.rows, Sorter_Row{key = keys, data = data}); aerr != nil {
			return .Out_Of_Memory
		}
	case .Sorter_Sort:
		if !so.has_spec {
			return .Invalid_Argument
		}
		sorter_sort_rows(so)
		if err := sorter_dedup(so); err != .None {
			return err
		}
		so.pos = 0
		so.sorted = true
	case .Sorter_Data:
		if !so.sorted || so.pos <= 0 || so.pos > len(so.rows) {
			return .Invalid_Argument
		}
		row := &so.rows[so.pos - 1]
		dest := int(instr.p2)
		count := int(instr.p3)
		if dest < 0 || count < 0 || dest + count > len(vm.regs) || count > len(row.data) {
			return .Invalid_Argument
		}
		for i in 0 ..< count {
			vm.regs[dest + i] = row.data[i]
		}
	case .Sorter_Next:
		if !so.sorted {
			return .Invalid_Argument
		}
		if so.pos < len(so.rows) {
			so.pos += 1
		} else {
			return jump_to(st, vm, instr.p2)
		}
	}
	return .None
}

@(private, require_results)
agg_distinct_accept :: proc(vm: ^VDBE, state: ^Agg_State, arg: Mem) -> (accepted: bool, err: Error) {
	if aerr0 := arena_ensure(&vm.exec, vm.allocator); aerr0 != .None {
		return false, aerr0
	}
	if state.distinct_vals.allocator.procedure == nil {
		state.distinct_vals.allocator = vm.exec.alloc
	}
	for existing in state.distinct_vals {
		if sqlite_compare(existing, arg) == 0 {
			return false, .None
		}
	}
	copied, cerr := mem_as_owned_deep(vm, arg)
	if cerr != .None {
		return false, cerr
	}
	if _, aerr := append(&state.distinct_vals, copied); aerr != nil {
		return false, .Out_Of_Memory
	}
	return true, .None
}

@(private, require_results)
agg_step_sum :: proc(state: ^Agg_State, spec: Agg_Spec, arg: Mem) -> Error {
	numeric := mem_numeric_operand(arg)
	if numeric.kind == .Null {
		return .None
	}
	state.seen = true
	if spec.kind == .Total || spec.kind == .Avg {
		state.count += 1
		state.rsum += mem_to_f64(numeric)
		return .None
	}
	if numeric.kind == .Int {
		if state.has_real {
			state.rsum += f64(numeric.i)
		} else {
			sum := i128(state.isum) + i128(numeric.i)
			if i128_fits_i64(sum) {
				state.isum = i64(sum)
			} else {
				state.overflow = true
			}
		}
	} else {
		if !state.has_real {
			state.has_real = true
			state.rsum = f64(state.isum)
			state.isum = 0
		}
		state.rsum += numeric.r
	}
	return .None
}

@(private, require_results)
agg_step_minmax :: proc(vm: ^VDBE, state: ^Agg_State, want_max: bool, arg: Mem) -> Error {
	if !state.seen {
		copied, err := mem_as_owned_deep(vm, arg)
		if err != .None {
			return err
		}
		state.seen = true
		state.minmax = copied
		return .None
	}
	cmp := sqlite_compare(arg, state.minmax)
	better := cmp < 0
	if want_max {
		better = cmp > 0
	}
	if better {
		copied, err := mem_as_owned_deep(vm, arg)
		if err != .None {
			return err
		}
		state.minmax = copied
	}
	return .None
}

@(private, require_results)
exec_agg :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	slot := int(instr.p1)
	spec_idx := int(instr.p3)
	if slot < 0 || slot >= len(vm.aggs) || spec_idx < 0 ||
		spec_idx >= len(st.program.agg_specs) {
		return .Invalid_Argument
	}
	state := &vm.aggs[slot]
	spec := st.program.agg_specs[spec_idx]
	#partial switch instr.op {
	case .Agg_Step:
		arg_idx := int(instr.p2)
		if arg_idx < 0 || arg_idx >= len(vm.regs) {
			return .Invalid_Argument
		}
		arg := vm.regs[arg_idx]
		if spec.kind != .Count_Star {
			if arg.kind == .Null {
				return .None
			}
			if spec.dedup {
				accepted, derr := agg_distinct_accept(vm, state, arg)
				if derr != .None {
					return derr
				}
				if !accepted {
					return .None
				}
			}
		}
		#partial switch spec.kind {
		case .Count_Star, .Count:
			state.count += 1
		case .Sum, .Total, .Avg:
			if err := agg_step_sum(state, spec, arg); err != .None {
				return err
			}
		case .Min:
			return agg_step_minmax(vm, state, false, arg)
		case .Max:
			return agg_step_minmax(vm, state, true, arg)
		}
	case .Agg_Final:
		dest := int(instr.p2)
		if dest < 0 || dest >= len(vm.regs) {
			return .Invalid_Argument
		}
		result: Mem
		#partial switch spec.kind {
		case .Count_Star, .Count:
			result = Mem{kind = .Int, i = state.count}
		case .Sum:
			if state.overflow {
				return .Type_Mismatch
			}
			if state.seen {
				if state.has_real {
					result = Mem{kind = .Real, r = state.rsum}
				} else {
					result = Mem{kind = .Int, i = state.isum}
				}
			}
		case .Total:
			result = Mem{kind = .Real, r = state.rsum}
		case .Avg:
			if state.seen && state.count > 0 {
				result = Mem{kind = .Real, r = state.rsum / f64(state.count)}
			}
		case .Min, .Max:
			if state.seen {
				result = state.minmax
			}
		}
		vm.regs[dest] = result
		state.count = 0
		state.isum = 0
		state.rsum = 0
		state.seen = false
		state.has_real = false
		state.overflow = false
		state.minmax = Mem{}
		clear(&state.distinct_vals)
	}
	return .None
}

