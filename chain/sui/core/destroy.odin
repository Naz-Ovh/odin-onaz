package sui_core

// Release the allocations owned by decoded or builder-constructed
// transaction values. All destroy procs are safe on zero values, borrowed
// slices must not be passed (only values produced by the builder or the
// allocating decoders own their strings/slices).

type_input_destroy :: proc(ti: ^Type_Input, allocator := context.allocator) {
	if ti == nil {
		return
	}
	switch v in ti^ {
	case Type_Input_Bool, Type_Input_U8, Type_Input_U64, Type_Input_U128,
		Type_Input_Address, Type_Input_Signer, Type_Input_U16, Type_Input_U32, Type_Input_U256:
		// no allocations
	case Type_Input_Vector:
		if v.element != nil {
			type_input_destroy(v.element, allocator)
			free(v.element, allocator)
		}
	case Type_Input_Struct:
		delete(v.module, allocator)
		delete(v.name, allocator)
		for i in 0 ..< len(v.type_params) {
			type_input_destroy(&v.type_params[i], allocator)
		}
		delete(v.type_params, allocator)
	}
	ti^ = nil
}

call_arg_destroy :: proc(arg: ^Call_Arg, allocator := context.allocator) {
	if arg == nil {
		return
	}
	switch v in arg^ {
	case Call_Arg_Pure:
		delete(v.bytes, allocator)
	case Call_Arg_Object:
		// no allocations
	}
	arg^ = nil
}

programmable_move_call_destroy :: proc(call: ^Programmable_Move_Call, allocator := context.allocator) {
	if call == nil {
		return
	}
	delete(call.module, allocator)
	delete(call.function, allocator)
	for i in 0 ..< len(call.type_arguments) {
		type_input_destroy(&call.type_arguments[i], allocator)
	}
	delete(call.type_arguments, allocator)
	delete(call.arguments, allocator)
	call^ = {}
}

modules_destroy :: proc(modules: [][]u8, allocator := context.allocator) {
	for module in modules {
		delete(module, allocator)
	}
	delete(modules, allocator)
}

command_destroy :: proc(cmd: ^Command, allocator := context.allocator) {
	if cmd == nil {
		return
	}
	switch v in cmd^ {
	case Command_Move_Call:
		call := v.call
		programmable_move_call_destroy(&call, allocator)
	case Command_Transfer_Objects:
		delete(v.objects, allocator)
	case Command_Split_Coins:
		delete(v.amounts, allocator)
	case Command_Merge_Coins:
		delete(v.sources, allocator)
	case Command_Publish:
		modules_destroy(v.modules, allocator)
		delete(v.dependencies, allocator)
	case Command_Make_Move_Vec:
		if ti, present := v.type_input.?; present {
			type_input_destroy(&ti, allocator)
		}
		delete(v.elements, allocator)
	case Command_Upgrade:
		modules_destroy(v.modules, allocator)
		delete(v.dependencies, allocator)
	}
	cmd^ = nil
}

programmable_transaction_destroy :: proc(pt: ^Programmable_Transaction, allocator := context.allocator) {
	if pt == nil {
		return
	}
	for i in 0 ..< len(pt.inputs) {
		call_arg_destroy(&pt.inputs[i], allocator)
	}
	delete(pt.inputs, allocator)
	for i in 0 ..< len(pt.commands) {
		command_destroy(&pt.commands[i], allocator)
	}
	delete(pt.commands, allocator)
	pt^ = {}
}

gas_data_destroy :: proc(gas: ^Gas_Data, allocator := context.allocator) {
	if gas == nil {
		return
	}
	delete(gas.payment, allocator)
	gas^ = {}
}

transaction_data_destroy :: proc(tx: ^Transaction_Data, allocator := context.allocator) {
	if tx == nil {
		return
	}
	switch v in tx.kind {
	case Transaction_Kind_Programmable:
		pt := v.transaction
		programmable_transaction_destroy(&pt, allocator)
	}
	gas_data_destroy(&tx.gas_data, allocator)
	tx^ = {}
}
