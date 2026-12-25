// ABI parser, JSON ABI, tuple-array encode/decode, i256 decimal and RLP
// list workload timing and fixtures for tools/bench_evm (T24 rows).
package bench_evm

import "core:time"
import abi "onaz:chain/evm/abi"
import rlp "onaz:encoding/rlp"
import types "onaz:chain/evm/types"

PARSE_ITERS :: 20_000
JSON_ABI_ITERS :: 1_000
TUPLE_ARRAY_ITERS :: 200
I256_ITERS :: 50_000
RLP_ITERS :: 50_000
TUPLE_ARRAY_N :: 1_000
TUPLE_ARRAY_ALLOC_ITERS :: 100
TUPLE_ARRAY_DECODE_ALLOC_ITERS :: 20
JSON_ABI_ALLOC_ITERS :: 100

PARSE_TYPE_SIGS := [3]string{
	"address",
	"(address,uint256,bytes)[]",
	"((address,(uint256,(bytes32,(bool,string)[])[]),uint8)[],(address,uint256))[2][]",
}

ERC20_ABI_JSON :: `[
{"type":"constructor","inputs":[{"name":"name_","type":"string"},{"name":"symbol_","type":"string"}],"stateMutability":"nonpayable"},
{"type":"function","name":"name","inputs":[],"outputs":[{"name":"","type":"string"}],"stateMutability":"view"},
{"type":"function","name":"symbol","inputs":[],"outputs":[{"name":"","type":"string"}],"stateMutability":"view"},
{"type":"function","name":"decimals","inputs":[],"outputs":[{"name":"","type":"uint8"}],"stateMutability":"view"},
{"type":"function","name":"totalSupply","inputs":[],"outputs":[{"name":"","type":"uint256"}],"stateMutability":"view"},
{"type":"function","name":"balanceOf","inputs":[{"name":"account","type":"address"}],"outputs":[{"name":"","type":"uint256"}],"stateMutability":"view"},
{"type":"function","name":"transfer","inputs":[{"name":"to","type":"address"},{"name":"amount","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
{"type":"function","name":"allowance","inputs":[{"name":"owner","type":"address"},{"name":"spender","type":"address"}],"outputs":[{"name":"","type":"uint256"}],"stateMutability":"view"},
{"type":"function","name":"approve","inputs":[{"name":"spender","type":"address"},{"name":"amount","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
{"type":"function","name":"transferFrom","inputs":[{"name":"from","type":"address"},{"name":"to","type":"address"},{"name":"amount","type":"uint256"}],"outputs":[{"name":"","type":"bool"}],"stateMutability":"nonpayable"},
{"type":"event","name":"Transfer","inputs":[{"name":"from","type":"address","indexed":true},{"name":"to","type":"address","indexed":true},{"name":"value","type":"uint256","indexed":false}],"anonymous":false},
{"type":"event","name":"Approval","inputs":[{"name":"owner","type":"address","indexed":true},{"name":"spender","type":"address","indexed":true},{"name":"value","type":"uint256","indexed":false}],"anonymous":false}
]`

I256_DEC_INPUTS := [8]string{
	"0",
	"1",
	"-1",
	"1234567890123456789012345678901234567890",
	"-57896044618658097711785492504343953926634992332820282019728792003956564819968",
	"+42",
	"9999999999999999999999999999999999999999999",
	"-123456789123456789123456789",
}

TUPLE_ARRAY_TYPE: abi.Abi_Type
TUPLE_ARRAY_PARAM_TYPES: [1]abi.Abi_Type
TUPLE_ARRAY_VALUES: [1]abi.Abi_Value
TUPLE_ARRAY_ITEMS: []abi.Abi_Value
TUPLE_ARRAY_OUTER_FIELDS: [][3]abi.Abi_Value
TUPLE_ARRAY_INNER_FIELDS: [][2]abi.Abi_Value
TUPLE_ARRAY_ENCODED: []u8

RLP_ITEM_A: [32]u8
RLP_ITEM_B: [64]u8
RLP_ITEM_C: [3]u8
RLP_ITEMS: [4][]u8

@(private)
init_abi_fixtures :: proc() {
	parsed, perr := abi.parse_type("(address,uint256,(uint64,bool))[]", context.allocator)
	assert(perr == .None, "bench_evm: tuple array type failed")
	TUPLE_ARRAY_TYPE = parsed
	TUPLE_ARRAY_PARAM_TYPES[0] = parsed
	TUPLE_ARRAY_ITEMS = make([]abi.Abi_Value, TUPLE_ARRAY_N, context.allocator)
	TUPLE_ARRAY_OUTER_FIELDS = make([][3]abi.Abi_Value, TUPLE_ARRAY_N, context.allocator)
	TUPLE_ARRAY_INNER_FIELDS = make([][2]abi.Abi_Value, TUPLE_ARRAY_N, context.allocator)
	for i in 0 ..< TUPLE_ARRAY_N {
		addr: types.Address
		addr[0] = u8(i * 3 + 1)
		addr[19] = u8(i)
		TUPLE_ARRAY_INNER_FIELDS[i][0] = abi.Val_Uint{value = types.u256_from_u64(u64(i + 7))}
		TUPLE_ARRAY_INNER_FIELDS[i][1] = abi.Val_Bool{value = (i & 1) == 0}
		TUPLE_ARRAY_OUTER_FIELDS[i][0] = abi.Val_Address{value = addr}
		TUPLE_ARRAY_OUTER_FIELDS[i][1] = abi.Val_Uint{value = types.u256_from_u64(u64(1_000_000 + i))}
		TUPLE_ARRAY_OUTER_FIELDS[i][2] = abi.Val_Tuple{fields = TUPLE_ARRAY_INNER_FIELDS[i][:]}
		TUPLE_ARRAY_ITEMS[i] = abi.Val_Tuple{fields = TUPLE_ARRAY_OUTER_FIELDS[i][:]}
	}
	TUPLE_ARRAY_VALUES[0] = abi.Val_Array{items = TUPLE_ARRAY_ITEMS}
	encoded, eerr := abi.encode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_VALUES[:], context.allocator)
	assert(eerr == .None, "bench_evm: tuple array fixture encode failed")
	TUPLE_ARRAY_ENCODED = encoded
	RLP_ITEM_A[0] = 1
	RLP_ITEM_A[1] = 2
	RLP_ITEM_A[2] = 3
	RLP_ITEM_B[0] = 4
	RLP_ITEM_B[1] = 5
	RLP_ITEM_C = [3]u8{0xab, 0xcd, 0xef}
	RLP_ITEMS = [4][]u8{RLP_ITEM_A[:], RLP_ITEM_B[:13], RLP_ITEM_C[:], {}}
}

@(private)
abi_type_sink :: proc(t: abi.Abi_Type) -> u64 {
	sink := u64(abi.type_head_words(t))
	if abi.type_is_dynamic(t) {
		sink += 1
	}
	return sink
}

@(private)
checksum_parse_type :: proc(sig: string) -> u64 {
	t, err := abi.parse_type(sig, context.allocator)
	assert(err == .None, "bench_evm: parse fixture failed")
	canon, cerr := abi.type_canonical(t, context.allocator)
	assert(cerr == .None, "bench_evm: canonical failed")
	checksum := fnv1a_bytes(FNV_OFFSET, transmute([]u8)canon)
	abi.type_destroy(&t, context.allocator)
	delete(canon, context.allocator)
	return checksum
}

@(private)
bench_parse_type :: proc(id: Workload_Id, label: string, sig_idx: int) -> Timing_Result {
	sig := PARSE_TYPE_SIGS[sig_idx]
	checksum := checksum_parse_type(sig)
	verify_checksum(id, checksum)
	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		t, err := abi.parse_type(sig, context.allocator)
		assert(err == .None)
		sink += abi_type_sink(t) + u64(i & 1)
		abi.type_destroy(&t, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< PARSE_ITERS {
		t, err := abi.parse_type(sig, context.allocator)
		assert(err == .None)
		sink += abi_type_sink(t) + u64(i & 1)
		abi.type_destroy(&t, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(id, label, PARSE_ITERS, checksum, sink, wall_s, cpu_s)
}

@(private)
bench_parse_type_address :: proc() -> Timing_Result { return bench_parse_type(.Parse_Type_Address, "Parse_Type_Address", 0) }
@(private)
bench_parse_type_tuple_array :: proc() -> Timing_Result { return bench_parse_type(.Parse_Type_Tuple_Array, "Parse_Type_Tuple_Array", 1) }
@(private)
bench_parse_type_deep :: proc() -> Timing_Result { return bench_parse_type(.Parse_Type_Deep, "Parse_Type_Deep", 2) }

@(private)
checksum_json_abi :: proc() -> u64 {
	json_str := ERC20_ABI_JSON
	c, err := abi.parse_json_abi(transmute([]u8)json_str, context.allocator)
	assert(err == .None, "bench_evm: ERC20 ABI failed")
	checksum := fnv1a_bytes(FNV_OFFSET, transmute([]u8)json_str[:64])
	for fn in c.functions {
		sig, serr := abi.function_canonical_sig(fn, context.allocator)
		assert(serr == .None)
		checksum = fnv1a_bytes(checksum, transmute([]u8)sig)
		delete(sig, context.allocator)
	}
	for ev in c.events {
		sig, serr := abi.event_canonical_sig(ev, context.allocator)
		assert(serr == .None)
		checksum = fnv1a_bytes(checksum, transmute([]u8)sig)
		delete(sig, context.allocator)
	}
	abi.contract_abi_destroy(&c, context.allocator)
	return checksum
}

@(private)
bench_parse_json_abi_erc20 :: proc() -> Timing_Result {
	checksum := checksum_json_abi()
	verify_checksum(.Parse_Json_Abi_Erc20, checksum)
	json_str := ERC20_ABI_JSON
	json_bytes := transmute([]u8)json_str
	sink: u64
	for _ in 0 ..< WARMUP_ENCODE {
		c, err := abi.parse_json_abi(json_bytes, context.allocator)
		assert(err == .None)
		sink += u64(len(c.functions) + len(c.events))
		abi.contract_abi_destroy(&c, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for _ in 0 ..< JSON_ABI_ITERS {
		c, err := abi.parse_json_abi(json_bytes, context.allocator)
		assert(err == .None)
		sink += u64(len(c.functions) + len(c.events))
		abi.contract_abi_destroy(&c, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Parse_Json_Abi_Erc20, "Parse_Json_Abi_Erc20",
		JSON_ABI_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
bench_encode_tuple_array :: proc() -> Timing_Result {
	checksum := fnv1a_bytes(FNV_OFFSET, TUPLE_ARRAY_ENCODED)
	verify_checksum(.Abi_Encode_Tuple_Array, checksum)
	sink: u64
	for _ in 0 ..< WARMUP_ENCODE {
		out, err := abi.encode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_VALUES[:], context.allocator)
		assert(err == .None)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for _ in 0 ..< TUPLE_ARRAY_ITERS {
		out, err := abi.encode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_VALUES[:], context.allocator)
		assert(err == .None)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Abi_Encode_Tuple_Array, "Abi_Encode_Tuple_Array",
		TUPLE_ARRAY_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
tuple_array_checksum :: proc(vals: []abi.Abi_Value) -> u64 {
	checksum := FNV_OFFSET
	arr, ok := vals[0].(abi.Val_Array)
	assert(ok && len(arr.items) == TUPLE_ARRAY_N, "bench_evm: decoded tuple array shape")
	for item in arr.items {
		tup, tok := item.(abi.Val_Tuple)
		assert(tok && len(tup.fields) == 3, "bench_evm: decoded tuple shape")
		addr, aok := tup.fields[0].(abi.Val_Address)
		amt, mok := tup.fields[1].(abi.Val_Uint)
		inner, iok := tup.fields[2].(abi.Val_Tuple)
		assert(aok && mok && iok && len(inner.fields) == 2)
		n, nok := inner.fields[0].(abi.Val_Uint)
		flag, fok := inner.fields[1].(abi.Val_Bool)
		assert(nok && fok)
		checksum = fnv1a_bytes(checksum, addr.value[:])
		checksum = fnv1a_u256_ext(checksum, amt.value)
		checksum = fnv1a_u256_ext(checksum, n.value)
		one := [1]u8{1 if flag.value else 0}
		checksum = fnv1a_bytes(checksum, one[:])
	}
	return checksum
}

@(private)
bench_decode_tuple_array :: proc() -> Timing_Result {
	vals, err := abi.decode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_ENCODED, context.allocator)
	assert(err == .None, "bench_evm: tuple array decode fixture failed")
	checksum := tuple_array_checksum(vals)
	abi.values_destroy(vals, context.allocator)
	verify_checksum(.Abi_Decode_Tuple_Array, checksum)
	sink: u64
	for _ in 0 ..< WARMUP_ENCODE {
		v, derr := abi.decode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_ENCODED, context.allocator)
		assert(derr == .None)
		sink += u64(len(v)) + tuple_array_sink(v)
		abi.values_destroy(v, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for _ in 0 ..< TUPLE_ARRAY_ITERS {
		v, derr := abi.decode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_ENCODED, context.allocator)
		assert(derr == .None)
		sink += u64(len(v)) + tuple_array_sink(v)
		abi.values_destroy(v, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Abi_Decode_Tuple_Array, "Abi_Decode_Tuple_Array",
		TUPLE_ARRAY_ITERS, checksum, sink, wall_s, cpu_s,
	)
}

@(private)
tuple_array_sink :: proc(vals: []abi.Abi_Value) -> u64 {
	arr, ok := vals[0].(abi.Val_Array)
	assert(ok)
	s := u64(len(arr.items))
	if len(arr.items) > 0 {
		tup, _ := arr.items[0].(abi.Val_Tuple)
		addr, _ := tup.fields[0].(abi.Val_Address)
		s += u64(addr.value[0]) + u64(addr.value[19])
	}
	return s
}

@(private)
bench_i256_from_dec :: proc() -> Timing_Result {
	checksum := FNV_OFFSET
	for input in I256_DEC_INPUTS {
		v, err := types.i256_from_dec(input)
		assert(err == .None)
		be := types.i256_to_be_bytes(v)
		checksum = fnv1a_bytes(checksum, be[:])
	}
	verify_checksum(.I256_From_Dec, checksum)
	sink: u64
	for i in 0 ..< WARMUP_SMALL {
		v, err := types.i256_from_dec(I256_DEC_INPUTS[i & 7])
		assert(err == .None)
		sink += v.limbs[0] ~ v.limbs[3]
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< I256_ITERS {
		v, err := types.i256_from_dec(I256_DEC_INPUTS[i & 7])
		assert(err == .None)
		sink += v.limbs[0] ~ v.limbs[3]
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(.I256_From_Dec, "I256_From_Dec", I256_ITERS, checksum, sink, wall_s, cpu_s)
}

@(private)
bench_rlp_list_items :: proc() -> Timing_Result {
	first, err := rlp.encode_list_items_alloc(RLP_ITEMS[:], context.allocator)
	assert(err == .None, "bench_evm: rlp list encode failed")
	checksum := fnv1a_bytes(FNV_OFFSET, first)
	delete(first, context.allocator)
	verify_checksum(.Rlp_Encode_List_Items, checksum)
	sink: u64
	for i in 0 ..< WARMUP_ENCODE {
		RLP_ITEM_A[0] = u8(i)
		out, e := rlp.encode_list_items_alloc(RLP_ITEMS[:], context.allocator)
		assert(e == .None)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall0 := time.tick_now()
	cpu0 := self_cpu_seconds()
	for i in 0 ..< RLP_ITERS {
		RLP_ITEM_A[0] = u8(i)
		out, e := rlp.encode_list_items_alloc(RLP_ITEMS[:], context.allocator)
		assert(e == .None)
		sink = bytes_sink(sink, out)
		delete(out, context.allocator)
	}
	wall_s := time.duration_seconds(time.tick_since(wall0))
	cpu_s := self_cpu_seconds() - cpu0
	return finish_timing(
		.Rlp_Encode_List_Items, "Rlp_Encode_List_Items",
		RLP_ITERS, checksum, sink, wall_s, cpu_s,
	)
}
