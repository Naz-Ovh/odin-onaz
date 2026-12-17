package sui_core

import "base:runtime"
import bcs "onaz:encoding/bcs"

// Explicit BCS decoders for Sui transaction data types. Decoders allocate
// their strings/slices with the supplied allocator; callers release them
// with the matching destroy proc. On error every partial allocation is
// rolled back and the zero value is returned.

@(private = "package", require_results)
decode_type_input_struct :: proc(
	d: ^bcs.Decoder,
	allocator: runtime.Allocator,
) -> (Type_Input_Struct, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	addr, aerr := address_decode(d)
	if aerr != .None {
		return {}, aerr
	}
	module_str, merr := bcs.get_string(d)
	if merr != .None {
		return {}, map_bcs_error(merr)
	}
	module_copy, mcerr := copy_string_alloc(module_str, allocator)
	if mcerr != .None {
		return {}, mcerr
	}
	name_str, nerr := bcs.get_string(d)
	if nerr != .None {
		delete(module_copy, allocator)
		return {}, map_bcs_error(nerr)
	}
	name_copy, ncerr := copy_string_alloc(name_str, allocator)
	if ncerr != .None {
		delete(module_copy, allocator)
		return {}, ncerr
	}
	count, cerr := bcs.get_seq_len(d)
	if cerr != .None {
		delete(module_copy, allocator)
		delete(name_copy, allocator)
		return {}, map_bcs_error(cerr)
	}
	params: []Type_Input
	if count > 0 {
		if count > max(int) / size_of(Type_Input) {
			delete(module_copy, allocator)
			delete(name_copy, allocator)
			return {}, .Bcs_Length_Overflow
		}
		allocated, aerr2 := make([]Type_Input, count, allocator)
		if aerr2 != nil {
			delete(module_copy, allocator)
			delete(name_copy, allocator)
			return {}, .Alloc_Failed
		}
		params = allocated
	}
	for i in 0 ..< count {
		param, perr2 := type_input_decode(d, allocator)
		if perr2 != .None {
			for j in 0 ..< i {
				type_input_destroy(&params[j], allocator)
			}
			delete(params, allocator)
			delete(module_copy, allocator)
			delete(name_copy, allocator)
			return {}, perr2
		}
		params[i] = param
	}
	return Type_Input_Struct{
		address = addr,
		module = module_copy,
		name = name_copy,
		type_params = params,
	}, .None
}

@(require_results)
decode_type_input_impl :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> (Type_Input, Error) {
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		return Type_Input_Bool{}, .None
	case 1:
		return Type_Input_U8{}, .None
	case 2:
		return Type_Input_U64{}, .None
	case 3:
		return Type_Input_U128{}, .None
	case 4:
		return Type_Input_Address{}, .None
	case 5:
		return Type_Input_Signer{}, .None
	case 6:
		ptr, perr := new(Type_Input, allocator)
		if perr != nil {
			return {}, .Alloc_Failed
		}
		child, cerr := type_input_decode(d, allocator)
		if cerr != .None {
			free(ptr, allocator)
			return {}, cerr
		}
		ptr^ = child
		return Type_Input_Vector{element = ptr}, .None
	case 7:
		st, serr := decode_type_input_struct(d, allocator)
		if serr != .None {
			return {}, serr
		}
		return st, .None
	case 8:
		return Type_Input_U16{}, .None
	case 9:
		return Type_Input_U32{}, .None
	case 10:
		return Type_Input_U256{}, .None
	}
	return {}, .Invalid_Transaction_Data
}

@(require_results)
type_input_decode :: proc(d: ^bcs.Decoder, allocator := context.allocator) -> (Type_Input, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	return decode_type_input_impl(d, allocator)
}

@(require_results)
argument_decode :: proc(d: ^bcs.Decoder) -> (Argument, Error) {
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		return Argument_Gas_Coin{}, .None
	case 1:
		index, ierr := bcs.get_u16(d)
		if ierr != .None {
			return {}, map_bcs_error(ierr)
		}
		return Argument_Input{index = index}, .None
	case 2:
		index, ierr := bcs.get_u16(d)
		if ierr != .None {
			return {}, map_bcs_error(ierr)
		}
		return Argument_Result{index = index}, .None
	case 3:
		command, cerr := bcs.get_u16(d)
		if cerr != .None {
			return {}, map_bcs_error(cerr)
		}
		index, ierr := bcs.get_u16(d)
		if ierr != .None {
			return {}, map_bcs_error(ierr)
		}
		return Argument_Nested_Result{command = command, index = index}, .None
	}
	return {}, .Invalid_Transaction_Data
}

@(private = "package", require_results)
decode_arguments :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> ([]Argument, Error) {
	count, cerr := bcs.get_seq_len(d)
	if cerr != .None {
		return nil, map_bcs_error(cerr)
	}
	if count > max(int) / size_of(Argument) {
		return nil, .Bcs_Length_Overflow
	}
	out: []Argument
	if count > 0 {
		allocated, aerr := make([]Argument, count, allocator)
		if aerr != nil {
			return nil, .Alloc_Failed
		}
		out = allocated
	}
	for i in 0 ..< count {
		arg, aerr2 := argument_decode(d)
		if aerr2 != .None {
			delete(out, allocator)
			return nil, aerr2
		}
		out[i] = arg
	}
	return out, .None
}

@(require_results)
programmable_move_call_decode :: proc(
	d: ^bcs.Decoder,
	allocator := context.allocator,
) -> (Programmable_Move_Call, Error) {
	out: Programmable_Move_Call
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	pkg, perr := address_decode(d)
	if perr != .None {
		return {}, perr
	}
	out.package_id = pkg
	mod_raw, merr := bcs.get_string(d)
	if merr != .None {
		return {}, map_bcs_error(merr)
	}
	mod_copy, mcerr := copy_string_alloc(mod_raw, allocator)
	if mcerr != .None {
		return {}, mcerr
	}
	out.module = mod_copy
	fn_raw, ferr := bcs.get_string(d)
	if ferr != .None {
		programmable_move_call_destroy(&out, allocator)
		return {}, map_bcs_error(ferr)
	}
	fn_copy, fcerr := copy_string_alloc(fn_raw, allocator)
	if fcerr != .None {
		programmable_move_call_destroy(&out, allocator)
		return {}, fcerr
	}
	out.function = fn_copy
	type_count, tcerr := bcs.get_seq_len(d)
	if tcerr != .None {
		programmable_move_call_destroy(&out, allocator)
		return {}, map_bcs_error(tcerr)
	}
	if type_count > 0 {
		if type_count > max(int) / size_of(Type_Input) {
			programmable_move_call_destroy(&out, allocator)
			return {}, .Bcs_Length_Overflow
		}
		tis, taerr := make([]Type_Input, type_count, allocator)
		if taerr != nil {
			programmable_move_call_destroy(&out, allocator)
			return {}, .Alloc_Failed
		}
		out.type_arguments = tis
		for i in 0 ..< type_count {
			ti, tierr := type_input_decode(d, allocator)
			if tierr != .None {
				programmable_move_call_destroy(&out, allocator)
				return {}, tierr
			}
			out.type_arguments[i] = ti
		}
	}
	args, aerr := decode_arguments(d, allocator)
	if aerr != .None {
		programmable_move_call_destroy(&out, allocator)
		return {}, aerr
	}
	out.arguments = args
	return out, .None
}

@(private = "package", require_results)
decode_modules :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> ([][]u8, Error) {
	count, cerr := bcs.get_seq_len(d)
	if cerr != .None {
		return nil, map_bcs_error(cerr)
	}
	if count > max(int) / size_of([]u8) {
		return nil, .Bcs_Length_Overflow
	}
	out: [][]u8
	if count > 0 {
		allocated, aerr := make([][]u8, count, allocator)
		if aerr != nil {
			return nil, .Alloc_Failed
		}
		out = allocated
	}
	for i in 0 ..< count {
		raw, rerr := bcs.get_bytes(d)
		if rerr != .None {
			for j in 0 ..< i {
				delete(out[j], allocator)
			}
			delete(out, allocator)
			return nil, map_bcs_error(rerr)
		}
		copied, ccerr := copy_bytes_alloc(raw, allocator)
		if ccerr != .None {
			for j in 0 ..< i {
				delete(out[j], allocator)
			}
			delete(out, allocator)
			return nil, ccerr
		}
		out[i] = copied
	}
	return out, .None
}

@(private = "package", require_results)
decode_dependencies :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> ([]Address, Error) {
	count, cerr := bcs.get_seq_len(d)
	if cerr != .None {
		return nil, map_bcs_error(cerr)
	}
	if count > max(int) / size_of(Address) {
		return nil, .Bcs_Length_Overflow
	}
	out: []Address
	if count > 0 {
		allocated, aerr := make([]Address, count, allocator)
		if aerr != nil {
			return nil, .Alloc_Failed
		}
		out = allocated
	}
	for i in 0 ..< count {
		addr, aerr2 := address_decode(d)
		if aerr2 != .None {
			delete(out, allocator)
			return nil, aerr2
		}
		out[i] = addr
	}
	return out, .None
}

@(private = "package", require_results)
decode_command_publish :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> (Command, Error) {
	modules, merr := decode_modules(d, allocator)
	if merr != .None {
		return {}, merr
	}
	deps, derr := decode_dependencies(d, allocator)
	if derr != .None {
		modules_destroy(modules, allocator)
		return {}, derr
	}
	return Command_Publish{modules = modules, dependencies = deps}, .None
}

@(private = "package", require_results)
decode_command_make_move_vec :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> (Command, Error) {
	present, perr := bcs.get_option_tag(d)
	if perr != .None {
		return {}, map_bcs_error(perr)
	}
	out := Command_Make_Move_Vec{}
	if present {
		ti, tierr := type_input_decode(d, allocator)
		if tierr != .None {
			return {}, tierr
		}
		out.type_input = ti
	}
	elements, eerr := decode_arguments(d, allocator)
	if eerr != .None {
		if ti, ok := out.type_input.?; ok {
			type_input_destroy(&ti, allocator)
		}
		return {}, eerr
	}
	out.elements = elements
	return out, .None
}

@(private = "package", require_results)
decode_command_upgrade :: proc(d: ^bcs.Decoder, allocator: runtime.Allocator) -> (Command, Error) {
	modules, merr := decode_modules(d, allocator)
	if merr != .None {
		return {}, merr
	}
	deps, derr := decode_dependencies(d, allocator)
	if derr != .None {
		modules_destroy(modules, allocator)
		return {}, derr
	}
	pkg, perr := address_decode(d)
	if perr != .None {
		modules_destroy(modules, allocator)
		delete(deps, allocator)
		return {}, perr
	}
	ticket, terr := argument_decode(d)
	if terr != .None {
		modules_destroy(modules, allocator)
		delete(deps, allocator)
		return {}, terr
	}
	return Command_Upgrade{
		modules = modules,
		dependencies = deps,
		package_id = pkg,
		ticket = ticket,
	}, .None
}

@(require_results)
command_decode :: proc(d: ^bcs.Decoder, allocator := context.allocator) -> (Command, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		call, cerr := programmable_move_call_decode(d, allocator)
		if cerr != .None {
			return {}, cerr
		}
		return Command_Move_Call{call = call}, .None
	case 1:
		objects, oerr := decode_arguments(d, allocator)
		if oerr != .None {
			return {}, oerr
		}
		addr, aerr := argument_decode(d)
		if aerr != .None {
			delete(objects, allocator)
			return {}, aerr
		}
		return Command_Transfer_Objects{objects = objects, address = addr}, .None
	case 2:
		coin, cerr := argument_decode(d)
		if cerr != .None {
			return {}, cerr
		}
		amounts, aerr := decode_arguments(d, allocator)
		if aerr != .None {
			return {}, aerr
		}
		return Command_Split_Coins{coin = coin, amounts = amounts}, .None
	case 3:
		dst, derr := argument_decode(d)
		if derr != .None {
			return {}, derr
		}
		sources, serr := decode_arguments(d, allocator)
		if serr != .None {
			return {}, serr
		}
		return Command_Merge_Coins{destination = dst, sources = sources}, .None
	case 4:
		return decode_command_publish(d, allocator)
	case 5:
		return decode_command_make_move_vec(d, allocator)
	case 6:
		return decode_command_upgrade(d, allocator)
	}
	return {}, .Invalid_Transaction_Data
}

@(require_results)
programmable_transaction_decode :: proc(
	d: ^bcs.Decoder,
	allocator := context.allocator,
) -> (Programmable_Transaction, Error) {
	out: Programmable_Transaction
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	input_count, icerr := bcs.get_seq_len(d)
	if icerr != .None {
		return {}, map_bcs_error(icerr)
	}
	if input_count > max(int) / size_of(Call_Arg) {
		return {}, .Bcs_Length_Overflow
	}
	if input_count > 0 {
		inputs, iaerr := make([]Call_Arg, input_count, allocator)
		if iaerr != nil {
			return {}, .Alloc_Failed
		}
		out.inputs = inputs
	}
	for i in 0 ..< input_count {
		arg, aerr := call_arg_decode(d, allocator)
		if aerr != .None {
			programmable_transaction_destroy(&out, allocator)
			return {}, aerr
		}
		out.inputs[i] = arg
	}
	cmd_count, ccerr := bcs.get_seq_len(d)
	if ccerr != .None {
		programmable_transaction_destroy(&out, allocator)
		return {}, map_bcs_error(ccerr)
	}
	if cmd_count > max(int) / size_of(Command) {
		programmable_transaction_destroy(&out, allocator)
		return {}, .Bcs_Length_Overflow
	}
	if cmd_count > 0 {
		cmds, caerr := make([]Command, cmd_count, allocator)
		if caerr != nil {
			programmable_transaction_destroy(&out, allocator)
			return {}, .Alloc_Failed
		}
		out.commands = cmds
	}
	for i in 0 ..< cmd_count {
		cmd, cerr := command_decode(d, allocator)
		if cerr != .None {
			programmable_transaction_destroy(&out, allocator)
			return {}, cerr
		}
		out.commands[i] = cmd
	}
	return out, .None
}

@(require_results)
transaction_kind_decode :: proc(
	d: ^bcs.Decoder,
	allocator := context.allocator,
) -> (Transaction_Kind, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	if tag != 0 {
		return {}, .Invalid_Transaction_Data
	}
	pt, perr := programmable_transaction_decode(d, allocator)
	if perr != .None {
		return {}, perr
	}
	return Transaction_Kind_Programmable{transaction = pt}, .None
}

@(require_results)
gas_data_decode :: proc(d: ^bcs.Decoder, allocator := context.allocator) -> (Gas_Data, Error) {
	out: Gas_Data
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	count, cerr := bcs.get_seq_len(d)
	if cerr != .None {
		return {}, map_bcs_error(cerr)
	}
	if count > max(int) / size_of(Object_Ref) {
		return {}, .Bcs_Length_Overflow
	}
	if count > 0 {
		payment, paerr := make([]Object_Ref, count, allocator)
		if paerr != nil {
			return {}, .Alloc_Failed
		}
		out.payment = payment
	}
	for i in 0 ..< count {
		ref, rerr := object_ref_decode(d)
		if rerr != .None {
			gas_data_destroy(&out, allocator)
			return {}, rerr
		}
		out.payment[i] = ref
	}
	owner, oerr := address_decode(d)
	if oerr != .None {
		gas_data_destroy(&out, allocator)
		return {}, oerr
	}
	out.owner = owner
	price, perr := bcs.get_u64(d)
	if perr != .None {
		gas_data_destroy(&out, allocator)
		return {}, map_bcs_error(perr)
	}
	out.price = price
	budget, berr := bcs.get_u64(d)
	if berr != .None {
		gas_data_destroy(&out, allocator)
		return {}, map_bcs_error(berr)
	}
	out.budget = budget
	return out, .None
}

@(require_results)
transaction_expiration_decode :: proc(d: ^bcs.Decoder) -> (Transaction_Expiration, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	switch tag {
	case 0:
		return Expiration_None{}, .None
	case 1:
		epoch, eerr := bcs.get_u64(d)
		if eerr != .None {
			return {}, map_bcs_error(eerr)
		}
		return Expiration_Epoch{epoch = epoch}, .None
	}
	return {}, .Invalid_Transaction_Data
}

@(require_results)
transaction_data_decode :: proc(
	d: ^bcs.Decoder,
	allocator := context.allocator,
) -> (Transaction_Data, Error) {
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	tag, terr := bcs.get_variant(d)
	if terr != .None {
		return {}, map_bcs_error(terr)
	}
	if tag != 0 {
		return {}, .Invalid_Transaction_Data
	}
	out: Transaction_Data
	if err := bcs.decoder_enter_container(d); err != .None {
		return {}, map_bcs_error(err)
	}
	defer bcs.decoder_leave_container(d)
	kind, kerr := transaction_kind_decode(d, allocator)
	if kerr != .None {
		return {}, kerr
	}
	out.kind = kind
	sender, serr := address_decode(d)
	if serr != .None {
		transaction_data_destroy(&out, allocator)
		return {}, serr
	}
	out.sender = sender
	gas, gerr := gas_data_decode(d, allocator)
	if gerr != .None {
		transaction_data_destroy(&out, allocator)
		return {}, gerr
	}
	out.gas_data = gas
	exp, eerr := transaction_expiration_decode(d)
	if eerr != .None {
		transaction_data_destroy(&out, allocator)
		return {}, eerr
	}
	out.expiration = exp
	return out, .None
}
