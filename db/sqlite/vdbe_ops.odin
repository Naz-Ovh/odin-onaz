// VDBE bytecode interpreter loop and opcode handlers.
package sqlite

import "base:intrinsics"

@(private, require_results)
p4_as_i64 :: proc(p4: P4_Value) -> (value: i64, ok: bool) {
	if v, is_i := p4.(i64); is_i {
		return v, true
	}
	return 0, false
}

@(private, require_results)
jump_to :: proc(st: ^Prepared_Stmt, vm: ^VDBE, target: i32) -> Error {
	if target < 0 || int(target) > len(st.program.ops) {
		return .Invalid_Argument
	}
	vm.pc = int(target)
	return .None
}

@(private, require_results)
truth_state :: proc(m: Mem) -> i32 {
	if m.kind == .Null {
		return -1
	}
	if mem_is_true(m) {
		return 1
	}
	return 0
}

@(private, require_results)
exec_compare_logic :: proc(op: Opcode, left, right: Mem) -> Mem {
	if op == .And || op == .Or {
		la := truth_state(left)
		ra := truth_state(right)
		if op == .And {
			if la == 0 || ra == 0 {
				return Mem{kind = .Int, i = 0}
			}
			if la < 0 || ra < 0 {
				return Mem{}
			}
			return Mem{kind = .Int, i = 1}
		}
		if la == 1 || ra == 1 {
			return Mem{kind = .Int, i = 1}
		}
		if la < 0 || ra < 0 {
			return Mem{}
		}
		return Mem{kind = .Int, i = 0}
	}
	if left.kind == .Null || right.kind == .Null {
		return Mem{}
	}
	cmp := sqlite_compare(left, right)
	ok := false
	#partial switch op {
	case .Eq:
		ok = cmp == 0
	case .Ne:
		ok = cmp != 0
	case .Lt:
		ok = cmp < 0
	case .Le:
		ok = cmp <= 0
	case .Gt:
		ok = cmp > 0
	case .Ge:
		ok = cmp >= 0
	case:
		ok = false
	}
	return Mem{kind = .Int, i = 1 if ok else 0}
}

@(private, require_results)
concat_mems :: proc(vm: ^VDBE, left, right: Mem) -> (Mem, Error) {
	if left.kind == .Null || right.kind == .Null {
		return Mem{}, .None
	}
	lb, lerr := mem_to_text_bytes(vm, left)
	if lerr != .None {
		return Mem{}, lerr
	}
	rb, rerr := mem_to_text_bytes(vm, right)
	if rerr != .None {
		return Mem{}, rerr
	}
	if len(lb) > max(int) - len(rb) {
		return Mem{}, .Out_Of_Memory
	}
	dst, aerr := vm_scratch_bytes(vm, len(lb) + len(rb))
	if aerr != .None {
		return Mem{}, aerr
	}
	copy(dst, lb)
	copy(dst[len(lb):], rb)
	return Mem{kind = .Text, bytes = dst}, .None
}

@(private, require_results)
i128_fits_i64 :: proc(v: i128) -> bool {
	return v >= i128(min(i64)) && v <= i128(max(i64))
}

@(private, require_results)
numeric_arith :: proc(op: Opcode, left, right: Mem) -> Mem {
	l := mem_numeric_operand(left)
	r := mem_numeric_operand(right)
	if l.kind == .Null || r.kind == .Null {
		return Mem{}
	}
	if op == .Add || op == .Sub || op == .Mul {
		if l.kind == .Int && r.kind == .Int {
			res: i128
			#partial switch op {
			case .Add:
				res = i128(l.i) + i128(r.i)
			case .Sub:
				res = i128(l.i) - i128(r.i)
			case .Mul:
				res = i128(l.i) * i128(r.i)
			case:
				res = 0
			}
			if i128_fits_i64(res) {
				return Mem{kind = .Int, i = i64(res)}
			}
			lf := f64(l.i)
			rf := f64(r.i)
			#partial switch op {
			case .Add:
				return Mem{kind = .Real, r = lf + rf}
			case .Sub:
				return Mem{kind = .Real, r = lf - rf}
			case .Mul:
				return Mem{kind = .Real, r = lf * rf}
			case:
				return Mem{}
			}
		}
		lf := mem_to_f64(l)
		rf := mem_to_f64(r)
		#partial switch op {
		case .Add:
			return Mem{kind = .Real, r = lf + rf}
		case .Sub:
			return Mem{kind = .Real, r = lf - rf}
		case .Mul:
			return Mem{kind = .Real, r = lf * rf}
		}
	}
	if op == .Div {
		if l.kind == .Int && r.kind == .Int {
			if r.i == 0 {
				return Mem{}
			}
			if l.i == min(i64) && r.i == -1 {
				return Mem{kind = .Real, r = f64(l.i) / f64(r.i)}
			}
			return Mem{kind = .Int, i = l.i / r.i}
		}
		lf := mem_to_f64(l)
		rf := mem_to_f64(r)
		if rf == 0.0 {
			return Mem{}
		}
		return Mem{kind = .Real, r = lf / rf}
	}
	if op == .Mod {
		if l.kind == .Int && r.kind == .Int {
			if r.i == 0 {
				return Mem{}
			}
			if r.i == -1 {
				return Mem{kind = .Int, i = 0}
			}
			return Mem{kind = .Int, i = l.i % r.i}
		}
		li := mem_to_i64(l)
		ri := mem_to_i64(r)
		if ri == 0 {
			return Mem{}
		}
		rem: i64 = 0
		if ri != -1 {
			rem = li % ri
		}
		if l.kind == .Real || r.kind == .Real {
			return Mem{kind = .Real, r = f64(rem)}
		}
		return Mem{kind = .Int, i = rem}
	}
	return Mem{}
}

@(private, require_results)
bit_arith :: proc(op: Opcode, left, right: Mem) -> Mem {
	l := mem_to_i64(left)
	r := mem_to_i64(right)
	#partial switch op {
	case .Bit_And:
		return Mem{kind = .Int, i = l & r}
	case .Bit_Or:
		return Mem{kind = .Int, i = l | r}
	case .Shift_Left, .Shift_Right:
		k := r
		dir_left := op == .Shift_Left
		if k < 0 {
			dir_left = !dir_left
			if k == min(i64) {
				k = 64
			} else {
				k = -k
			}
		}
		if dir_left {
			if k >= 64 {
				return Mem{kind = .Int, i = 0}
			}
			raw := u64(l) << uint(k)
			return Mem{kind = .Int, i = i64(raw)}
		}
		if k >= 64 {
			return Mem{kind = .Int, i = -1 if l < 0 else 0}
		}
		if l >= 0 {
			return Mem{kind = .Int, i = l >> uint(k)}
		}
		return Mem{kind = .Int, i = ~(~l >> uint(k))}
	}
	return Mem{}
}

@(private, require_results)
arith_binary :: proc(vm: ^VDBE, op: Opcode, left, right: Mem) -> (Mem, Error) {
	if left.kind == .Null || right.kind == .Null {
		return Mem{}, .None
	}
	if op == .Concat {
		return concat_mems(vm, left, right)
	}
	if op == .Bit_And || op == .Bit_Or || op == .Shift_Left || op == .Shift_Right {
		return bit_arith(op, left, right), .None
	}
	return numeric_arith(op, left, right), .None
}

@(private, require_results)
unary_value :: proc(op: Opcode, m: Mem) -> Mem {
	if op == .Not {
		if m.kind == .Null {
			return Mem{}
		}
		return Mem{kind = .Int, i = 0 if mem_is_true(m) else 1}
	}
	if m.kind == .Null {
		return Mem{}
	}
	if op == .Bit_Not {
		return Mem{kind = .Int, i = ~mem_to_i64(m)}
	}
	num := mem_numeric_operand(m)
	if num.kind == .Null {
		return Mem{}
	}
	if num.kind == .Int {
		if num.i == min(i64) {
			return Mem{kind = .Real, r = -f64(num.i)}
		}
		return Mem{kind = .Int, i = -num.i}
	}
	return Mem{kind = .Real, r = -num.r}
}

@(private, require_results)
exec_control :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .Halt:
		vm.done = true
	case .Init:
		return jump_to(st, vm, instr.p1)
	case .Goto:
		return jump_to(st, vm, instr.p2)
	}
	return .None
}

@(private, require_results)
exec_arith :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .Null:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{}
	case .Integer:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		v, ok := p4_as_i64(instr.p4)
		if !ok {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Int, i = v}
	case .Real:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		v, ok := instr.p4.(f64)
		if !ok {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Real, r = v}
	case .String:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		v, ok := instr.p4.(string)
		if !ok {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Text, bytes = string_as_bytes(v)}
	case .Blob:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		v, ok := instr.p4.([]u8)
		if !ok {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Blob, bytes = v}
	case .Copy:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = vm.regs[int(instr.p2)]
	case .Param:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		idx := int(instr.p2) - 1
		if idx < 0 || idx >= len(vm.bindings) {
			return .Parameter_Out_Of_Range
		}
		vm.regs[int(instr.p1)] = vm.bindings[idx]
	case .Add, .Sub, .Mul, .Div, .Mod, .Concat, .Bit_And, .Bit_Or, .Shift_Left, .Shift_Right:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) ||
			instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
			return .Invalid_Argument
		}
		result, err := arith_binary(vm, instr.op, vm.regs[int(instr.p2)], vm.regs[int(instr.p3)])
		if err != .None {
			return err
		}
		vm.regs[int(instr.p1)] = result
	case .Neg, .Not, .Bit_Not:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = unary_value(instr.op, vm.regs[int(instr.p2)])
	case .Cast:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) {
			return .Invalid_Argument
		}
		type_name, ok := instr.p4.(string)
		if !ok {
			return .Invalid_Argument
		}
		result, err := mem_cast_value(vm, vm.regs[int(instr.p2)], type_name, instr.p5 != 0)
		if err != .None {
			return err
		}
		vm.regs[int(instr.p1)] = result
	case .Count:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		reg := &vm.regs[int(instr.p1)]
		if reg.kind == .Int {
			reg.i += 1
		} else {
			reg^ = Mem{kind = .Int, i = 1}
		}
	case .Make_Record:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = Mem{}
	}
	return .None
}

@(private, require_results)
exec_compare :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .Eq, .Ne, .Lt, .Le, .Gt, .Ge, .And, .Or:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) ||
			instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
			return .Invalid_Argument
		}
		vm.regs[int(instr.p1)] = exec_compare_logic(
			instr.op, vm.regs[int(instr.p2)], vm.regs[int(instr.p3)])
	case .Is_Null, .Not_Null:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) {
			return .Invalid_Argument
		}
		is_null := vm.regs[int(instr.p2)].kind == .Null
		value: i64 = 0
		if (instr.op == .Is_Null && is_null) || (instr.op == .Not_Null && !is_null) {
			value = 1
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Int, i = value}
	case .Like, .Glob:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) ||
			instr.p2 < 0 || int(instr.p2) >= len(vm.regs) ||
			instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
			return .Invalid_Argument
		}
		value := vm.regs[int(instr.p2)]
		pattern := vm.regs[int(instr.p3)]
		if value.kind == .Null || pattern.kind == .Null {
			vm.regs[int(instr.p1)] = Mem{}
			return .None
		}
		use_escape := false
		escape_byte: u8 = 0
		if instr.op == .Like && instr.p5 > 0 {
			esc_idx := int(instr.p5) - 1
			if esc_idx < 0 || esc_idx >= len(vm.regs) {
				return .Invalid_Argument
			}
			esc_mem := vm.regs[esc_idx]
			if esc_mem.kind == .Null {
				vm.regs[int(instr.p1)] = Mem{}
				return .None
			}
			esc_bytes, eerr := mem_to_text_bytes(vm, esc_mem)
			if eerr != .None {
				return eerr
			}
			if len(esc_bytes) != 1 {
				return .Invalid_Argument
			}
			use_escape = true
			escape_byte = esc_bytes[0]
		}
		vbytes, verr := mem_to_text_bytes(vm, value)
		if verr != .None {
			return verr
		}
		pbytes, perr := mem_to_text_bytes(vm, pattern)
		if perr != .None {
			return perr
		}
		matched := false
		if instr.op == .Like {
			matched = like_match(vbytes, pbytes, escape_byte, use_escape)
		} else {
			matched = glob_match(vbytes, pbytes)
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Int, i = 1 if matched else 0}
	}
	return .None
}

@(private, require_results)
ensure_cursor_decoded :: proc(vm: ^VDBE, cs: ^Cursor_State) -> Error {
	if cs.decoded {
		return .None
	}
	payload, perr := cursor_payload(&cs.cursor)
	if perr != .None {
		return perr
	}
	count, rerr := record_parse(payload, cs.values[:cs.col_count])
	if rerr != .None {
		return rerr
	}
	for i in count ..< cs.col_count {
		cs.values[i] = nil
	}
	cs.decoded = true
	return .None
}

@(private, require_results)
exec_cursor :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .Open_Read:
		slot := int(instr.p1)
		if slot < 0 || slot >= len(vm.cursors) || instr.p2 <= 0 {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if cs.open {
			cursor_destroy(&cs.cursor)
			cs.open = false
		}
		if err := cursor_init(&cs.cursor, vm.pager, u32(instr.p2), vm.allocator); err != .None {
			return err
		}
		cs.open = true
		cs.decoded = false
		cs.col_count = int(instr.p5)
		if cs.values.allocator.procedure == nil {
			cs.values.allocator = vm.allocator
		}
		if len(cs.values) < cs.col_count {
			if rerr := resize(&cs.values, cs.col_count); rerr != nil {
				return .Out_Of_Memory
			}
		}
	case .Close:
		slot := int(instr.p1)
		if slot < 0 || slot >= len(vm.cursors) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if cs.open {
			cursor_destroy(&cs.cursor)
			cs.open = false
		}
		cs.decoded = false
	case .Rewind:
		slot := int(instr.p1)
		if slot < 0 || slot >= len(vm.cursors) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if !cs.open {
			return .Invalid_Argument
		}
		cs.decoded = false
		err := cursor_first(&cs.cursor)
		if err == .Not_Found {
			return jump_to(st, vm, instr.p2)
		}
		if err != .None {
			return err
		}
	case .Next:
		slot := int(instr.p1)
		if slot < 0 || slot >= len(vm.cursors) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if !cs.open {
			return .Invalid_Argument
		}
		cs.decoded = false
		err := cursor_next(&cs.cursor)
		if err == .None {
			return jump_to(st, vm, instr.p2)
		}
		if err != .Not_Found {
			return err
		}
	case .Seek_Rowid:
		slot := int(instr.p1)
		if slot < 0 || slot >= len(vm.cursors) {
			return .Invalid_Argument
		}
		if instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if !cs.open {
			return .Invalid_Argument
		}
		target := mem_to_i64(vm.regs[int(instr.p3)])
		cs.decoded = false
		err := cursor_seek_rowid(&cs.cursor, target)
		if err == .Not_Found {
			return jump_to(st, vm, instr.p2)
		}
		if err != .None {
			return err
		}
		found, rerr := cursor_rowid(&cs.cursor)
		if rerr != .None {
			return rerr
		}
		if found != target {
			return jump_to(st, vm, instr.p2)
		}
	case .Rowid:
		slot := int(instr.p2)
		if slot < 0 || slot >= len(vm.cursors) ||
			instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if !cs.open {
			return .Invalid_Argument
		}
		rowid, rerr := cursor_rowid(&cs.cursor)
		if rerr != .None {
			return rerr
		}
		vm.regs[int(instr.p1)] = Mem{kind = .Int, i = rowid}
	case .Column:
		slot := int(instr.p2)
		dest := int(instr.p1)
		col := int(instr.p3)
		if slot < 0 || slot >= len(vm.cursors) ||
			dest < 0 || dest >= len(vm.regs) {
			return .Invalid_Argument
		}
		cs := &vm.cursors[slot]
		if !cs.open || col < 0 || col >= cs.col_count {
			return .Invalid_Argument
		}
		if err := ensure_cursor_decoded(vm, cs); err != .None {
			return err
		}
		value := mem_from_value(cs.values[col])
		if instr.p5 == u16(Affinity.Real) && value.kind == .Int {
			value = Mem{kind = .Real, r = f64(value.i)}
		}
		vm.regs[dest] = value
	}
	return .None
}

@(private, require_results)
exec_flow :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .If, .If_Not:
		if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
			return .Invalid_Argument
		}
		cond := mem_is_true(vm.regs[int(instr.p1)])
		if instr.op == .If_Not {
			cond = !cond
		}
		if cond {
			return jump_to(st, vm, instr.p2)
		}
	case .Result_Row:
		start := int(instr.p1)
		count := int(instr.p2)
		if start < 0 || count < 0 || start + count > len(vm.regs) {
			return .Invalid_Argument
		}
		for i in 0 ..< len(vm.output) {
			if i < count {
				vm.output[i] = vm.regs[start + i]
			} else {
				vm.output[i] = Mem{}
			}
		}
		vm.yielded = true
	}
	return .None
}

@(private, require_results)
exec_function :: proc(vm: ^VDBE, instr: Instruction) -> Error {
	if instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
		return .Invalid_Argument
	}
	arg_start := int(instr.p2)
	arg_count := int(instr.p3)
	if arg_start < 0 || arg_count < 0 || arg_start + arg_count > len(vm.regs) {
		return .Invalid_Argument
	}
	name, ok := instr.p4.(string)
	if !ok {
		return .Invalid_Argument
	}
	args := vm.regs[arg_start:arg_start + arg_count]
	result, err := call_scalar(vm, name, args)
	if err != .None {
		return err
	}
	vm.regs[int(instr.p1)] = result
	return .None
}

// execute_instruction dispatches one decoded VDBE instruction.
@(private, require_results)
execute_instruction :: proc(st: ^Prepared_Stmt, instr: Instruction) -> Error {
	vm := &st.vm
	switch instr.op {
	case .Halt, .Init, .Goto:
		return exec_control(st, vm, instr)
	case .Null, .Integer, .Real, .String, .Blob, .Copy, .Param,
		.Add, .Sub, .Mul, .Div, .Mod, .Concat, .Neg, .Not, .Bit_Not,
		.Bit_And, .Bit_Or, .Shift_Left, .Shift_Right, .Cast, .Count,
		.Make_Record:
		return exec_arith(st, vm, instr)
	case .Eq, .Ne, .Lt, .Le, .Gt, .Ge, .Is_Null, .Not_Null,
		.And, .Or, .Like, .Glob:
		return exec_compare(st, vm, instr)
	case .Open_Read, .Close, .Rewind, .Next, .Seek_Rowid, .Rowid, .Column:
		return exec_cursor(st, vm, instr)
	case .If, .If_Not, .Result_Row:
		return exec_flow(st, vm, instr)
	case .Sorter_Open, .Sorter_Insert, .Sorter_Sort, .Sorter_Data, .Sorter_Next:
		return exec_sorter(st, vm, instr)
	case .Agg_Step, .Agg_Final:
		return exec_agg(st, vm, instr)
	case .Function:
		return exec_function(vm, instr)
	}
	return .None
}

// vm_execute_step runs bytecode until a result row, completion or error.
@(private, require_results)
vm_execute_step :: proc(st: ^Prepared_Stmt) -> (Step_Result, Error) {
	vm := &st.vm
	for {
		if vm.pc < 0 || vm.pc >= len(st.program.ops) {
			vm.done = true
			return .Done, .None
		}
		instr := st.program.ops[vm.pc]
		vm.pc += 1
		err := execute_instruction(st, instr)
		if err != .None {
			vm.failed = true
			vm.fail_err = err
			vm.done = true
			return .Done, err
		}
		if vm.yielded {
			vm.yielded = false
			return .Row, .None
		}
		if vm.done {
			return .Done, .None
		}
	}
}
