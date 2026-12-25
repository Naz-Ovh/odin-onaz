package bench_compare

import "core:strconv"
import "core:strings"

import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import eip712 "onaz:chain/evm/eip712"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

FIXTURE_BYTES :: #load("../fixtures.txt")

Addr_Buf :: [42]u8

Nested_Item :: struct {
	addr:   types.Address,
	amount: types.U256,
	data:   []u8,
}

Ctx :: struct {
	sections:               map[string]string,
	addr_lower_str:         [8]string,
	addr_checksum_str:      [8]string,
	u256_dec_str:           [8]string,
	u256_hex_str:           [8]string,
	u256_dec_vals:          [8]types.U256,
	u256_hex_vals:          [8]types.U256,
	keccak_inputs:          [3][]u8,
	transfer_sig:           string,
	transfer_addr:          [8]types.Address,
	transfer_amount:        [8]types.U256,
	transfer_calldata:      [8][]u8,
	transfer_types_static:  [2]abi.Abi_Type,
	transfer_values_static: [8][2]abi.Abi_Value,
	nested_type_str:        string,
	nested_items:           [3]Nested_Item,
	nested_encoded:         []u8,
	nested_fields:          [3][3]abi.Abi_Value,
	nested_tuple_vals:      [3]abi.Abi_Value,
	nested_array_val:       abi.Abi_Value,
	tx1559:                 tx.Signed_Tx,
	tx1559_raw:             []u8,
	tx1559_expected_hash:   types.Hash,
	tx7702:                 tx.Signed_Tx,
	tx7702_auth_list:       [1]tx.Signed_Authorization,
	tx7702_raw:             []u8,
	tx7702_expected_hash:   types.Hash,
	permit_json:            []u8,
	permit_td:              eip712.Typed_Data,
	permit_expected_hash:   types.Hash,
	mail_json:              []u8,
	mail_td:                eip712.Typed_Data,
	mail_expected_hash:     types.Hash,
	secp_ctx:               secp256k1.Context,
	secp_priv:              secp256k1.Secret_Key,
	secp_payload:           [32]u8,
	secp_expected_sig:      [65]u8,
	secp_expected_addr:     types.Address,
	rpc_logs_1:             string,
	rpc_logs_1000:          string,
	rpc_logs_4000:          string,
	rpc_receipt:            string,
	rpc_block:              string,
	balance_id:             u64,
	balance_addr:           types.Address,
	balance_block:          string,
	balance_canonical:      string,
	userop:                 client.User_Operation,
	userop_call_data:       []u8,
	userop_init_code:       []u8,
	userop_expected_hash:   types.Hash,
	pool_lower:             []Addr_Buf,
	pool_checksum:          []Addr_Buf,
	pool_addr:              []types.Address,
}

@(private)
split_lines :: proc(s: string) -> []string {
	out := make([dynamic]string, 0, 8)
	start := 0
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			append(&out, s[start:i])
			start = i + 1
		}
	}
	if start <= len(s) {
		append(&out, s[start:])
	}
	return out[:]
}

@(private)
parse_sections :: proc(raw: string) -> map[string]string {
	out := make(map[string]string, 128)
	pos := 0
	for pos < len(raw) {
		assert(strings.has_prefix(raw[pos:], "== "), "fixtures: bad section header")
		name_start := pos + 3
		nl := strings.index_byte(raw[name_start:], '\n')
		assert(nl >= 0, "fixtures: header without newline")
		name_end := name_start + nl
		name := raw[name_start:name_end]
		val_start := name_end + 1
		next := strings.index(raw[val_start:], "\n== ")
		val_end := len(raw) if next < 0 else val_start + next
		if val_end > val_start && raw[val_end - 1] == '\n' {
			val_end -= 1
		}
		out[name] = raw[val_start:val_end]
		pos = len(raw) if next < 0 else val_end + 1
	}
	return out
}

@(private)
sec :: proc(ctx: ^Ctx, name: string) -> string {
	s, ok := ctx.sections[name]
	assert(ok, "fixtures: missing section")
	return s
}

@(private)
parse_hex_bytes :: proc(s: string) -> []u8 {
	body := types.strip_hex_prefix(s)
	n := len(body) / 2
	out := make([]u8, n)
	if n > 0 {
		_, err := types.hex_decode_buf(body, out)
		assert(err == .None, "fixtures: bad hex")
	}
	return out
}

@(private)
parse_addr :: proc(s: string) -> types.Address {
	a, err := types.address_from_hex(s)
	assert(err == .None, "fixtures: bad address")
	return a
}

@(private)
parse_hash :: proc(s: string) -> types.Hash {
	h, err := types.hash_from_hex(s)
	assert(err == .None, "fixtures: bad hash")
	return h
}

@(private)
parse_dec :: proc(s: string) -> types.U256 {
	v, err := types.u256_from_dec(s)
	assert(err == .None, "fixtures: bad decimal")
	return v
}

@(private)
parse_hex_u256 :: proc(s: string) -> types.U256 {
	v, err := types.u256_from_hex(s)
	assert(err == .None, "fixtures: bad hex u256")
	return v
}

parse_u64 :: proc(s: string) -> u64 {
	v, ok := strconv.parse_u64(s)
	assert(ok, "fixtures: bad u64")
	return v
}

@(private)
init_basic :: proc(ctx: ^Ctx) {
	lines := split_lines(sec(ctx, "addresses_lower"))
	assert(len(lines) == 8)
	for i in 0 ..< 8 {
		ctx.addr_lower_str[i] = lines[i]
	}
	lines = split_lines(sec(ctx, "addresses_checksum"))
	assert(len(lines) == 8)
	for i in 0 ..< 8 {
		ctx.addr_checksum_str[i] = lines[i]
	}
	lines = split_lines(sec(ctx, "u256_dec"))
	assert(len(lines) == 8)
	for i in 0 ..< 8 {
		ctx.u256_dec_str[i] = lines[i]
		ctx.u256_dec_vals[i] = parse_dec(lines[i])
	}
	lines = split_lines(sec(ctx, "u256_hex"))
	assert(len(lines) == 8)
	for i in 0 ..< 8 {
		ctx.u256_hex_str[i] = lines[i]
		v, err := types.u256_from_quantity_hex(lines[i])
		assert(err == .None, "fixtures: bad quantity")
		ctx.u256_hex_vals[i] = v
	}
	ctx.keccak_inputs[0] = parse_hex_bytes(sec(ctx, "keccak_32"))
	ctx.keccak_inputs[1] = parse_hex_bytes(sec(ctx, "keccak_68"))
	ctx.keccak_inputs[2] = parse_hex_bytes(sec(ctx, "keccak_4096"))
	assert(len(ctx.keccak_inputs[0]) == 32)
	assert(len(ctx.keccak_inputs[1]) == 68)
	assert(len(ctx.keccak_inputs[2]) == 4096)
}

@(private)
init_abi :: proc(ctx: ^Ctx) {
	ctx.transfer_sig = sec(ctx, "transfer_sig")
	lines_addr := split_lines(sec(ctx, "transfer_addresses"))
	lines_amt := split_lines(sec(ctx, "transfer_amounts"))
	lines_data := split_lines(sec(ctx, "transfer_calldatas"))
	assert(len(lines_addr) == 8 && len(lines_amt) == 8 && len(lines_data) == 8)
	for i in 0 ..< 8 {
		ctx.transfer_addr[i] = parse_addr(lines_addr[i])
		ctx.transfer_amount[i] = parse_dec(lines_amt[i])
		ctx.transfer_calldata[i] = parse_hex_bytes(lines_data[i])
		ctx.transfer_values_static[i][0] = abi.Val_Address{value = ctx.transfer_addr[i]}
		ctx.transfer_values_static[i][1] = abi.Val_Uint{value = ctx.transfer_amount[i]}
	}
	ctx.transfer_types_static[0] = abi.Type_Address{}
	ctx.transfer_types_static[1] = abi.Type_Uint{bits = 256}

	ctx.nested_type_str = sec(ctx, "nested_type")
	n_addr := split_lines(sec(ctx, "nested_addresses"))
	n_amt := split_lines(sec(ctx, "nested_amounts"))
	n_data := split_lines(sec(ctx, "nested_bytes"))
	assert(len(n_addr) == 3 && len(n_amt) == 3 && len(n_data) == 3)
	for i in 0 ..< 3 {
		ctx.nested_items[i] = Nested_Item{
			addr   = parse_addr(n_addr[i]),
			amount = parse_dec(n_amt[i]),
			data   = parse_hex_bytes(n_data[i]),
		}
	}
	ctx.nested_encoded = parse_hex_bytes(sec(ctx, "nested_encoded"))
	for i in 0 ..< 3 {
		ctx.nested_fields[i][0] = abi.Val_Address{value = ctx.nested_items[i].addr}
		ctx.nested_fields[i][1] = abi.Val_Uint{value = ctx.nested_items[i].amount}
		ctx.nested_fields[i][2] = abi.Val_Bytes{data = ctx.nested_items[i].data}
		ctx.nested_tuple_vals[i] = abi.Val_Tuple{fields = ctx.nested_fields[i][:]}
	}
	ctx.nested_array_val = abi.Val_Array{items = ctx.nested_tuple_vals[:]}
}

@(private)
init_tx :: proc(ctx: ^Ctx) {
	sig_r := parse_hex_u256(sec(ctx, "tx1559_r"))
	sig_s := parse_hex_u256(sec(ctx, "tx1559_s"))
	to := parse_addr(sec(ctx, "tx1559_to"))
	data := parse_hex_bytes(sec(ctx, "tx1559_data"))
	ctx.tx1559 = tx.Signed_Tx{
		tx = tx.Eip1559_Tx{
			chain_id                 = parse_u64(sec(ctx, "tx1559_chain_id")),
			nonce                    = parse_u64(sec(ctx, "tx1559_nonce")),
			max_priority_fee_per_gas = parse_dec(sec(ctx, "tx1559_max_priority_fee")),
			max_fee_per_gas          = parse_dec(sec(ctx, "tx1559_max_fee")),
			gas_limit                = parse_u64(sec(ctx, "tx1559_gas_limit")),
			to                       = to,
			value                    = parse_dec(sec(ctx, "tx1559_value")),
			input                    = data,
		},
		signature = types.Signature{
			r        = sig_r,
			s        = sig_s,
			y_parity = u8(parse_u64(sec(ctx, "tx1559_y_parity"))),
		},
	}
	ctx.tx1559_raw = parse_hex_bytes(sec(ctx, "tx1559_raw"))
	ctx.tx1559_expected_hash = parse_hash(sec(ctx, "tx1559_hash"))

	auth_r := parse_hex_u256(sec(ctx, "tx7702_auth_r"))
	auth_s := parse_hex_u256(sec(ctx, "tx7702_auth_s"))
	ctx.tx7702_auth_list[0] = tx.Signed_Authorization{
		auth = tx.Authorization{
			chain_id = parse_dec(sec(ctx, "tx7702_auth_chain_id")),
			address  = parse_addr(sec(ctx, "tx7702_auth_address")),
			nonce    = parse_u64(sec(ctx, "tx7702_auth_nonce")),
		},
		signature = types.Signature{
			r        = auth_r,
			s        = auth_s,
			y_parity = u8(parse_u64(sec(ctx, "tx7702_auth_y_parity"))),
		},
	}
	data7702 := parse_hex_bytes(sec(ctx, "tx7702_data"))
	ctx.tx7702 = tx.Signed_Tx{
		tx = tx.Eip7702_Tx{
			chain_id                 = parse_u64(sec(ctx, "tx7702_chain_id")),
			nonce                    = parse_u64(sec(ctx, "tx7702_nonce")),
			max_priority_fee_per_gas = parse_dec(sec(ctx, "tx7702_max_priority_fee")),
			max_fee_per_gas          = parse_dec(sec(ctx, "tx7702_max_fee")),
			gas_limit                = parse_u64(sec(ctx, "tx7702_gas_limit")),
			to                       = parse_addr(sec(ctx, "tx7702_to")),
			value                    = parse_dec(sec(ctx, "tx7702_value")),
			input                    = data7702,
			authorization_list       = ctx.tx7702_auth_list[:],
		},
		signature = types.Signature{
			r        = parse_hex_u256(sec(ctx, "tx7702_r")),
			s        = parse_hex_u256(sec(ctx, "tx7702_s")),
			y_parity = u8(parse_u64(sec(ctx, "tx7702_y_parity"))),
		},
	}
	ctx.tx7702_raw = parse_hex_bytes(sec(ctx, "tx7702_raw"))
	ctx.tx7702_expected_hash = parse_hash(sec(ctx, "tx7702_hash"))
}

@(private)
init_eip712 :: proc(ctx: ^Ctx) {
	p := sec(ctx, "eip712_permit")
	ctx.permit_json = make([]u8, len(p))
	copy(ctx.permit_json, transmute([]u8)p)
	td, perr := eip712.parse_typed_data_json(ctx.permit_json)
	assert(perr == .None, "fixtures: permit typed data failed")
	ctx.permit_td = td
	ctx.permit_expected_hash = parse_hash(sec(ctx, "eip712_permit_hash"))

	m := sec(ctx, "eip712_mail")
	ctx.mail_json = make([]u8, len(m))
	copy(ctx.mail_json, transmute([]u8)m)
	md, merr := eip712.parse_typed_data_json(ctx.mail_json)
	assert(merr == .None, "fixtures: mail typed data failed")
	ctx.mail_td = md
	ctx.mail_expected_hash = parse_hash(sec(ctx, "eip712_mail_hash"))
}

@(private)
init_secp :: proc(ctx: ^Ctx) {
	priv_bytes := parse_hex_bytes(sec(ctx, "secp_private_key"))
	assert(len(priv_bytes) == 32)
	copy(ctx.secp_priv[:], priv_bytes)
	delete(priv_bytes)
	payload := parse_hex_bytes(sec(ctx, "secp_payload"))
	assert(len(payload) == 32)
	copy(ctx.secp_payload[:], payload)
	delete(payload)
	sig := parse_hex_bytes(sec(ctx, "secp_signature"))
	assert(len(sig) == 65)
	copy(ctx.secp_expected_sig[:], sig)
	delete(sig)
	ctx.secp_expected_addr = parse_addr(sec(ctx, "secp_address"))
	secp_ctx, err := secp256k1.context_create()
	assert(err == .None, "fixtures: secp context failed")
	ctx.secp_ctx = secp_ctx
}

@(private)
init_rpc :: proc(ctx: ^Ctx) {
	ctx.rpc_logs_1 = sec(ctx, "rpc_logs_1_response")
	ctx.rpc_logs_1000 = sec(ctx, "rpc_logs_1000_response")
	ctx.rpc_logs_4000 = sec(ctx, "rpc_logs_4000_response")
	ctx.rpc_receipt = sec(ctx, "rpc_receipt_response")
	ctx.rpc_block = sec(ctx, "rpc_block_response")
	ctx.balance_id = parse_u64(sec(ctx, "balance_id"))
	ctx.balance_addr = parse_addr(sec(ctx, "balance_address"))
	ctx.balance_block = sec(ctx, "balance_block")
	ctx.balance_canonical = sec(ctx, "balance_request_canonical")

	ctx.userop_call_data = parse_hex_bytes(sec(ctx, "userop_call_data"))
	ctx.userop_init_code = parse_hex_bytes(sec(ctx, "userop_init_code"))
	ctx.userop = client.User_Operation{
		version                        = .V08,
		entry_point                    = parse_addr(sec(ctx, "userop_entry_point")),
		chain_id                       = parse_dec(sec(ctx, "userop_chain_id")),
		sender                         = parse_addr(sec(ctx, "userop_sender")),
		nonce                          = parse_dec(sec(ctx, "userop_nonce")),
		init_code                      = ctx.userop_init_code,
		call_data                      = ctx.userop_call_data,
		verification_gas_limit         = parse_dec(sec(ctx, "userop_verification_gas_limit")),
		call_gas_limit                 = parse_dec(sec(ctx, "userop_call_gas_limit")),
		pre_verification_gas           = parse_dec(sec(ctx, "userop_pre_verification_gas")),
		max_priority_fee_per_gas       = parse_dec(sec(ctx, "userop_max_priority_fee")),
		max_fee_per_gas                = parse_dec(sec(ctx, "userop_max_fee")),
		paymaster                      = nil,
		paymaster_verification_gas_limit = {},
		paymaster_post_op_gas_limit    = {},
		paymaster_data                 = nil,
		eip7702                        = nil,
		eip7702_auth                   = nil,
	}
	ctx.userop_expected_hash = parse_hash(sec(ctx, "userop_hash"))
}

@(private)
init_pools :: proc(ctx: ^Ctx) {
	base := ctx.addr_lower_str[0]
	assert(len(base) == 42)
	ctx.pool_lower = make([]Addr_Buf, POOL_N)
	ctx.pool_checksum = make([]Addr_Buf, POOL_N)
	ctx.pool_addr = make([]types.Address, POOL_N)
	digits := "0123456789abcdef"
	for i in 0 ..< POOL_N {
		copy(ctx.pool_lower[i][:], base[:])
		v := u32(i)
		for j in 0 ..< 8 {
			shift := u32(4 * (7 - j))
			ctx.pool_lower[i][34 + j] = digits[(v >> shift) & 0xf]
		}
		a, err := types.address_from_hex(string(ctx.pool_lower[i][:]))
		assert(err == .None, "fixtures: pool address failed")
		ctx.pool_addr[i] = a
		s := types.address_to_checksum_buf(a, &ctx.pool_checksum[i])
		assert(len(s) == 42)
	}
}

init_fixtures :: proc(ctx: ^Ctx, with_pools: bool) {
	ctx.sections = parse_sections(string(FIXTURE_BYTES))
	init_basic(ctx)
	init_abi(ctx)
	init_tx(ctx)
	init_eip712(ctx)
	init_secp(ctx)
	init_rpc(ctx)
	if with_pools {
		init_pools(ctx)
	}
}
