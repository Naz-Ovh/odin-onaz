package staticgen

import "core:mem"
import "core:testing"
import abi "onaz:chain/evm/abi"
import types "onaz:chain/evm/types"

@(private)
dec_check :: proc(
	kind: Dec_Kind,
	type_arr: []abi.Abi_Type,
	data: []u8,
	allocator := context.allocator,
) -> (same: bool, gerr, werr: abi.Error) {
	switch kind {
	case .Balance:
		got, g := Dec_balance_of_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		wv, ok := dec_want_uint(want[0])
		return ok && types.u256_eq(got, wv), g, w
	case .Text:
		got, g := Dec_text_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		wv, ok := dec_want_string(want[0])
		return ok && got == wv, g, w
	case .Records:
		got, g := Dec_records_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		items, ok := dec_want_array(want[0])
		if !ok || len(items) != len(got) {
			return false, g, w
		}
		for i in 0 ..< len(got) {
			t, tok := items[i].(abi.Val_Tuple)
			if !tok || len(t.fields) != 2 {
				return false, g, w
			}
			id, iok := dec_want_uint(t.fields[0])
			note, nok := dec_want_string(t.fields[1])
			if !iok || !nok || !types.u256_eq(got[i].id, id) || got[i].note != note {
				return false, g, w
			}
		}
		return true, g, w
	case .Many:
		got, g := Dec_many_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		small, ok0 := dec_want_uint(want[0])
		delta, ok1 := dec_want_int(want[1])
		who, ok2 := dec_want_addr(want[2])
		okv, ok3 := dec_want_bool(want[3])
		code, ok4 := want[4].(abi.Val_Fixed_Bytes)
		digest, ok5 := want[5].(abi.Val_Fixed_Bytes)
		pair, ok6 := dec_want_array(want[6])
		if !ok0 || !ok1 || !ok2 || !ok3 || !ok4 || !ok5 || !ok6 {
			return false, g, w
		}
		if len(pair) != 2 {
			return false, g, w
		}
		p0, p0ok := dec_want_uint(pair[0])
		p1, p1ok := dec_want_uint(pair[1])
		if !p0ok || !p1ok {
			return false, g, w
		}
		if !types.u256_eq(got.small, small) || got.delta.limbs != delta.limbs ||
			got.who != who || got.ok != okv || !same_bytes(got.code[:], code.data[:4]) ||
			!same_bytes(got.digest[:], digest.data[:32]) || !types.u256_eq(got.pair[0], p0) ||
			!types.u256_eq(got.pair[1], p1) {
			return false, g, w
		}
		return true, g, w
	case .Nested:
		got, g := Dec_nested_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		items, ok := dec_want_array(want[0])
		if !ok || len(items) != 2 {
			return false, g, w
		}
		for i in 0 ..< 2 {
			outer, ook := items[i].(abi.Val_Tuple)
			if !ook || len(outer.fields) != 2 {
				return false, g, w
			}
			id, iok := dec_want_uint(outer.fields[0])
			inner, nok := outer.fields[1].(abi.Val_Tuple)
			if !iok || !nok || len(inner.fields) != 2 {
				return false, g, w
			}
			blob, bok := dec_want_bytes(inner.fields[0])
			owners, ook2 := dec_want_array(inner.fields[1])
			if !bok || !ook2 || !types.u256_eq(got[i].id, id) ||
				!same_bytes(got[i].inner.data, blob) ||
				len(got[i].inner.owners) != len(owners) {
				return false, g, w
			}
			for j in 0 ..< len(owners) {
				addr, aok := dec_want_addr(owners[j])
				if !aok || got[i].inner.owners[j] != addr {
					return false, g, w
				}
			}
		}
		return true, g, w
	case .Grid:
		got, g := Dec_grid_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		rows, ok := dec_want_array(want[0])
		if !ok || len(rows) != len(got) {
			return false, g, w
		}
		for i in 0 ..< len(got) {
			cells, cok := dec_want_array(rows[i])
			if !cok || len(cells) != len(got[i]) {
				return false, g, w
			}
			for j in 0 ..< len(cells) {
				cell, bok := dec_want_bytes(cells[j])
				if !bok || !same_bytes(got[i][j], cell) {
					return false, g, w
				}
			}
		}
		return true, g, w
	case .Strings:
		got, g := Dec_strings_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		items, ok := dec_want_array(want[0])
		if !ok || len(items) != len(got) {
			return false, g, w
		}
		for i in 0 ..< len(got) {
			s, sok := dec_want_string(items[i])
			if !sok || got[i] != s {
				return false, g, w
			}
		}
		return true, g, w
	case .Uints:
		got, g := Dec_uints_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		items, ok := dec_want_array(want[0])
		if !ok || len(items) != len(got) {
			return false, g, w
		}
		for i in 0 ..< len(got) {
			v, vok := dec_want_uint(items[i])
			if !vok || !types.u256_eq(got[i], v) {
				return false, g, w
			}
		}
		return true, g, w
	case .StaticTuple:
		got, g := Dec_static_tuple_decode_result(data, allocator)
		want, w := abi.decode_params(type_arr, data, allocator)
		if g != w || g != .None {
			return g == w, g, w
		}
		t, tok := want[0].(abi.Val_Tuple)
		if !tok || len(t.fields) != 3 {
			return false, g, w
		}
		maker, mok := dec_want_addr(t.fields[0])
		amount, aok := dec_want_uint(t.fields[1])
		small, sok := dec_want_uint(t.fields[2])
		if !mok || !aok || !sok || got.maker != maker ||
			!types.u256_eq(got.amount, amount) || !types.u256_eq(got.small, small) {
			return false, g, w
		}
		return true, g, w
	case .Empty:
		_, g := Dec_empty_decode_result(data, allocator)
		_, w := abi.decode_params(type_arr, data, allocator)
		return g == w, g, w
	}
	return false, .None, .None
}

@(private)
write_word_u64 :: proc(dst: []u8, pos: int, val: u64) {
	for i in 0 ..< 32 {
		dst[pos + i] = 0
	}
	for i in 0 ..< 8 {
		dst[pos + 31 - i] = u8(val >> uint(8 * i))
	}
}

@(private)
mutate_data :: proc(base: []u8, rng: ^u64, allocator: mem.Allocator) -> []u8 {
	op := next_u64(rng) % 6
	switch op {
	case 0:
		out := make([]u8, len(base), allocator)
		copy(out, base)
		if len(out) > 0 {
			idx := int(next_u64(rng) % u64(len(out)))
			out[idx] ~= u8(1) << uint(next_u64(rng) % 8)
		}
		return out
	case 1:
		cut := 0
		if len(base) > 0 {
			cut = int(next_u64(rng) % u64(len(base)))
		}
		out := make([]u8, cut, allocator)
		if cut > 0 {
			copy(out, base[:cut])
		}
		return out
	case 2:
		out := make([]u8, len(base), allocator)
		copy(out, base)
		if len(out) >= 32 {
			pos := int(next_u64(rng) % u64(len(out) / 32)) * 32
			for i in 0 ..< 32 {
				out[pos + i] = u8(next_u64(rng) & 0xff)
			}
		}
		return out
	case 3:
		out := make([]u8, len(base), allocator)
		copy(out, base)
		if len(out) >= 32 {
			pos := int(next_u64(rng) % u64(len(out) / 32)) * 32
			val := next_u64(rng) % u64(len(out) * 2 + 97)
			switch next_u64(rng) % 3 {
			case 0:
				val = 0
			case 1:
				val = u64(len(out) + 32)
			}
			write_word_u64(out, pos, val)
		}
		return out
	case 4:
		extra := int(next_u64(rng) % 33) + 1
		out := make([]u8, len(base) + extra, allocator)
		copy(out, base)
		for i in len(base) ..< len(out) {
			out[i] = u8(next_u64(rng) & 0xff)
		}
		return out
	case 5:
		out := make([]u8, len(base), allocator)
		copy(out, base)
		if len(out) > 0 {
			idx := int(next_u64(rng) % u64(len(out)))
			pick := next_u64(rng) % 3
			if pick == 0 {
				out[idx] = 0
			} else if pick == 1 {
				out[idx] = 0xff
			} else {
				out[idx] = u8(next_u64(rng) & 0xff)
			}
		}
		return out
	}
	return nil
}

@(test)
test_decode_all_random_and_mutations :: proc(t: ^testing.T) {
	arena_buf := make([]u8, 8 * mem.Megabyte)
	defer delete(arena_buf)
	base_buf := make([]u8, 16 * mem.Megabyte)
	defer delete(base_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	arena_alloc := mem.arena_allocator(&arena)
	base_arena: mem.Arena
	mem.arena_init(&base_arena, base_buf)
	base_alloc := mem.arena_allocator(&base_arena)

	rng: u64 = 0x1357_9bdf_2468_ace0
	kinds := [10]Dec_Kind{
		.Balance, .Text, .Records, .Many, .Nested,
		.Grid, .Strings, .Uints, .StaticTuple, .Empty,
	}
	for kind in kinds {
		names := dec_type_names(kind)
		type_arr := parse_types(t, names)
		for _ in 0 ..< 1000 {
			data, derr := dec_make_data(kind, type_arr, &rng, arena_alloc)
			if !testing.expect_value(t, derr, abi.Error.None) {
				destroy_types(type_arr)
				return
			}
			same, gerr, werr := dec_check(kind, type_arr, data, arena_alloc)
			if !testing.expect(t, same && gerr == werr, "valid decode mismatch") {
				destroy_types(type_arr)
				return
			}
			mem.arena_free_all(&arena)
		}
		bases: [8][]u8
		for i in 0 ..< len(bases) {
			data, derr := dec_make_data(kind, type_arr, &rng, base_alloc)
			if !testing.expect_value(t, derr, abi.Error.None) {
				mem.arena_free_all(&base_arena)
				destroy_types(type_arr)
				return
			}
			bases[i] = data
		}
		for _ in 0 ..< 2000 {
			base := bases[int(next_u64(&rng) % u64(len(bases)))]
			mut := mutate_data(base, &rng, arena_alloc)
			same, gerr, werr := dec_check(kind, type_arr, mut, arena_alloc)
			if !testing.expect(t, same && gerr == werr, "mutation decode mismatch") {
				mem.arena_free_all(&arena)
				mem.arena_free_all(&base_arena)
				destroy_types(type_arr)
				return
			}
			mem.arena_free_all(&arena)
		}
		mem.arena_free_all(&base_arena)
		destroy_types(type_arr)
	}
}
