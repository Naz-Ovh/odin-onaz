package abi

import "base:runtime"
import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

Differential_Fixture :: struct {
	types: []Abi_Type,
	data:  []u8,
}

differential_next :: proc(state: ^u64) -> u64 {
	x := state^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	state^ = x
	return x
}

differential_bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

differential_value_equal :: proc(a, b: Abi_Value) -> bool {
	switch va in a {
	case Val_Uint:
		vb, ok := b.(Val_Uint)
		return ok && va.value == vb.value
	case Val_Int:
		vb, ok := b.(Val_Int)
		return ok && va.value == vb.value
	case Val_Address:
		vb, ok := b.(Val_Address)
		return ok && va.value == vb.value
	case Val_Bool:
		vb, ok := b.(Val_Bool)
		return ok && va.value == vb.value
	case Val_Fixed_Bytes:
		vb, ok := b.(Val_Fixed_Bytes)
		return ok && va.len == vb.len && va.data == vb.data
	case Val_Bytes:
		vb, ok := b.(Val_Bytes)
		return ok && differential_bytes_equal(va.data, vb.data)
	case Val_String:
		vb, ok := b.(Val_String)
		return ok && va.value == vb.value
	case Val_Array:
		vb, ok := b.(Val_Array)
		if !ok || len(va.items) != len(vb.items) {
			return false
		}
		for i in 0 ..< len(va.items) {
			if !differential_value_equal(va.items[i], vb.items[i]) {
				return false
			}
		}
		return true
	case Val_Tuple:
		vb, ok := b.(Val_Tuple)
		if !ok || len(va.fields) != len(vb.fields) {
			return false
		}
		for i in 0 ..< len(va.fields) {
			if !differential_value_equal(va.fields[i], vb.fields[i]) {
				return false
			}
		}
		return true
	}
	return false
}

differential_values_equal :: proc(a, b: []Abi_Value) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if !differential_value_equal(a[i], b[i]) {
			return false
		}
	}
	return true
}

differential_alphabet :: [26]u8{
	'(', ')', '[', ']', ',', '0', '1', '2', '3', '4', '5',
	'6', '7', '8', '9', 'u', 'i', 'n', 't', 'b', 'y', 'e',
	's', 'a', ' ', '\t',
}

@(test)
test_parse_type_differential_corpus :: proc(t: ^testing.T) {
	bases := [?]string{
		"", " ", "uint256", "address", "bool", "bytes32", "bytes", "string", "uint", "int", "int8", "uint7", "bytes0", "bytes33", "uint512", "uint08", "≈", "()", "(uint256)", "()[]", "(uint256,)", "(,uint256)", "uint256[0]", "uint256[ 2 ] []", "  uint256  ", "(address,uint256,bytes)[]", "(address,(uint64,bool))[]", "(address,uint256,(uint64,bool))[]", "((address,(uint256,(bytes32,(bool,string)[])[]),uint8)[],(address,uint256))[2][]", "(uint256,uint256)[3][2][]", "uint256[18446744073709551615]", "uint256[99999999999999999999999999999999999999]", "((((((((((((((((uint256)[])[])[])[])[])[])[])[])[])[])[])[])[])[])[])[]", "(((((((((((((((((uint256)[])[])[])[])[])[])[])[])[])[])[])[])[])[])[])[])[]", "uint256[][][][][][][][][][][][][][][][][][][][][][][][][][][][][][][][]", "uint256[][][][][][][][][][][][][][][][][][][][][][][][][][][][][][][][][]",
	}
	arena_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	a := mem.arena_allocator(&arena)
	work: [1024]u8
	alphabet := differential_alphabet
	state: u64 = 0x9E3779B97F4A7C15
	mismatches := 0
	for _ in 0 ..< 35_000 {
		sig: string
		r := differential_next(&state)
		if r & 3 == 0 {
			n := int(differential_next(&state) % 65)
			for k in 0 ..< n {
				work[k] = alphabet[int(differential_next(&state) % len(differential_alphabet))]
			}
			sig = string(work[:n])
		} else {
			base := bases[int(differential_next(&state) % u64(len(bases)))]
			n := len(base)
			copy(work[:n], base)
			edits := int(differential_next(&state) % 5) + 1
			for _ in 0 ..< edits {
				x := differential_next(&state)
				if n == 0 {
					work[0] = alphabet[int(x % len(differential_alphabet))]
					n = 1
					continue
				}
				pos := int((x >> 8) % u64(n))
				switch (x >> 16) % 4 {
				case 0:
					work[pos] = alphabet[int(x % len(differential_alphabet))]
				case 1:
					if n < len(work) {
						for k := n; k > pos; k -= 1 {
							work[k] = work[k - 1]
						}
						work[pos] = alphabet[int(x % len(differential_alphabet))]
						n += 1
					}
				case 2:
					for k := pos; k + 1 < n; k += 1 {
						work[k] = work[k + 1]
					}
					n -= 1
				case 3:
					n = pos
				}
			}
			sig = string(work[:n])
		}
		old_t, old_err := old_parse_type(sig, a)
		new_t, new_err := parse_type(sig, a)
		if old_err != new_err {
			mismatches += 1
			testing.expectf(t, false, "parse error mismatch sig=%q old=%v new=%v", sig, old_err, new_err)
		} else if old_err == .None {
			old_c, old_cerr := type_canonical(old_t, a)
			new_c, new_cerr := type_canonical(new_t, a)
			if old_cerr != new_cerr || old_c != new_c || validate_type(old_t) != validate_type(new_t) {
				mismatches += 1
				testing.expectf(t, false, "parse value mismatch sig=%q old=%q new=%q", sig, old_c, new_c)
			}
		}
		mem.arena_free_all(&arena)
		if mismatches >= 5 {
			break
		}
	}
	testing.expect_value(t, mismatches, 0)
}

@(private)
differential_add_fixture :: proc(
	fixtures: ^[dynamic]Differential_Fixture,
	sig: string,
	values: []Abi_Value,
	arena: runtime.Allocator,
) {
	parsed, perr := parse_type(sig, arena)
	assert(perr == .None, "fixture type failed")
	types := make([]Abi_Type, 1, arena)
	types[0] = parsed
	encoded, eerr := encode_params(types, values, arena)
	assert(eerr == .None, "fixture encode failed")
	_, aerr := append(fixtures, Differential_Fixture{types = types, data = encoded})
	assert(aerr == nil, "fixture append failed")
}

@(test)
test_decode_params_differential_corpus :: proc(t: ^testing.T) {
	farena_buf := make([]u8, 1 * mem.Megabyte)
	defer delete(farena_buf)
	farena: mem.Arena
	mem.arena_init(&farena, farena_buf)
	fa := mem.arena_allocator(&farena)
	fixtures: [dynamic]Differential_Fixture
	defer delete(fixtures)
	{
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Uint{value = types.u256_from_u64(0x123456789abcdef)}
		differential_add_fixture(&fixtures, "uint256", vals, fa)
	}
	{
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Bytes{data = transmute([]u8)string("differential payload")}
		differential_add_fixture(&fixtures, "bytes", vals, fa)
	}
	{
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Int{value = types.i256_from_i64(-1234567)}
		differential_add_fixture(&fixtures, "int64", vals, fa)
	}
	{
		items := make([]Abi_Value, 2, fa)
		items[0] = Val_Uint{value = types.u256_from_u64(1)}
		items[1] = Val_Uint{value = types.u256_from_u64(255)}
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Array{items = items}
		differential_add_fixture(&fixtures, "uint8[2]", vals, fa)
	}
	{
		items := make([]Abi_Value, 2, fa)
		for k in 0 ..< 2 {
			fields := make([]Abi_Value, 3, fa)
			addr := types.Address{}
			addr[0] = u8(k + 1)
			fields[0] = Val_Address{value = addr}
			fields[1] = Val_Uint{value = types.u256_from_u64(u64(100 + k))}
			inner := make([]Abi_Value, 2, fa)
			inner[0] = Val_Uint{value = types.u256_from_u64(u64(7 + k))}
			inner[1] = Val_Bool{value = (k & 1) == 0}
			fields[2] = Val_Tuple{fields = inner}
			items[k] = Val_Tuple{fields = fields}
		}
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Array{items = items}
		differential_add_fixture(&fixtures, "(address,uint256,(uint64,bool))[]", vals, fa)
	}
	{
		items := make([]Abi_Value, 2, fa)
		items[0] = Val_String{value = "alpha"}
		items[1] = Val_String{value = "beta"}
		vals := make([]Abi_Value, 1, fa)
		vals[0] = Val_Array{items = items}
		differential_add_fixture(&fixtures, "string[]", vals, fa)
	}
	arena_buf := make([]u8, 255 * mem.Kilobyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	a := mem.arena_allocator(&arena)
	work: [1024]u8
	state: u64 = 0xD1B54A32D192ED03
	mismatches := 0
	for _ in 0 ..< 20_000 {
		fixture := fixtures[int(differential_next(&state) % u64(len(fixtures)))]
		n := len(fixture.data)
		copy(work[:n], fixture.data)
		edits := int(differential_next(&state) % 4) + 1
		for _ in 0 ..< edits {
			x := differential_next(&state)
			if n == 0 {
				n = 1
				work[0] = u8(x)
				continue
			}
			pos := int((x >> 8) % u64(n))
			switch (x >> 16) % 5 {
			case 0:
				work[pos] = u8(x)
			case 1:
				work[pos] ~= u8((x >> 24) | 1)
			case 2:
				n = pos
			case 3:
				if n < len(work) {
					work[n] = u8((x >> 32) | 0x80)
					n += 1
				}
			case 4:
				end := min(n, pos + int((x >> 40) % 32))
				for k in pos ..< end {
					work[k] = 0xFF if x & 1 != 0 else 0
				}
			}
		}
		payload := work[:n]
		old_v, old_err := old_decode_params(fixture.types, payload, a)
		new_v, new_err := decode_params(fixture.types, payload, a)
		if old_err != new_err || !differential_values_equal(old_v, new_v) {
			mismatches += 1
			testing.expectf(t, false, "decode mismatch old=%v new=%v len=%d", old_err, new_err, n)
		}
		if old_err != .None && (old_v != nil || new_v != nil) {
			mismatches += 1
			testing.expectf(t, false, "decode error returned values old=%v new=%v", old_err, new_err)
		}
		mem.arena_free_all(&arena)
		if mismatches >= 5 {
			break
		}
	}
	testing.expect_value(t, mismatches, 0)
}


@(test)
test_t24_allocation_failure_sweep :: proc(t: ^testing.T) {
	// parse_type: small tuple, wide tuple (dynamic fallback), and nested arrays.
	sigs := [3]string{
		"(address,uint256,bytes)[]",
		"((uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256),bool)",
		"((address,(uint256,(bytes32,(bool,string)[])[]),uint8)[],(address,uint256))[2][]",
	}
	for sig in sigs {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		state := R11_Fail_Alloc_State{}
		state.backing = mem.tracking_allocator(&track)
		fail_alloc := runtime.Allocator{procedure = r11_fail_alloc_proc, data = &state}
		saw_oom, saw_ok := false, false
		for limit in 0 ..< 128 {
			mem.tracking_allocator_reset(&track)
			state.remaining = limit
			parsed, err := parse_type(sig, fail_alloc)
			if err == .None {
				saw_ok = true
				type_destroy(&parsed, fail_alloc)
				r11_expect_clean(t, &track)
				break
			}
			saw_oom = true
			testing.expect_value(t, err, Error.Alloc_Failed)
			r11_expect_clean(t, &track)
		}
		testing.expect(t, saw_oom && saw_ok)
	}
	// encode_params and decode_params on a tuple array.
	parsed_type, perr := parse_type("(address,uint256,(uint64,bool))[]", context.allocator)
	defer type_destroy(&parsed_type)
	testing.expect_value(t, perr, Error.None)
	param_types := [1]Abi_Type{parsed_type}
	items: [4]Abi_Value
	outer: [4][3]Abi_Value
	inner: [4][2]Abi_Value
	for i in 0 ..< 4 {
		inner[i][0] = Val_Uint{value = types.u256_from_u64(u64(i + 1))}
		inner[i][1] = Val_Bool{value = (i & 1) == 0}
		outer[i][0] = Val_Address{value = types.Address{}}
		outer[i][1] = Val_Uint{value = types.u256_from_u64(u64(10 + i))}
		outer[i][2] = Val_Tuple{fields = inner[i][:]}
		items[i] = Val_Tuple{fields = outer[i][:]}
	}
	values := [1]Abi_Value{Val_Array{items = items[:]}}
	encoded, eerr := encode_params(param_types[:], values[:], context.allocator)
	testing.expect_value(t, eerr, Error.None)
	defer delete(encoded, context.allocator)
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		state := R11_Fail_Alloc_State{}
		state.backing = mem.tracking_allocator(&track)
		fail_alloc := runtime.Allocator{procedure = r11_fail_alloc_proc, data = &state}
		saw_oom, saw_ok := false, false
		for limit in 0 ..< 8 {
			mem.tracking_allocator_reset(&track)
			state.remaining = limit
			out, err := encode_params(param_types[:], values[:], fail_alloc)
			if err == .None {
				saw_ok = true
				delete(out, fail_alloc)
				r11_expect_clean(t, &track)
				break
			}
			saw_oom = true
			testing.expect_value(t, err, Error.Alloc_Failed)
			r11_expect_clean(t, &track)
		}
		testing.expect(t, saw_oom && saw_ok)
	}
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		state := R11_Fail_Alloc_State{}
		state.backing = mem.tracking_allocator(&track)
		fail_alloc := runtime.Allocator{procedure = r11_fail_alloc_proc, data = &state}
		saw_oom, saw_ok := false, false
		for limit in 0 ..< 32 {
			mem.tracking_allocator_reset(&track)
			state.remaining = limit
			decoded, err := decode_params(param_types[:], encoded, fail_alloc)
			if err == .None {
				saw_ok = true
				values_destroy(decoded, fail_alloc)
				r11_expect_clean(t, &track)
				break
			}
			saw_oom = true
			testing.expect_value(t, err, Error.Alloc_Failed)
			testing.expect(t, decoded == nil)
			r11_expect_clean(t, &track)
		}
		testing.expect(t, saw_oom && saw_ok)
	}
}
