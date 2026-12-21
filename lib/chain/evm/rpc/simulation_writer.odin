package evm_rpc

import "core:strings"
import types "onaz:chain/evm/types"

@(private)
Simulation_Writer :: struct {
	b:     ^strings.Builder,
	count: int,
	ok:    bool,
}

@(private)
simulation_writer_add :: proc(w: ^Simulation_Writer, amount: int) {
	if !w.ok || amount < 0 || w.count > max(int) - amount {
		w.ok = false
		return
	}
	w.count += amount
}

@(private)
simulation_write_byte :: proc(w: ^Simulation_Writer, value: u8) {
	if !w.ok {
		return
	}
	if w.b == nil {
		simulation_writer_add(w, 1)
		return
	}
	n, err := strings.write_byte(w.b, value)
	if err != nil || n != 1 {
		w.ok = false
		return
	}
	simulation_writer_add(w, 1)
}

@(private)
simulation_write_string :: proc(w: ^Simulation_Writer, value: string) {
	if !w.ok || len(value) == 0 {
		return
	}
	if w.b == nil {
		simulation_writer_add(w, len(value))
		return
	}
	n, err := strings.write_string(w.b, value)
	if err != nil || n != len(value) {
		w.ok = false
		return
	}
	simulation_writer_add(w, len(value))
}

@(private)
simulation_write_quoted :: proc(w: ^Simulation_Writer, value: string) {
	simulation_write_byte(w, '"')
	simulation_write_string(w, value)
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_json_key :: proc(w: ^Simulation_Writer, key: string, first: ^bool) {
	if !first^ {
		simulation_write_byte(w, ',')
	} else {
		first^ = false
	}
	simulation_write_quoted(w, key)
	simulation_write_byte(w, ':')
}

@(private)
simulation_hex_digits :: proc(w: ^Simulation_Writer, value: u64) {
	if value == 0 {
		simulation_write_byte(w, '0')
		return
	}
	digits := types.HEX_DIGITS_LOWER
	buf: [16]u8
	n := 0
	x := value
	for x > 0 {
		buf[n] = digits[x & 0x0f]
		n += 1
		x >>= 4
	}
	for i := n - 1; i >= 0; i -= 1 {
		simulation_write_byte(w, buf[i])
	}
}

@(private)
simulation_write_quantity_u64 :: proc(w: ^Simulation_Writer, value: u64) {
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_hex_digits(w, value)
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_quantity_u256 :: proc(w: ^Simulation_Writer, value: types.U256) {
	buf: [66]u8
	hex, err := types.u256_to_quantity_hex_buf(value, buf[:])
	if err != .None {
		w.ok = false
		return
	}
	simulation_write_byte(w, '"')
	simulation_write_string(w, hex)
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_hex_bytes :: proc(w: ^Simulation_Writer, src: []u8) {
	if !w.ok || len(src) == 0 {
		return
	}
	if len(src) > max(int) / 2 {
		w.ok = false
		return
	}
	size := 2 * len(src)
	simulation_writer_add(w, size)
	if !w.ok || w.b == nil {
		return
	}
	// The size pass reserved the entire suffix. Never grow while encoding.
	start := len(w.b.buf)
	if size > cap(w.b.buf) - start {
		w.ok = false
		return
	}
	if err := resize(&w.b.buf, start + size); err != nil {
		w.ok = false
		return
	}
	n, err := types.hex_encode_buf(src, w.b.buf[start:])
	w.ok = err == .None && n == size
}

@(private)
simulation_write_address :: proc(w: ^Simulation_Writer, address: types.Address) {
	hex: [40]u8
	a := address
	_, err := types.hex_encode_buf(a[:], hex[:])
	if err != .None {
		w.ok = false
		return
	}
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_write_string(w, string(hex[:]))
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_hash :: proc(w: ^Simulation_Writer, hash: types.Hash) {
	hex: [64]u8
	h := hash
	_, err := types.hex_encode_buf(h[:], hex[:])
	if err != .None {
		w.ok = false
		return
	}
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_write_string(w, string(hex[:]))
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_bytes :: proc(w: ^Simulation_Writer, data: []u8) {
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_write_hex_bytes(w, data)
	simulation_write_byte(w, '"')
}

@(private)
simulation_write_address_map_key :: proc(w: ^Simulation_Writer, address: types.Address, first: ^bool) {
	if !first^ {
		simulation_write_byte(w, ',')
	} else {
		first^ = false
	}
	a := address
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_write_hex_bytes(w, a[:])
	simulation_write_byte(w, '"')
	simulation_write_byte(w, ':')
}

@(private)
simulation_write_hash_map_key :: proc(w: ^Simulation_Writer, hash: types.Hash, first: ^bool) {
	if !first^ {
		simulation_write_byte(w, ',')
	} else {
		first^ = false
	}
	h := hash
	simulation_write_byte(w, '"')
	simulation_write_string(w, "0x")
	simulation_write_hex_bytes(w, h[:])
	simulation_write_byte(w, '"')
	simulation_write_byte(w, ':')
}

@(private)
simulation_write_call_object :: proc(w: ^Simulation_Writer, call: Call_Request) {
	simulation_write_byte(w, '{')
	first := true
	if value, ok := call.from.?; ok {
		simulation_write_json_key(w, "from", &first)
		simulation_write_address(w, value)
	}
	if value, ok := call.to.?; ok {
		simulation_write_json_key(w, "to", &first)
		simulation_write_address(w, value)
	}
	if value, ok := call.gas.?; ok {
		simulation_write_json_key(w, "gas", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := call.gas_price.?; ok {
		simulation_write_json_key(w, "gasPrice", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := call.max_fee_per_gas.?; ok {
		simulation_write_json_key(w, "maxFeePerGas", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := call.max_priority_fee_per_gas.?; ok {
		simulation_write_json_key(w, "maxPriorityFeePerGas", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := call.value.?; ok {
		simulation_write_json_key(w, "value", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := call.data.?; ok {
		simulation_write_json_key(w, "data", &first)
		simulation_write_bytes(w, value)
	}
	if value, ok := call.nonce.?; ok {
		simulation_write_json_key(w, "nonce", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := call.chain_id.?; ok {
		simulation_write_json_key(w, "chainId", &first)
		simulation_write_quantity_u64(w, value)
	}
	if list, ok := call.access_list.?; ok {
		simulation_write_json_key(w, "accessList", &first)
		simulation_write_byte(w, '[')
		for entry, entry_index in list {
			if entry_index > 0 {
				simulation_write_byte(w, ',')
			}
			simulation_write_byte(w, '{')
			item_first := true
			simulation_write_json_key(w, "address", &item_first)
			simulation_write_address(w, entry.address)
			simulation_write_json_key(w, "storageKeys", &item_first)
			simulation_write_byte(w, '[')
			for key, key_index in entry.storage_keys {
				if key_index > 0 {
					simulation_write_byte(w, ',')
				}
				simulation_write_hash(w, key)
			}
			simulation_write_byte(w, ']')
			simulation_write_byte(w, '}')
		}
		simulation_write_byte(w, ']')
	}
	if list, ok := call.authorization_list.?; ok {
		simulation_write_json_key(w, "authorizationList", &first)
		simulation_write_byte(w, '[')
		for entry, entry_index in list {
			if entry_index > 0 {
				simulation_write_byte(w, ',')
			}
			simulation_write_byte(w, '{')
			item_first := true
			simulation_write_json_key(w, "chainId", &item_first)
			simulation_write_quantity_u256(w, entry.chain_id)
			simulation_write_json_key(w, "address", &item_first)
			simulation_write_address(w, entry.address)
			simulation_write_json_key(w, "nonce", &item_first)
			simulation_write_quantity_u64(w, entry.nonce)
			simulation_write_json_key(w, "yParity", &item_first)
			simulation_write_quantity_u64(w, u64(entry.y_parity))
			simulation_write_json_key(w, "r", &item_first)
			simulation_write_quantity_u256(w, entry.r)
			simulation_write_json_key(w, "s", &item_first)
			simulation_write_quantity_u256(w, entry.s)
			simulation_write_byte(w, '}')
		}
		simulation_write_byte(w, ']')
	}
	simulation_write_byte(w, '}')
}

@(private)
simulation_write_block_tag :: proc(w: ^Simulation_Writer, block: Block_Tag) {
	switch value in block {
	case u64:
		simulation_write_quantity_u64(w, value)
	case Block_Tag_Name:
		simulation_write_quoted(w, block_tag_name_string(value))
	}
}

@(private)
simulation_write_storage_map :: proc(w: ^Simulation_Writer, slots: []Storage_Override) {
	simulation_write_byte(w, '{')
	first := true
	for slot in slots {
		simulation_write_hash_map_key(w, slot.slot, &first)
		simulation_write_hash(w, slot.value)
	}
	simulation_write_byte(w, '}')
}

@(private)
simulation_write_state_override_account :: proc(w: ^Simulation_Writer, account: State_Override_Account) {
	simulation_write_byte(w, '{')
	first := true
	if value, ok := account.balance.?; ok {
		simulation_write_json_key(w, "balance", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := account.nonce.?; ok {
		simulation_write_json_key(w, "nonce", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := account.code.?; ok {
		simulation_write_json_key(w, "code", &first)
		simulation_write_bytes(w, value)
	}
	if value, ok := account.state.?; ok {
		simulation_write_json_key(w, "state", &first)
		simulation_write_storage_map(w, value)
	}
	if value, ok := account.state_diff.?; ok {
		simulation_write_json_key(w, "stateDiff", &first)
		simulation_write_storage_map(w, value)
	}
	if value, ok := account.move_precompile_to.?; ok {
		simulation_write_json_key(w, "movePrecompileToAddress", &first)
		simulation_write_address(w, value)
	}
	simulation_write_byte(w, '}')
}

@(private)
simulation_write_state_overrides :: proc(w: ^Simulation_Writer, overrides: State_Overrides) {
	simulation_write_byte(w, '{')
	first := true
	for account in overrides {
		simulation_write_address_map_key(w, account.address, &first)
		simulation_write_state_override_account(w, account)
	}
	simulation_write_byte(w, '}')
}

@(private)
simulation_write_block_overrides :: proc(w: ^Simulation_Writer, overrides: Block_Overrides) {
	simulation_write_byte(w, '{')
	first := true
	if value, ok := overrides.number.?; ok {
		simulation_write_json_key(w, "number", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := overrides.prev_randao.?; ok {
		simulation_write_json_key(w, "prevRandao", &first)
		simulation_write_hash(w, value)
	}
	if value, ok := overrides.time.?; ok {
		simulation_write_json_key(w, "time", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := overrides.gas_limit.?; ok {
		simulation_write_json_key(w, "gasLimit", &first)
		simulation_write_quantity_u64(w, value)
	}
	if value, ok := overrides.fee_recipient.?; ok {
		simulation_write_json_key(w, "feeRecipient", &first)
		simulation_write_address(w, value)
	}
	if value, ok := overrides.base_fee_per_gas.?; ok {
		simulation_write_json_key(w, "baseFeePerGas", &first)
		simulation_write_quantity_u256(w, value)
	}
	if value, ok := overrides.blob_base_fee.?; ok {
		simulation_write_json_key(w, "blobBaseFee", &first)
		simulation_write_quantity_u256(w, value)
	}
	simulation_write_byte(w, '}')
}

@(private)
simulation_builder_last_non_ws :: proc(b: ^strings.Builder) -> u8 {
	for i := len(b.buf) - 1; i >= 0; i -= 1 {
		c := b.buf[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return c
		}
	}
	return 0
}

@(private)
simulation_builder_needs_param_sep :: proc(b: ^strings.Builder) -> bool {
	last := simulation_builder_last_non_ws(b)
	return last != 0 && last != '[' && last != '{' && last != ':' && last != ','
}

@(private)
simulation_write_params_unchecked :: proc(w: ^Simulation_Writer, params: Eth_Call_Params, initial_sep: bool) {
	if initial_sep {
		simulation_write_byte(w, ',')
	}
	simulation_write_call_object(w, params.call)
	simulation_write_byte(w, ',')
	simulation_write_block_tag(w, params.block)
	has_state := false
	if overrides, ok := params.state_overrides.?; ok {
		simulation_write_byte(w, ',')
		simulation_write_state_overrides(w, overrides)
		has_state = true
	}
	if overrides, ok := params.block_overrides.?; ok {
		if !has_state {
			simulation_write_byte(w, ',')
			simulation_write_string(w, "null")
		}
		simulation_write_byte(w, ',')
		simulation_write_block_overrides(w, overrides)
	}
}
