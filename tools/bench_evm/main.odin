// Reproducible release benchmark for onaz EVM hot paths. Builds on native
// targets and js_wasm32 (see tools/bench_evm/README.md). Timing and allocation
// measurement run in separate passes: timing uses the public allocator path,
// allocation counts use core:mem Tracking_Allocator. Checksums verify that
// every workload produced identical output on both targets.
package bench_evm

import "core:fmt"
import types "onaz:chain/evm/types"
import abi "onaz:chain/evm/abi"
import tx "onaz:chain/evm/tx"

TRANSFER_SIGNATURE :: "transfer(address,uint256)"
FNV_OFFSET :: u64(14695981039346656037)
FNV_PRIME :: u64(1099511628211)

EIP55_VECTORS := [8]string{
	"0x5aAeb6053F3E94C9b9A09f33669435E7Ef1BeAed",
	"0xfB6916095ca1df60bB79Ce92cE3Ea74c37c5d359",
	"0xdbF03B407c01E7cD3CBea99509d93f8DDDC8C6FB",
	"0xD1220A0cf47c7B9Be7A2E6BA89F429762e7b9aDb",
	"0x52908400098527886E0F7030069857D2E4169EE7",
	"0x8617E340B3D01FA5F11F306F4090FD50E238070D",
	"0xde0B295669a9FD93d5F28D9Ec85E40f4cb697BAe",
	"0x27b1fdb04752bbc536007a920d24acb045561c26",
}

QUANTITY_INPUTS := [8]string{
	"0x0",
	"0x1",
	"0xff",
	"0x1a2b",
	"0x5208",
	"0xde0b6b3a7640000",
	"0x152d02c7e14af6800000",
	"0xffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff",
}

Workload_Id :: enum int {
	Address_Parse_Lower,
	Address_Parse_Checksum,
	U256_Quantity_Parse,
	U256_Quantity_Format,
	Keccak256_68B,
	Abi_Encode_Transfer,
	Tx_Encode_Eip1559_Signed,
	Abi_Decode_Transfer,
	Tx_Decode_Eip1559_Signed,
	Tx_Encode_Eip7702_Signed,
	UserOp_Pack_Hash_V08,
	Bundler_Request_Encode_Buf,
	Multicall3_16_Encode_Decode,
	Eip5792_Send_Calls_Encode,
	WebAuthn_Reg_And_Verify_ES256,
	Parse_Type_Address,
	Parse_Type_Tuple_Array,
	Parse_Type_Deep,
	Parse_Json_Abi_Erc20,
	Abi_Encode_Tuple_Array,
	Abi_Decode_Tuple_Array,
	I256_From_Dec,
	Rlp_Encode_List_Items,
	Hex_Encode_32,
	Hex_Encode_256,
	Hex_Encode_4096,
	Hex_Encode_65536,
	Hex_Decode_32,
	Hex_Decode_256,
	Hex_Decode_4096,
	Hex_Decode_65536,
	U256_Decimal_Parse,
	U256_Decimal_Format,
	Parse_Units,
	Format_Units,
}

Num_Workloads :: 35

// Expected FNV-1a/64 checksums of the deterministic output fixtures. Both
// native and js_wasm32 builds assert against the same table.
EXPECTED_CHECKSUMS := [Num_Workloads]u64{
	0x50c135b2830b0845,
	0x50c135b2830b0845,
	0x5236b4e3aaa0f37b,
	0xbc3231cb4496bc10,
	0xe911791d1dc01b49,
	0xf3f66f14de280e40,
	0xe66d3e9ebec3ce72,
	0x6c01dfaf11b7e8fb, // Abi_Decode_Transfer
	0xa06aaf7386145877, // Tx_Decode_Eip1559_Signed
	0x22ef23bb95d6f952, // Tx_Encode_Eip7702_Signed
	0x39dbf143d5fe374c, // UserOp_Pack_Hash_V08
	0x3a1aa7b38585efc2, // Bundler_Request_Encode_Buf
	0xa009d3f63b9fa0a7, // Multicall3_16_Encode_Decode
	0x7ed6f693ff0d468f, // Eip5792_Send_Calls_Encode
	0x521cff26b42d896a, // WebAuthn_Reg_And_Verify_ES256
	0x1737f69e334c12b3, // Parse_Type_Address
	0x8d624a6fed58fede, // Parse_Type_Tuple_Array
	0x110ea3e43d3982ae, // Parse_Type_Deep
	0x44f4e6388d1e58ce, // Parse_Json_Abi_Erc20
	0x23cb929a2b0bb639, // Abi_Encode_Tuple_Array
	0x5aa88f96314c4fca, // Abi_Decode_Tuple_Array
	0xb12719edd8e9b5bf, // I256_From_Dec
	0x0ee12ba5f1947021, // Rlp_Encode_List_Items
	0x689354eccef8d27e, // Hex_Encode_32
	0x6c3f91b66d268919, // Hex_Encode_256
	0xab1c745ea4e299e5, // Hex_Encode_4096
	0xc840c1342533af25, // Hex_Encode_65536
	0x98005e0e1048b9c5, // Hex_Decode_32
	0xcdea226717516125, // Hex_Decode_256
	0x228d5a18db560325, // Hex_Decode_4096
	0xa2cde04e37602325, // Hex_Decode_65536
	0x692f2929355c498b, // U256_Decimal_Parse
	0x88f0b416e38e5024, // U256_Decimal_Format
	0xa95f07ee3fece825, // Parse_Units
	0xc9f218194d174a9e, // Format_Units
}

Timing_Result :: struct {
	id:         Workload_Id,
	label:      string,
	iters:      int,
	wall_ns_op: f64,
	cpu_ns_op:  f64,
	has_cpu:    bool,
	checksum:   u64,
	sink:       u64,
}

Alloc_Result :: struct {
	id:          Workload_Id,
	label:       string,
	iters:       int,
	allocs:      i64,
	bytes:       i64,
	peak_bytes:  i64,
	remaining:   i64,
	leaked:      int,
	bad_frees:   int,
	sink:        u64,
}

LOWER_STORAGE: [8][42]u8
LOWER_POOL: [8]string
ADDRESS_POOL: [8]types.Address
QUANTITY_VALUES: [8]types.U256
KECCAK_FIXTURE: [68]u8
TRANSFER_CALLDATA: [68]u8
TX_FIXTURE: tx.Signed_Tx

@(private)
fnv1a_bytes :: proc(hash: u64, data: []u8) -> u64 {
	h := hash
	for b in data {
		h ~= u64(b)
		h *= FNV_PRIME
	}
	return h
}

@(private)
verify_checksum :: proc(id: Workload_Id, got: u64) {
	want := EXPECTED_CHECKSUMS[int(id)]
	assert(got == want, "bench_evm: fixture checksum mismatch")
}

@(private)
init_fixtures :: proc() {
	for v, idx in EIP55_VECTORS {
		for j in 0 ..< len(v) {
			c := v[j]
			if c >= 'A' && c <= 'F' {
				c += 'a' - 'A'
			}
			LOWER_STORAGE[idx][j] = c
		}
		LOWER_POOL[idx] = string(LOWER_STORAGE[idx][:len(v)])
		addr, err := types.address_from_hex(v)
		assert(err == .None, "bench_evm: invalid EIP-55 fixture")
		ADDRESS_POOL[idx] = addr
	}
	for input, idx in QUANTITY_INPUTS {
		value, err := types.u256_from_quantity_hex(input)
		assert(err == .None, "bench_evm: invalid quantity fixture")
		QUANTITY_VALUES[idx] = value
	}
	for i in 0 ..< len(KECCAK_FIXTURE) {
		KECCAK_FIXTURE[i] = u8((i * 37 + 11) & 0xff)
	}

	param_types := [2]abi.Abi_Type{
		abi.Type_Address{},
		abi.Type_Uint{bits = 256},
	}
	values := [2]abi.Abi_Value{
		abi.Val_Address{value = ADDRESS_POOL[0]},
		abi.Val_Uint{value = types.u256_from_u64(1000)},
	}
	call, call_err := abi.encode_call(
		TRANSFER_SIGNATURE,
		param_types[:],
		values[:],
		context.allocator,
	)
	assert(call_err == .None && len(call) == 68, "bench_evm: transfer fixture failed")
	copy(TRANSFER_CALLDATA[:], call)
	delete(call, context.allocator)

	sig_r, rerr := types.u256_from_hex("0x1111111111111111111111111111111111111111111111111111111111111111")
	assert(rerr == .None, "bench_evm: invalid tx r fixture")
	sig_s, serr := types.u256_from_hex("0x2222222222222222222222222222222222222222222222222222222222222222")
	assert(serr == .None, "bench_evm: invalid tx s fixture")
	TX_FIXTURE = tx.Signed_Tx{
		tx = tx.Eip1559_Tx{
			chain_id                 = 1,
			nonce                    = 42,
			max_priority_fee_per_gas = types.u256_from_u64(1_500_000_000),
			max_fee_per_gas          = types.u256_from_u64(30_000_000_000),
			gas_limit                = 60_000,
			to                       = ADDRESS_POOL[1],
			value                    = types.u256_from_u64(777),
			input                    = TRANSFER_CALLDATA[:],
			access_list              = nil,
		},
		signature = types.Signature{
			r        = sig_r,
			s        = sig_s,
			y_parity = 1,
		},
	}
}

@(private)
print_timing :: proc(r: Timing_Result) {
	if r.has_cpu {
		fmt.printfln(
			"timing %-30s iters=%-9d wall_ns_op=%-10.3f cpu_ns_op=%-10.3f checksum=%016x sink=%016x",
			r.label, r.iters, r.wall_ns_op, r.cpu_ns_op, r.checksum, r.sink,
		)
	} else {
		fmt.printfln(
			"timing %-30s iters=%-9d wall_ns_op=%-10.3f cpu_ns_op=%-10s checksum=%016x sink=%016x",
			r.label, r.iters, r.wall_ns_op, "n/a", r.checksum, r.sink,
		)
	}
}

@(private)
print_alloc :: proc(r: Alloc_Result) {
	allocs_op := f64(r.allocs) / f64(r.iters)
	bytes_op := f64(r.bytes) / f64(r.iters)
	fmt.printfln(
		"alloc  %-30s iters=%-9d allocs=%d (%.3f/op) bytes=%d (%.2f/op) peak_bytes=%d remaining=%d leaked=%d bad_frees=%d sink=%016x",
		r.label, r.iters, r.allocs, allocs_op, r.bytes, bytes_op,
		r.peak_bytes, r.remaining, r.leaked, r.bad_frees, r.sink,
	)
}

@(private)
check_alloc_clean :: proc(r: Alloc_Result) {
	assert(r.remaining == 0, "bench_evm: tracked allocation leaked")
	assert(r.leaked == 0, "bench_evm: tracking map not empty")
	assert(r.bad_frees == 0, "bench_evm: bad free recorded")
}

main :: proc() {
	init_fixtures()
	init_extended_fixtures()
	init_abi_fixtures()
	init_t17_hex_fixtures()
	init_t17_dec_fixtures()

	when ODIN_OS == .JS {
		fmt.println("bench_evm target=js_wasm32 release=on")
	} else {
		fmt.println("bench_evm target=native release=on")
	}
	fmt.println("timing uses public allocator path; alloc line is a separate Tracking_Allocator pass")

	timings := make([]Timing_Result, Num_Workloads)
	allocs := make([]Alloc_Result, Num_Workloads)
	defer delete(timings)
	defer delete(allocs)

	timings[0] = bench_address_parse_lower()
	timings[1] = bench_address_parse_checksum()
	timings[2] = bench_u256_quantity_parse()
	timings[3] = bench_u256_quantity_format()
	timings[4] = bench_keccak()
	timings[5] = bench_abi_transfer()
	timings[6] = bench_tx_encode()
	timings[7] = bench_abi_decode_transfer()
	timings[8] = bench_tx_decode_eip1559()
	timings[9] = bench_tx_encode_7702()
	timings[10] = bench_userop_pack_hash()
	timings[11] = bench_bundler_request_buf()
	timings[12] = bench_multicall3_16()
	timings[13] = bench_eip5792_send_calls()
	timings[14] = bench_webauthn_reg_verify()
	timings[15] = bench_parse_type_address()
	timings[16] = bench_parse_type_tuple_array()
	timings[17] = bench_parse_type_deep()
	timings[18] = bench_parse_json_abi_erc20()
	timings[19] = bench_encode_tuple_array()
	timings[20] = bench_decode_tuple_array()
	timings[21] = bench_i256_from_dec()
	timings[22] = bench_rlp_list_items()
	timings[23] = bench_hex_encode_32()
	timings[24] = bench_hex_encode_256()
	timings[25] = bench_hex_encode_4096()
	timings[26] = bench_hex_encode_65536()
	timings[27] = bench_hex_decode_32()
	timings[28] = bench_hex_decode_256()
	timings[29] = bench_hex_decode_4096()
	timings[30] = bench_hex_decode_65536()
	timings[31] = bench_t17_decimal_parse()
	timings[32] = bench_t17_decimal_format()
	timings[33] = bench_t17_parse_units()
	timings[34] = bench_t17_format_units()

	for r in timings {
		print_timing(r)
	}

	allocs[0] = alloc_address_parse_lower()
	allocs[1] = alloc_address_parse_checksum()
	allocs[2] = alloc_u256_quantity_parse()
	allocs[3] = alloc_u256_quantity_format()
	allocs[4] = alloc_keccak()
	allocs[5] = alloc_abi_transfer()
	allocs[6] = alloc_tx_encode()
	allocs[7] = alloc_abi_decode_transfer()
	allocs[8] = alloc_tx_decode_eip1559()
	allocs[9] = alloc_tx_encode_7702()
	allocs[10] = alloc_userop_pack_hash()
	allocs[11] = alloc_bundler_request_buf()
	allocs[12] = alloc_multicall3_16()
	allocs[13] = alloc_eip5792_send_calls()
	allocs[14] = alloc_webauthn_reg_verify()
	allocs[15] = alloc_parse_type_address()
	allocs[16] = alloc_parse_type_tuple_array()
	allocs[17] = alloc_parse_type_deep()
	allocs[18] = alloc_parse_json_abi_erc20()
	allocs[19] = alloc_encode_tuple_array()
	allocs[20] = alloc_decode_tuple_array()
	allocs[21] = alloc_i256_from_dec()
	allocs[22] = alloc_rlp_list_items()
	allocs[23] = alloc_hex_encode_32()
	allocs[24] = alloc_hex_encode_256()
	allocs[25] = alloc_hex_encode_4096()
	allocs[26] = alloc_hex_encode_65536()
	allocs[27] = alloc_hex_decode_32()
	allocs[28] = alloc_hex_decode_256()
	allocs[29] = alloc_hex_decode_4096()
	allocs[30] = alloc_hex_decode_65536()
	allocs[31] = alloc_u256_decimal_parse()
	allocs[32] = alloc_u256_decimal_format()
	allocs[33] = alloc_parse_units()
	allocs[34] = alloc_format_units()

	for r in allocs {
		check_alloc_clean(r)
		print_alloc(r)
	}
}
