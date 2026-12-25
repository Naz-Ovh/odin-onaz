// Allocation pass for the T17 hex, decimal and unit rows.
package bench_evm

import types "onaz:chain/evm/types"

HEX_ALLOC_4096_ITERS :: 100
HEX_ALLOC_65536_ITERS :: 10

@(private)
alloc_t17_hex_encode :: proc(id: Workload_Id, label: string, size: int, iters: int) -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< iters {
		T17_HEX_INPUT[0] = u8(i)
		_, err := types.hex_encode_buf(T17_HEX_INPUT[:size], T17_HEX_OUT[:2 * size])
		assert(err == .None)
		sink = bytes_sink(sink, T17_HEX_OUT[:2 * size])
	}
	return finish_alloc(id, label, &scope.track, iters, sink)
}

@(private)
alloc_t17_hex_decode :: proc(id: Workload_Id, label: string, size: int, iters: int) -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	T17_HEX_ENCODED[0] = '0'
	sink: u64
	for i in 0 ..< iters {
		T17_HEX_ENCODED[0] = u8('0' + u8(i % 10))
		_, err := types.hex_decode_buf(string(T17_HEX_ENCODED[:2 * size]), T17_HEX_DEC[:size])
		assert(err == .None)
		sink = bytes_sink(sink, T17_HEX_DEC[:size])
	}
	return finish_alloc(id, label, &scope.track, iters, sink)
}

@(private)
alloc_hex_encode_32 :: proc() -> Alloc_Result {
	return alloc_t17_hex_encode(.Hex_Encode_32, "Hex_Encode_32", 32, ALLOC_ITERS)
}

@(private)
alloc_hex_encode_256 :: proc() -> Alloc_Result {
	return alloc_t17_hex_encode(.Hex_Encode_256, "Hex_Encode_256", 256, ALLOC_ITERS)
}

@(private)
alloc_hex_encode_4096 :: proc() -> Alloc_Result {
	return alloc_t17_hex_encode(.Hex_Encode_4096, "Hex_Encode_4096", 4096, HEX_ALLOC_4096_ITERS)
}

@(private)
alloc_hex_encode_65536 :: proc() -> Alloc_Result {
	return alloc_t17_hex_encode(.Hex_Encode_65536, "Hex_Encode_65536", 65536, HEX_ALLOC_65536_ITERS)
}

@(private)
alloc_hex_decode_32 :: proc() -> Alloc_Result {
	return alloc_t17_hex_decode(.Hex_Decode_32, "Hex_Decode_32", 32, ALLOC_ITERS)
}

@(private)
alloc_hex_decode_256 :: proc() -> Alloc_Result {
	return alloc_t17_hex_decode(.Hex_Decode_256, "Hex_Decode_256", 256, ALLOC_ITERS)
}

@(private)
alloc_hex_decode_4096 :: proc() -> Alloc_Result {
	return alloc_t17_hex_decode(.Hex_Decode_4096, "Hex_Decode_4096", 4096, HEX_ALLOC_4096_ITERS)
}

@(private)
alloc_hex_decode_65536 :: proc() -> Alloc_Result {
	return alloc_t17_hex_decode(.Hex_Decode_65536, "Hex_Decode_65536", 65536, HEX_ALLOC_65536_ITERS)
}

@(private)
alloc_u256_decimal_format :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	buf: [80]u8
	for i in 0 ..< ALLOC_ITERS {
		s, err := types.u256_to_dec_buf(T17_DEC_VALUES[i & 3], buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	return finish_alloc(.U256_Decimal_Format, "U256_Decimal_Format", &scope.track, ALLOC_ITERS, sink)
}

@(private)
alloc_u256_decimal_parse :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		v, err := types.u256_from_dec(T17_DEC_STRINGS[i & 3])
		assert(err == .None)
		sink = word_sink(sink, v)
	}
	return finish_alloc(.U256_Decimal_Parse, "U256_Decimal_Parse", &scope.track, ALLOC_ITERS, sink)
}

@(private)
alloc_parse_units :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	for i in 0 ..< ALLOC_ITERS {
		v, err := types.parse_units(T17_UNIT_STRINGS[i & 3], UNITS_DECIMALS)
		assert(err == .None)
		sink = word_sink(sink, v)
	}
	return finish_alloc(.Parse_Units, "Parse_Units", &scope.track, ALLOC_ITERS, sink)
}

@(private)
alloc_format_units :: proc() -> Alloc_Result {
	scope: Alloc_Scope
	alloc_scope_begin(&scope)
	defer alloc_scope_end(&scope)
	sink: u64
	buf: [160]u8
	for i in 0 ..< ALLOC_ITERS {
		s, err := types.format_units_buf(T17_UNIT_VALUES[i & 3], UNITS_DECIMALS, buf[:])
		assert(err == .None)
		sink = bytes_sink(sink, transmute([]u8)s)
	}
	return finish_alloc(.Format_Units, "Format_Units", &scope.track, ALLOC_ITERS, sink)
}
