package tx

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"
import rlp "onaz:encoding/rlp"

// Hardening tests: malformed RLP, boundary fields, oversized lists,
// deterministic corpus replay, and allocation-failure cleanup.

@(private)
Hard_Kind :: enum {
	Legacy,
	Eip2930,
	Eip1559,
	Eip7702,
}

@(private)
Hard_Case :: struct {
	kind: Hard_Kind,
	idx:  int,
	raw:  []u8,
	want: Error,
}

@(private)
Hard_Fail_State :: struct {
	track:   ^mem.Tracking_Allocator,
	fail_at: int,
	used:    int,
}

@(private)
hard_addr :: proc(b: u8) -> types.Address {
	out: types.Address
	for i in 0 ..< 20 {
		out[i] = b + u8(i)
	}
	return out
}

@(private)
hard_key :: proc(seed: u8) -> types.Hash {
	out: types.Hash
	for i in 0 ..< 32 {
		out[i] = seed + u8(i * 3)
	}
	return out
}

@(private)
hard_enc_owned :: proc(e: ^rlp.Encoder) -> []u8 {
	src := rlp.encoder_bytes(e)
	out := make([]u8, len(src))
	copy(out, src)
	return out
}

@(private)
hard_rlp_bytes :: proc(data: []u8) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	_ = rlp.encode_bytes(&e, data)
	return hard_enc_owned(&e)
}

@(private)
hard_rlp_u64 :: proc(v: u64) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	_ = rlp.encode_u64(&e, v)
	return hard_enc_owned(&e)
}

@(private)
hard_rlp_u256 :: proc(v: types.U256) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	_ = rlp.encode_u256_limbs(&e, v.limbs)
	return hard_enc_owned(&e)
}

@(private)
hard_rlp_list :: proc(items: [][]u8) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	for item in items {
		_ = rlp.encode_raw(&e, item)
	}
	_ = rlp.list_end(&e, mark)
	return hard_enc_owned(&e)
}

@(private)
hard_encode_field :: proc(e: ^rlp.Encoder, kind: Hard_Kind, idx: int) {
	addr := hard_addr(0x44)
	one := types.u256_from_u64(1).limbs
	two := types.u256_from_u64(2).limbs
	switch kind {
	case .Legacy:
		switch idx {
		case 0: _ = rlp.encode_u64(e, 0)
		case 1: _ = rlp.encode_u256_limbs(e, {})
		case 2: _ = rlp.encode_u64(e, 21000)
		case 3: _ = rlp.encode_bytes(e, addr[:])
		case 4: _ = rlp.encode_u256_limbs(e, {})
		case 5: _ = rlp.encode_bytes(e, nil)
		case 6: _ = rlp.encode_u64(e, 27)
		case 7: _ = rlp.encode_u256_limbs(e, one)
		case 8: _ = rlp.encode_u256_limbs(e, two)
		}
	case .Eip2930:
		switch idx {
		case 0: _ = rlp.encode_u64(e, 1)
		case 1: _ = rlp.encode_u64(e, 0)
		case 2: _ = rlp.encode_u256_limbs(e, {})
		case 3: _ = rlp.encode_u64(e, 21000)
		case 4: _ = rlp.encode_bytes(e, addr[:])
		case 5: _ = rlp.encode_u256_limbs(e, {})
		case 6: _ = rlp.encode_bytes(e, nil)
		case 7:
			mark := rlp.list_begin(e)
			_ = rlp.list_end(e, mark)
		case 8: _ = rlp.encode_u8(e, 0)
		case 9: _ = rlp.encode_u256_limbs(e, one)
		case 10: _ = rlp.encode_u256_limbs(e, two)
		}
	case .Eip1559:
		switch idx {
		case 0: _ = rlp.encode_u64(e, 1)
		case 1: _ = rlp.encode_u64(e, 0)
		case 2: _ = rlp.encode_u256_limbs(e, {})
		case 3: _ = rlp.encode_u256_limbs(e, {})
		case 4: _ = rlp.encode_u64(e, 21000)
		case 5: _ = rlp.encode_bytes(e, addr[:])
		case 6: _ = rlp.encode_u256_limbs(e, {})
		case 7: _ = rlp.encode_bytes(e, nil)
		case 8:
			mark := rlp.list_begin(e)
			_ = rlp.list_end(e, mark)
		case 9: _ = rlp.encode_u8(e, 0)
		case 10: _ = rlp.encode_u256_limbs(e, one)
		case 11: _ = rlp.encode_u256_limbs(e, two)
		}
	case .Eip7702:
		switch idx {
		case 0: _ = rlp.encode_u64(e, 1)
		case 1: _ = rlp.encode_u64(e, 0)
		case 2: _ = rlp.encode_u256_limbs(e, {})
		case 3: _ = rlp.encode_u256_limbs(e, {})
		case 4: _ = rlp.encode_u64(e, 21000)
		case 5: _ = rlp.encode_bytes(e, addr[:])
		case 6: _ = rlp.encode_u256_limbs(e, {})
		case 7: _ = rlp.encode_bytes(e, nil)
		case 8:
			mark := rlp.list_begin(e)
			_ = rlp.list_end(e, mark)
		case 9:
			amark := rlp.list_begin(e)
			imark := rlp.list_begin(e)
			_ = rlp.encode_u256_limbs(e, one)
			_ = rlp.encode_bytes(e, addr[:])
			_ = rlp.encode_u64(e, 0)
			_ = rlp.encode_u8(e, 0)
			_ = rlp.encode_u256_limbs(e, one)
			_ = rlp.encode_u256_limbs(e, two)
			_ = rlp.list_end(e, imark)
			_ = rlp.list_end(e, amark)
		case 10: _ = rlp.encode_u8(e, 0)
		case 11: _ = rlp.encode_u256_limbs(e, one)
		case 12: _ = rlp.encode_u256_limbs(e, two)
		}
	}
}

@(private)
hard_signed_raw :: proc(kind: Hard_Kind, override_idx := -1, override_raw: []u8 = nil) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	mark := rlp.list_begin(&e)
	nfields := 9
	ty: u8 = 0
	switch kind {
	case .Legacy:
	case .Eip2930:
		nfields = 11
		ty = 0x01
	case .Eip1559:
		nfields = 12
		ty = 0x02
	case .Eip7702:
		nfields = 13
		ty = 0x04
	}
	for i in 0 ..< nfields {
		if i == override_idx {
			_ = rlp.encode_raw(&e, override_raw)
		} else {
			hard_encode_field(&e, kind, i)
		}
	}
	_ = rlp.list_end(&e, mark)
	body := hard_enc_owned(&e)
	if ty == 0 {
		return body
	}
	out := make([]u8, len(body) + 1)
	out[0] = ty
	copy(out[1:], body)
	delete(body)
	return out
}

@(private)
hard_access_item :: proc(addr: types.Address, key_count: int) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	a := addr
	imark := rlp.list_begin(&e)
	_ = rlp.encode_bytes(&e, a[:])
	kmark := rlp.list_begin(&e)
	for k in 0 ..< key_count {
		key := hard_key(u8(k + 1))
		_ = rlp.encode_bytes(&e, key[:])
	}
	_ = rlp.list_end(&e, kmark)
	_ = rlp.list_end(&e, imark)
	return hard_enc_owned(&e)
}

@(private)
hard_auth_tuple :: proc(addr: types.Address, parity: u8) -> []u8 {
	e: rlp.Encoder
	_ = rlp.encoder_init(&e)
	defer rlp.encoder_destroy(&e)
	a := addr
	mark := rlp.list_begin(&e)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.encode_bytes(&e, a[:])
	_ = rlp.encode_u64(&e, 7)
	_ = rlp.encode_u8(&e, parity)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(1).limbs)
	_ = rlp.encode_u256_limbs(&e, types.u256_from_u64(2).limbs)
	_ = rlp.list_end(&e, mark)
	return hard_enc_owned(&e)
}

@(private)
hard_expect_override_err :: proc(
	t: ^testing.T,
	track: ^mem.Tracking_Allocator,
	kind: Hard_Kind,
	idx: int,
	override_raw: []u8,
	want: Error,
) {
	raw := hard_signed_raw(kind, idx, override_raw)
	defer delete(raw)
	tracked := mem.tracking_allocator(track)
	dec, err := signed_tx_decode(raw, tracked)
	testing.expect_value(t, err, want)
	if err == .None {
		signed_tx_destroy(&dec, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}


@(private)
hard_access_list_one :: proc(addr_enc, keys_raw: []u8, extra: bool = false) -> []u8 {
	fields: [3][]u8
	fields[0] = addr_enc
	fields[1] = keys_raw
	n := 2
	if extra {
		fields[2] = []u8{0x80}
		n = 3
	}
	item := hard_rlp_list(fields[:n])
	defer delete(item)
	return hard_rlp_list([][]u8{item})
}


@(private)
hard_auth_list_one :: proc(fields: [][]u8) -> []u8 {
	tuple := hard_rlp_list(fields)
	defer delete(tuple)
	return hard_rlp_list([][]u8{tuple})
}


@(private)
hard_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Hard_Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		if st.used >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		st.used += 1
	}
	return mem.tracking_allocator_proc(st.track, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
hard_oom_sweep :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, raw: []u8) {
	saw_oom := false
	saw_ok := false
	for fail_at in 0 ..< 256 {
		mem.tracking_allocator_reset(track)
		st := Hard_Fail_State{track = track, fail_at = fail_at}
		fa := mem.Allocator{procedure = hard_fail_alloc_proc, data = &st}
		dec, err := signed_tx_decode(raw, fa)
		if err == .None {
			saw_ok = true
			signed_tx_destroy(&dec, fa)
		} else if err == .Alloc_Failed {
			saw_oom = true
		} else {
			testing.expectf(t, false, "unexpected error %v at fail_at %d", err, fail_at)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		if saw_ok {
			break
		}
	}
	testing.expect(t, saw_oom)
	testing.expect(t, saw_ok)
}
