// Extended EVM/WebAuthn workload timing and separate Tracking_Allocator
// passes for tools/bench_evm (R7-R10 hot paths). Deterministic fixtures only.
package bench_evm

import "core:crypto/ecdsa"
import "core:time"
import abi "onaz:chain/evm/abi"
import client "onaz:chain/evm/client"
import eip5792 "onaz:chain/evm/eip5792"
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import webauthn "onaz:crypto/webauthn"

ABI_DECODE_ITERS :: 50_000
TX_DECODE_ITERS :: 20_000
TX7702_ITERS :: 20_000
USEROP_ITERS :: 10_000
BUNDLER_ITERS :: 50_000
MC_ITERS :: 20_000
EIP5792_ITERS :: 20_000
WEBAUTHN_ITERS :: 500
EXT_WARMUP :: 100

// Cross-target fixtures shared by the extended timing and allocation passes.
ABI_DECODE_SELECTOR: [4]u8
ABI_DECODE_TYPES: [2]abi.Abi_Type
ABI_DECODE_CALLS: [8][68]u8
TX1559_RAW: []u8
TX7702_FIXTURE: tx.Signed_Tx
TX7702_AUTH: [1]tx.Signed_Authorization
TX7702_KEYS: [1]types.Hash
TX7702_ACCESS: [1]tx.Access_List_Item
USEROP_V08: client.User_Operation
USEROP_INIT_CODE: [24]u8
USEROP_PAYMASTER_DATA: [2]u8
BUNDLER_SIGNATURE: [65]u8
MC_CALLS: [16]client.Multicall3_Call
MC_CALL_DATA: [4]u8
MC_PAYLOAD: [40]u8
MC_EXPECTED_VIEWS: [16]client.Multicall3_Result_View
MC_RESULT_WIRE: []u8
MC_ENCODE_BUF: [4096]u8
MC_DECODE_VIEWS: [16]client.Multicall3_Result_View
EIP5792_CALLS: [4]eip5792.Call
EIP5792_CALL_DATA: [4]u8
EIP5792_TOP_CAPS: [1]eip5792.Capability
EIP5792_CALL_CAPS: [1]eip5792.Capability
EIP5792_PARAMS: eip5792.Send_Calls_Params

WA_ORIGIN :: "https://example.com"
WA_CRED_ID :: "cred-01"
WA_RP_HASH_HEX :: "a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce1947"
WA_CHALLENGE_HEX :: "0102030405060708090a0b0c0d0e0f10"
WA_C1 :: `{"type":"webauthn.get","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false}`
WA_AD1_HEX :: "a379a6f6eeafb9a55e378c118034e2751e682fab9f2d30ab13d2125586ce19471d0000002a"
WA_SIG1_HEX :: "304402201f2e0d6b27851bc279649a1e9255b9920eb2f2a29ce98808c9ce384a18be4a4b022024f266d9859f3ad345abdd6be81c446d990dda8805d1241f6f33e3b355d095e6"
WA_PUB_HEX :: "043f7062eb0f7a522fb49d0ad356c29ace98b8ba952f1a1c8c62075cf045fa6083c17700f011be0b82a353ca3ab3ee7d8741beb24bb57cf3018e24179daad98a0f"
WA_REG_JSON :: `{"type":"webauthn.create","challenge":"AQIDBAUGBwgJCgsMDQ4PEA","origin":"https://example.com","crossOrigin":false}`
WA_REG_AUTH_BYTES :: 512

WA_RP_HASH: [32]u8
WA_CHALLENGE: [16]u8
WA_AD1: [37]u8
WA_SIG1: [80]u8
WA_SIG1_LEN: int
WA_PUB_BYTES: [65]u8
WA_ASSERT_PUB: ecdsa.Public_Key
WA_REG_AUTH_DATA: [WA_REG_AUTH_BYTES]u8
WA_REG_AUTH_LEN: int
@(private)
wa_ext_hex :: proc(hex: string, dst: []u8) {
	n, err := types.hex_decode_buf(hex, dst[:len(hex) / 2])
	assert(err == .None && n == len(hex) / 2, "bench_evm: bad webauthn hex")
}
@(private)
wa_ext_cose :: proc(dst, x, y: []u8) -> int {
	n := 0
	dst[n] = 0xa5
	dst[n + 1] = 0x01
	dst[n + 2] = 0x02
	dst[n + 3] = 0x03
	dst[n + 4] = 0x26
	dst[n + 5] = 0x20
	dst[n + 6] = 0x01
	dst[n + 7] = 0x21
	dst[n + 8] = 0x58
	dst[n + 9] = 0x20
	n += 10
	copy(dst[n:n + 32], x)
	n += 32
	dst[n] = 0x22
	dst[n + 1] = 0x58
	dst[n + 2] = 0x20
	n += 3
	copy(dst[n:n + 32], y)
	n += 32
	return n
}
@(private)
init_abi_tx_ext_fixtures :: proc() {
	ABI_DECODE_SELECTOR = abi.function_selector(TRANSFER_SIGNATURE)
	ABI_DECODE_TYPES = [2]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
	}
	for idx in 0 ..< 8 {
		values := [2]abi.Abi_Value{
			abi.Val_Address{value = ADDRESS_POOL[idx]},
			abi.Val_Uint{value = QUANTITY_VALUES[(idx + 1) & 7]},
		}
		call, cerr := abi.encode_call(
			TRANSFER_SIGNATURE, ABI_DECODE_TYPES[:], values[:], context.allocator,
		)
		assert(cerr == .None && len(call) == 68, "bench_evm: transfer fixture failed")
		copy(ABI_DECODE_CALLS[idx][:], call)
		delete(call, context.allocator)
	}

	raw, rerr := tx.signed_tx_encode(TX_FIXTURE, context.allocator)
	assert(rerr == .None && len(raw) > 0, "bench_evm: eip1559 fixture failed")
	TX1559_RAW = raw

	for i in 0 ..< 32 {
		TX7702_KEYS[0][i] = u8((i * 5 + 3) & 0xff)
	}
	TX7702_ACCESS[0] = tx.Access_List_Item{
		address      = ADDRESS_POOL[2],
		storage_keys = TX7702_KEYS[:],
	}
	TX7702_AUTH[0] = tx.Signed_Authorization{
		auth = tx.Authorization{
			chain_id = types.u256_from_u64(1),
			address  = ADDRESS_POOL[6],
			nonce    = 7,
		},
		signature = types.Signature{
			r        = types.u256_from_u64(0x1234),
			s        = types.u256_from_u64(0x5678),
			y_parity = 0,
		},
	}
	r_sig, rs_err := types.u256_from_hex("0x1111111111111111111111111111111111111111111111111111111111111111")
	assert(rs_err == .None, "bench_evm: invalid 7702 r fixture")
	s_sig, ss_err := types.u256_from_hex("0x2222222222222222222222222222222222222222222222222222222222222222")
	assert(ss_err == .None, "bench_evm: invalid 7702 s fixture")
	TX7702_FIXTURE = tx.Signed_Tx{
		tx = tx.Eip7702_Tx{
			chain_id                 = 1,
			nonce                    = 43,
			max_priority_fee_per_gas = types.u256_from_u64(1_500_000_000),
			max_fee_per_gas          = types.u256_from_u64(30_000_000_000),
			gas_limit                = 80_000,
			to                       = ADDRESS_POOL[3],
			value                    = types.u256_from_u64(999),
			input                    = TRANSFER_CALLDATA[:],
			access_list              = TX7702_ACCESS[:],
			authorization_list       = TX7702_AUTH[:],
		},
		signature = types.Signature{r = r_sig, s = s_sig, y_parity = 1},
	}
}
@(private)
init_userop_ext_fixtures :: proc() {
	copy(USEROP_INIT_CODE[:20], ADDRESS_POOL[1][:])
	USEROP_INIT_CODE[20] = 0xde
	USEROP_INIT_CODE[21] = 0xad
	USEROP_INIT_CODE[22] = 0xbe
	USEROP_INIT_CODE[23] = 0xef
	USEROP_PAYMASTER_DATA = [2]u8{0xca, 0xfe}
	for i in 0 ..< len(BUNDLER_SIGNATURE) {
		BUNDLER_SIGNATURE[i] = u8((i * 7 + 3) & 0xff)
	}
	USEROP_V08 = client.User_Operation{
		version                          = .V08,
		entry_point                      = ADDRESS_POOL[4],
		chain_id                         = types.u256_from_u64(1),
		sender                           = ADDRESS_POOL[5],
		nonce                            = types.u256_from_u64(42),
		init_code                        = USEROP_INIT_CODE[:],
		call_data                        = TRANSFER_CALLDATA[:],
		verification_gas_limit           = types.u256_from_u64(100_000),
		call_gas_limit                   = types.u256_from_u64(200_000),
		pre_verification_gas             = types.u256_from_u64(21_000),
		max_priority_fee_per_gas         = types.u256_from_u64(1_000_000_000),
		max_fee_per_gas                  = types.u256_from_u64(2_000_000_000),
		paymaster                        = ADDRESS_POOL[6],
		paymaster_verification_gas_limit = types.u256_from_u64(30_000),
		paymaster_post_op_gas_limit      = types.u256_from_u64(40_000),
		paymaster_data                   = USEROP_PAYMASTER_DATA[:],
	}
}
@(private)
ext_make_result_wire :: proc(views: []client.Multicall3_Result_View) -> ([]u8, abi.Error) {
	components := [2]abi.Abi_Param{
		{name = "success", type = abi.Type_Bool{}},
		{name = "returnData", type = abi.Type_Bytes{}},
	}
	fields := make([][2]abi.Abi_Value, len(views), context.allocator)
	defer delete(fields, context.allocator)
	items := make([]abi.Abi_Value, len(views), context.allocator)
	defer delete(items, context.allocator)
	for view, i in views {
		fields[i][0] = abi.Abi_Value(abi.Val_Bool{value = view.success})
		fields[i][1] = abi.Abi_Value(abi.Val_Bytes{data = view.return_data})
		items[i] = abi.Abi_Value(abi.Val_Tuple{fields = fields[i][:]})
	}
	values := [1]abi.Abi_Value{abi.Abi_Value(abi.Val_Array{items = items})}
	tuple_type := abi.Abi_Type(abi.Type_Tuple{components = components[:]})
	array_type := abi.Abi_Type(abi.Type_Array{elem = &tuple_type})
	param_types := [1]abi.Abi_Type{array_type}
	return abi.encode_params(param_types[:], values[:], context.allocator)
}
@(private)
init_mc_ext_fixtures :: proc() {
	MC_CALL_DATA = [4]u8{0xa9, 0x05, 0x9c, 0xbb}
	for i in 0 ..< 16 {
		MC_CALLS[i] = client.Multicall3_Call{
			target        = ADDRESS_POOL[i & 7],
			allow_failure = (i & 1) == 0,
			call_data     = MC_CALL_DATA[:],
		}
	}
	for i in 0 ..< len(MC_PAYLOAD) {
		MC_PAYLOAD[i] = u8((i * 11 + 5) & 0xff)
	}
	lens := [6]int{0, 1, 4, 13, 33, 40}
	for i in 0 ..< 16 {
		MC_EXPECTED_VIEWS[i] = client.Multicall3_Result_View{
			success     = (i % 3) != 0,
			return_data = MC_PAYLOAD[:lens[i % 6]],
		}
	}
	wire, werr := ext_make_result_wire(MC_EXPECTED_VIEWS[:])
	assert(werr == .None && len(wire) > 0, "bench_evm: multicall fixture failed")
	MC_RESULT_WIRE = wire
	required, req_err := client.multicall3_aggregate3_required_bytes(MC_CALLS[:])
	assert(req_err == nil && required <= len(MC_ENCODE_BUF), "bench_evm: multicall buf too small")
}
@(private)
init_eip5792_ext_fixtures :: proc() {
	EIP5792_CALL_DATA = [4]u8{0xde, 0xad, 0xbe, 0xef}
	EIP5792_TOP_CAPS[0] = eip5792.Capability{name = "sponsor", optional = false}
	EIP5792_CALL_CAPS[0] = eip5792.Capability{name = "paymasterService", optional = true}
	EIP5792_CALLS[0] = eip5792.Call{
		to           = ADDRESS_POOL[0],
		data         = EIP5792_CALL_DATA[:],
		value        = types.u256_from_u64(0x9184e72a),
		capabilities = EIP5792_CALL_CAPS[:],
	}
	EIP5792_CALLS[1] = eip5792.Call{
		to    = ADDRESS_POOL[1],
		value = types.u256_from_u64(1000),
	}
	EIP5792_CALLS[2] = eip5792.Call{to = ADDRESS_POOL[2]}
	EIP5792_CALLS[3] = eip5792.Call{
		to   = ADDRESS_POOL[3],
		data = EIP5792_CALL_DATA[:],
	}
	EIP5792_PARAMS = eip5792.Send_Calls_Params{
		id              = "bundle-1",
		from            = ADDRESS_POOL[0],
		chain_id        = 8453,
		atomic_required = true,
		calls           = EIP5792_CALLS[:],
		capabilities    = EIP5792_TOP_CAPS[:],
	}
}
@(private)
init_webauthn_ext_fixtures :: proc() {
	wa_ext_hex(WA_RP_HASH_HEX, WA_RP_HASH[:])
	wa_ext_hex(WA_CHALLENGE_HEX, WA_CHALLENGE[:])
	wa_ext_hex(WA_AD1_HEX, WA_AD1[:])
	wa_ext_hex(WA_SIG1_HEX, WA_SIG1[:])
	WA_SIG1_LEN = len(WA_SIG1_HEX) / 2
	wa_ext_hex(WA_PUB_HEX, WA_PUB_BYTES[:])
	assert(
		ecdsa.public_key_set_bytes(&WA_ASSERT_PUB, .SECP256R1, WA_PUB_BYTES[:]),
		"bench_evm: invalid P-256 public key",
	)
	assert(WA_RP_HASH == webauthn.rp_id_hash("example.com"))

	n := 0
	copy(WA_REG_AUTH_DATA[n:n + 32], WA_RP_HASH[:])
	n += 32
	WA_REG_AUTH_DATA[n] = 0x5d
	n += 1
	WA_REG_AUTH_DATA[n] = 0
	WA_REG_AUTH_DATA[n + 1] = 0
	WA_REG_AUTH_DATA[n + 2] = 0
	WA_REG_AUTH_DATA[n + 3] = 42
	n += 4
	for i in 0 ..< 16 {
		WA_REG_AUTH_DATA[n + i] = u8(i)
	}
	n += 16
	cred := transmute([]u8)string(WA_CRED_ID)
	WA_REG_AUTH_DATA[n] = u8(len(cred) >> 8)
	WA_REG_AUTH_DATA[n + 1] = u8(len(cred))
	n += 2
	copy(WA_REG_AUTH_DATA[n:n + len(cred)], cred)
	n += len(cred)
	cose_len := wa_ext_cose(WA_REG_AUTH_DATA[n:], WA_PUB_BYTES[1:33], WA_PUB_BYTES[33:65])
	n += cose_len
	WA_REG_AUTH_LEN = n
	assert(WA_REG_AUTH_LEN == 139 && cose_len == 77, "bench_evm: reg fixture layout failed")
}
@(private)
init_extended_fixtures :: proc() {
	init_abi_tx_ext_fixtures()
	init_userop_ext_fixtures()
	init_mc_ext_fixtures()
	init_eip5792_ext_fixtures()
	init_webauthn_ext_fixtures()
}
@(private)
fnv1a_u64_ext :: proc(h0: u64, value: u64) -> u64 {
	h := h0
	v := value
	for _ in 0 ..< 8 {
		h ~= v & 0xff
		h *= FNV_PRIME
		v >>= 8
	}
	return h
}

@(private)
fnv1a_u256_ext :: proc(h0: u64, value: types.U256) -> u64 {
	be := types.u256_to_be_bytes(value)
	return fnv1a_bytes(h0, be[:])
}

@(private)
abi_decoded_sink :: proc(sink: u64, vals: []abi.Abi_Value) -> u64 {
	addr, aok := vals[0].(abi.Val_Address)
	assert(aok, "bench_evm: decoded address type mismatch")
	val, vok := vals[1].(abi.Val_Uint)
	assert(vok, "bench_evm: decoded uint type mismatch")
	return word_sink(address_sink(sink, addr.value), val.value)
}

@(private)
abi_decoded_hash :: proc(h0: u64, vals: []abi.Abi_Value) -> u64 {
	addr, aok := vals[0].(abi.Val_Address)
	assert(aok, "bench_evm: decoded address type mismatch")
	val, vok := vals[1].(abi.Val_Uint)
	assert(vok, "bench_evm: decoded uint type mismatch")
	h := fnv1a_bytes(h0, addr.value[:])
	return fnv1a_u256_ext(h, val.value)
}

@(private)
bench_abi_decode_transfer :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for idx in 0 ..< 8 {
		vals, derr := abi.decode_call(
			ABI_DECODE_SELECTOR, ABI_DECODE_TYPES[:],
			ABI_DECODE_CALLS[idx][:], context.allocator,
		)
		assert(derr == .None && len(vals) == 2, "bench_evm: abi decode failed")
		checksum = abi_decoded_hash(checksum, vals)
		abi.values_destroy(vals, context.allocator)
	}
	verify_checksum(.Abi_Decode_Transfer, checksum)

	sink: u64
	for i in 0 ..< EXT_WARMUP {
		vals, derr := abi.decode_call(
			ABI_DECODE_SELECTOR, ABI_DECODE_TYPES[:],
			ABI_DECODE_CALLS[i & 7][:], context.allocator,
		)
		assert(derr == .None && len(vals) == 2)
		sink = abi_decoded_sink(sink, vals)
		abi.values_destroy(vals, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< ABI_DECODE_ITERS {
		vals, derr := abi.decode_call(
			ABI_DECODE_SELECTOR, ABI_DECODE_TYPES[:],
			ABI_DECODE_CALLS[i & 7][:], context.allocator,
		)
		assert(derr == .None && len(vals) == 2)
		sink = abi_decoded_sink(sink, vals)
		abi.values_destroy(vals, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Abi_Decode_Transfer, "Abi_Decode_Transfer",
		ABI_DECODE_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
tx1559_sink :: proc(sink0: u64, stx: tx.Signed_Tx) -> u64 {
	s := sink0
	if v, ok := stx.tx.(tx.Eip1559_Tx); ok {
		s += v.chain_id + v.nonce + u64(v.gas_limit)
		s = word_sink(s, v.value)
		s = word_sink(s, stx.signature.r)
		s = word_sink(s, stx.signature.s)
		if to, has := v.to.?; has {
			s = address_sink(s, to)
		}
		s = bytes_sink(s, v.input)
	}
	return s
}

@(private)
tx1559_hash :: proc(h0: u64, stx: tx.Signed_Tx) -> u64 {
	h := h0
	v, ok := stx.tx.(tx.Eip1559_Tx)
	assert(ok, "bench_evm: decoded tx is not EIP-1559")
	h = fnv1a_u64_ext(h, v.chain_id)
	h = fnv1a_u64_ext(h, v.nonce)
	h = fnv1a_u256_ext(h, v.max_priority_fee_per_gas)
	h = fnv1a_u256_ext(h, v.max_fee_per_gas)
	h = fnv1a_u64_ext(h, v.gas_limit)
	if to, has := v.to.?; has {
		h = fnv1a_bytes(h, to[:])
	}
	h = fnv1a_u256_ext(h, v.value)
	h = fnv1a_bytes(h, v.input)
	h = fnv1a_u64_ext(h, u64(stx.signature.y_parity))
	h = fnv1a_u256_ext(h, stx.signature.r)
	return fnv1a_u256_ext(h, stx.signature.s)
}

@(private)
bench_tx_decode_eip1559 :: proc() -> Timing_Result {
	decoded, derr := tx.signed_tx_decode(TX1559_RAW, context.allocator)
	assert(derr == .None, "bench_evm: eip1559 decode failed")
	checksum := tx1559_hash(FNV_OFFSET, decoded)
	tx.signed_tx_destroy(&decoded, context.allocator)
	verify_checksum(.Tx_Decode_Eip1559_Signed, checksum)

	sink: u64
	for _ in 0 ..< EXT_WARMUP {
		d, e := tx.signed_tx_decode(TX1559_RAW, context.allocator)
		assert(e == .None)
		sink = tx1559_sink(sink, d)
		tx.signed_tx_destroy(&d, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for _ in 0 ..< TX_DECODE_ITERS {
		d, e := tx.signed_tx_decode(TX1559_RAW, context.allocator)
		assert(e == .None)
		sink = tx1559_sink(sink, d)
		tx.signed_tx_destroy(&d, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Tx_Decode_Eip1559_Signed, "Tx_Decode_Eip1559_Signed",
		TX_DECODE_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_tx_encode_7702 :: proc() -> Timing_Result {
	raw, err := tx.signed_tx_encode(TX7702_FIXTURE, context.allocator)
	assert(err == .None && len(raw) > 0 && raw[0] == 0x04, "bench_evm: 7702 encode failed")
	checksum := fnv1a_bytes(FNV_OFFSET, raw)
	delete(raw, context.allocator)
	verify_checksum(.Tx_Encode_Eip7702_Signed, checksum)

	sink: u64
	stx := TX7702_FIXTURE
	for i in 0 ..< EXT_WARMUP {
		stx.signature.y_parity = u8(i & 1)
		out, e := tx.signed_tx_encode(stx, context.allocator)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< TX7702_ITERS {
		stx.signature.y_parity = u8(i & 1)
		out, e := tx.signed_tx_encode(stx, context.allocator)
		assert(e == .None && len(out) > 0)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Tx_Encode_Eip7702_Signed, "Tx_Encode_Eip7702_Signed",
		TX7702_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
userop_sink :: proc(sink: u64, packed: client.User_Operation_Packed, h: types.Hash) -> u64 {
	s := hash_sink(sink, packed.account_gas_limits)
	s = hash_sink(s, packed.gas_fees)
	return hash_sink(s, h)
}

@(private)
bench_userop_pack_hash :: proc() -> Timing_Result {
	op := USEROP_V08
	packed, perr := client.user_operation_pack_fields(&op)
	assert(perr == .None, "bench_evm: userop pack failed")
	h, herr := client.user_operation_hash(&op)
	assert(herr == .None, "bench_evm: userop hash failed")
	checksum := fnv1a_bytes(FNV_OFFSET, packed.account_gas_limits[:])
	checksum = fnv1a_bytes(checksum, packed.gas_fees[:])
	checksum = fnv1a_bytes(checksum, h[:])
	verify_checksum(.UserOp_Pack_Hash_V08, checksum)

	sink: u64
	for i in 0 ..< EXT_WARMUP {
		op.verification_gas_limit = types.u256_from_u64(100_000 + u64(i & 7))
		p, pe := client.user_operation_pack_fields(&op)
		assert(pe == .None)
		hh, he := client.user_operation_hash(&op)
		assert(he == .None)
		sink = userop_sink(sink, p, hh)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< USEROP_ITERS {
		op.verification_gas_limit = types.u256_from_u64(100_000 + u64(i & 7))
		p, pe := client.user_operation_pack_fields(&op)
		assert(pe == .None)
		hh, he := client.user_operation_hash(&op)
		assert(he == .None)
		sink = userop_sink(sink, p, hh)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.UserOp_Pack_Hash_V08, "UserOp_Pack_Hash_V08",
		USEROP_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_bundler_request_buf :: proc() -> Timing_Result {
	buf: [1024]u8
	op := USEROP_V08
	out, berr := client.bundler_request_send_params_buf(
		&op, BUNDLER_SIGNATURE[:], buf[:],
	)
	assert(berr == nil && len(out) > 4 && out[0] == '[' && out[1] == '{', "bench_evm: bundler encode failed")
	checksum := fnv1a_bytes(FNV_OFFSET, out)
	verify_checksum(.Bundler_Request_Encode_Buf, checksum)

	sink: u64
	for i in 0 ..< EXT_WARMUP {
		op.nonce = types.u256_from_u64(42 + u64(i & 63))
		o, e := client.bundler_request_send_params_buf(
			&op, BUNDLER_SIGNATURE[:], buf[:],
		)
		assert(e == nil && o != nil)
		sink = bytes_sink(sink, o)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< BUNDLER_ITERS {
		op.nonce = types.u256_from_u64(42 + u64(i & 63))
		o, e := client.bundler_request_send_params_buf(
			&op, BUNDLER_SIGNATURE[:], buf[:],
		)
		assert(e == nil && o != nil)
		sink = bytes_sink(sink, o)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Bundler_Request_Encode_Buf, "Bundler_Request_Encode_Buf",
		BUNDLER_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
mc_views_sink :: proc(sink0: u64, views: []client.Multicall3_Result_View) -> u64 {
	s := sink0
	for v, i in views {
		s += (1 if v.success else 0) + u64(len(v.return_data)) + u64(i)
		if len(v.return_data) > 0 {
			s += u64(v.return_data[0]) | (u64(v.return_data[len(v.return_data) - 1]) << 8)
		}
	}
	return s
}

@(private)
mc_views_hash :: proc(h0: u64, views: []client.Multicall3_Result_View) -> u64 {
	h := h0
	for v in views {
		flag_buf := [1]u8{1 if v.success else 0}
		h = fnv1a_bytes(h, flag_buf[:])
		h = fnv1a_bytes(h, v.return_data)
	}
	return h
}

@(private)
bench_multicall3_16 :: proc() -> Timing_Result {
	out, eerr := client.multicall3_aggregate3_calldata_buf(MC_CALLS[:], MC_ENCODE_BUF[:])
	assert(eerr == nil && len(out) > 0, "bench_evm: multicall encode failed")
	views, verr := client.multicall3_decode_aggregate3_view(
		MC_RESULT_WIRE, 16, MC_DECODE_VIEWS[:],
	)
	assert(verr == nil && len(views) == 16, "bench_evm: multicall decode failed")
	checksum := fnv1a_bytes(FNV_OFFSET, out)
	checksum = mc_views_hash(checksum, views)
	verify_checksum(.Multicall3_16_Encode_Decode, checksum)

	sink: u64
	for i in 0 ..< EXT_WARMUP {
		MC_CALL_DATA[0] = u8(i)
		o, ee := client.multicall3_aggregate3_calldata_buf(MC_CALLS[:], MC_ENCODE_BUF[:])
		assert(ee == nil && len(o) > 0)
		vs, ve := client.multicall3_decode_aggregate3_view(
			MC_RESULT_WIRE, 16, MC_DECODE_VIEWS[:],
		)
		assert(ve == nil && len(vs) == 16)
		sink = bytes_sink(sink, o)
		sink = mc_views_sink(sink, vs)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< MC_ITERS {
		MC_CALL_DATA[0] = u8(i)
		o, ee := client.multicall3_aggregate3_calldata_buf(MC_CALLS[:], MC_ENCODE_BUF[:])
		assert(ee == nil && len(o) > 0)
		vs, ve := client.multicall3_decode_aggregate3_view(
			MC_RESULT_WIRE, 16, MC_DECODE_VIEWS[:],
		)
		assert(ve == nil && len(vs) == 16)
		sink = bytes_sink(sink, o)
		sink = mc_views_sink(sink, vs)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Multicall3_16_Encode_Decode, "Multicall3_16_Encode_Decode",
		MC_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_eip5792_send_calls :: proc() -> Timing_Result {
	out, err := eip5792.wallet_send_calls_params_json(EIP5792_PARAMS, context.allocator)
	assert(err == .None && len(out) > 0, "bench_evm: eip5792 encode failed")
	checksum := fnv1a_bytes(FNV_OFFSET, transmute([]u8)out)
	delete(out, context.allocator)
	verify_checksum(.Eip5792_Send_Calls_Encode, checksum)

	sink: u64
	params := EIP5792_PARAMS
	for i in 0 ..< EXT_WARMUP {
		params.chain_id = 0x1000 + u64(i & 0xfff)
		o, e := eip5792.wallet_send_calls_params_json(params, context.allocator)
		assert(e == .None && len(o) > 0)
		sink = bytes_sink(sink, transmute([]u8)o)
		delete(o, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< EIP5792_ITERS {
		params.chain_id = 0x1000 + u64(i & 0xfff)
		o, e := eip5792.wallet_send_calls_params_json(params, context.allocator)
		assert(e == .None && len(o) > 0)
		sink = bytes_sink(sink, transmute([]u8)o)
		delete(o, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Eip5792_Send_Calls_Encode, "Eip5792_Send_Calls_Encode",
		EIP5792_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
wa_reg_options :: proc() -> webauthn.Registration_Options {
	return webauthn.Registration_Options{
		rp_id_hash         = WA_RP_HASH,
		origin             = WA_ORIGIN,
		challenge          = WA_CHALLENGE[:],
		user_verification  = .Required,
		allow_cross_origin = false,
	}
}

@(private)
wa_reg_response :: proc() -> webauthn.Registration_Response {
	return webauthn.Registration_Response{
		client_data_json   = transmute([]u8)string(WA_REG_JSON),
		authenticator_data = WA_REG_AUTH_DATA[:WA_REG_AUTH_LEN],
	}
}

@(private)
wa_assertion_options :: proc() -> webauthn.Assertion_Options {
	return webauthn.Assertion_Options{
		public_key          = &WA_ASSERT_PUB,
		rp_id_hash          = WA_RP_HASH,
		origin              = WA_ORIGIN,
		challenge           = WA_CHALLENGE[:],
		credential_id       = transmute([]u8)string(WA_CRED_ID),
		previous_sign_count = 0,
		counter_policy      = .Reject_Rollback,
		user_verification   = .Required,
	}
}

@(private)
wa_assertion_response :: proc() -> webauthn.Assertion_Response {
	return webauthn.Assertion_Response{
		credential_id      = transmute([]u8)string(WA_CRED_ID),
		authenticator_data = WA_AD1[:],
		client_data_json   = transmute([]u8)string(WA_C1),
		signature          = WA_SIG1[:WA_SIG1_LEN],
	}
}

@(private)
wa_result_bits :: proc(
	flags: u8,
	sign_count: u32,
	up, uv, be, bs: bool,
) -> (out: [8]u8) {
	out[0] = flags
	out[1] = u8(sign_count >> 24)
	out[2] = u8(sign_count >> 16)
	out[3] = u8(sign_count >> 8)
	out[4] = u8(sign_count)
	out[5] = 1 if up else 0
	out[6] = 1 if uv else 0
	out[7] = (1 if be else 0) | (2 if bs else 0)
	return
}

@(private)
bench_webauthn_reg_verify :: proc() -> Timing_Result {
	reg_opts := wa_reg_options()
	reg_resp := wa_reg_response()
	reg, rerr := webauthn.verify_registration_none(reg_opts, reg_resp)
	assert(rerr == .None, "bench_evm: webauthn registration failed")
	a_opts := wa_assertion_options()
	a_resp := wa_assertion_response()
	asrt, aerr := webauthn.verify_assertion(a_opts, a_resp)
	assert(aerr == .None, "bench_evm: webauthn assertion failed")

	checksum := fnv1a_bytes(FNV_OFFSET, reg.credential_id)
	checksum = fnv1a_bytes(checksum, reg.public_key[:])
	checksum = fnv1a_bytes(checksum, reg.aaguid[:])
	reg_bits := wa_result_bits(
		reg.flags, reg.sign_count, reg.user_present, reg.user_verified,
		reg.backup_eligible, reg.backup_state,
	)
	checksum = fnv1a_bytes(checksum, reg_bits[:])
	a_bits := wa_result_bits(
		asrt.flags, asrt.sign_count, asrt.user_present, asrt.user_verified,
		asrt.backup_eligible, asrt.backup_state,
	)
	checksum = fnv1a_bytes(checksum, a_bits[:])
	verify_checksum(.WebAuthn_Reg_And_Verify_ES256, checksum)

	sink: u64
	for _ in 0 ..< EXT_WARMUP {
		r, re := webauthn.verify_registration_none(reg_opts, reg_resp)
		assert(re == .None)
		a, ae := webauthn.verify_assertion(a_opts, a_resp)
		assert(ae == .None)
		sink += u64(r.flags) + u64(r.sign_count) + u64(r.public_key[0])
		sink += u64(a.flags) + u64(a.sign_count)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for _ in 0 ..< WEBAUTHN_ITERS {
		r, re := webauthn.verify_registration_none(reg_opts, reg_resp)
		assert(re == .None)
		a, ae := webauthn.verify_assertion(a_opts, a_resp)
		assert(ae == .None)
		sink += u64(r.flags) + u64(r.sign_count) + u64(r.public_key[0])
		sink += u64(a.flags) + u64(a.sign_count)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.WebAuthn_Reg_And_Verify_ES256, "WebAuthn_Reg_And_Verify_ES256",
		WEBAUTHN_ITERS, checksum, sink, wall_s, cpu_s,
	)
}
