package main

import "core:fmt"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

same_bytes :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

main :: proc() {
	from := types.Address{
		0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a,
		0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10, 0x11, 0x12, 0x13, 0x14,
	}
	to := types.Address{
		0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x10, 0x20, 0x30, 0x40,
		0x50, 0x60, 0x70, 0x80, 0x90, 0xa0, 0xb0, 0xc0, 0xd0, 0xe0,
	}
	amount := types.u256_from_u64(123_456_789)

	// High-level: generated typed wrapper.
	calldata, err := transfer_encode(to, amount)
	assert(err == .None)
	defer delete(calldata)
	assert(len(calldata) == 4 + 64)
	selector := TRANSFER_SELECTOR
	assert(selector == [4]u8{0xa9, 0x05, 0x9c, 0xbb})
	assert(same_bytes(calldata[:4], selector[:]))
	amount_word := types.u256_to_be_bytes(amount)
	expected: [68]u8
	copy(expected[:4], selector[:])
	copy(expected[16:36], to[:])
	copy(expected[36:68], amount_word[:])
	assert(same_bytes(calldata, expected[:]))

	balance_word := types.u256_to_be_bytes(types.u256_from_u64(42_000))
	balance, berr := balance_of_decode_result(balance_word[:])
	assert(berr == .None)
	assert(types.u256_eq(balance, types.u256_from_u64(42_000)))

	from_topic: types.Hash
	to_topic: types.Hash
	copy(from_topic[12:], from[:])
	copy(to_topic[12:], to[:])
	topics := [3]types.Hash{TRANSFER_TOPIC0, from_topic, to_topic}
	ev, eerr := Transfer_decode(topics[:], amount_word[:])
	assert(eerr == .None)
	assert(ev.from == from)
	assert(ev.to == to)
	assert(types.u256_eq(ev.value, amount))

	// Low-level: the same operations through onaz:chain/evm/abi directly.
	addr_type, addr_err := abi.parse_type("address")
	assert(addr_err == .None)
	defer abi.type_destroy(&addr_type)
	uint_type, uint_err := abi.parse_type("uint256")
	assert(uint_err == .None)
	defer abi.type_destroy(&uint_type)

	transfer_types := [2]abi.Abi_Type{addr_type, uint_type}
	transfer_values := [2]abi.Abi_Value{
		abi.Val_Address{value = to},
		abi.Val_Uint{value = amount},
	}
	low_calldata, lerr := abi.encode_call(
		"transfer(address,uint256)",
		transfer_types[:],
		transfer_values[:],
	)
	assert(lerr == .None)
	defer delete(low_calldata)
	assert(same_bytes(low_calldata, calldata))

	balance_types := [1]abi.Abi_Type{uint_type}
	balance_vals, derr := abi.decode_params(balance_types[:], balance_word[:])
	assert(derr == .None)
	balance_val, balance_ok := balance_vals[0].(abi.Val_Uint)
	assert(balance_ok)
	assert(types.u256_eq(balance_val.value, balance))
	abi.values_destroy(balance_vals)

	event_params := [3]abi.Abi_Param{
		abi.Abi_Param{name = "from", type = addr_type, indexed = true},
		abi.Abi_Param{name = "to", type = addr_type, indexed = true},
		abi.Abi_Param{name = "value", type = uint_type, indexed = false},
	}
	event := abi.Abi_Event{name = "Transfer", inputs = event_params[:], anonymous = false}
	log_vals, log_err := abi.decode_event_log(event, topics[:], amount_word[:])
	assert(log_err == .None)
	defer abi.values_destroy(log_vals)
	ev_from, from_ok := log_vals[0].(abi.Val_Address)
	ev_to, to_ok := log_vals[1].(abi.Val_Address)
	ev_value, value_ok := log_vals[2].(abi.Val_Uint)
	assert(from_ok && to_ok && value_ok)
	assert(ev_from.value == ev.from)
	assert(ev_to.value == ev.to)
	assert(types.u256_eq(ev_value.value, ev.value))

	fmt.println("abigen example: ERC-20 transfer encode/decode and Transfer log decode OK")
}
