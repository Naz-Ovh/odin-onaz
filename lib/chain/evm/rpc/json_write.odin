package evm_rpc

import "base:intrinsics"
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
	w: jsonrpc.Request_Writer
	jsonrpc.request_writer_init(&w, b)
	if !jsonrpc.request_writer_param_sep(&w) {
		return
	}
	if v == 0 {
		if !jsonrpc.request_writer_write_string(&w, `"0x0"`) {
			return
		}
		jsonrpc.request_writer_flush(&w)
		return
	}
	digits := (64 - int(intrinsics.count_leading_zeros(v)) + 3) / 4
	if !jsonrpc.request_writer_ensure(&w, digits + 4) {
		return
	}
	// #no_bounds_check proof: ensure reserved digits+4 bytes for quote, 0x,
	// digits, and the closing quote at pos.
	pos := w.pos
	w.data[pos] = '"'
	w.data[pos + 1] = '0'
	w.data[pos + 2] = 'x'
	i := pos + 3 + digits
	x := v
	table := types.HEX_DIGITS_LOWER
	for x > 0 {
		i -= 1
		w.data[i] = table[int(x & 0x0F)]
		x >>= 4
	}
	w.data[i + digits] = '"'
	w.pos = pos + 3 + digits + 1
	jsonrpc.request_writer_flush(&w)
}

// param_quantity_u256 writes a QUANTITY from a 256-bit unsigned integer.
param_quantity_u256 :: proc(b: ^strings.Builder, v: types.U256) {
	w: jsonrpc.Request_Writer
	jsonrpc.request_writer_init(&w, b)
	if !jsonrpc.request_writer_param_sep(&w) {
		return
	}
	trimmed := types.u256_be_trimmed_len(v)
	contents := 3
	if trimmed > 0 {
		top_bit := u32((trimmed - 1) * 8)
		top_byte := u8(v.limbs[top_bit >> 6] >> (top_bit & 63))
		contents = 2 + 2 * trimmed
		if top_byte >> 4 == 0 {
			contents -= 1
		}
	}
	if !jsonrpc.request_writer_ensure(&w, contents + 2) {
		return
	}
	// #no_bounds_check proof: ensure reserved contents+2 bytes, and
	// u256_to_quantity_hex_buf receives exactly contents bytes for its output.
	start := w.pos
	w.data[start] = '"'
	s, err := types.u256_to_quantity_hex_buf(v, w.data[start + 1:start + 1 + contents])
	if err != .None {
		return
	}
	close := start + 1 + len(s)
	w.data[close] = '"'
	w.pos = close + 1
	jsonrpc.request_writer_flush(&w)
}

// param_address writes a 20-byte address as a quoted 0x DATA hex string.
param_address :: proc(b: ^strings.Builder, addr: types.Address) {
	w: jsonrpc.Request_Writer
	jsonrpc.request_writer_init(&w, b)
	if !jsonrpc.request_writer_param_sep(&w) || !jsonrpc.request_writer_ensure(&w, 44) {
		return
	}
	// #no_bounds_check proof: ensure reserved 44 bytes for `"0x`, 40 hex
	// digits, and the closing quote.
	start := w.pos
	w.data[start] = '"'
	w.data[start + 1] = '0'
	w.data[start + 2] = 'x'
	a := addr
	_, err := types.hex_encode_buf(a[:], w.data[start + 3:start + 43])
	if err != .None {
		if !jsonrpc.request_writer_write_string(&w, "null") {
			return
		}
	} else {
		w.data[start + 43] = '"'
		w.pos = start + 44
	}
	jsonrpc.request_writer_flush(&w)
}

// param_hash writes a 32-byte hash as a quoted 0x DATA hex string.
param_hash :: proc(b: ^strings.Builder, h: types.Hash) {
	w: jsonrpc.Request_Writer
	jsonrpc.request_writer_init(&w, b)
	if !jsonrpc.request_writer_param_sep(&w) || !jsonrpc.request_writer_ensure(&w, 68) {
		return
	}
	// #no_bounds_check proof: ensure reserved 68 bytes for `"0x`, 64 hex
	// digits, and the closing quote.
	start := w.pos
	w.data[start] = '"'
	w.data[start + 1] = '0'
	w.data[start + 2] = 'x'
	hh := h
	_, err := types.hex_encode_buf(hh[:], w.data[start + 3:start + 67])
	if err != .None {
		if !jsonrpc.request_writer_write_string(&w, "null") {
			return
		}
	} else {
		w.data[start + 67] = '"'
		w.pos = start + 68
	}
	jsonrpc.request_writer_flush(&w)
}

// param_bytes writes arbitrary bytes as a quoted 0x DATA hex string.
param_bytes :: proc(b: ^strings.Builder, data: []u8) {
	w: jsonrpc.Request_Writer
	jsonrpc.request_writer_init(&w, b)
	if !jsonrpc.request_writer_param_sep(&w) {
		return
	}
	n := len(data)
	if n > (max(int) - 4) / 2 || !jsonrpc.request_writer_ensure(&w, 2 * n + 4) {
		return
	}
	// #no_bounds_check proof: ensure reserved 2*n+4 bytes for `"0x`, the
	// 2*n hex digits and the closing quote, so the exact 2*n window fits.
	start := w.pos
	w.data[start] = '"'
	w.data[start + 1] = '0'
	w.data[start + 2] = 'x'
	enc_n, err := types.hex_encode_buf(data, w.data[start + 3:start + 3 + 2 * n])
	if err != .None {
		return
	}
	w.data[start + 3 + enc_n] = '"'
	w.pos = start + 4 + enc_n
	jsonrpc.request_writer_flush(&w)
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
		w: jsonrpc.Request_Writer
		jsonrpc.request_writer_init(&w, b)
		if !jsonrpc.request_writer_param_sep(&w) {
			return
		}
		ok := false
		switch t {
		case .Latest:
			ok = jsonrpc.request_writer_write_string(&w, `"latest"`)
		case .Pending:
			ok = jsonrpc.request_writer_write_string(&w, `"pending"`)
		case .Safe:
			ok = jsonrpc.request_writer_write_string(&w, `"safe"`)
		case .Finalized:
			ok = jsonrpc.request_writer_write_string(&w, `"finalized"`)
		case .Earliest:
			ok = jsonrpc.request_writer_write_string(&w, `"earliest"`)
		}
		if !ok {
			return
		}
		jsonrpc.request_writer_flush(&w)
	}
}

// param_call_object writes an eth_call / eth_estimateGas call object.
// Absent Maybe fields are omitted.
param_call_object :: proc(b: ^strings.Builder, call: Call_Request) {
	jsonrpc.param_object_begin(b)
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
	jsonrpc.param_object_begin(b)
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
