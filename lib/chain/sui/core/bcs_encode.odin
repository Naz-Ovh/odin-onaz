package sui_core

import bcs "onaz:encoding/bcs"

// Explicit BCS encoders for Sui transaction data types. Each function
// appends one value to e and returns the package Error. Variant tags are the
// Sui enum indices documented in types.odin.

@(private = "package", require_results)
put_variant :: proc(e: ^bcs.Encoder, index: u32) -> Error {
	return map_bcs_error(bcs.put_variant(e, index))
}

@(require_results)
address_encode :: proc(e: ^bcs.Encoder, addr: Address) -> Error {
	raw := address_bytes(addr)
	return map_bcs_error(bcs.put_raw(e, raw[:]))
}

@(require_results)
object_digest_encode :: proc(e: ^bcs.Encoder, digest: Object_Digest) -> Error {
	raw := object_digest_bytes(digest)
	// Sui's ObjectDigest serializes as serde bytes: ULEB128 length 0x20
	// followed by the 32 bytes (see @mysten/sui bcs.byteVector).
	return map_bcs_error(bcs.put_bytes(e, raw[:]))
}

@(require_results)
object_ref_encode :: proc(e: ^bcs.Encoder, ref: Object_Ref) -> Error {
	if err := address_encode(e, ref.object_id); err != .None {
		return err
	}
	if err := map_bcs_error(bcs.put_u64(e, ref.version)); err != .None {
		return err
	}
	return object_digest_encode(e, ref.digest)
}

@(require_results)
shared_object_mutability_encode :: proc(e: ^bcs.Encoder, m: Shared_Object_Mutability) -> Error {
	return put_variant(e, u32(m))
}

@(require_results)
object_arg_encode :: proc(e: ^bcs.Encoder, arg: Object_Arg) -> Error {
	switch v in arg {
	case Object_Arg_Imm_Or_Owned:
		if err := put_variant(e, 0); err != .None {
			return err
		}
		return object_ref_encode(e, v.reference)
	case Object_Arg_Shared:
		if err := put_variant(e, 1); err != .None {
			return err
		}
		if err := address_encode(e, v.id); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_u64(e, v.initial_shared_version)); err != .None {
			return err
		}
		return shared_object_mutability_encode(e, v.mutability)
	case Object_Arg_Receiving:
		if err := put_variant(e, 2); err != .None {
			return err
		}
		return object_ref_encode(e, v.reference)
	}
	return .Invalid_Transaction_Data
}

@(require_results)
call_arg_encode :: proc(e: ^bcs.Encoder, arg: Call_Arg) -> Error {
	switch v in arg {
	case Call_Arg_Pure:
		if err := put_variant(e, 0); err != .None {
			return err
		}
		return map_bcs_error(bcs.put_bytes(e, v.bytes))
	case Call_Arg_Object:
		if err := put_variant(e, 1); err != .None {
			return err
		}
		return object_arg_encode(e, v.object)
	}
	return .Invalid_Transaction_Data
}

@(private = "package", require_results)
encode_empty_type_input :: proc(e: ^bcs.Encoder, tag: u32) -> Error {
	return put_variant(e, tag)
}

@(require_results)
type_input_encode :: proc(e: ^bcs.Encoder, ti: Type_Input) -> Error {
	switch v in ti {
	case Type_Input_Bool:
		return encode_empty_type_input(e, 0)
	case Type_Input_U8:
		return encode_empty_type_input(e, 1)
	case Type_Input_U64:
		return encode_empty_type_input(e, 2)
	case Type_Input_U128:
		return encode_empty_type_input(e, 3)
	case Type_Input_Address:
		return encode_empty_type_input(e, 4)
	case Type_Input_Signer:
		return encode_empty_type_input(e, 5)
	case Type_Input_Vector:
		if err := put_variant(e, 6); err != .None {
			return err
		}
		if v.element == nil {
			return .Invalid_Transaction_Data
		}
		return type_input_encode(e, v.element^)
	case Type_Input_Struct:
		if err := put_variant(e, 7); err != .None {
			return err
		}
		if err := address_encode(e, v.address); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_string(e, v.module)); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_string(e, v.name)); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_seq_len(e, len(v.type_params))); err != .None {
			return err
		}
		for param in v.type_params {
			if err := type_input_encode(e, param); err != .None {
				return err
			}
		}
		return .None
	case Type_Input_U16:
		return encode_empty_type_input(e, 8)
	case Type_Input_U32:
		return encode_empty_type_input(e, 9)
	case Type_Input_U256:
		return encode_empty_type_input(e, 10)
	}
	return .Invalid_Transaction_Data
}

@(require_results)
argument_encode :: proc(e: ^bcs.Encoder, arg: Argument) -> Error {
	switch v in arg {
	case Argument_Gas_Coin:
		return put_variant(e, 0)
	case Argument_Input:
		if err := put_variant(e, 1); err != .None {
			return err
		}
		return map_bcs_error(bcs.put_u16(e, v.index))
	case Argument_Result:
		if err := put_variant(e, 2); err != .None {
			return err
		}
		return map_bcs_error(bcs.put_u16(e, v.index))
	case Argument_Nested_Result:
		if err := put_variant(e, 3); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_u16(e, v.command)); err != .None {
			return err
		}
		return map_bcs_error(bcs.put_u16(e, v.index))
	}
	return .Invalid_Transaction_Data
}

@(private = "package", require_results)
encode_arguments :: proc(e: ^bcs.Encoder, args: []Argument) -> Error {
	if err := map_bcs_error(bcs.put_seq_len(e, len(args))); err != .None {
		return err
	}
	for arg in args {
		if err := argument_encode(e, arg); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
programmable_move_call_encode :: proc(e: ^bcs.Encoder, call: Programmable_Move_Call) -> Error {
	if err := address_encode(e, call.package_id); err != .None {
		return err
	}
	if err := map_bcs_error(bcs.put_string(e, call.module)); err != .None {
		return err
	}
	if err := map_bcs_error(bcs.put_string(e, call.function)); err != .None {
		return err
	}
	if err := map_bcs_error(bcs.put_seq_len(e, len(call.type_arguments))); err != .None {
		return err
	}
	for ti in call.type_arguments {
		if err := type_input_encode(e, ti); err != .None {
			return err
		}
	}
	return encode_arguments(e, call.arguments)
}

@(require_results)
command_encode :: proc(e: ^bcs.Encoder, cmd: Command) -> Error {
	switch v in cmd {
	case Command_Move_Call:
		if err := put_variant(e, 0); err != .None {
			return err
		}
		return programmable_move_call_encode(e, v.call)
	case Command_Transfer_Objects:
		if err := put_variant(e, 1); err != .None {
			return err
		}
		if err := encode_arguments(e, v.objects); err != .None {
			return err
		}
		return argument_encode(e, v.address)
	case Command_Split_Coins:
		if err := put_variant(e, 2); err != .None {
			return err
		}
		if err := argument_encode(e, v.coin); err != .None {
			return err
		}
		return encode_arguments(e, v.amounts)
	case Command_Merge_Coins:
		if err := put_variant(e, 3); err != .None {
			return err
		}
		if err := argument_encode(e, v.destination); err != .None {
			return err
		}
		return encode_arguments(e, v.sources)
	case Command_Publish:
		if err := put_variant(e, 4); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_seq_len(e, len(v.modules))); err != .None {
			return err
		}
		for module in v.modules {
			if err := map_bcs_error(bcs.put_bytes(e, module)); err != .None {
				return err
			}
		}
		if err := map_bcs_error(bcs.put_seq_len(e, len(v.dependencies))); err != .None {
			return err
		}
		for dep in v.dependencies {
			if err := address_encode(e, dep); err != .None {
				return err
			}
		}
		return .None
	case Command_Make_Move_Vec:
		if err := put_variant(e, 5); err != .None {
			return err
		}
		if ti, present := v.type_input.?; present {
			if err := map_bcs_error(bcs.put_option_tag(e, true)); err != .None {
				return err
			}
			if err := type_input_encode(e, ti); err != .None {
				return err
			}
		} else {
			if err := map_bcs_error(bcs.put_option_tag(e, false)); err != .None {
				return err
			}
		}
		return encode_arguments(e, v.elements)
	case Command_Upgrade:
		if err := put_variant(e, 6); err != .None {
			return err
		}
		if err := map_bcs_error(bcs.put_seq_len(e, len(v.modules))); err != .None {
			return err
		}
		for module in v.modules {
			if err := map_bcs_error(bcs.put_bytes(e, module)); err != .None {
				return err
			}
		}
		if err := map_bcs_error(bcs.put_seq_len(e, len(v.dependencies))); err != .None {
			return err
		}
		for dep in v.dependencies {
			if err := address_encode(e, dep); err != .None {
				return err
			}
		}
		if err := address_encode(e, v.package_id); err != .None {
			return err
		}
		return argument_encode(e, v.ticket)
	}
	return .Invalid_Transaction_Data
}

@(require_results)
programmable_transaction_encode :: proc(e: ^bcs.Encoder, pt: Programmable_Transaction) -> Error {
	if err := map_bcs_error(bcs.put_seq_len(e, len(pt.inputs))); err != .None {
		return err
	}
	for input in pt.inputs {
		if err := call_arg_encode(e, input); err != .None {
			return err
		}
	}
	if err := map_bcs_error(bcs.put_seq_len(e, len(pt.commands))); err != .None {
		return err
	}
	for cmd in pt.commands {
		if err := command_encode(e, cmd); err != .None {
			return err
		}
	}
	return .None
}

@(require_results)
transaction_kind_encode :: proc(e: ^bcs.Encoder, kind: Transaction_Kind) -> Error {
	switch v in kind {
	case Transaction_Kind_Programmable:
		if err := put_variant(e, 0); err != .None {
			return err
		}
		return programmable_transaction_encode(e, v.transaction)
	}
	return .Invalid_Transaction_Data
}

@(require_results)
gas_data_encode :: proc(e: ^bcs.Encoder, gas: Gas_Data) -> Error {
	if err := map_bcs_error(bcs.put_seq_len(e, len(gas.payment))); err != .None {
		return err
	}
	for ref in gas.payment {
		if err := object_ref_encode(e, ref); err != .None {
			return err
		}
	}
	if err := address_encode(e, gas.owner); err != .None {
		return err
	}
	if err := map_bcs_error(bcs.put_u64(e, gas.price)); err != .None {
		return err
	}
	return map_bcs_error(bcs.put_u64(e, gas.budget))
}

@(require_results)
transaction_expiration_encode :: proc(e: ^bcs.Encoder, exp: Transaction_Expiration) -> Error {
	switch v in exp {
	case Expiration_None:
		return put_variant(e, 0)
	case Expiration_Epoch:
		if err := put_variant(e, 1); err != .None {
			return err
		}
		return map_bcs_error(bcs.put_u64(e, v.epoch))
	}
	return .Invalid_Transaction_Data
}

@(require_results)
transaction_data_encode :: proc(e: ^bcs.Encoder, tx: Transaction_Data) -> Error {
	// TransactionData::V1 is enum variant 0.
	if err := put_variant(e, 0); err != .None {
		return err
	}
	if err := transaction_kind_encode(e, tx.kind); err != .None {
		return err
	}
	if err := address_encode(e, tx.sender); err != .None {
		return err
	}
	if err := gas_data_encode(e, tx.gas_data); err != .None {
		return err
	}
	return transaction_expiration_encode(e, tx.expiration)
}
