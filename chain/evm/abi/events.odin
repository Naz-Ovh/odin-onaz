package abi

import types "onaz:chain/evm/types"

// Revert-data decoding (Error(string), Panic(uint256), custom
// errors) and event-log decoding (topics + data back into the
// declared input order).

REVERT_ERROR_SELECTOR :: [4]u8{0x08, 0xc3, 0x79, 0xa0}
REVERT_PANIC_SELECTOR :: [4]u8{0x4e, 0x48, 0x7b, 0x71}

@(require_results)
decode_revert_string :: proc(data: []u8, allocator := context.allocator) -> (string, Error) {
	param_types := [1]Abi_Type{Type_String{}}
	vals, err := decode_params(param_types[:], data, allocator)
	if err != .None {
		return "", err
	}
	vv, ok := vals[0].(Val_String)
	if !ok {
		values_destroy(vals, allocator)
		return "", .Type_Mismatch
	}
	msg := vv.value
	vals[0] = Val_Uint{}
	values_destroy(vals, allocator)
	return msg, .None
}

@(require_results)
decode_revert_code :: proc(data: []u8, allocator := context.allocator) -> (types.U256, Error) {
	param_types := [1]Abi_Type{Type_Uint{bits = 256}}
	vals, err := decode_params(param_types[:], data, allocator)
	if err != .None {
		return {}, err
	}
	vv, ok := vals[0].(Val_Uint)
	if !ok {
		values_destroy(vals, allocator)
		return {}, .Type_Mismatch
	}
	code := vv.value
	vals[0] = Val_Uint{}
	values_destroy(vals, allocator)
	return code, .None
}

// decode_revert classifies EVM revert data: empty data is
// Revert_Empty, selector 0x08c379a0 is Error(string), 0x4e487b71 is
// Panic(uint256), and any other 4-byte selector (with its trailing
// data cloned into allocator) is Revert_Custom. Data of 1-3 bytes
// is .Input_Too_Short. Release with decoded_revert_destroy.
@(require_results)
decode_revert :: proc(data: []u8, allocator := context.allocator) -> (Decoded_Revert, Error) {
	if len(data) == 0 {
		return Revert_Empty{}, .None
	}
	if len(data) < 4 {
		return {}, .Input_Too_Short
	}
	sel: [4]u8
	copy(sel[:], data[:4])
	if sel == REVERT_ERROR_SELECTOR {
		msg, err := decode_revert_string(data[4:], allocator)
		if err != .None {
			return {}, err
		}
		return Revert_Error{message = msg}, .None
	}
	if sel == REVERT_PANIC_SELECTOR {
		code, err := decode_revert_code(data[4:], allocator)
		if err != .None {
			return {}, err
		}
		return Revert_Panic{code = code}, .None
	}
	trailing, cerr := clone_bytes(data[4:], allocator)
	if cerr != .None {
		return {}, cerr
	}
	return Revert_Custom{selector = sel, data = trailing}, .None
}

// decoded_revert_destroy releases the owned payload of r (message
// string or custom data) using allocator, then zeroes r.
decoded_revert_destroy :: proc(r: ^Decoded_Revert, allocator := context.allocator) {
	if r == nil {
		return
	}
	switch &v in r^ {
	case Revert_Error:
		if len(v.message) > 0 {
			delete(v.message, allocator)
		}
		v.message = ""
	case Revert_Custom:
		if len(v.data) > 0 {
			delete(v.data, allocator)
		}
		v.data = nil
	case Revert_Empty, Revert_Panic:
	}
	r^ = Revert_Empty{}
}

@(require_results)
decode_indexed_param :: proc(t: Abi_Type, topic: types.Hash, allocator := context.allocator) -> (Abi_Value, Error) {
	if err := validate_type(t); err != .None {
		return {}, err
	}
	if type_is_dynamic(t) {
		return Val_Fixed_Bytes{data = topic, len = 32}, .None
	}
	hw := type_head_words(t)
	if hw == 1 || hw == 0 {
		topic_copy := topic
		return decode_value_at(t, topic_copy[:], 0, allocator, 0)
	}
	// Static multi-word values (structs, multi-element static
	// arrays) are hashed into a single topic by the EVM, so the
	// 32-byte topic hash is surfaced exactly like a dynamic value.
	return Val_Fixed_Bytes{data = topic, len = 32}, .None
}

// decode_event_log decodes a log for event ev: it verifies topic0
// against the event signature (unless ev.anonymous), decodes static
// indexed parameters from their topics, returns the raw 32-byte
// topic as Val_Fixed_Bytes{len=32} for dynamic (or multi-word
// static) indexed parameters, decodes non-indexed parameters from
// data, and returns every value in the declared ev.inputs order.
// The result is owned by the caller; release it with
// values_destroy.
@(require_results)
decode_event_log :: proc(ev: Abi_Event, topics: []types.Hash, data: []u8, allocator := context.allocator) -> ([]Abi_Value, Error) {
	for input in ev.inputs {
		if err := validate_type(input.type); err != .None {
			return nil, err
		}
	}
	indexed_count := 0
	for input in ev.inputs {
		if input.indexed {
			indexed_count += 1
		}
	}
	expected_topics := indexed_count
	if !ev.anonymous {
		expected_topics += 1
	}
	if len(topics) != expected_topics {
		return nil, .Topic_Count_Mismatch
	}
	topic_offset := 0
	if !ev.anonymous {
		want, terr := event_topic_from_abi(ev, allocator)
		if terr != .None {
			return nil, terr
		}
		if topics[0] != want {
			return nil, .Selector_Mismatch
		}
		topic_offset = 1
	}
	data_count := len(ev.inputs) - indexed_count
	decoded_data: []Abi_Value
	if data_count > 0 {
		tmp_types, terr := make([]Abi_Type, data_count, allocator)
		if terr != nil {
			return nil, .Alloc_Failed
		}
		j := 0
		for input in ev.inputs {
			if !input.indexed {
				tmp_types[j] = input.type
				j += 1
			}
		}
		vals, derr := decode_params(tmp_types, data, allocator)
		delete(tmp_types, allocator)
		if derr != .None {
			return nil, derr
		}
		decoded_data = vals
	}
	result, rerr := make([]Abi_Value, len(ev.inputs), allocator)
	if rerr != nil {
		values_destroy(decoded_data, allocator)
		return nil, .Alloc_Failed
	}
	topic_idx := topic_offset
	data_idx := 0
	filled := 0
	for i in 0 ..< len(ev.inputs) {
		input := ev.inputs[i]
		if input.indexed {
			val, derr := decode_indexed_param(input.type, topics[topic_idx], allocator)
			topic_idx += 1
			if derr != .None {
				for k in 0 ..< filled {
					value_destroy(&result[k], allocator)
				}
				if len(result) > 0 {
					delete(result, allocator)
				}
				values_destroy(decoded_data, allocator)
				return nil, derr
			}
			result[i] = val
		} else {
			result[i] = decoded_data[data_idx]
			decoded_data[data_idx] = Val_Uint{}
			data_idx += 1
		}
		filled += 1
	}
	if len(decoded_data) > 0 {
		delete(decoded_data, allocator)
	}
	return result, .None
}
