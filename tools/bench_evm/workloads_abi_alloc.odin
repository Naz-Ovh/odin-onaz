// Allocation pass for the T24 ABI parser, tuple-array and decimal/RLP rows.
package bench_evm

import abi "onaz:chain/evm/abi"
import rlp "onaz:encoding/rlp"
import types "onaz:chain/evm/types"

@(private)
alloc_parse_type_row :: proc(id: Workload_Id, label: string, sig: string, iters: int) -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< iters {
		t, err := abi.parse_type(sig, scope.ta)
		assert(err == .None)
		sink += abi_type_sink(t) + u64(i & 1)
		abi.type_destroy(&t, scope.ta)
	}
	return finish_alloc(id, label, &scope.track, iters, sink)
}

@(private)
alloc_parse_type_address :: proc() -> Alloc_Result {
	return alloc_parse_type_row(.Parse_Type_Address, "Parse_Type_Address", PARSE_TYPE_SIGS[0], ALLOC_ITERS)
}

@(private)
alloc_parse_type_tuple_array :: proc() -> Alloc_Result {
	return alloc_parse_type_row(.Parse_Type_Tuple_Array, "Parse_Type_Tuple_Array", PARSE_TYPE_SIGS[1], ALLOC_ITERS)
}

@(private)
alloc_parse_type_deep :: proc() -> Alloc_Result {
	return alloc_parse_type_row(.Parse_Type_Deep, "Parse_Type_Deep", PARSE_TYPE_SIGS[2], ALLOC_ITERS)
}

@(private)
alloc_parse_json_abi_erc20 :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	json_str := ERC20_ABI_JSON
	json_bytes := transmute([]u8)json_str
	for _ in 0 ..< JSON_ABI_ALLOC_ITERS {
		c, err := abi.parse_json_abi(json_bytes, scope.ta)
		assert(err == .None)
		sink += u64(len(c.functions) + len(c.events))
		abi.contract_abi_destroy(&c, scope.ta)
	}
	return finish_alloc(
		.Parse_Json_Abi_Erc20, "Parse_Json_Abi_Erc20",
		&scope.track, JSON_ABI_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_encode_tuple_array :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for _ in 0 ..< TUPLE_ARRAY_ALLOC_ITERS {
		out, err := abi.encode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_VALUES[:], scope.ta)
		assert(err == .None)
		sink = bytes_sink(sink, out)
		delete(out, scope.ta)
	}
	return finish_alloc(
		.Abi_Encode_Tuple_Array, "Abi_Encode_Tuple_Array",
		&scope.track, TUPLE_ARRAY_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_decode_tuple_array :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for _ in 0 ..< TUPLE_ARRAY_DECODE_ALLOC_ITERS {
		v, err := abi.decode_params(TUPLE_ARRAY_PARAM_TYPES[:], TUPLE_ARRAY_ENCODED, scope.ta)
		assert(err == .None)
		sink += u64(len(v)) + tuple_array_sink(v)
		abi.values_destroy(v, scope.ta)
	}
	return finish_alloc(
		.Abi_Decode_Tuple_Array, "Abi_Decode_Tuple_Array",
		&scope.track, TUPLE_ARRAY_DECODE_ALLOC_ITERS, sink,
	)
}

@(private)
alloc_i256_from_dec :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		v, err := types.i256_from_dec(I256_DEC_INPUTS[i & 7])
		assert(err == .None)
		sink += v.limbs[0] ~ v.limbs[3]
	}
	return finish_alloc(.I256_From_Dec, "I256_From_Dec", &scope.track, ALLOC_ITERS, sink)
}

@(private)
alloc_rlp_list_items :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		RLP_ITEM_A[0] = u8(i)
		out, err := rlp.encode_list_items_alloc(RLP_ITEMS[:], scope.ta)
		assert(err == .None)
		sink = bytes_sink(sink, out)
		delete(out, scope.ta)
	}
	return finish_alloc(
		.Rlp_Encode_List_Items, "Rlp_Encode_List_Items",
		&scope.track, ALLOC_ITERS, sink,
	)
}
