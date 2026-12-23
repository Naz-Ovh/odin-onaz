package tx

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"


@(test)
test_hardening_truncated_trailing_and_unsupported :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	kinds := [4]Hard_Kind{.Legacy, .Eip2930, .Eip1559, .Eip7702}
	want_types := [4]Tx_Type{.Legacy, .Eip_2930, .Eip_1559, .Eip_7702}
	for kind, ki in kinds {
		raw := hard_signed_raw(kind)
		defer delete(raw)
		dec, err := signed_tx_decode(raw, tracked)
		testing.expect_value(t, err, Error.None)
		if err == .None {
			testing.expect_value(t, tx_type(dec.tx), want_types[ki])
			signed_tx_destroy(&dec, tracked)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		for cut in 0 ..< len(raw) {
			part, perr := signed_tx_decode(raw[:cut], tracked)
			testing.expectf(t, perr != .None, "%v cut %d accepted", kind, cut)
			if perr == .None {
				signed_tx_destroy(&part, tracked)
			}
			testing.expect_value(t, track.current_memory_allocated, i64(0))
		}
		for extra in ([4]u8{0x00, 0x80, 0xc0, 0x7f}) {
			with_tail := make([]u8, len(raw) + 1, tracked)
			copy(with_tail, raw)
			with_tail[len(raw)] = extra
			part, perr := signed_tx_decode(with_tail, tracked)
			testing.expect_value(t, perr, Error.Trailing_Bytes)
			if perr == .None {
				signed_tx_destroy(&part, tracked)
			}
			delete(with_tail, tracked)
			testing.expect_value(t, track.current_memory_allocated, i64(0))
		}
	}
	_, e4844 := signed_tx_decode([]u8{0x03, 0xc0})
	testing.expect_value(t, e4844, Error.Unsupported_Tx_Type)
	_, e5 := signed_tx_decode([]u8{0x05, 0xc0})
	testing.expect_value(t, e5, Error.Unsupported_Tx_Type)
	_, enil := signed_tx_decode(nil)
	testing.expect_value(t, enil, Error.Invalid_Rlp)
}

@(test)
test_hardening_noncanonical_integers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	cases := []Hard_Case{
		{.Eip2930, 0, []u8{0x81, 0x01}, .Invalid_Rlp},
		{.Eip2930, 0, []u8{0x82, 0x00, 0x01}, .Invalid_Rlp},
		{.Eip2930, 1, []u8{0x00}, .Invalid_Rlp},
		{.Eip2930, 1, []u8{0x82, 0x00, 0x01}, .Invalid_Rlp},
		{.Eip2930, 2, []u8{0x00}, .Invalid_Rlp},
		{.Eip2930, 3, []u8{0x82, 0x00, 0x01}, .Invalid_Rlp},
		{.Eip2930, 5, []u8{0x00}, .Invalid_Rlp},
		{.Eip2930, 8, []u8{0x00}, .Invalid_Rlp},
		{.Eip2930, 8, []u8{0x81, 0x01}, .Invalid_Rlp},
		{.Eip2930, 9, []u8{0x00}, .Invalid_Rlp},
		{.Eip2930, 10, []u8{0xb8, 0x01, 0x02}, .Invalid_Rlp},
		{.Eip1559, 1, []u8{0x00}, .Invalid_Rlp},
		{.Eip1559, 2, []u8{0x81, 0x00}, .Invalid_Rlp},
		{.Eip1559, 10, []u8{0x00}, .Invalid_Rlp},
		{.Eip7702, 11, []u8{0x00}, .Invalid_Rlp},
		{.Legacy, 0, []u8{0x00}, .Invalid_Rlp},
		{.Legacy, 1, []u8{0x82, 0x00, 0x01}, .Invalid_Rlp},
		{.Legacy, 6, []u8{0x82, 0x00, 0x1b}, .Invalid_Rlp},
		{.Legacy, 7, []u8{0x00}, .Invalid_Rlp},
	}
	for c in cases {
		hard_expect_override_err(t, &track, c.kind, c.idx, c.raw, c.want)
	}
}

@(test)
test_hardening_noncanonical_lengths :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	cases := []Hard_Case{
		{.Eip2930, 7, []u8{0xf8, 0x01, 0xc0}, .Invalid_Rlp},
		{.Eip2930, 7, []u8{0xb8, 0x01, 0xc0}, .Invalid_Rlp},
		{.Eip2930, 7, []u8{0xf9, 0x00, 0x01, 0xc0}, .Invalid_Rlp},
		{.Eip2930, 7, []u8{0xf8}, .Invalid_Rlp},
		{.Eip2930, 6, []u8{0xb8, 0x00}, .Invalid_Rlp},
		{.Eip2930, 4, []u8{0x81, 0x04}, .Invalid_Rlp},
		{.Eip1559, 8, []u8{0xf8, 0x01, 0xc0}, .Invalid_Rlp},
		{.Eip7702, 8, []u8{0xb8, 0x01, 0xc0}, .Invalid_Rlp},
	}
	for c in cases {
		hard_expect_override_err(t, &track, c.kind, c.idx, c.raw, c.want)
	}
	addr := hard_addr(0x44)
	long_to := make([]u8, 2 + len(addr))
	long_to[0] = 0xb8
	long_to[1] = u8(len(addr))
	copy(long_to[2:], addr[:])
	defer delete(long_to)
	hard_expect_override_err(t, &track, .Eip2930, 4, long_to, .Invalid_Rlp)
	tracked := mem.tracking_allocator(&track)
	typed_raw := hard_signed_raw(.Eip1559)
	defer delete(typed_raw)
	long_typed := make([]u8, len(typed_raw) + 1, tracked)
	long_typed[0] = typed_raw[0]
	long_typed[1] = 0xf8
	long_typed[2] = u8(len(typed_raw) - 2)
	copy(long_typed[3:], typed_raw[2:])
	_, lerr := signed_tx_decode(long_typed, tracked)
	testing.expect_value(t, lerr, Error.Invalid_Rlp)
	delete(long_typed, tracked)
	legacy_raw := hard_signed_raw(.Legacy)
	defer delete(legacy_raw)
	long_legacy := make([]u8, len(legacy_raw) + 1, tracked)
	long_legacy[0] = 0xf8
	long_legacy[1] = u8(len(legacy_raw) - 1)
	copy(long_legacy[2:], legacy_raw[1:])
	_, gerr := signed_tx_decode(long_legacy, tracked)
	testing.expect_value(t, gerr, Error.Invalid_Rlp)
	delete(long_legacy, tracked)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}


@(test)
test_hardening_malformed_access_lists :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	addr := hard_addr(0x55)
	addr_enc := hard_rlp_bytes(addr[:])
	defer delete(addr_enc)
	addr19 := hard_rlp_bytes(addr[:19])
	defer delete(addr19)
	addr21_buf: [21]u8
	copy(addr21_buf[:], addr[:])
	addr21 := hard_rlp_bytes(addr21_buf[:])
	defer delete(addr21)
	key31_buf: [31]u8
	key31 := hard_rlp_bytes(key31_buf[:])
	defer delete(key31)
	key33_buf: [33]u8
	key33 := hard_rlp_bytes(key33_buf[:])
	defer delete(key33)
	empty_keys := []u8{0xc0}
	bad_key_list := hard_rlp_list([][]u8{key31})
	defer delete(bad_key_list)
	bad_key_list2 := hard_rlp_list([][]u8{key33})
	defer delete(bad_key_list2)
	key_as_list := hard_rlp_list([][]u8{empty_keys})
	defer delete(key_as_list)
	al_bad_key := hard_access_list_one(addr_enc, bad_key_list)
	defer delete(al_bad_key)
	al_bad_key2 := hard_access_list_one(addr_enc, bad_key_list2)
	defer delete(al_bad_key2)
	al_key_list := hard_access_list_one(addr_enc, key_as_list)
	defer delete(al_key_list)
	al_addr19 := hard_access_list_one(addr19, empty_keys)
	defer delete(al_addr19)
	al_addr21 := hard_access_list_one(addr21, empty_keys)
	defer delete(al_addr21)
	al_extra := hard_access_list_one(addr_enc, empty_keys, true)
	defer delete(al_extra)
	al_missing := hard_rlp_list([][]u8{addr_enc})
	defer delete(al_missing)
	al_empty_item := hard_rlp_list([][]u8{empty_keys})
	defer delete(al_empty_item)
	item_string := hard_rlp_bytes([]u8{0x01})
	defer delete(item_string)
	al_item_string := hard_rlp_list([][]u8{item_string})
	defer delete(al_item_string)
	keys_string := hard_rlp_bytes([]u8{0x01, 0x02})
	defer delete(keys_string)
	item_fields := [2][]u8{addr_enc, keys_string}
	item_bad_keys := hard_rlp_list(item_fields[:])
	defer delete(item_bad_keys)
	al_keys_string := hard_rlp_list([][]u8{item_bad_keys})
	defer delete(al_keys_string)
	al_not_list := hard_rlp_bytes([]u8{0x01})
	defer delete(al_not_list)
	al_huge := []u8{0xf8, 0xff}
	hard_expect_override_err(t, &track, .Eip2930, 7, al_addr19, .Invalid_Address)
	hard_expect_override_err(t, &track, .Eip1559, 8, al_addr21, .Invalid_Address)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_bad_key, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip1559, 8, al_bad_key2, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_key_list, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 8, al_addr19, .Invalid_Address)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_extra, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_missing, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_empty_item, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_item_string, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_keys_string, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_not_list, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip2930, 7, al_huge, .Invalid_Rlp)
}


@(test)
test_hardening_malformed_authorizations :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	addr := hard_addr(0x66)
	addr_enc := hard_rlp_bytes(addr[:])
	defer delete(addr_enc)
	addr19 := hard_rlp_bytes(addr[:19])
	defer delete(addr19)
	addr21_buf: [21]u8
	copy(addr21_buf[:], addr[:])
	addr21 := hard_rlp_bytes(addr21_buf[:])
	defer delete(addr21)
	zero := []u8{0x80}
	one := []u8{0x01}
	two := []u8{0x02}
	base := [6][]u8{zero, addr_enc, zero, zero, one, two}
	al_bad_addr := hard_auth_list_one([][]u8{zero, addr19, zero, zero, one, two})
	defer delete(al_bad_addr)
	al_bad_addr2 := hard_auth_list_one([][]u8{zero, addr21, zero, zero, one, two})
	defer delete(al_bad_addr2)
	al_bad_parity := hard_auth_list_one([][]u8{zero, addr_enc, zero, two, one, two})
	defer delete(al_bad_parity)
	al_noncanon_parity := hard_auth_list_one([][]u8{zero, addr_enc, zero, []u8{0x00}, one, two})
	defer delete(al_noncanon_parity)
	al_r0 := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, zero, two})
	defer delete(al_r0)
	al_s0 := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, one, zero})
	defer delete(al_s0)
	al_extra := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, one, two, zero})
	defer delete(al_extra)
	al_missing := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, one})
	defer delete(al_missing)
	al_short_nonce := hard_auth_list_one([][]u8{zero, addr_enc, []u8{0x89, 1, 0, 0, 0, 0, 0, 0, 0, 0}, zero, one, two})
	defer delete(al_short_nonce)
	al_bad_nonce := hard_auth_list_one([][]u8{zero, addr_enc, []u8{0x82, 0x00, 0x01}, zero, one, two})
	defer delete(al_bad_nonce)
	al_bad_chain := hard_auth_list_one([][]u8{[]u8{0x00}, addr_enc, zero, zero, one, two})
	defer delete(al_bad_chain)
	al_rn := hard_rlp_u256(types.SECP256K1_N)
	defer delete(al_rn)
	al_rn_list := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, []u8{0x80}, al_rn})
	defer delete(al_rn_list)
	al_sn := hard_rlp_u256(types.U256_MAX)
	defer delete(al_sn)
	al_sn_list := hard_auth_list_one([][]u8{zero, addr_enc, zero, zero, one, al_sn})
	defer delete(al_sn_list)
	al_empty := []u8{0xc0}
	tuple_string := hard_rlp_bytes([]u8{0x01})
	defer delete(tuple_string)
	al_tuple_string := hard_rlp_list([][]u8{tuple_string})
	defer delete(al_tuple_string)
	al_not_list := hard_rlp_bytes([]u8{0x01})
	defer delete(al_not_list)
	al_valid := hard_auth_list_one(base[:])
	defer delete(al_valid)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_bad_addr, .Invalid_Address)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_bad_addr2, .Invalid_Address)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_bad_parity, .Invalid_V)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_noncanon_parity, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_r0, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_s0, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_extra, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_missing, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_short_nonce, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_bad_nonce, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_bad_chain, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_rn_list, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_sn_list, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_empty, .Invalid_Auth_List)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_tuple_string, .Invalid_Rlp)
	hard_expect_override_err(t, &track, .Eip7702, 9, al_not_list, .Invalid_Rlp)
	_ = al_valid
}

@(test)
test_hardening_large_and_partial_lists :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	addr := hard_addr(0x77)
	item := hard_access_item(addr, 4)
	defer delete(item)
	access_items: [128][]u8
	for i in 0 ..< len(access_items) {
		access_items[i] = item
	}
	big_access := hard_rlp_list(access_items[:])
	defer delete(big_access)
	raw := hard_signed_raw(.Eip1559, 8, big_access)
	defer delete(raw)
	dec, err := signed_tx_decode(raw, tracked)
	testing.expect_value(t, err, Error.None)
	if err == .None {
		if etx, ok := dec.tx.(Eip1559_Tx); ok {
			testing.expect_value(t, len(etx.access_list), 128)
			if len(etx.access_list) > 0 {
				testing.expect_value(t, len(etx.access_list[0].storage_keys), 4)
				testing.expect_value(t, etx.access_list[0].storage_keys[0], hard_key(1))
			}
		} else {
			testing.expect(t, false)
		}
		signed_tx_destroy(&dec, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	addr11 := hard_addr(0x11)
	bad_addr := hard_rlp_bytes(addr11[:19])
	defer delete(bad_addr)
	// Build a 16-item valid prefix plus one malformed tail item.
	partial_items: [17][]u8
	for i in 0 ..< 16 {
		partial_items[i] = item
	}
	bad_only_item := hard_rlp_list([][]u8{bad_addr, []u8{0xc0}})
	defer delete(bad_only_item)
	partial_items[16] = bad_only_item
	partial_access := hard_rlp_list(partial_items[:])
	defer delete(partial_access)
	partial_raw := hard_signed_raw(.Eip2930, 7, partial_access)
	defer delete(partial_raw)
	dec2, err2 := signed_tx_decode(partial_raw, tracked)
	testing.expect_value(t, err2, Error.Invalid_Address)
	if err2 == .None {
		signed_tx_destroy(&dec2, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	tuple := hard_auth_tuple(addr, 0)
	defer delete(tuple)
	auth_items: [64][]u8
	for i in 0 ..< len(auth_items) {
		auth_items[i] = tuple
	}
	big_auth := hard_rlp_list(auth_items[:])
	defer delete(big_auth)
	auth_raw := hard_signed_raw(.Eip7702, 9, big_auth)
	defer delete(auth_raw)
	dec3, err3 := signed_tx_decode(auth_raw, tracked)
	testing.expect_value(t, err3, Error.None)
	if err3 == .None {
		if etx, ok := dec3.tx.(Eip7702_Tx); ok {
			testing.expect_value(t, len(etx.authorization_list), 64)
		} else {
			testing.expect(t, false)
		}
		signed_tx_destroy(&dec3, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	// 16 valid tuples followed by a malformed tuple must free the prefix.
	bad_fields := [6][]u8{
		[]u8{0x80},
		[]u8{0x94, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
		[]u8{0x80}, []u8{0x02}, []u8{0x01}, []u8{0x02},
	}
	bad_tuple := hard_rlp_list(bad_fields[:])
	defer delete(bad_tuple)
	partial_auth_items: [17][]u8
	for i in 0 ..< 16 {
		partial_auth_items[i] = tuple
	}
	partial_auth_items[16] = bad_tuple
	partial_auth := hard_rlp_list(partial_auth_items[:])
	defer delete(partial_auth)
	partial_auth_raw := hard_signed_raw(.Eip7702, 9, partial_auth)
	defer delete(partial_auth_raw)
	dec4, err4 := signed_tx_decode(partial_auth_raw, tracked)
	testing.expect_value(t, err4, Error.Invalid_V)
	if err4 == .None {
		signed_tx_destroy(&dec4, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(test)
test_hardening_signature_boundaries :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	parity_cases := []Hard_Case{
		{.Eip1559, 9, []u8{0x02}, .Invalid_V},
		{.Eip1559, 9, []u8{0x7f}, .Invalid_V},
		{.Eip1559, 9, []u8{0x00}, .Invalid_Rlp},
		{.Eip1559, 9, []u8{0x81, 0x01}, .Invalid_Rlp},
		{.Eip1559, 9, []u8{0x82, 0x01, 0x00}, .Invalid_V},
		{.Eip1559, 9, []u8{0xc0}, .Invalid_Rlp},
		{.Legacy, 6, []u8{0x80}, .Invalid_V},
		{.Legacy, 6, []u8{0x01}, .Invalid_V},
		{.Legacy, 6, []u8{0x02}, .Invalid_V},
		{.Legacy, 6, []u8{0x1a}, .Invalid_V},
		{.Legacy, 6, []u8{0x1d}, .Invalid_V},
		{.Legacy, 6, []u8{0x22}, .Invalid_V},
		{.Legacy, 6, []u8{0x89, 1, 0, 0, 0, 0, 0, 0, 0, 0}, .Invalid_V},
	}
	for c in parity_cases {
		hard_expect_override_err(t, &track, c.kind, c.idx, c.raw, c.want)
	}
	legacy_ok := [4]u64{27, 28, 35, 36}
	for v in legacy_ok {
		venc := hard_rlp_u64(v)
		raw := hard_signed_raw(.Legacy, 6, venc)
		tracked := mem.tracking_allocator(&track)
		dec, err := signed_tx_decode(raw, tracked)
		testing.expectf(t, err == .None, "legacy v=%d rejected: %v", v, err)
		if err == .None {
			signed_tx_destroy(&dec, tracked)
		}
		delete(raw)
		delete(venc)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
	}
	r0 := []u8{0x80}
	hard_expect_override_err(t, &track, .Eip1559, 10, r0, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip1559, 11, r0, .Invalid_Signature)
	rn := types.SECP256K1_N
	rn_enc := hard_rlp_u256(rn)
	defer delete(rn_enc)
	hard_expect_override_err(t, &track, .Eip1559, 10, rn_enc, .Invalid_Signature)
	hard_expect_override_err(t, &track, .Eip1559, 11, rn_enc, .Invalid_Signature)
	max_enc := hard_rlp_u256(types.U256_MAX)
	defer delete(max_enc)
	hard_expect_override_err(t, &track, .Eip1559, 10, max_enc, .Invalid_Signature)
	high_s, herr := types.u256_checked_sub(types.SECP256K1_N, types.u256_from_u64(1))
	testing.expect_value(t, herr, types.Error.None)
	high_s_enc := hard_rlp_u256(high_s)
	defer delete(high_s_enc)
	high_raw := hard_signed_raw(.Eip1559, 11, high_s_enc)
	defer delete(high_raw)
	tracked := mem.tracking_allocator(&track)
	dec, derr := signed_tx_decode(high_raw, tracked)
	testing.expect_value(t, derr, Error.None)
	if derr == .None {
		testing.expect_value(t, dec.signature.s, high_s)
		testing.expect(t, !types.signature_is_low_s(dec.signature))
		if secp256k1.SECP256K1_SUPPORTED {
			ctx, cerr := secp256k1.context_create()
			testing.expect_value(t, cerr, secp256k1.Error.None)
			if cerr == .None {
				_, rerr := signed_tx_recover_sender(&ctx, dec, tracked)
				testing.expect_value(t, rerr, Error.High_S)
				secp256k1.context_destroy(&ctx)
			}
		}
		signed_tx_destroy(&dec, tracked)
	}
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}


@(test)
test_hardening_oom_failure_injection :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	addr := hard_addr(0x33)
	keys_storage: [3][2]types.Hash
	access: [3]Access_List_Item
	for i in 0 ..< len(access) {
		keys_storage[i][0] = hard_key(u8(i + 1))
		keys_storage[i][1] = hard_key(u8(i + 10))
		access[i] = Access_List_Item{
			address      = addr,
			storage_keys = keys_storage[i][:],
		}
	}
	auths: [2]Signed_Authorization
	for i in 0 ..< len(auths) {
		auths[i] = Signed_Authorization{
			auth = Authorization{
				chain_id = types.u256_from_u64(u64(i + 1)),
				address  = addr,
				nonce    = u64(i),
			},
			signature = types.Signature{
				r        = types.u256_from_u64(u64(i + 1)),
				s        = types.u256_from_u64(u64(i + 2)),
				y_parity = u8(i & 1),
			},
		}
	}
	sig := types.Signature{r = types.u256_from_u64(1), s = types.u256_from_u64(2), y_parity = 1}
	inputs := [4]Signed_Tx{
		{
			tx = Legacy_Tx{
				chain_id  = 1,
				nonce     = 7,
				gas_price = types.u256_from_u64(9),
				gas_limit = 21000,
				to        = addr,
				value     = types.u256_from_u64(11),
				input     = []u8{0x01, 0x02, 0x03},
			},
			signature = sig,
		},
		{
			tx = Eip2930_Tx{
				chain_id    = 1,
				nonce       = 7,
				gas_price   = types.u256_from_u64(9),
				gas_limit   = 21000,
				to          = addr,
				value       = types.u256_from_u64(11),
				input       = []u8{0x01, 0x02, 0x03},
				access_list = access[:],
			},
			signature = sig,
		},
		{
			tx = Eip1559_Tx{
				chain_id                 = 1,
				nonce                    = 7,
				max_priority_fee_per_gas = types.u256_from_u64(1),
				max_fee_per_gas          = types.u256_from_u64(9),
				gas_limit                = 21000,
				to                       = addr,
				value                    = types.u256_from_u64(11),
				input                    = []u8{0x01, 0x02, 0x03},
				access_list              = access[:],
			},
			signature = sig,
		},
		{
			tx = Eip7702_Tx{
				chain_id                 = 1,
				nonce                    = 7,
				max_priority_fee_per_gas = types.u256_from_u64(1),
				max_fee_per_gas          = types.u256_from_u64(9),
				gas_limit                = 21000,
				to                       = addr,
				value                    = types.u256_from_u64(11),
				input                    = []u8{0x01, 0x02, 0x03},
				access_list              = access[:],
				authorization_list       = auths[:],
			},
			signature = sig,
		},
	}
	for stx in inputs {
		raw, err := signed_tx_encode(stx)
		testing.expect_value(t, err, Error.None)
		if err == .None {
			hard_oom_sweep(t, &track, raw)
			delete(raw)
		}
	}
}

@(test)
test_hardening_malformed_corpus_replay :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	corpus := [][]u8{
		nil,
		[]u8{},
		[]u8{0x00},
		[]u8{0x01},
		[]u8{0x02},
		[]u8{0x04},
		[]u8{0x03, 0xc0},
		[]u8{0x05, 0xc0},
		[]u8{0x7f, 0xc0},
		[]u8{0xc0},
		[]u8{0xc1, 0x80},
		[]u8{0xc1, 0xc0},
		[]u8{0xf8, 0xff},
		[]u8{0xf8, 0x00},
		[]u8{0xbf, 0xff},
		[]u8{0xff, 0x01, 0x02},
		[]u8{0x01, 0x80},
		[]u8{0x01, 0xc0, 0x80},
		[]u8{0x02, 0xf8, 0x0e},
		[]u8{0x02, 0xce, 0x01, 0x80},
		[]u8{0x04, 0xc0, 0x80},
		[]u8{0x01, 0xcd, 0x01, 0x00, 0x80, 0x80, 0x82, 0x52, 0x08, 0x80, 0x80, 0x80, 0xc0, 0x80, 0x01, 0x02},
		[]u8{0x04, 0xf8, 0x01, 0xc0},
	}
	for raw in corpus {
		mem.tracking_allocator_reset(&track)
		d1, e1 := signed_tx_decode(raw, tracked)
		if e1 == .None {
			signed_tx_destroy(&d1, tracked)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		mem.tracking_allocator_reset(&track)
		d2, e2 := signed_tx_decode(raw, tracked)
		if e2 == .None {
			signed_tx_destroy(&d2, tracked)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, e1, e2)
		testing.expect(t, e1 != .None)
	}
}

@(test)
test_hardening_generated_corpus_replay :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	seed: u64 = 0x9e3779b97f4a7c15
	leaders := [8]u8{0x01, 0x02, 0x04, 0xc0, 0xd0, 0xf8, 0xf9, 0xff}
	for _ in 0 ..< 256 {
		seed = seed * 6364136223846793005 + 1442695040888963407
		n := int((seed >> 58) + 1)
		buf: [66]u8
		seed = seed * 6364136223846793005 + 1442695040888963407
		buf[0] = leaders[int(seed >> 61) & 7]
		for j in 1 ..< n {
			seed = seed * 6364136223846793005 + 1442695040888963407
			buf[j] = u8(seed >> 56)
		}
		mem.tracking_allocator_reset(&track)
		d1, e1 := signed_tx_decode(buf[:n], tracked)
		if e1 == .None {
			signed_tx_destroy(&d1, tracked)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		mem.tracking_allocator_reset(&track)
		d2, e2 := signed_tx_decode(buf[:n], tracked)
		if e2 == .None {
			signed_tx_destroy(&d2, tracked)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, e1, e2)
	}
}
