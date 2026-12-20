package evm_rpc

import "core:strconv"
import "core:strings"
import "onaz:net/jsonrpc"
import types "onaz:chain/evm/types"

write_json_string :: jsonrpc.write_json_string
write_param_sep :: jsonrpc.write_param_sep
write_object_key :: jsonrpc.write_object_key
request_begin :: jsonrpc.request_begin
request_end :: jsonrpc.request_end
batch_begin :: jsonrpc.batch_begin
batch_end :: jsonrpc.batch_end
param_raw :: jsonrpc.param_raw
param_null :: jsonrpc.param_null
param_bool :: jsonrpc.param_bool
param_string :: jsonrpc.param_string

// param_quantity_u64 writes a QUANTITY (quoted minimal hex, 0x0 for zero).
param_quantity_u64 :: proc(b: ^strings.Builder, v: u64) {
	write_param_sep(b)
	if v == 0 {
		strings.write_string(b, "\"0x0\"")
		return
	}
	buf: [24]u8
	hex, _ := strconv.write_uint(buf[:], v, 16)
	strings.write_string(b, "\"0x")
	strings.write_string(b, hex)
	strings.write_byte(b, '"')
}

// param_quantity_u256 writes a QUANTITY from a 256-bit unsigned integer.
param_quantity_u256 :: proc(b: ^strings.Builder, v: types.U256) {
	write_param_sep(b)
	buf: [66]u8
	s, err := types.u256_to_quantity_hex_buf(v, buf[:])
	if err != .None {
		strings.write_string(b, "\"0x0\"")
		return
	}
	strings.write_byte(b, '"')
	strings.write_string(b, s)
	strings.write_byte(b, '"')
}

// param_address writes a 20-byte address as a quoted 0x DATA hex string.
param_address :: proc(b: ^strings.Builder, addr: types.Address) {
	write_param_sep(b)
	a := addr
	hex: [40]u8
	_, err := types.hex_encode_buf(a[:], hex[:])
	if err != .None {
		strings.write_string(b, "null")
		return
	}
	strings.write_string(b, "\"0x")
	strings.write_string(b, string(hex[:]))
	strings.write_byte(b, '"')
}

// param_hash writes a 32-byte hash as a quoted 0x DATA hex string.
param_hash :: proc(b: ^strings.Builder, h: types.Hash) {
	write_param_sep(b)
	hh := h
	hex: [64]u8
	_, err := types.hex_encode_buf(hh[:], hex[:])
	if err != .None {
		strings.write_string(b, "null")
		return
	}
	strings.write_string(b, "\"0x")
	strings.write_string(b, string(hex[:]))
	strings.write_byte(b, '"')
}

// param_bytes writes arbitrary bytes as a quoted 0x DATA hex string.
param_bytes :: proc(b: ^strings.Builder, data: []u8) {
	write_param_sep(b)
	digits := types.HEX_DIGITS_LOWER
	strings.write_string(b, "\"0x")
	for i in 0 ..< len(data) {
		c := data[i]
		strings.write_byte(b, digits[c >> 4])
		strings.write_byte(b, digits[c & 0x0f])
	}
	strings.write_byte(b, '"')
}

block_tag_name_string :: proc(name: Block_Tag_Name) -> string {
	switch name {
	case .Latest:
		return "latest"
	case .Pending:
		return "pending"
	case .Safe:
		return "safe"
	case .Finalized:
		return "finalized"
	case .Earliest:
		return "earliest"
	}
	return "latest"
}

// param_block_tag writes a block tag: a named tag string or a QUANTITY.
param_block_tag :: proc(b: ^strings.Builder, tag: Block_Tag) {
	switch t in tag {
	case u64:
		param_quantity_u64(b, t)
	case Block_Tag_Name:
		param_string(b, block_tag_name_string(t))
	}
}

// param_call_object writes an eth_call / eth_estimateGas call object.
// Absent Maybe fields are omitted.
param_call_object :: proc(b: ^strings.Builder, call: Call_Request) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	if v, ok := call.from.?; ok {
		write_object_key(b, "from")
		param_address(b, v)
	}
	if v, ok := call.to.?; ok {
		write_object_key(b, "to")
		param_address(b, v)
	}
	if v, ok := call.gas.?; ok {
		write_object_key(b, "gas")
		param_quantity_u64(b, v)
	}
	if v, ok := call.gas_price.?; ok {
		write_object_key(b, "gasPrice")
		param_quantity_u256(b, v)
	}
	if v, ok := call.max_fee_per_gas.?; ok {
		write_object_key(b, "maxFeePerGas")
		param_quantity_u256(b, v)
	}
	if v, ok := call.max_priority_fee_per_gas.?; ok {
		write_object_key(b, "maxPriorityFeePerGas")
		param_quantity_u256(b, v)
	}
	if v, ok := call.value.?; ok {
		write_object_key(b, "value")
		param_quantity_u256(b, v)
	}
	if v, ok := call.data.?; ok {
		write_object_key(b, "data")
		param_bytes(b, v)
	}
	if v, ok := call.nonce.?; ok {
		write_object_key(b, "nonce")
		param_quantity_u64(b, v)
	}
	if v, ok := call.chain_id.?; ok {
		write_object_key(b, "chainId")
		param_quantity_u64(b, v)
	}
	if list, ok := call.access_list.?; ok {
		write_object_key(b, "accessList")
		strings.write_byte(b, '[')
		for item, idx in list {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			strings.write_byte(b, '{')
			write_object_key(b, "address")
			param_address(b, item.address)
			write_object_key(b, "storageKeys")
			strings.write_byte(b, '[')
			for key, kidx in item.storage_keys {
				if kidx > 0 {
					strings.write_byte(b, ',')
				}
				param_hash(b, key)
			}
			strings.write_byte(b, ']')
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
	}
	if list, ok := call.authorization_list.?; ok {
		write_object_key(b, "authorizationList")
		strings.write_byte(b, '[')
		for item, idx in list {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			strings.write_byte(b, '{')
			write_object_key(b, "chainId")
			param_quantity_u256(b, item.chain_id)
			write_object_key(b, "address")
			param_address(b, item.address)
			write_object_key(b, "nonce")
			param_quantity_u64(b, item.nonce)
			write_object_key(b, "yParity")
			param_quantity_u64(b, u64(item.y_parity))
			write_object_key(b, "r")
			param_quantity_u256(b, item.r)
			write_object_key(b, "s")
			param_quantity_u256(b, item.s)
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
	}
	strings.write_byte(b, '}')
}

// param_log_filter writes an eth_getLogs filter object.
param_log_filter :: proc(b: ^strings.Builder, filter: Log_Filter) {
	write_param_sep(b)
	strings.write_byte(b, '{')
	if tag, ok := filter.from_block.?; ok {
		write_object_key(b, "fromBlock")
		param_block_tag(b, tag)
	}
	if tag, ok := filter.to_block.?; ok {
		write_object_key(b, "toBlock")
		param_block_tag(b, tag)
	}
	if h, ok := filter.block_hash.?; ok {
		write_object_key(b, "blockHash")
		param_hash(b, h)
	}
	if addr, ok := filter.address.?; ok {
		write_object_key(b, "address")
		param_address(b, addr)
	}
	if len(filter.topics) > 0 {
		write_object_key(b, "topics")
		strings.write_byte(b, '[')
		for topic, idx in filter.topics {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			if h, ok := topic.?; ok {
				param_hash(b, h)
			} else {
				strings.write_string(b, "null")
			}
		}
		strings.write_byte(b, ']')
	}
	strings.write_byte(b, '}')
}

// param_percentiles writes a JSON array of numeric percentile values.
param_percentiles :: proc(b: ^strings.Builder, percentiles: []f64) {
	write_param_sep(b)
	strings.write_byte(b, '[')
	for p, idx in percentiles {
		if idx > 0 {
			strings.write_byte(b, ',')
		}
		buf: [64]u8
		s, ok := strconv.write_float(buf[:], p, 'g', -1, 64, {})
		if !ok || len(s) == 0 {
			strings.write_string(b, "0")
		} else {
			strings.write_string(b, s)
		}
	}
	strings.write_byte(b, ']')
}
