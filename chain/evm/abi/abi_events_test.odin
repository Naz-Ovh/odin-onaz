package abi

import "core:testing"
import types "onaz:chain/evm/types"

address_topic_test :: proc(addr: types.Address) -> types.Hash {
	h: types.Hash
	a := addr
	copy(h[12:], a[:])
	return h
}

uint_topic_test :: proc(v: u64) -> types.Hash {
	return types.u256_to_be_bytes(types.u256_from_u64(v))
}

@(test)
test_decode_revert_all_kinds :: proc(t: ^testing.T) {
	{
		decoded, err := decode_revert({})
		testing.expect_value(t, err, Error.None)
		_, is_empty := decoded.(Revert_Empty)
		testing.expect(t, is_empty)
		decoded_revert_destroy(&decoded)
	}
	{
		param_types := parse_types_test(t, "string")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_String{value = "Insufficient balance"}}
		encoded, err := encode_call("Error(string)", param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		testing.expect(t, encoded[0] == 0x08 && encoded[1] == 0xc3 && encoded[2] == 0x79 && encoded[3] == 0xa0)
		decoded, derr := decode_revert(encoded)
		testing.expect_value(t, derr, Error.None)
		re, ok := decoded.(Revert_Error)
		testing.expect(t, ok && re.message == "Insufficient balance")
		decoded_revert_destroy(&decoded)
	}
	{
		param_types := parse_types_test(t, "uint256")
		defer destroy_types_test(param_types)
		values := []Abi_Value{Val_Uint{value = types.u256_from_u64(0x11)}}
		encoded, err := encode_call("Panic(uint256)", param_types, values)
		testing.expect_value(t, err, Error.None)
		defer delete(encoded)
		decoded, derr := decode_revert(encoded)
		testing.expect_value(t, derr, Error.None)
		rp, ok := decoded.(Revert_Panic)
		testing.expect(t, ok && rp.code == types.u256_from_u64(0x11))
		decoded_revert_destroy(&decoded)
	}
	{
		data := []u8{0xde, 0xad, 0xbe, 0xef, 1, 2, 3}
		decoded, err := decode_revert(data)
		testing.expect_value(t, err, Error.None)
		rc, ok := decoded.(Revert_Custom)
		testing.expect(t, ok && rc.selector == [4]u8{0xde, 0xad, 0xbe, 0xef})
		if ok {
			testing.expect(t, bytes_eq_test(rc.data, []u8{1, 2, 3}))
		}
		decoded_revert_destroy(&decoded)
	}
	{
		_, err := decode_revert([]u8{1, 2})
		testing.expect_value(t, err, Error.Input_Too_Short)
	}
	{
		// Error(string) selector with a truncated tail must fail.
		data := []u8{0x08, 0xc3, 0x79, 0xa0, 0x00, 0x01}
		_, err := decode_revert(data)
		testing.expect(t, err != Error.None)
	}
}

@(test)
test_decode_event_transfer :: proc(t: ^testing.T) {
	params := make_test_params(t, {
		{"from", "address", true},
		{"to", "address", true},
		{"value", "uint256", false},
	})
	defer destroy_test_params(params)
	ev := Abi_Event{name = "Transfer", inputs = params}
	topic0, terr := event_topic_from_abi(ev)
	testing.expect_value(t, terr, Error.None)
	from_addr := address_fill_test(0x11)
	to_addr := address_fill_test(0x22)
	topics := [3]types.Hash{topic0, address_topic_test(from_addr), address_topic_test(to_addr)}
	data_types := parse_types_test(t, "uint256")
	defer destroy_types_test(data_types)
	data_values := []Abi_Value{Val_Uint{value = types.u256_from_u64(1000)}}
	data, derr := encode_params(data_types, data_values)
	testing.expect_value(t, derr, Error.None)
	defer delete(data)
	decoded, err := decode_event_log(ev, topics[:], data)
	testing.expect_value(t, err, Error.None)
	defer values_destroy(decoded)
	testing.expect_value(t, len(decoded), 3)
	if len(decoded) == 3 {
		a0, ok0 := decoded[0].(Val_Address)
		testing.expect(t, ok0 && a0.value == from_addr)
		a1, ok1 := decoded[1].(Val_Address)
		testing.expect(t, ok1 && a1.value == to_addr)
		u2, ok2 := decoded[2].(Val_Uint)
		testing.expect(t, ok2 && u2.value == types.u256_from_u64(1000))
	}
	{
		bad_topics := topics
		bad_topics[0] = {}
		_, merr := decode_event_log(ev, bad_topics[:], data)
		testing.expect_value(t, merr, Error.Selector_Mismatch)
	}
	{
		_, cerr := decode_event_log(ev, topics[:2], data)
		testing.expect_value(t, cerr, Error.Topic_Count_Mismatch)
	}
	{
		// A topic with non-zero address padding must be rejected.
		bad_topics := topics
		bad_topics[1][0] = 1
		_, perr := decode_event_log(ev, bad_topics[:], data)
		testing.expect_value(t, perr, Error.Invalid_Padding)
	}
}

@(test)
test_decode_event_indexed_string_and_anonymous :: proc(t: ^testing.T) {
	{
		params := make_test_params(t, {
			{"text", "string", true},
			{"value", "uint256", false},
		})
		defer destroy_test_params(params)
		ev := Abi_Event{name = "Message", inputs = params}
		topic0, terr := event_topic_from_abi(ev)
		testing.expect_value(t, terr, Error.None)
		text_hash := types.keccak256(transmute([]u8)string("hello"))
		topics := [2]types.Hash{topic0, text_hash}
		data_types := parse_types_test(t, "uint256")
		defer destroy_types_test(data_types)
		data_values := []Abi_Value{Val_Uint{value = types.u256_from_u64(7)}}
		data, derr := encode_params(data_types, data_values)
		testing.expect_value(t, derr, Error.None)
		defer delete(data)
		decoded, err := decode_event_log(ev, topics[:], data)
		testing.expect_value(t, err, Error.None)
		defer values_destroy(decoded)
		testing.expect_value(t, len(decoded), 2)
		if len(decoded) == 2 {
			fb, ok := decoded[0].(Val_Fixed_Bytes)
			testing.expect(t, ok && fb.len == 32 && fb.data == text_hash)
			u1, ok1 := decoded[1].(Val_Uint)
			testing.expect(t, ok1 && u1.value == types.u256_from_u64(7))
		}
	}
	{
		params := make_test_params(t, {
			{"x", "uint256", true},
			{"y", "string", false},
		})
		defer destroy_test_params(params)
		ev := Abi_Event{name = "Ping", inputs = params, anonymous = true}
		topics := [1]types.Hash{uint_topic_test(42)}
		data_types := parse_types_test(t, "string")
		defer destroy_types_test(data_types)
		data_values := []Abi_Value{Val_String{value = "hi"}}
		data, derr := encode_params(data_types, data_values)
		testing.expect_value(t, derr, Error.None)
		defer delete(data)
		decoded, err := decode_event_log(ev, topics[:], data)
		testing.expect_value(t, err, Error.None)
		defer values_destroy(decoded)
		testing.expect_value(t, len(decoded), 2)
		if len(decoded) == 2 {
			u0, ok0 := decoded[0].(Val_Uint)
			testing.expect(t, ok0 && u0.value == types.u256_from_u64(42))
			s1, ok1 := decoded[1].(Val_String)
			testing.expect(t, ok1 && s1.value == "hi")
		}
	}
}
