// Legacy EVM request param writers frozen for byte compatibility tests.
package evm_rpc

import "core:strconv"
import "core:strings"
import types "onaz:chain/evm/types"

@(private)
legacy_sep :: proc(b: ^strings.Builder) {
	buf := b.buf[:]
	for i := len(buf) - 1; i >= 0; i -= 1 {
		c := buf[i]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			if c != 0 && c != '[' && c != '{' && c != ':' && c != ',' {
				strings.write_byte(b, ',')
			}
			return
		}
	}
}

@(private)
legacy_json_string :: proc(b: ^strings.Builder, s: string) {
	digits := "0123456789abcdef"
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case 0x08:
			strings.write_string(b, "\\b")
		case 0x0c:
			strings.write_string(b, "\\f")
		case '\n':
			strings.write_string(b, "\\n")
		case '\r':
			strings.write_string(b, "\\r")
		case '\t':
			strings.write_string(b, "\\t")
		case:
			if c < 0x20 {
				strings.write_string(b, "\\u00")
				strings.write_byte(b, digits[c >> 4])
				strings.write_byte(b, digits[c & 0x0f])
			} else {
				strings.write_byte(b, c)
			}
		}
	}
	strings.write_byte(b, '"')
}

@(private)
legacy_object_key :: proc(b: ^strings.Builder, key: string) {
	legacy_sep(b)
	legacy_json_string(b, key)
	strings.write_byte(b, ':')
}

@(private)
legacy_param_string :: proc(b: ^strings.Builder, s: string) {
	legacy_sep(b)
	legacy_json_string(b, s)
}

@(private)
legacy_quantity_u64 :: proc(b: ^strings.Builder, v: u64) {
	legacy_sep(b)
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

@(private)
legacy_quantity_u256 :: proc(b: ^strings.Builder, v: types.U256) {
	legacy_sep(b)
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

@(private)
legacy_address :: proc(b: ^strings.Builder, addr: types.Address) {
	legacy_sep(b)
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

@(private)
legacy_hash :: proc(b: ^strings.Builder, h: types.Hash) {
	legacy_sep(b)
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

@(private)
legacy_bytes :: proc(b: ^strings.Builder, data: []u8) {
	legacy_sep(b)
	digits := types.HEX_DIGITS_LOWER
	strings.write_string(b, "\"0x")
	for i in 0 ..< len(data) {
		c := data[i]
		strings.write_byte(b, digits[c >> 4])
		strings.write_byte(b, digits[c & 0x0f])
	}
	strings.write_byte(b, '"')
}

@(private)
legacy_block_tag :: proc(b: ^strings.Builder, tag: Block_Tag) {
	switch t in tag {
	case u64:
		legacy_quantity_u64(b, t)
	case Block_Tag_Name:
		name := "latest"
		switch t {
		case .Latest:
			name = "latest"
		case .Pending:
			name = "pending"
		case .Safe:
			name = "safe"
		case .Finalized:
			name = "finalized"
		case .Earliest:
			name = "earliest"
		}
		legacy_param_string(b, name)
	}
}

@(private)
legacy_call_object :: proc(b: ^strings.Builder, call: Call_Request) {
	legacy_sep(b)
	strings.write_byte(b, '{')
	if v, ok := call.from.?; ok {
		legacy_object_key(b, "from")
		legacy_address(b, v)
	}
	if v, ok := call.to.?; ok {
		legacy_object_key(b, "to")
		legacy_address(b, v)
	}
	if v, ok := call.gas.?; ok {
		legacy_object_key(b, "gas")
		legacy_quantity_u64(b, v)
	}
	if v, ok := call.gas_price.?; ok {
		legacy_object_key(b, "gasPrice")
		legacy_quantity_u256(b, v)
	}
	if v, ok := call.max_fee_per_gas.?; ok {
		legacy_object_key(b, "maxFeePerGas")
		legacy_quantity_u256(b, v)
	}
	if v, ok := call.max_priority_fee_per_gas.?; ok {
		legacy_object_key(b, "maxPriorityFeePerGas")
		legacy_quantity_u256(b, v)
	}
	if v, ok := call.value.?; ok {
		legacy_object_key(b, "value")
		legacy_quantity_u256(b, v)
	}
	if v, ok := call.data.?; ok {
		legacy_object_key(b, "data")
		legacy_bytes(b, v)
	}
	if v, ok := call.nonce.?; ok {
		legacy_object_key(b, "nonce")
		legacy_quantity_u64(b, v)
	}
	if v, ok := call.chain_id.?; ok {
		legacy_object_key(b, "chainId")
		legacy_quantity_u64(b, v)
	}
	if list, ok := call.access_list.?; ok {
		legacy_object_key(b, "accessList")
		strings.write_byte(b, '[')
		for item, idx in list {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			strings.write_byte(b, '{')
			legacy_object_key(b, "address")
			legacy_address(b, item.address)
			legacy_object_key(b, "storageKeys")
			strings.write_byte(b, '[')
			for key, kidx in item.storage_keys {
				if kidx > 0 {
					strings.write_byte(b, ',')
				}
				legacy_hash(b, key)
			}
			strings.write_byte(b, ']')
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
	}
	if list, ok := call.authorization_list.?; ok {
		legacy_object_key(b, "authorizationList")
		strings.write_byte(b, '[')
		for item, idx in list {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			strings.write_byte(b, '{')
			legacy_object_key(b, "chainId")
			legacy_quantity_u256(b, item.chain_id)
			legacy_object_key(b, "address")
			legacy_address(b, item.address)
			legacy_object_key(b, "nonce")
			legacy_quantity_u64(b, item.nonce)
			legacy_object_key(b, "yParity")
			legacy_quantity_u64(b, u64(item.y_parity))
			legacy_object_key(b, "r")
			legacy_quantity_u256(b, item.r)
			legacy_object_key(b, "s")
			legacy_quantity_u256(b, item.s)
			strings.write_byte(b, '}')
		}
		strings.write_byte(b, ']')
	}
	strings.write_byte(b, '}')
}

@(private)
legacy_log_filter :: proc(b: ^strings.Builder, filter: Log_Filter) {
	legacy_sep(b)
	strings.write_byte(b, '{')
	if tag, ok := filter.from_block.?; ok {
		legacy_object_key(b, "fromBlock")
		legacy_block_tag(b, tag)
	}
	if tag, ok := filter.to_block.?; ok {
		legacy_object_key(b, "toBlock")
		legacy_block_tag(b, tag)
	}
	if h, ok := filter.block_hash.?; ok {
		legacy_object_key(b, "blockHash")
		legacy_hash(b, h)
	}
	if addr, ok := filter.address.?; ok {
		legacy_object_key(b, "address")
		legacy_address(b, addr)
	}
	if len(filter.topics) > 0 {
		legacy_object_key(b, "topics")
		strings.write_byte(b, '[')
		for topic, idx in filter.topics {
			if idx > 0 {
				strings.write_byte(b, ',')
			}
			if h, ok := topic.?; ok {
				legacy_hash(b, h)
			} else {
				strings.write_string(b, "null")
			}
		}
		strings.write_byte(b, ']')
	}
	strings.write_byte(b, '}')
}

@(private)
legacy_percentiles :: proc(b: ^strings.Builder, percentiles: []f64) {
	legacy_sep(b)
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


@(private)
legacy_null :: proc(b: ^strings.Builder) {
	legacy_sep(b)
	strings.write_string(b, "null")
}

@(private)
legacy_bool :: proc(b: ^strings.Builder, v: bool) {
	legacy_sep(b)
	if v {
		strings.write_string(b, "true")
	} else {
		strings.write_string(b, "false")
	}
}

@(private)
legacy_raw :: proc(b: ^strings.Builder, raw: string) {
	legacy_sep(b)
	strings.write_string(b, raw)
}

