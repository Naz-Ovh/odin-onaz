// VDBE cursor opcode handlers: open/close, navigation and rowid/index seeks.
package sqlite

@(private, require_results)
decode_record_mems :: proc(payload: []u8, dst: []Mem) -> (count: int, err: Error) {
	if len(payload) == 0 {
		return 0, .Corrupt_Record
	}
	header_size_u64, header_varint_size, verr := decode_varint(payload)
	if verr != .None {
		return 0, .Corrupt_Record
	}
	if header_size_u64 < u64(header_varint_size) || header_size_u64 > u64(len(payload)) {
		return 0, .Corrupt_Record
	}
	header_size := int(header_size_u64)
	pos := header_varint_size
	body := header_size
	written := 0
	for pos < header_size {
		serial, serial_size, serr := decode_varint_at(payload[:header_size], pos)
		if serr != .None || serial_size <= 0 {
			return 0, .Corrupt_Record
		}
		pos += serial_size
		value_size, kind, kerr := serial_info(serial)
		if kerr != .None {
			return 0, kerr
		}
		if body > len(payload) || value_size > len(payload) - body {
			return 0, .Corrupt_Record
		}
		if written < len(dst) {
			switch kind {
			case .Null:
				dst[written] = Mem{}
			case .Int:
				dst[written] = Mem{kind = .Int, i = read_int_be(payload[body:body + value_size], value_size)}
			case .Float:
				dst[written] = Mem{kind = .Real, r = read_float_be(payload[body:body + value_size])}
			case .Blob:
				dst[written] = Mem{kind = .Blob, bytes = payload[body:body + value_size]}
			case .Text:
				dst[written] = Mem{kind = .Text, bytes = payload[body:body + value_size]}
			case .Const_Zero:
				dst[written] = Mem{kind = .Int, i = 0}
			case .Const_One:
				dst[written] = Mem{kind = .Int, i = 1}
			}
			written += 1
		}
		body += value_size
	}
	if body != len(payload) {
		return 0, .Corrupt_Record
	}
	return written, .None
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
	count, rerr := decode_record_mems(payload, cs.mems[:cs.col_count])
	if rerr != .None {
		return rerr
	}
	for i in count ..< cs.col_count {
		cs.mems[i] = Mem{}
	}
	cs.decoded = true
	return .None
}

@(private, require_results)
cursor_exec_open_read :: proc(vm: ^VDBE, instr: Instruction) -> Error {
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
	if cs.mems.allocator.procedure == nil {
		cs.mems.allocator = vm.allocator
	}
	if len(cs.mems) < cs.col_count {
		if rerr := resize(&cs.mems, cs.col_count); rerr != nil {
			return .Out_Of_Memory
		}
	}
	return .None
}

@(private, require_results)
cursor_exec_close :: proc(vm: ^VDBE, instr: Instruction) -> Error {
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
	return .None
}

@(private, require_results)
cursor_exec_nav :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	slot := int(instr.p1)
	if slot < 0 || slot >= len(vm.cursors) {
		return .Invalid_Argument
	}
	cs := &vm.cursors[slot]
	if !cs.open {
		return .Invalid_Argument
	}
	cs.decoded = false
	err: Error
	if instr.op == .Rewind {
		err = cursor_first(&cs.cursor)
		if err == .Not_Found {
			return jump_to(st, vm, instr.p2)
		}
	} else {
		err = cursor_next(&cs.cursor)
		if err == .None {
			return jump_to(st, vm, instr.p2)
		}
		if err == .Not_Found {
			return .None
		}
	}
	return err
}

@(private, require_results)
cursor_exec_seek_rowid :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	slot := int(instr.p1)
	if slot < 0 || slot >= len(vm.cursors) || instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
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
	if instr.p5 != 0 {
		if instr.p5 == 2 {
			found, ferr := cursor_rowid(&cs.cursor)
			if ferr != .None {
				return ferr
			}
			if found == target {
				nerr := cursor_next(&cs.cursor)
				if nerr == .Not_Found {
					return jump_to(st, vm, instr.p2)
				}
				if nerr != .None {
					return nerr
				}
			}
		}
		return .None
	}
	found, rerr := cursor_rowid(&cs.cursor)
	if rerr != .None {
		return rerr
	}
	if found != target {
		return jump_to(st, vm, instr.p2)
	}
	return .None
}

@(private, require_results)
cursor_exec_seek_index :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	slot := int(instr.p1)
	if slot < 0 || slot >= len(vm.cursors) || instr.p3 < 0 || int(instr.p3) >= len(vm.regs) {
		return .Invalid_Argument
	}
	cs := &vm.cursors[slot]
	if !cs.open {
		return .Invalid_Argument
	}
	cs.decoded = false
	target := vm.regs[int(instr.p3)]
	err := cursor_index_seek_prefix(&cs.cursor, []Mem{target})
	if err == .Not_Found {
		return jump_to(st, vm, instr.p2)
	}
	return err
}

@(private, require_results)
cursor_exec_read :: proc(vm: ^VDBE, instr: Instruction) -> Error {
	if instr.op == .Rowid {
		slot := int(instr.p2)
		if slot < 0 || slot >= len(vm.cursors) || instr.p1 < 0 || int(instr.p1) >= len(vm.regs) {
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
		return .None
	}
	slot := int(instr.p2)
	dest := int(instr.p1)
	col := int(instr.p3)
	if slot < 0 || slot >= len(vm.cursors) || dest < 0 || dest >= len(vm.regs) {
		return .Invalid_Argument
	}
	cs := &vm.cursors[slot]
	if !cs.open || col < 0 || col >= cs.col_count {
		return .Invalid_Argument
	}
	if err := ensure_cursor_decoded(vm, cs); err != .None {
		return err
	}
	value := cs.mems[col]
	if instr.p5 == u16(Affinity.Real) && value.kind == .Int {
		value = Mem{kind = .Real, r = f64(value.i)}
	}
	vm.regs[dest] = value
	return .None
}

@(private, require_results)
exec_cursor :: proc(st: ^Prepared_Stmt, vm: ^VDBE, instr: Instruction) -> Error {
	#partial switch instr.op {
	case .Open_Read:
		return cursor_exec_open_read(vm, instr)
	case .Close:
		return cursor_exec_close(vm, instr)
	case .Rewind, .Next:
		return cursor_exec_nav(st, vm, instr)
	case .Seek_Rowid:
		return cursor_exec_seek_rowid(st, vm, instr)
	case .Seek_Index:
		return cursor_exec_seek_index(st, vm, instr)
	case .Rowid, .Column:
		return cursor_exec_read(vm, instr)
	}
	return .None
}
