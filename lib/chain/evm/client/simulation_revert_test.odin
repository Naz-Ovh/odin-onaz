package client

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import abi "onaz:chain/evm/abi"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
SR_JSON_ABI: string = `[
{"type":"error","name":"InsufficientBalance","inputs":[{"name":"available","type":"uint256"},{"name":"required","type":"uint256"}]},
{"type":"error","name":"BadItems","inputs":[{"name":"items","type":"tuple[]","components":[{"name":"who","type":"address"},{"name":"amount","type":"uint256"}]},{"name":"note","type":"string"}]},
{"type":"error","name":"burn","inputs":[{"name":"value","type":"uint256"}]},
{"type":"error","name":"collate_propagate_storage","inputs":[{"name":"data","type":"bytes16"}]},
{"type":"error","name":"Ping","inputs":[]}
]`

@(private)
SR_STD_ERROR_HEX :: "0x08c379a0"

@(private)
sr_addr :: proc(b: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< len(out) {
		out[i] = b
	}
	return out
}

@(private)
sr_write_word_u64 :: proc(dst: []u8, pos: int, value: u64) {
	for i in 0 ..< 8 {
		dst[pos + 24 + i] = u8(value >> (56 - u8(i) * 8))
	}
}

@(private)
sr_copy_mut :: proc(src: []u8) -> []u8 {
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private, require_results)
sr_hex :: proc(bytes: []u8, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "0x")
	digits := "0123456789abcdef"
	for byte in bytes {
		strings.write_byte(&b, digits[byte >> 4])
		strings.write_byte(&b, digits[byte & 0x0f])
	}
	return strings.to_string(b)
}

@(private, require_results)
sr_error :: proc(data: string) -> rpc.Rpc_Error {
	return rpc.Rpc_Error{code = -32000, message = "execution reverted", data = data}
}

@(private, require_results)
sr_find_error :: proc(contract: ^abi.Contract_Abi, name: string) -> ^abi.Abi_Error {
	for &er in contract.errors {
		if er.name == name {
			return &er
		}
	}
	return nil
}

@(private, require_results)
sr_setup :: proc(
	t: ^testing.T,
	contract: ^abi.Contract_Abi,
	entries: []abi.Selector_Entry,
	scratch: []u8,
) -> abi.Error_Selector_Index {
	parsed, err := abi.parse_json_abi(transmute([]u8)SR_JSON_ABI)
	testing.expect_value(t, err, abi.Error.None)
	contract^ = parsed
	required, req_status := abi.selector_errors_required_scratch(contract.errors)
	testing.expect(t, req_status == .Ok && required <= len(scratch))
	index, status := abi.selector_index_build_errors(contract.errors, entries, scratch[:required])
	testing.expect_value(t, status, abi.Selector_Index_Status.Ok)
	return index
}

@(private, require_results)
sr_encode :: proc(t: ^testing.T, er: ^abi.Abi_Error, values: []abi.Abi_Value) -> []u8 {
	input_types, terr := abi.types_from_params(er.inputs)
	testing.expect_value(t, terr, abi.Error.None)
	defer delete(input_types)
	fn := abi.Abi_Function{name = er.name, inputs = er.inputs}
	selector, serr := abi.function_selector_from_abi(fn)
	testing.expect_value(t, serr, abi.Error.None)
	out, err := abi.encode_call_selector(selector, input_types, values)
	testing.expect_value(t, err, abi.Error.None)
	return out
}

@(private)
SR_Bad_Items_Storage :: struct {
	fields0: [2]abi.Abi_Value,
	fields1: [2]abi.Abi_Value,
	items:   [2]abi.Abi_Value,
	values:  [2]abi.Abi_Value,
}

@(private)
sr_bad_items_init :: proc(st: ^SR_Bad_Items_Storage) -> []abi.Abi_Value {
	st.fields0[0] = abi.Abi_Value(abi.Val_Address{value = sr_addr(0x11)})
	st.fields0[1] = abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(1)})
	st.fields1[0] = abi.Abi_Value(abi.Val_Address{value = sr_addr(0x22)})
	st.fields1[1] = abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(2)})
	st.items[0] = abi.Abi_Value(abi.Val_Tuple{fields = st.fields0[:]})
	st.items[1] = abi.Abi_Value(abi.Val_Tuple{fields = st.fields1[:]})
	st.values[0] = abi.Abi_Value(abi.Val_Array{items = st.items[:]})
	st.values[1] = abi.Abi_Value(abi.Val_String{value = "hello"})
	return st.values[:]
}

@(test)
test_simulation_revert_standard_and_empty :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	scratch: [256]u8

	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	error_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(error_bytes)
	error_hex := sr_hex(error_bytes)
	defer delete(error_hex)
	err := rpc.Error(sr_error(error_hex))
	out, status := simulation_revert_interpret(err, &index, scratch[:])
	testing.expect_value(t, status, Simulation_Revert_Status.Standard_Error)
	testing.expect(t, out.has_selector && out.selector == abi.REVERT_ERROR_SELECTOR)
	testing.expect(t, out.message == "boom" && out.panic_code == types.U256{})
	testing.expect(t, out.custom.definition == nil && len(out.custom.values) == 0)
	original, ok := err.(rpc.Rpc_Error)
	testing.expect(t, ok && original.code == -32000 && original.data == error_hex &&
		original.message == "execution reverted")
	simulation_revert_destroy(&out)

	panic_types := [1]abi.Abi_Type{abi.Type_Uint{bits = 256}}
	panic_values := [1]abi.Abi_Value{abi.Val_Uint{value = types.u256_from_u64(0x11)}}
	panic_bytes, perr := abi.encode_call_selector(
		abi.REVERT_PANIC_SELECTOR, panic_types[:], panic_values[:],
	)
	testing.expect_value(t, perr, abi.Error.None)
	defer delete(panic_bytes)
	panic_hex := sr_hex(panic_bytes)
	defer delete(panic_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(panic_hex)), &index, scratch[:])
	testing.expect(t, status == .Standard_Panic && out.panic_code == types.u256_from_u64(0x11))
	testing.expect(t, out.selector == abi.REVERT_PANIC_SELECTOR && out.message == "")
	simulation_revert_destroy(&out)

	out, status = simulation_revert_interpret(rpc.Error(sr_error("0X")), &index, scratch[:])
	testing.expect(t, status == .Empty && !out.has_selector && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	out, status = simulation_revert_interpret(rpc.Error(sr_error("0x1234")), &index, scratch[:])
	testing.expect(t, status == .Short && out.error == abi.Error.Input_Too_Short && !out.has_selector)
	simulation_revert_destroy(&out)

	out, status = simulation_revert_interpret(nil, &index, scratch[:])
	testing.expect_value(t, status, Simulation_Revert_Status.Not_Rpc_Error)
	out, status = simulation_revert_interpret(
		rpc.Error(rpc.Transport_Error.Not_Configured), &index, scratch[:],
	)
	testing.expect_value(t, status, Simulation_Revert_Status.Not_Rpc_Error)
	out, status = simulation_revert_interpret(
		rpc.Error(rpc.Decode_Error.Invalid_Json), &index, scratch[:],
	)
	testing.expect_value(t, status, Simulation_Revert_Status.Not_Rpc_Error)
	simulation_revert_destroy(&out)
}

@(test)
test_simulation_revert_missing_unsupported_and_nonrevert :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	scratch: [256]u8

	out, status := simulation_revert_interpret(rpc.Error(sr_error("")), &index, scratch[:])
	testing.expect(t, status == .Missing_Data && !out.has_selector && len(out.custom.values) == 0)
	unsupported := [5]string{"execution reverted", `{"code":3}`, "deadbeef", "0xabc", "0xzz"}
	for data in unsupported {
		out, status = simulation_revert_interpret(rpc.Error(sr_error(data)), &index, scratch[:])
		testing.expect(t, status == .Unsupported_Data && !out.has_selector)
		simulation_revert_destroy(&out)
	}
	out, status = simulation_revert_interpret(rpc.Error(sr_error("0x08c3")), &index, scratch[:])
	testing.expect(t, status == .Short && !out.has_selector && out.error == abi.Error.Input_Too_Short)
	simulation_revert_destroy(&out)
	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	error_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(error_bytes)
	error_hex := sr_hex(error_bytes)
	defer delete(error_hex)
	small: [1]u8
	out, status = simulation_revert_interpret(rpc.Error(sr_error(error_hex)), &index, small[:])
	testing.expect(t, status == .Scratch_Too_Small && !out.has_selector &&
		out.error == abi.Error.Buffer_Too_Small)
	simulation_revert_destroy(&out)

	unknown_sel := abi.function_selector("UnknownError()")
	unknown := [36]u8{}
	copy(unknown[:4], unknown_sel[:])
	unknown_hex := sr_hex(unknown[:])
	defer delete(unknown_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(unknown_hex)), &index, scratch[:])
	testing.expect(t, status == .Non_Revert && out.has_selector && out.selector == unknown_sel)
	testing.expect(t, out.custom.definition == nil && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)

	rpc_err := sr_error(unknown_hex)
	direct, direct_status := simulation_revert_interpret_rpc_error(rpc_err, &index, scratch[:])
	testing.expect(t, direct_status == .Non_Revert && direct.selector == unknown_sel)
	simulation_revert_destroy(&direct)
	testing.expect(t, rpc_err.code == -32000 && rpc_err.data == unknown_hex)
}

@(test)
test_simulation_revert_automatic_gate :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	insufficient := sr_find_error(&contract, "InsufficientBalance")
	testing.expect(t, insufficient != nil)
	if insufficient == nil {
		return
	}
	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	std_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(std_bytes)
	std_hex := sr_hex(std_bytes)
	defer delete(std_hex)
	scratch: [256]u8
	accepted := [3]rpc.Rpc_Error{
		{code = 3, message = "execution reverted", data = std_hex},
		{code = 3, message = "anything", data = std_hex},
		{code = -32000, message = "execution reverted", data = std_hex},
	}
	for err in accepted {
		out, status := simulation_revert_interpret(rpc.Error(err), nil, scratch[:])
		testing.expect(t, status == .Standard_Error && out.message == "boom")
		simulation_revert_destroy(&out)
	}
	rejected := [5]rpc.Rpc_Error{
		{code = -32000, message = "execution reverted: details", data = std_hex},
		{code = -32000, message = "execution reverted ", data = std_hex},
		{code = -32000, message = "out of gas", data = std_hex},
		{code = -32603, message = "internal error", data = std_hex},
		{code = 3, message = "out of gas", data = "0x"},
	}
	for err in rejected {
		out, status := simulation_revert_interpret(rpc.Error(err), nil, scratch[:])
		if err.code == 3 {
			testing.expect(t, status == .Empty && !out.has_selector)
		} else {
			testing.expect(t, status == .Non_Revert && !out.has_selector &&
				out.custom.definition == nil && len(out.custom.values) == 0)
		}
		simulation_revert_destroy(&out)
	}
	balance_values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(10)}),
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(20)}),
	}
	custom_bytes := sr_encode(t, insufficient, balance_values[:])
	defer delete(custom_bytes)
	custom_hex := sr_hex(custom_bytes)
	defer delete(custom_hex)
	unrelated := rpc.Rpc_Error{code = -32603, message = "internal error", data = custom_hex}
	out, status := simulation_revert_interpret(rpc.Error(unrelated), &index, scratch[:])
	testing.expect(t, status == .Non_Revert && !out.has_selector && out.custom.definition == nil)
	testing.expect(t, len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	code3 := rpc.Rpc_Error{code = 3, message = "internal error", data = custom_hex}
	out, status = simulation_revert_interpret(rpc.Error(code3), &index, scratch[:])
	testing.expect(t, status == .Custom_Error && len(out.custom.values) == 2)
	simulation_revert_destroy(&out)
	testing.expect(t, unrelated.data == custom_hex && code3.data == custom_hex)
}

@(test)
test_simulation_revert_explicit_raw_override :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	insufficient := sr_find_error(&contract, "InsufficientBalance")
	testing.expect(t, insufficient != nil)
	if insufficient == nil {
		return
	}
	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	std_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(std_bytes)
	std_hex := sr_hex(std_bytes)
	defer delete(std_hex)
	scratch: [256]u8
	std_err := rpc.Rpc_Error{code = -32603, message = "provider custom error", data = std_hex}
	out, status := simulation_revert_interpret(rpc.Error(std_err), nil, scratch[:])
	testing.expect(t, status == .Non_Revert && !out.has_selector)
	simulation_revert_destroy(&out)
	raw_out, raw_status := simulation_revert_interpret_raw(rpc.Error(std_err), nil, scratch[:])
	testing.expect(t, raw_status == .Standard_Error && raw_out.message == "boom")
	simulation_revert_destroy(&raw_out)
	direct_out, direct_status := simulation_revert_interpret_rpc_error(std_err, nil, scratch[:])
	testing.expect(t, direct_status == .Standard_Error && direct_out.message == "boom")
	simulation_revert_destroy(&direct_out)

	balance_values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(10)}),
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(20)}),
	}
	custom_bytes := sr_encode(t, insufficient, balance_values[:])
	defer delete(custom_bytes)
	custom_hex := sr_hex(custom_bytes)
	defer delete(custom_hex)
	custom_err := rpc.Rpc_Error{code = -32000, message = "out of gas", data = custom_hex}
	out, status = simulation_revert_interpret(rpc.Error(custom_err), &index, scratch[:])
	testing.expect(t, status == .Non_Revert && out.custom.definition == nil)
	simulation_revert_destroy(&out)
	raw_out, raw_status = simulation_revert_interpret_raw(rpc.Error(custom_err), &index, scratch[:])
	testing.expect(t, raw_status == .Custom_Error && raw_out.custom.definition == insufficient)
	testing.expect(t, len(raw_out.custom.values) == 2)
	simulation_revert_destroy(&raw_out)
	direct_out, direct_status = simulation_revert_interpret_rpc_error(custom_err, &index, scratch[:])
	testing.expect(t, direct_status == .Custom_Error && direct_out.custom.definition == insufficient)
	simulation_revert_destroy(&direct_out)
	testing.expect(t, std_err.data == std_hex && custom_err.message == "out of gas" &&
		custom_err.data == custom_hex)
}

@(test)
test_simulation_revert_scratch_alias_rejected :: proc(t: ^testing.T) {
	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	std_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(std_bytes)
	std_hex := sr_hex(std_bytes)
	defer delete(std_hex)

	data_buf: [256]u8
	copy(data_buf[:], std_hex)
	data_before := data_buf
	data_err := rpc.Rpc_Error{
		code    = 3,
		message = "execution reverted",
		data    = string(data_buf[:len(std_hex)]),
	}
	out, status := simulation_revert_interpret(rpc.Error(data_err), nil, data_buf[:])
	testing.expect(t, status == .Scratch_Aliasing && !out.has_selector && len(out.custom.values) == 0)
	testing.expect(t, data_buf == data_before)
	simulation_revert_destroy(&out)
	raw_out, raw_status := simulation_revert_interpret_rpc_error(data_err, nil, data_buf[:])
	testing.expect(t, raw_status == .Scratch_Aliasing && !raw_out.has_selector)
	testing.expect(t, data_buf == data_before)
	simulation_revert_destroy(&raw_out)
	partial_out, partial_status := simulation_revert_interpret_rpc_error(
		data_err, nil, data_buf[1:],
	)
	testing.expect(t, partial_status == .Scratch_Aliasing && data_buf == data_before)
	simulation_revert_destroy(&partial_out)

	msg_text := "execution reverted"
	msg_buf: [64]u8
	copy(msg_buf[:], msg_text)
	msg_before := msg_buf
	msg_err := rpc.Rpc_Error{
		code    = -32000,
		message = string(msg_buf[:len(msg_text)]),
		data    = std_hex,
	}
	out, status = simulation_revert_interpret(rpc.Error(msg_err), nil, msg_buf[:])
	testing.expect(t, status == .Scratch_Aliasing && !out.has_selector && msg_buf == msg_before)
	simulation_revert_destroy(&out)
	raw_out, raw_status = simulation_revert_interpret_rpc_error(msg_err, nil, msg_buf[:])
	testing.expect(t, raw_status == .Scratch_Aliasing && !raw_out.has_selector &&
		msg_buf == msg_before)
	simulation_revert_destroy(&raw_out)
}

@(test)
test_simulation_revert_custom_nested_and_owned :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	bad_items := sr_find_error(&contract, "BadItems")
	ping := sr_find_error(&contract, "Ping")
	testing.expect(t, bad_items != nil && ping != nil)
	if bad_items == nil || ping == nil {
		return
	}
	storage: SR_Bad_Items_Storage
	values := sr_bad_items_init(&storage)
	data := sr_encode(t, bad_items, values)
	defer delete(data)
	hex := sr_hex(data)
	defer delete(hex)
	scratch: [512]u8
	err := rpc.Error(sr_error(hex))
	out, status := simulation_revert_interpret(err, &index, scratch[:])
	testing.expect_value(t, status, Simulation_Revert_Status.Custom_Error)
	testing.expect(t, out.has_selector && out.selector == abi.function_selector("BadItems((address,uint256)[],string)"))
	testing.expect(t, out.custom.definition == bad_items && out.custom.inputs[0].name == "items" &&
		out.custom.inputs[1].name == "note")
	testing.expect(t, len(scratch) >= len(data))
	testing.expect(t, string(scratch[:len(data)]) == string(data))
	if len(out.custom.values) == 2 {
		arr, aok := out.custom.values[0].(abi.Val_Array)
		note, nok := out.custom.values[1].(abi.Val_String)
		testing.expect(t, aok && len(arr.items) == 2 && nok && note.value == "hello")
		if aok && len(arr.items) == 2 {
			tup, tok := arr.items[1].(abi.Val_Tuple)
			testing.expect(t, tok && len(tup.fields) == 2)
			if tok && len(tup.fields) == 2 {
				addr, addr_ok := tup.fields[0].(abi.Val_Address)
				amount, amount_ok := tup.fields[1].(abi.Val_Uint)
				testing.expect(t, addr_ok && amount_ok && addr.value == sr_addr(0x22) &&
					types.u256_eq(amount.value, types.u256_from_u64(2)))
			}
		}
	}
	definition := out.custom.definition
	simulation_revert_destroy(&out)
	testing.expect(t, out.custom.definition == nil && len(out.custom.values) == 0 &&
		len(out.custom.inputs) == 0 && definition == bad_items)
	simulation_revert_destroy(&out)

	ping_data := sr_encode(t, ping, nil)
	defer delete(ping_data)
	ping_hex := sr_hex(ping_data)
	defer delete(ping_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(ping_hex)), &index, scratch[:])
	testing.expect(t, status == .Custom_Error && out.custom.definition == ping &&
		len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
}

@(test)
test_simulation_revert_collision_and_invalid_index :: proc(t: ^testing.T) {
	burn_param := [1]abi.Abi_Param{{name = "value", type = abi.Type_Uint{bits = 256}}}
	collate_param := [1]abi.Abi_Param{{name = "data", type = abi.Type_Fixed_Bytes{len = 16}}}
	collision_errors := [2]abi.Abi_Error{
		{name = "burn", inputs = burn_param[:]},
		{name = "collate_propagate_storage", inputs = collate_param[:]},
	}
	burn_sel := abi.function_selector("burn(uint256)")
	testing.expect(t, burn_sel == abi.function_selector("collate_propagate_storage(bytes16)"))
	entries: [2]abi.Selector_Entry
	required, req_status := abi.selector_errors_required_scratch(collision_errors[:])
	testing.expect(t, req_status == .Ok && required <= 256)
	index_scratch: [256]u8
	collision_index, coll_status := abi.selector_index_build_errors(
		collision_errors[:], entries[:], index_scratch[:required],
	)
	testing.expect_value(t, coll_status, abi.Selector_Index_Status.Ok)
	ambiguous := [36]u8{}
	copy(ambiguous[:4], burn_sel[:])
	ambiguous_hex := sr_hex(ambiguous[:])
	defer delete(ambiguous_hex)
	scratch: [256]u8
	out, status := simulation_revert_interpret(
		rpc.Error(sr_error(ambiguous_hex)), &collision_index, scratch[:],
	)
	testing.expect(t, status == .Ambiguous_Selector && out.has_selector && out.selector == burn_sel)
	testing.expect(t, out.custom.definition == nil && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(ambiguous_hex)), nil, scratch[:])
	testing.expect(t, status == .Invalid_Index && out.has_selector && out.custom.definition == nil)
	testing.expect(t, len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	bad_index := abi.Error_Selector_Index{definitions = collision_errors[:], entries = entries[:1]}
	out, status = simulation_revert_interpret(rpc.Error(sr_error(ambiguous_hex)), &bad_index, scratch[:])
	testing.expect(t, status == .Invalid_Index && out.custom.definition == nil)
	simulation_revert_destroy(&out)
}

@(test)
test_simulation_revert_malformed_standard :: proc(t: ^testing.T) {
	scratch: [512]u8
	error_types := [1]abi.Abi_Type{abi.Type_String{}}
	error_values := [1]abi.Abi_Value{abi.Val_String{value = "boom"}}
	std_bytes, eerr := abi.encode_call_selector(
		abi.REVERT_ERROR_SELECTOR, error_types[:], error_values[:],
	)
	testing.expect_value(t, eerr, abi.Error.None)
	defer delete(std_bytes)
	bad_offset := sr_copy_mut(std_bytes)
	defer delete(bad_offset)
	sr_write_word_u64(bad_offset, 4, 64)
	bad_offset_hex := sr_hex(bad_offset)
	defer delete(bad_offset_hex)
	out, status := simulation_revert_interpret(rpc.Error(sr_error(bad_offset_hex)), nil, scratch[:])
	testing.expect(t, status == .Malformed && out.has_selector && out.custom.definition == nil)
	simulation_revert_destroy(&out)
	trailing := make([]u8, len(std_bytes) + 1)
	defer delete(trailing)
	copy(trailing, std_bytes)
	trailing_hex := sr_hex(trailing)
	defer delete(trailing_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(trailing_hex)), nil, scratch[:])
	testing.expect(t, status == .Malformed && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	truncated_hex := sr_hex(std_bytes[:len(std_bytes) - 1])
	defer delete(truncated_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(truncated_hex)), nil, scratch[:])
	testing.expect(t, status == .Malformed && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
}

@(test)
test_simulation_revert_malformed_custom :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	insufficient := sr_find_error(&contract, "InsufficientBalance")
	bad_items := sr_find_error(&contract, "BadItems")
	testing.expect(t, insufficient != nil && bad_items != nil)
	if insufficient == nil || bad_items == nil {
		return
	}
	scratch: [512]u8

	balance_values := [2]abi.Abi_Value{
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(10)}),
		abi.Abi_Value(abi.Val_Uint{value = types.u256_from_u64(20)}),
	}
	balance_bytes := sr_encode(t, insufficient, balance_values[:])
	defer delete(balance_bytes)
	short_hex := sr_hex(balance_bytes[:len(balance_bytes) - 1])
	defer delete(short_hex)
	out, status := simulation_revert_interpret(rpc.Error(sr_error(short_hex)), &index, scratch[:])
	testing.expect(t, status == .Malformed && out.error == abi.Error.Input_Too_Short)
	testing.expect(t, out.custom.definition == nil && len(out.custom.values) == 0)
	simulation_revert_destroy(&out)
	balance_trailing := make([]u8, len(balance_bytes) + 1)
	defer delete(balance_trailing)
	copy(balance_trailing, balance_bytes)
	balance_trailing_hex := sr_hex(balance_trailing)
	defer delete(balance_trailing_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(balance_trailing_hex)), &index, scratch[:])
	testing.expect(t, status == .Malformed && out.error == abi.Error.Invalid_Length)
	simulation_revert_destroy(&out)

	storage: SR_Bad_Items_Storage
	values := sr_bad_items_init(&storage)
	nested_bytes := sr_encode(t, bad_items, values)
	defer delete(nested_bytes)
	bad_nested_offset := sr_copy_mut(nested_bytes)
	defer delete(bad_nested_offset)
	sr_write_word_u64(bad_nested_offset, 4, 96)
	bad_nested_offset_hex := sr_hex(bad_nested_offset)
	defer delete(bad_nested_offset_hex)
	out, status = simulation_revert_interpret(
		rpc.Error(sr_error(bad_nested_offset_hex)), &index, scratch[:],
	)
	testing.expect(t, status == .Malformed && out.error == abi.Error.Invalid_Offset)
	simulation_revert_destroy(&out)
	bad_padding := sr_copy_mut(nested_bytes)
	defer delete(bad_padding)
	bad_padding[len(bad_padding) - 1] = 1
	bad_padding_hex := sr_hex(bad_padding)
	defer delete(bad_padding_hex)
	out, status = simulation_revert_interpret(rpc.Error(sr_error(bad_padding_hex)), &index, scratch[:])
	testing.expect(t, status == .Malformed && out.error == abi.Error.Invalid_Padding)
	simulation_revert_destroy(&out)
}

@(private)
SR_Fail_Alloc_State :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

@(private)
sr_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	state := (^SR_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if state.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		state.remaining -= 1
	case .Resize, .Resize_Non_Zeroed:
		if state.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return state.backing.procedure(
		state.backing.data, mode, size, alignment, old_memory, old_size, location,
	)
}

@(test)
test_simulation_revert_ownership_memory_and_oom :: proc(t: ^testing.T) {
	contract: abi.Contract_Abi
	defer abi.contract_abi_destroy(&contract)
	entries: [5]abi.Selector_Entry
	index_scratch: [512]u8
	index := sr_setup(t, &contract, entries[:], index_scratch[:])
	bad_items := sr_find_error(&contract, "BadItems")
	testing.expect(t, bad_items != nil)
	if bad_items == nil {
		return
	}
	storage: SR_Bad_Items_Storage
	values := sr_bad_items_init(&storage)
	data := sr_encode(t, bad_items, values)
	defer delete(data)
	hex := sr_hex(data)
	defer delete(hex)
	scratch: [512]u8
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	out, status := simulation_revert_interpret(rpc.Error(sr_error(hex)), &index, scratch[:], tracked)
	testing.expect_value(t, status, Simulation_Revert_Status.Custom_Error)
	testing.expect(t, track.total_allocation_count > 0 && track.current_memory_allocated > 0)
	simulation_revert_destroy(&out, tracked)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	msg, _ := strings.clone("execution reverted", context.allocator)
	data_copy, _ := strings.clone(hex, context.allocator)
	owned_err := rpc.Error(rpc.Rpc_Error{code = -32000, message = msg, data = data_copy})
	mem.tracking_allocator_reset(&track)
	owned_out, owned_status := simulation_revert_interpret(owned_err, &index, scratch[:], tracked)
	testing.expect_value(t, owned_status, Simulation_Revert_Status.Custom_Error)
	simulation_revert_destroy(&owned_out, tracked)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	original := owned_err.(rpc.Rpc_Error)
	testing.expect(t, original.code == -32000 && original.message == "execution reverted" &&
		original.data == hex)
	rpc.error_destroy(&owned_err, context.allocator)
	testing.expect(t, owned_err == nil)

	fail_state := SR_Fail_Alloc_State{}
	fail_state.backing = tracked
	fail_alloc := runtime.Allocator{procedure = sr_fail_alloc_proc, data = &fail_state}
	saw_oom, saw_ok := false, false
	for limit in 0 ..< 32 {
		mem.tracking_allocator_reset(&track)
		fail_state.remaining = limit
		fail_out, fail_status := simulation_revert_interpret(
			rpc.Error(sr_error(hex)), &index, scratch[:], fail_alloc,
		)
		if fail_status == .Custom_Error {
			saw_ok = true
			simulation_revert_destroy(&fail_out, fail_alloc)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
			break
		}
		saw_oom = true
		testing.expect(t, fail_status == .Alloc_Failed && fail_out.error == abi.Error.Alloc_Failed)
		testing.expect(t, fail_out.custom.definition == nil && len(fail_out.custom.values) == 0)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, saw_oom && saw_ok)

	mem.tracking_allocator_reset(&track)
	non_custom := [4]string{"", "not-hex", "0x1234", SR_STD_ERROR_HEX}
	for data_hex in non_custom {
		zero_out, _ := simulation_revert_interpret(
			rpc.Error(sr_error(data_hex)), &index, scratch[:], tracked,
		)
		simulation_revert_destroy(&zero_out, tracked)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
