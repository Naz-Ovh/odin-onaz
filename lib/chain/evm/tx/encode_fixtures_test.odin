package tx

import types "onaz:chain/evm/types"

// Fixture matrix covering every envelope, signed/unsigned variants, edge
// integer widths, access lists, authorization lists and input encodings.

@(private="package")
Enc_Fixtures :: struct {
	input_68:           [68]u8,
	input_small:        [3]u8,
	input_one_low:      [1]u8,
	input_one_high:     [1]u8,
	keys:               [4]types.Hash,
	access:             [4]Access_List_Item,
	access_list:        []Access_List_Item,
	auths:              [3]Signed_Authorization,
	auth_list:          []Signed_Authorization,
	unsigned:           [12]Tx,
	unsigned_n:         int,
	signed:             [12]Signed_Tx,
	signed_n:           int,
	signed_skip_decode: [12]bool,
}

@(private="package")
enc_fixtures_init :: proc(f: ^Enc_Fixtures) {
	for i in 0 ..< len(f.input_68) {
		f.input_68[i] = u8((i * 37 + 11) & 0xff)
	}
	f.input_small = [3]u8{0x01, 0x80, 0xff}
	f.input_one_low = [1]u8{0x01}
	f.input_one_high = [1]u8{0x80}
	for i in 0 ..< len(f.keys) {
		f.keys[i] = enc_hash(u8(0xa0 + i * 0x10))
	}
	f.access[0] = Access_List_Item{address = enc_addr(0x33), storage_keys = f.keys[0:2]}
	f.access[1] = Access_List_Item{address = enc_addr(0x44), storage_keys = f.keys[2:4]}
	f.access[2] = Access_List_Item{address = enc_addr(0x55), storage_keys = nil}
	f.access[3] = Access_List_Item{address = enc_addr(0x66), storage_keys = f.keys[1:3]}
	f.access_list = f.access[0:3]

	valid_sig := types.Signature{
		r = types.u256_from_u64(1),
		s = types.u256_from_u64(2),
		y_parity = 0,
	}
	f.auths[0] = Signed_Authorization{
		auth = Authorization{
			chain_id = types.u256_from_u64(31337),
			address = enc_addr(0x11),
			nonce = 7,
		},
		signature = valid_sig,
	}
	auth_sig_1 := valid_sig
	auth_sig_1.y_parity = 1
	auth_sig_1.r = types.u256_from_u64(0x80)
	auth_sig_1.s = types.u256_from_u64(0x1234)
	f.auths[1] = Signed_Authorization{
		auth = Authorization{
			chain_id = types.u256_from_u64(1),
			address = enc_addr(0x22),
			nonce = 8,
		},
		signature = auth_sig_1,
	}
	f.auths[2] = Signed_Authorization{
		auth = Authorization{
			chain_id = types.U256_ZERO,
			address = enc_addr(0x33),
			nonce = 0,
		},
		signature = valid_sig,
	}
	f.auth_list = f.auths[0:2]

	u := 0
	f.unsigned[u] = Legacy_Tx{
		gas_limit = 21000,
	}
	u += 1
	f.unsigned[u] = Legacy_Tx{
		chain_id = 1,
		nonce = 9,
		gas_price = types.u256_from_u64(20_000_000_000),
		gas_limit = 21000,
		to = enc_addr(0x35),
		value = types.u256_from_u64(1_000_000_000_000_000_000),
	}
	u += 1
	f.unsigned[u] = Legacy_Tx{
		chain_id = 31337,
		nonce = 0,
		gas_price = types.u256_from_u64(0x80),
		gas_limit = 50000,
		to = enc_addr(0x22),
		value = types.U256_MAX,
		input = f.input_small[:],
	}
	u += 1
	f.unsigned[u] = Eip2930_Tx{
		chain_id = 31337,
		nonce = 2,
		gas_price = types.u256_from_u64(2_000_000_000),
		gas_limit = 50000,
		to = enc_addr(0x77),
		value = types.u256_from_u64(12345),
		input = f.input_small[:],
		access_list = f.access_list,
	}
	u += 1
	f.unsigned[u] = Eip2930_Tx{
		chain_id = 1,
		gas_price = types.U256_MAX,
		to = nil,
		value = types.U256_MAX,
		input = f.input_one_low[:],
		access_list = nil,
	}
	u += 1
	f.unsigned[u] = Eip1559_Tx{
		chain_id = 1,
		nonce = 42,
		max_priority_fee_per_gas = types.u256_from_u64(1_500_000_000),
		max_fee_per_gas = types.u256_from_u64(30_000_000_000),
		gas_limit = 60_000,
		to = enc_addr(0x88),
		value = types.u256_from_u64(777),
		input = f.input_68[:],
		access_list = f.access_list,
	}
	u += 1
	f.unsigned[u] = Eip1559_Tx{
		chain_id = 1,
		gas_limit = 21000,
		input = f.input_one_high[:],
	}
	u += 1
	f.unsigned[u] = Eip1559_Tx{
		chain_id = 1,
		nonce = 0,
		max_priority_fee_per_gas = types.U256_MAX,
		max_fee_per_gas = types.U256_MAX,
		gas_limit = 21000,
		to = enc_addr(0x99),
		value = types.U256_MAX,
		input = f.input_small[:],
	}
	u += 1
	f.unsigned[u] = Eip7702_Tx{
		chain_id = 31337,
		nonce = 1,
		max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas = types.u256_from_u64(20_000_000_000),
		gas_limit = 80000,
		to = enc_addr(0x22),
		value = types.u256_from_u64(42),
		input = f.input_small[:],
		access_list = f.access_list,
		authorization_list = f.auth_list,
	}
	u += 1
	f.unsigned[u] = Eip7702_Tx{
		chain_id = 1,
		gas_limit = 30000,
		to = enc_addr(0x44),
		authorization_list = f.auths[0:3],
	}
	u += 1
	f.unsigned[u] = Eip7702_Tx{
		chain_id = 1,
		gas_limit = 30000,
		to = enc_addr(0x55),
		authorization_list = nil,
	}
	u += 1
	f.unsigned_n = u

	s := 0
	f.signed[s] = Signed_Tx{
		tx = Legacy_Tx{
			nonce = 3,
			gas_price = types.u256_from_u64(1_000_000_000),
			gas_limit = 53000,
			to = enc_addr(0x55),
			value = types.u256_from_u64(5),
			input = f.input_small[:],
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 1,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Legacy_Tx{
			chain_id = 1,
			nonce = 9,
			gas_price = types.u256_from_u64(20_000_000_000),
			gas_limit = 21000,
			to = enc_addr(0x35),
			value = types.u256_from_u64(1_000_000_000_000_000_000),
		},
		signature = types.Signature{
			r = types.u256_from_u64(0x1111),
			s = types.u256_from_u64(0x2222),
			y_parity = 0,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Legacy_Tx{
			chain_id = 31337,
			nonce = 4,
			gas_price = types.u256_from_u64(0x80),
			gas_limit = 50000,
			to = enc_addr(0x66),
			value = types.U256_MAX,
			input = f.input_one_high[:],
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 1,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip2930_Tx{
			chain_id = 31337,
			nonce = 2,
			gas_price = types.u256_from_u64(2_000_000_000),
			gas_limit = 50000,
			to = enc_addr(0x77),
			value = types.u256_from_u64(12345),
			input = f.input_small[:],
			access_list = f.access_list,
		},
		signature = types.Signature{
			r = types.u256_from_u64(0x1234),
			s = types.u256_from_u64(0x5678),
			y_parity = 1,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip2930_Tx{
			chain_id = 1,
			gas_price = types.U256_MAX,
			gas_limit = 21000,
			to = nil,
			value = types.U256_MAX,
			input = f.input_one_low[:],
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 0,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip1559_Tx{
			chain_id = 1,
			nonce = 42,
			max_priority_fee_per_gas = types.u256_from_u64(1_500_000_000),
			max_fee_per_gas = types.u256_from_u64(30_000_000_000),
			gas_limit = 60000,
			to = enc_addr(0x77),
			value = types.u256_from_u64(777),
			input = f.input_68[:],
			access_list = nil,
		},
		signature = types.Signature{
			r = types.u256_from_u64(0x1111111111111111),
			s = types.u256_from_u64(0x2222222222222222),
			y_parity = 1,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip1559_Tx{
			chain_id = 1,
			gas_limit = 21000,
			input = f.input_one_high[:],
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 0,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip1559_Tx{
			chain_id = 1,
			max_priority_fee_per_gas = types.U256_MAX,
			max_fee_per_gas = types.U256_MAX,
			gas_limit = 21000,
			to = enc_addr(0x99),
			value = types.U256_MAX,
			input = f.input_small[:],
		},
		signature = types.Signature{r = types.U256_MAX, s = types.U256_MAX, y_parity = 1},
	}
	f.signed_skip_decode[s] = true
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip7702_Tx{
			chain_id = 31337,
			nonce = 1,
			max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
			max_fee_per_gas = types.u256_from_u64(20_000_000_000),
			gas_limit = 80000,
			to = enc_addr(0x22),
			value = types.u256_from_u64(42),
			input = f.input_small[:],
			access_list = f.access_list,
			authorization_list = f.auth_list,
		},
		signature = types.Signature{
			r = types.u256_from_u64(1),
			s = types.u256_from_u64(2),
			y_parity = 1,
		},
	}
	s += 1
	f.signed[s] = Signed_Tx{
		tx = Eip7702_Tx{
			chain_id = 1,
			gas_limit = 30000,
			to = enc_addr(0x55),
			input = f.input_one_low[:],
			authorization_list = f.auth_list,
		},
		signature = types.Signature{
			r = types.u256_from_u64(3),
			s = types.u256_from_u64(4),
			y_parity = 0,
		},
	}
	s += 1
	f.signed_n = s
}
