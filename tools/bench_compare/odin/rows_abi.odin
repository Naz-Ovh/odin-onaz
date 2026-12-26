package bench_compare

import "core:strings"

import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
transfer_type_strings :: proc(sig: string) -> (addr_t: string, uint_t: string) {
	open := strings.index_byte(sig, '(')
	comma := strings.index_byte(sig, ',')
	close := strings.index_byte(sig, ')')
	assert(open >= 0 && comma > open && close > comma)
	return sig[open + 1:comma], sig[comma + 1:close]
}

@(private)
feed_transfer_values :: proc(h: u64, vals: []abi.Abi_Value) -> u64 {
	h := h
	#partial switch v in vals[0] {
	case abi.Val_Address:
		h = fnv_addr(h, v.value)
	case:
		assert(false, "expected address")
	}
	#partial switch v in vals[1] {
	case abi.Val_Uint:
		h = fnv_u256(h, v.value)
	case:
		assert(false, "expected uint")
	}
	return h
}

@(private)
consume_transfer_values :: proc(sink: ^u64, vals: []abi.Abi_Value) {
	#partial switch v in vals[0] {
	case abi.Val_Address:
		sink^ ~= u64(v.value[0]) | (u64(v.value[19]) << 8)
	case:
	}
	#partial switch v in vals[1] {
	case abi.Val_Uint:
		sink^ ~= v.value.limbs[0] ~ (v.value.limbs[3] << 1)
	case:
	}
}

row_erc20_encode_static :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	sel := abi.function_selector(ctx.transfer_sig)
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			out, err := abi.encode_call_selector(
				sel, ctx.transfer_types_static[:], ctx.transfer_values_static[i][:], context.allocator,
			)
			assert(err == .None, "static encode failed")
			assert(len(out) == len(ctx.transfer_calldata[i]))
			for j in 0 ..< len(out) {
				assert(out[j] == ctx.transfer_calldata[i][j], "static encode fixture mismatch")
			}
			h = fnv_bytes(h, out)
			delete(out, context.allocator)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		idx := i & 7
		out, err := abi.encode_call_selector(
			sel, ctx.transfer_types_static[:], ctx.transfer_values_static[idx][:], context.allocator,
		)
		if err == .None {
			consume_bytes(&sink, out)
			delete(out, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_erc20_encode_generated :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			out, err := transfer_encode(ctx.transfer_addr[i], ctx.transfer_amount[i], context.allocator)
			assert(err == .None, "generated encode failed")
			assert(len(out) == len(ctx.transfer_calldata[i]))
			for j in 0 ..< len(out) {
				assert(out[j] == ctx.transfer_calldata[i][j], "generated encode fixture mismatch")
			}
			h = fnv_bytes(h, out)
			delete(out, context.allocator)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		idx := i & 7
		out, err := transfer_encode(ctx.transfer_addr[idx], ctx.transfer_amount[idx], context.allocator)
		if err == .None {
			consume_bytes(&sink, out)
			delete(out, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_erc20_encode_dynamic :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	addr_t, uint_t := transfer_type_strings(ctx.transfer_sig)
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			t0, e0 := abi.parse_type(addr_t, context.allocator)
			assert(e0 == .None, "parse address failed")
			t1, e1 := abi.parse_type(uint_t, context.allocator)
			assert(e1 == .None, "parse uint failed")
			types_arr := [2]abi.Abi_Type{t0, t1}
			out, err := abi.encode_call(
				ctx.transfer_sig, types_arr[:], ctx.transfer_values_static[i][:], context.allocator,
			)
			assert(err == .None, "dynamic encode failed")
			assert(len(out) == len(ctx.transfer_calldata[i]))
			for j in 0 ..< len(out) {
				assert(out[j] == ctx.transfer_calldata[i][j], "dynamic encode fixture mismatch")
			}
			h = fnv_bytes(h, out)
			delete(out, context.allocator)
			abi.type_destroy(&t0, context.allocator)
			abi.type_destroy(&t1, context.allocator)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		idx := i & 7
		t0, e0 := abi.parse_type(addr_t, context.allocator)
		if e0 != .None {
			continue
		}
		t1, e1 := abi.parse_type(uint_t, context.allocator)
		if e1 != .None {
			abi.type_destroy(&t0, context.allocator)
			continue
		}
		types_arr := [2]abi.Abi_Type{t0, t1}
		out, err := abi.encode_call(
			ctx.transfer_sig, types_arr[:], ctx.transfer_values_static[idx][:], context.allocator,
		)
		if err == .None {
			consume_bytes(&sink, out)
			delete(out, context.allocator)
		}
		abi.type_destroy(&t0, context.allocator)
		abi.type_destroy(&t1, context.allocator)
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

@(private)
row_erc20_decode_common :: proc(ctx: ^Ctx, is_dynamic: bool, mode: Row_Mode, iters: int) -> u64 {
	sel := abi.function_selector(ctx.transfer_sig)
	addr_t, uint_t := transfer_type_strings(ctx.transfer_sig)
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			t0, t1: abi.Abi_Type
			use_sel := sel
			if is_dynamic {
				e0, e1: abi.Error
				t0, e0 = abi.parse_type(addr_t, context.allocator)
				assert(e0 == .None, "decode parse failed")
				t1, e1 = abi.parse_type(uint_t, context.allocator)
				assert(e1 == .None, "decode parse failed")
				use_sel = abi.function_selector(ctx.transfer_sig)
			} else {
				t0 = ctx.transfer_types_static[0]
				t1 = ctx.transfer_types_static[1]
			}
			types_arr := [2]abi.Abi_Type{t0, t1}
			vals, err := abi.decode_call(
				use_sel, types_arr[:], ctx.transfer_calldata[i], context.allocator,
			)
			assert(err == .None, "decode call failed")
			h = feed_transfer_values(h, vals)
			abi.values_destroy(vals, context.allocator)
			if is_dynamic {
				abi.type_destroy(&t0, context.allocator)
				abi.type_destroy(&t1, context.allocator)
			}
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		idx := i & 7
		t0, t1: abi.Abi_Type
		use_sel := sel
		if is_dynamic {
			e0, e1: abi.Error
			t0, e0 = abi.parse_type(addr_t, context.allocator)
			if e0 != .None {
				continue
			}
			t1, e1 = abi.parse_type(uint_t, context.allocator)
			if e1 != .None {
				abi.type_destroy(&t0, context.allocator)
				continue
			}
			use_sel = abi.function_selector(ctx.transfer_sig)
		} else {
			t0 = ctx.transfer_types_static[0]
			t1 = ctx.transfer_types_static[1]
		}
		types_arr := [2]abi.Abi_Type{t0, t1}
		vals, err := abi.decode_call(
			use_sel, types_arr[:], ctx.transfer_calldata[idx], context.allocator,
		)
		if err == .None {
			consume_transfer_values(&sink, vals)
			abi.values_destroy(vals, context.allocator)
		}
		if is_dynamic {
			abi.type_destroy(&t0, context.allocator)
			abi.type_destroy(&t1, context.allocator)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_erc20_decode_static :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_erc20_decode_common(ctx, false, mode, iters)
}

row_erc20_decode_dynamic :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	return row_erc20_decode_common(ctx, true, mode, iters)
}

@(private)
decode_transfer_direct :: proc(data: []u8) -> (types.Address, types.U256, abi.Error) {
	if len(data) < 4 {
		return {}, {}, .Input_Too_Short
	}
	actual: [4]u8
	copy(actual[:], data[:4])
	if actual != TRANSFER_SELECTOR {
		return {}, {}, .Selector_Mismatch
	}
	r := abi.word_reader_at(data, 4, 4)
	to, aerr := abi.word_reader_address(&r)
	if aerr != .None {
		return {}, {}, aerr
	}
	amount, uerr := abi.word_reader_uint(&r, 256)
	if uerr != .None {
		return {}, {}, uerr
	}
	return to, amount, .None
}

row_erc20_decode_direct :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		h := FNV_OFFSET
		for i in 0 ..< 8 {
			to, amount, err := decode_transfer_direct(ctx.transfer_calldata[i])
			assert(err == .None, "direct decode failed")
			h = fnv_addr(h, to)
			h = fnv_u256(h, amount)
		}
		return h
	}
	sink: u64 = 0
	for i in 0 ..< iters {
		idx := i & 7
		to, amount, err := decode_transfer_direct(ctx.transfer_calldata[idx])
		if err == .None {
			sink ~= u64(to[0]) | (u64(to[19]) << 8)
			sink ~= amount.limbs[0] ~ (amount.limbs[3] << 1)
		}
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

@(private)
feed_nested_value :: proc(h: u64, val: abi.Abi_Value) -> u64 {
	h := h
	#partial switch outer in val {
	case abi.Val_Array:
		h = fnv_u64(h, u64(len(outer.items)))
		for item in outer.items {
			#partial switch tv in item {
			case abi.Val_Tuple:
				assert(len(tv.fields) == 3)
				#partial switch f0 in tv.fields[0] {
				case abi.Val_Address:
					h = fnv_addr(h, f0.value)
				case:
					assert(false)
				}
				#partial switch f1 in tv.fields[1] {
				case abi.Val_Uint:
					h = fnv_u256(h, f1.value)
				case:
					assert(false)
				}
				#partial switch f2 in tv.fields[2] {
				case abi.Val_Bytes:
					h = fnv_u64(h, u64(len(f2.data)))
					h = fnv_bytes(h, f2.data)
				case:
					assert(false)
				}
			case:
				assert(false)
			}
		}
	case:
		assert(false)
	}
	return h
}

@(private)
consume_nested_value :: proc(sink: ^u64, val: abi.Abi_Value) {
	#partial switch outer in val {
	case abi.Val_Array:
		sink^ ~= u64(len(outer.items))
		for item in outer.items {
			#partial switch tv in item {
			case abi.Val_Tuple:
				#partial switch f0 in tv.fields[0] {
				case abi.Val_Address:
					sink^ ~= u64(f0.value[0]) | (u64(f0.value[19]) << 8)
				case:
				}
				#partial switch f2 in tv.fields[2] {
				case abi.Val_Bytes:
					sink^ ~= u64(len(f2.data))
				case:
				}
			case:
			}
		}
	case:
	}
}

row_tuple_array_encode :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		t, terr := abi.parse_type(ctx.nested_type_str, context.allocator)
		assert(terr == .None, "nested parse failed")
		types_arr := [1]abi.Abi_Type{t}
		values := [1]abi.Abi_Value{ctx.nested_array_val}
		out, err := abi.encode_params(types_arr[:], values[:], context.allocator)
		assert(err == .None, "nested encode failed")
		assert(len(out) == len(ctx.nested_encoded))
		for j in 0 ..< len(out) {
			assert(out[j] == ctx.nested_encoded[j], "nested encode fixture mismatch")
		}
		h := fnv_bytes(FNV_OFFSET, out)
		delete(out, context.allocator)
		abi.type_destroy(&t, context.allocator)
		return h
	}
	sink: u64 = 0
	data := ctx.nested_items[2].data
	for i in 0 ..< iters {
		t, terr := abi.parse_type(ctx.nested_type_str, context.allocator)
		if terr != .None {
			continue
		}
		data[len(data) - 1] = u8(i)
		types_arr := [1]abi.Abi_Type{t}
		values := [1]abi.Abi_Value{ctx.nested_array_val}
		out, err := abi.encode_params(types_arr[:], values[:], context.allocator)
		if err == .None {
			consume_bytes(&sink, out)
			delete(out, context.allocator)
		}
		abi.type_destroy(&t, context.allocator)
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}

row_tuple_array_decode :: proc(ctx: ^Ctx, mode: Row_Mode, iters: int) -> u64 {
	if mode == .Verify {
		t, terr := abi.parse_type(ctx.nested_type_str, context.allocator)
		assert(terr == .None, "nested parse failed")
		types_arr := [1]abi.Abi_Type{t}
		vals, err := abi.decode_params(types_arr[:], ctx.nested_encoded, context.allocator)
		assert(err == .None, "nested decode failed")
		assert(len(vals) == 1)
		h := feed_nested_value(FNV_OFFSET, vals[0])
		abi.values_destroy(vals, context.allocator)
		abi.type_destroy(&t, context.allocator)
		return h
	}
	sink: u64 = 0
	data := ctx.nested_encoded
	for i in 0 ..< iters {
		t, terr := abi.parse_type(ctx.nested_type_str, context.allocator)
		if terr != .None {
			continue
		}
		data[len(data) - 1] = u8(i)
		types_arr := [1]abi.Abi_Type{t}
		vals, err := abi.decode_params(types_arr[:], data, context.allocator)
		if err == .None && len(vals) == 1 {
			consume_nested_value(&sink, vals[0])
			abi.values_destroy(vals, context.allocator)
		}
		abi.type_destroy(&t, context.allocator)
		sink = (sink ~ u64(i)) * FNV_PRIME
	}
	return sink
}
