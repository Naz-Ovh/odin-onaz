package abi

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Reference encoder used only by tests: the pre-T1 count-then-write encoder.

Old_Mode :: enum { Count, Write }

oldref_seq_types :: proc(ts: []Abi_Type, vals: []Abi_Value, dst: []u8, base: int, mode: Old_Mode, depth: int) -> int {
	words := 0
	for t in ts {
		words += type_head_words(t)
	}
	head_bytes := words * WORD_BYTES
	tail := base + head_bytes
	head := base
	for i in 0 ..< len(ts) {
		t := ts[i]
		if type_is_dynamic(t) {
			off := tail - base
			if mode == .Write {
				oldref_put_u64(dst, head, u64(off))
			}
			head += WORD_BYTES
			tail = oldref_value(t, vals[i], dst, tail, mode, depth)
		} else {
			head = oldref_value(t, vals[i], dst, head, mode, depth)
		}
	}
	return tail
}

oldref_seq_params :: proc(ps: []Abi_Param, vals: []Abi_Value, dst: []u8, base: int, mode: Old_Mode, depth: int) -> int {
	words := 0
	for p in ps {
		words += type_head_words(p.type)
	}
	head_bytes := words * WORD_BYTES
	tail := base + head_bytes
	head := base
	for i in 0 ..< len(ps) {
		t := ps[i].type
		if type_is_dynamic(t) {
			off := tail - base
			if mode == .Write {
				oldref_put_u64(dst, head, u64(off))
			}
			head += WORD_BYTES
			tail = oldref_value(t, vals[i], dst, tail, mode, depth)
		} else {
			head = oldref_value(t, vals[i], dst, head, mode, depth)
		}
	}
	return tail
}

oldref_seq_repeated :: proc(elem: Abi_Type, vals: []Abi_Value, dst: []u8, base: int, mode: Old_Mode, depth: int) -> int {
	hw := type_head_words(elem)
	head_bytes := hw * len(vals) * WORD_BYTES
	dyn := type_is_dynamic(elem)
	tail := base + head_bytes
	head := base
	for i in 0 ..< len(vals) {
		if dyn {
			off := tail - base
			if mode == .Write {
				oldref_put_u64(dst, head, u64(off))
			}
			head += WORD_BYTES
			tail = oldref_value(elem, vals[i], dst, tail, mode, depth)
		} else {
			head = oldref_value(elem, vals[i], dst, head, mode, depth)
		}
	}
	return tail
}

oldref_put_u64 :: proc(dst: []u8, pos: int, v: u64) {
	for i in 0 ..< WORD_BYTES {
		dst[pos + i] = 0
	}
	for i in 0 ..< 8 {
		dst[pos + 24 + i] = u8(v >> uint(56 - 8 * i))
	}
}

oldref_copy :: proc(dst: []u8, pos: int, data: []u8) {
	for i in 0 ..< len(data) {
		dst[pos + i] = data[i]
	}
}

oldref_value :: proc(t: Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Old_Mode, depth: int) -> int {
	if depth > MAX_DEPTH {
		return pos
	}
	switch tv in t {
	case Type_Uint:
		vv := v.(Val_Uint)
		if mode == .Write {
			be := types.u256_to_be_bytes(vv.value)
			oldref_copy(dst, pos, be[:])
		}
		return pos + WORD_BYTES
	case Type_Int:
		vv := v.(Val_Int)
		if mode == .Write {
			be := types.u256_to_be_bytes(types.U256{limbs = vv.value.limbs})
			oldref_copy(dst, pos, be[:])
		}
		return pos + WORD_BYTES
	case Type_Address:
		vv := v.(Val_Address)
		if mode == .Write {
			for i in 0 ..< 12 { dst[pos + i] = 0 }
			a := vv.value
			oldref_copy(dst, pos + 12, a[:])
		}
		return pos + WORD_BYTES
	case Type_Bool:
		vv := v.(Val_Bool)
		if mode == .Write {
			for i in 0 ..< WORD_BYTES { dst[pos + i] = 0 }
			dst[pos + 31] = 1 if vv.value else 0
		}
		return pos + WORD_BYTES
	case Type_Fixed_Bytes:
		vv := v.(Val_Fixed_Bytes)
		if mode == .Write {
			n := int(tv.len)
			for i in 0 ..< n { dst[pos + i] = vv.data[i] }
			for i in n ..< WORD_BYTES { dst[pos + i] = 0 }
		}
		return pos + WORD_BYTES
	case Type_Bytes:
		vv := v.(Val_Bytes)
		return oldref_bytes_tail(vv.data, dst, pos, mode)
	case Type_String:
		vv := v.(Val_String)
		return oldref_bytes_tail(transmute([]u8)vv.value, dst, pos, mode)
	case Type_Fixed_Array:
		vv := v.(Val_Array)
		if tv.len == 0 {
			return pos
		}
		if type_is_dynamic(t) {
			return oldref_seq_repeated(tv.elem^, vv.items, dst, pos, mode, depth + 1)
		}
		cur := pos
		for item in vv.items {
			cur = oldref_value(tv.elem^, item, dst, cur, mode, depth + 1)
		}
		return cur
	case Type_Array:
		vv := v.(Val_Array)
		if mode == .Write {
			oldref_put_u64(dst, pos, u64(len(vv.items)))
		}
		return oldref_seq_repeated(tv.elem^, vv.items, dst, pos + WORD_BYTES, mode, depth + 1)
	case Type_Tuple:
		vv := v.(Val_Tuple)
		if type_is_dynamic(t) {
			return oldref_seq_params(tv.components, vv.fields, dst, pos, mode, depth + 1)
		}
		cur := pos
		for i in 0 ..< len(tv.components) {
			cur = oldref_value(tv.components[i].type, vv.fields[i], dst, cur, mode, depth + 1)
		}
		return cur
	}
	return pos
}

oldref_bytes_tail :: proc(data: []u8, dst: []u8, pos: int, mode: Old_Mode) -> int {
	n := len(data)
	padded := ((n + WORD_BYTES - 1) / WORD_BYTES) * WORD_BYTES
	if mode == .Write {
		oldref_put_u64(dst, pos, u64(n))
		if n > 0 {
			oldref_copy(dst, pos + WORD_BYTES, data)
		}
		for i in n ..< padded {
			dst[pos + WORD_BYTES + i] = 0
		}
	}
	return pos + WORD_BYTES + padded
}

oldref_encode_params_into :: proc(ts: []Abi_Type, vals: []Abi_Value, dst: []u8) -> int {
	size := oldref_seq_types(ts, vals, nil, 0, .Count, 0)
	end := oldref_seq_types(ts, vals, dst, 0, .Write, 0)
	assert(end == size)
	return end
}

oldref_pack_elem :: proc(t: Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Old_Mode) -> int {
	if _, ok := t.(Type_Bytes); ok {
		vv := v.(Val_Bytes)
		padded := ((len(vv.data) + WORD_BYTES - 1) / WORD_BYTES) * WORD_BYTES
		if mode == .Write {
			if len(vv.data) > 0 { oldref_copy(dst, pos, vv.data) }
			for i in len(vv.data) ..< padded { dst[pos + i] = 0 }
		}
		return pos + padded
	}
	if _, ok := t.(Type_String); ok {
		vv := v.(Val_String)
		raw := transmute([]u8)vv.value
		padded := ((len(raw) + WORD_BYTES - 1) / WORD_BYTES) * WORD_BYTES
		if mode == .Write {
			if len(raw) > 0 { oldref_copy(dst, pos, raw) }
			for i in len(raw) ..< padded { dst[pos + i] = 0 }
		}
		return pos + padded
	}
	return oldref_value(t, v, dst, pos, mode, 0)
}

oldref_pack_value :: proc(t: Abi_Type, v: Abi_Value, dst: []u8, pos: int, mode: Old_Mode) -> int {
	switch tv in t {
	case Type_Uint:
		vv := v.(Val_Uint)
		nb := int(tv.bits) / 8
		if mode == .Write {
			be := types.u256_to_be_bytes(vv.value)
			oldref_copy(dst, pos, be[WORD_BYTES - nb:])
		}
		return pos + nb
	case Type_Int:
		vv := v.(Val_Int)
		nb := int(tv.bits) / 8
		if mode == .Write {
			be := types.u256_to_be_bytes(types.U256{limbs = vv.value.limbs})
			oldref_copy(dst, pos, be[WORD_BYTES - nb:])
		}
		return pos + nb
	case Type_Address:
		vv := v.(Val_Address)
		if mode == .Write {
			a := vv.value
			oldref_copy(dst, pos, a[:])
		}
		return pos + 20
	case Type_Bool:
		vv := v.(Val_Bool)
		if mode == .Write { dst[pos] = 1 if vv.value else 0 }
		return pos + 1
	case Type_Fixed_Bytes:
		vv := v.(Val_Fixed_Bytes)
		if mode == .Write { oldref_copy(dst, pos, vv.data[:tv.len]) }
		return pos + int(tv.len)
	case Type_Bytes:
		vv := v.(Val_Bytes)
		if mode == .Write { oldref_copy(dst, pos, vv.data) }
		return pos + len(vv.data)
	case Type_String:
		vv := v.(Val_String)
		raw := transmute([]u8)vv.value
		if mode == .Write { oldref_copy(dst, pos, raw) }
		return pos + len(raw)
	case Type_Fixed_Array:
		vv := v.(Val_Array)
		cur := pos
		for item in vv.items {
			cur = oldref_pack_elem(tv.elem^, item, dst, cur, mode)
		}
		return cur
	case Type_Array:
		vv := v.(Val_Array)
		cur := pos
		for item in vv.items {
			cur = oldref_pack_elem(tv.elem^, item, dst, cur, mode)
		}
		return cur
	case Type_Tuple:
		return pos
	}
	return pos
}

oldref_encode_packed_into :: proc(ts: []Abi_Type, vals: []Abi_Value, dst: []u8) -> int {
	size := 0
	for t, i in ts {
		size = oldref_pack_value(t, vals[i], nil, size, .Count)
	}
	end := 0
	for t, i in ts {
		end = oldref_pack_value(t, vals[i], dst, end, .Write)
	}
	assert(end == size)
	return end
}

// --- random valid type/value generation ---

Oldref_Gen :: struct { state: u64 }

oldref_next :: proc(g: ^Oldref_Gen) -> u64 {
	x := g.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	g.state = x
	return x
}

oldref_word :: #force_no_inline proc(g: ^Oldref_Gen, idx: int) -> Abi_Type {
	r := oldref_next(g)
	switch idx {
	case 0: return Type_Uint{bits = u16(8 * (1 + int(r % 32)))}
	case 1: return Type_Int{bits = u16(8 * (1 + int((r >> 5) % 32)))}
	case 2: return Type_Address{}
	case 3: return Type_Bool{}
	case 4: return Type_Fixed_Bytes{len = u8(1 + int((r >> 8) % 32))}
	case 5: return Type_Bytes{}
	case 6: return Type_String{}
	}
	return Type_Uint{bits = 256}
}

oldref_gen_type :: #force_no_inline proc(g: ^Oldref_Gen, arena: mem.Allocator, depth: int) -> Abi_Type {
	r := oldref_next(g)
	if depth >= 2 || r % 5 != 0 {
		return oldref_word(g, int((r >> 8) % 7))
	}
	if (r >> 8) & 1 == 0 {
		elem_ptr, aerr := new(Abi_Type, arena)
		assert(aerr == nil)
		elem_ptr^ = oldref_gen_type(g, arena, depth + 1)
		if (r >> 9) & 1 == 0 {
			return Type_Array{elem = elem_ptr}
		}
		return Type_Fixed_Array{elem = elem_ptr, len = int((r >> 16) % 4)}
	}
	n := 1 + int((r >> 16) % 3)
	comps, cerr := make([]Abi_Param, n, arena)
	assert(cerr == nil)
	for i in 0 ..< n {
		comps[i] = Abi_Param{type = oldref_gen_type(g, arena, depth + 1)}
	}
	return Type_Tuple{components = comps}
}

oldref_gen_value :: #force_no_inline proc(g: ^Oldref_Gen, t: Abi_Type, arena: mem.Allocator) -> Abi_Value {
	switch tv in t {
	case Type_Uint:
		r := oldref_next(g)
		v := r
		if tv.bits < 64 {
			v &= (u64(1) << uint(tv.bits)) - 1
		}
		wide := types.u256_from_u64(v)
		// Every limb the width allows gets its own random bits.
		for limb in 1 ..< int(tv.bits) / 64 {
			wide.limbs[limb] = oldref_next(g)
		}
		return Val_Uint{value = wide}
	case Type_Int:
		r := oldref_next(g)
		lim := u64(1) << uint(min(int(tv.bits) - 1, 63))
		v := i64(r % (lim * 2 + 1)) - i64(lim)
		return Val_Int{value = types.i256_from_i64(v)}
	case Type_Address:
		a: types.Address
		r := oldref_next(g)
		for i in 0 ..< 20 { a[i] = u8(r >> uint((i * 3) % 56)) }
		return Val_Address{value = a}
	case Type_Bool:
		return Val_Bool{value = oldref_next(g) & 1 == 0}
	case Type_Fixed_Bytes:
		d: [32]u8
		r := oldref_next(g)
		for i in 0 ..< int(tv.len) { d[i] = u8(r >> uint((i * 5) % 56)) }
		return Val_Fixed_Bytes{data = d, len = tv.len}
	case Type_Bytes:
		n := int(oldref_next(g) % 45)
		b, e := make([]u8, n, arena)
		assert(e == nil)
		r := oldref_next(g)
		for i in 0 ..< n { b[i] = u8(r >> uint((i * 7) % 56)) }
		return Val_Bytes{data = b}
	case Type_String:
		n := int(oldref_next(g) % 35)
		b, e := make([]u8, n, arena)
		assert(e == nil)
		r := oldref_next(g)
		for i in 0 ..< n { b[i] = u8('a' + (r >> uint((i * 3) % 20)) % 26) }
		return Val_String{value = string(b)}
	case Type_Fixed_Array:
		items, e := make([]Abi_Value, tv.len, arena)
		assert(e == nil)
		for i in 0 ..< tv.len { items[i] = oldref_gen_value(g, tv.elem^, arena) }
		return Val_Array{items = items}
	case Type_Array:
		n := int(oldref_next(g) % 4)
		items, e := make([]Abi_Value, n, arena)
		assert(e == nil)
		for i in 0 ..< n { items[i] = oldref_gen_value(g, tv.elem^, arena) }
		return Val_Array{items = items}
	case Type_Tuple:
		fields, e := make([]Abi_Value, len(tv.components), arena)
		assert(e == nil)
		for i in 0 ..< len(tv.components) {
			fields[i] = oldref_gen_value(g, tv.components[i].type, arena)
		}
		return Val_Tuple{fields = fields}
	}
	return {}
}

oldref_flat_valid :: proc(ts: []Abi_Type) -> bool {
	for t in ts {
		if packed_type_check(t) != .None { return false }
	}
	return true
}

@(test)
test_encode_into_0xaa_matches_old_encoder :: proc(t: ^testing.T) {
	arena_buf := make([]u8, 2 * mem.Megabyte)
	defer delete(arena_buf)
	arena: mem.Arena
	mem.arena_init(&arena, arena_buf)
	a := mem.arena_allocator(&arena)
	g := Oldref_Gen{state = 0xA5A5F00DDEADBEEF}
	old_buf: [8192]u8
	new_buf: [8192]u8
	old_call: [8192]u8
	new_call: [8192]u8
	types_buf: [8]Abi_Type
	types: []Abi_Type = types_buf[:]
	values_buf: [8]Abi_Value
	values: []Abi_Value = values_buf[:]
	for iter in 0 ..< 300 {
		mem.arena_free_all(&arena)
		n := 1 + int(oldref_next(&g) % 4)
		types = types_buf[:n]
		values = values_buf[:n]
		for i in 0 ..< n {
			types[i] = oldref_gen_type(&g, a, 0)
			values[i] = oldref_gen_value(&g, types[i], a)
		}
		for i in 0 ..< len(old_buf) {
			old_buf[i] = 0xAA
			new_buf[i] = 0xAA
			old_call[i] = 0xAA
			new_call[i] = 0xAA
		}
		old_n := oldref_encode_params_into(types, values, old_buf[:])
		out, err := encode_params_buf(types, values, new_buf[:])
		if err != .None || len(out) != old_n {
			testing.expectf(t, false, "params buf iter %d err %v len %d old %d", iter, err, len(out), old_n)
			continue
		}
		for i in 0 ..< old_n {
			if out[i] != old_buf[i] {
				testing.expectf(t, false, "params buf iter %d byte %d %02x != %02x", iter, i, out[i], old_buf[i])
				break
			}
		}
		alloced, aerr := encode_params(types, values, context.allocator)
		if aerr != .None || len(alloced) != old_n {
			testing.expectf(t, false, "params alloc iter %d err %v", iter, aerr)
			if aerr == .None { delete(alloced) }
			continue
		}
		for i in 0 ..< old_n {
			if alloced[i] != old_buf[i] {
				testing.expectf(t, false, "params alloc iter %d byte %d", iter, i)
				break
			}
		}
		delete(alloced)
		sig := "f(uint256,address)"
		old_sel := function_selector(sig)
		copy(old_call[:4], old_sel[:])
		oldref_seq_types(types, values, old_call[:], 4, .Write, 0)
		call_out, cerr := encode_call_buf(sig, types, values, new_call[:])
		if cerr != .None || len(call_out) != old_n + 4 || call_out[0] != old_sel[0] {
			testing.expectf(t, false, "call buf iter %d err %v", iter, cerr)
			continue
		}
		for i in 0 ..< old_n + 4 {
			if call_out[i] != old_call[i] {
				testing.expectf(t, false, "call buf iter %d byte %d", iter, i)
				break
			}
		}
		// Packed encoder comparison on packed-valid types.
		if oldref_flat_valid(types) {
			for i in 0 ..< len(old_buf) { old_buf[i] = 0xAA; new_buf[i] = 0xAA }
			old_pn := oldref_encode_packed_into(types, values, old_buf[:])
			packed, perr := encode_packed_buf(types, values, new_buf[:])
			if perr != .None || len(packed) != old_pn {
				testing.expectf(t, false, "packed buf iter %d err %v len %d old %d", iter, perr, len(packed), old_pn)
				continue
			}
			for i in 0 ..< old_pn {
				if packed[i] != old_buf[i] {
					testing.expectf(t, false, "packed buf iter %d byte %d %02x != %02x", iter, i, packed[i], old_buf[i])
					break
				}
			}
			palloc, paerr := encode_packed(types, values, context.allocator)
			if paerr != .None || len(palloc) != old_pn {
				testing.expectf(t, false, "packed alloc iter %d err %v", iter, paerr)
			} else {
				for i in 0 ..< old_pn {
					if palloc[i] != old_buf[i] {
						testing.expectf(t, false, "packed alloc iter %d byte %d", iter, i)
						break
					}
				}
			}
			if paerr == .None { delete(palloc) }
		}
	}
}
