package tx

import "core:mem"
import "core:testing"
import types "onaz:chain/evm/types"

// Allocation, caller-buffer, dirty/short-buffer, large-payload, failure,
// and byte-fixture checks for EIP-2718 transaction encoding.

@(test)
test_encode_allocation_and_buffers :: proc(t: ^testing.T) {
	f: Enc_Fixtures
	enc_fixtures_init(&f)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	// Owned encoding makes one exact-size allocation for every envelope.
	for tx_case in f.unsigned[:f.unsigned_n] {
		want := enc_ref_unsigned(tx_case)
		defer delete(want)
		mem.tracking_allocator_reset(&track)
		out, err := tx_encode_unsigned(tx_case, tracked)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, track.total_memory_allocated, i64(len(out)))
		testing.expect_value(t, track.current_memory_allocated, i64(len(out)))
		testing.expect_value(t, track.peak_memory_allocated, i64(len(out)))
		delete(out, tracked)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	for signed_case in f.signed[:f.signed_n] {
		want := enc_ref_signed(signed_case)
		defer delete(want)
		mem.tracking_allocator_reset(&track)
		out, err := signed_tx_encode(signed_case, tracked)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, track.total_memory_allocated, i64(len(out)))
		testing.expect_value(t, track.current_memory_allocated, i64(len(out)))
		testing.expect_value(t, track.peak_memory_allocated, i64(len(out)))
		delete(out, tracked)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}

	// Caller buffers allocate nothing; dirty trailing bytes stay untouched,
	// and short buffers leave the destination untouched.
	mem.tracking_allocator_reset(&track)
	buf: [4096]u8
	for tx_case in f.unsigned[:f.unsigned_n] {
		want := enc_ref_unsigned(tx_case)
		defer delete(want)
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		old_alloc := context.allocator
		context.allocator = tracked
		out, err := tx_encode_unsigned_buf(tx_case, buf[:])
		context.allocator = old_alloc
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xA5))
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		context.allocator = tracked
		short, serr := tx_encode_unsigned_buf(tx_case, buf[:len(want) - 1])
		empty, eerr := tx_encode_unsigned_buf(tx_case, nil)
		context.allocator = old_alloc
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
		testing.expect(t, short == nil)
		testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
		testing.expect_value(t, eerr, Error.Buffer_Too_Small)
		testing.expect(t, empty == nil)
	}
	for signed_case in f.signed[:f.signed_n] {
		want := enc_ref_signed(signed_case)
		defer delete(want)
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		old_alloc := context.allocator
		context.allocator = tracked
		out, err := signed_tx_encode_buf(signed_case, buf[:])
		context.allocator = old_alloc
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xA5))
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		context.allocator = tracked
		short, serr := signed_tx_encode_buf(signed_case, buf[:len(want) - 1])
		empty, eerr := signed_tx_encode_buf(signed_case, nil)
		context.allocator = old_alloc
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
		testing.expect(t, short == nil)
		testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
		testing.expect_value(t, eerr, Error.Buffer_Too_Small)
		testing.expect(t, empty == nil)
	}
	testing.expect_value(t, track.total_allocation_count, i64(0))
	testing.expect_value(t, track.total_memory_allocated, i64(0))
	testing.expect_value(t, track.current_memory_allocated, i64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_encode_byte_fixtures_and_roundtrip :: proc(t: ^testing.T) {
	f: Enc_Fixtures
	enc_fixtures_init(&f)
	for tx_case in f.unsigned[:f.unsigned_n] {
		want := enc_ref_unsigned(tx_case)
		defer delete(want)
		owned, err := tx_encode_unsigned(tx_case)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(owned, want))
		buf := make([]u8, len(want) + 8)
		defer delete(buf)
		for i in 0 ..< len(buf) {
			buf[i] = 0x5A
		}
		written, berr := tx_encode_unsigned_buf(tx_case, buf[:])
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, enc_bytes_eq(written, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0x5A))
		delete(owned)
	}
	for signed_case, i in f.signed[:f.signed_n] {
		want := enc_ref_signed(signed_case)
		defer delete(want)
		owned, err := signed_tx_encode(signed_case)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(owned, want))
		buf := make([]u8, len(want) + 8)
		defer delete(buf)
		for j in 0 ..< len(buf) {
			buf[j] = 0x5A
		}
		written, berr := signed_tx_encode_buf(signed_case, buf[:])
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, enc_bytes_eq(written, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0x5A))
		delete(owned)
		if f.signed_skip_decode[i] {
			continue
		}
		decoded, derr := signed_tx_decode(want)
		testing.expect_value(t, derr, Error.None)
		raw, rerr := signed_tx_encode(decoded)
		testing.expect_value(t, rerr, Error.None)
		testing.expect(t, enc_bytes_eq(raw, want))
		delete(raw)
		signed_tx_destroy(&decoded)
	}
}

@(test)
test_encode_large_payload :: proc(t: ^testing.T) {
	f: Enc_Fixtures
	enc_fixtures_init(&f)
	large := make([]u8, 70_000)
	defer delete(large)
	for i in 0 ..< len(large) {
		large[i] = u8((i * 29 + 7) & 0xff)
	}
	access_items := make([]Access_List_Item, 16)
	defer delete(access_items)
	keys := make([][16]types.Hash, 16)
	defer delete(keys)
	for i in 0 ..< 16 {
		for j in 0 ..< 16 {
			keys[i][j] = enc_hash(u8(i * 16 + j))
		}
	}
	key_slices := make([][]types.Hash, 16)
	defer delete(key_slices)
	for i in 0 ..< 16 {
		key_slices[i] = keys[i][:]
		access_items[i] = Access_List_Item{
			address = enc_addr(u8(i)),
			storage_keys = key_slices[i],
		}
	}
	auth_list := make([]Signed_Authorization, 16)
	defer delete(auth_list)
	for i in 0 ..< 16 {
		auth_list[i] = Signed_Authorization{
			auth = Authorization{
				chain_id = types.u256_from_u64(u64(i + 1)),
				address = enc_addr(u8(i + 1)),
				nonce = u64(i),
			},
			signature = types.Signature{
				r = types.u256_from_u64(u64(i + 1)),
				s = types.u256_from_u64(u64(i + 2)),
				y_parity = u8(i & 1),
			},
		}
	}

	sig := types.Signature{
		r = types.u256_from_u64(1),
		s = types.u256_from_u64(2),
		y_parity = 1,
	}
	big_unsigned := []Tx{
		Legacy_Tx{
			chain_id = 1,
			gas_price = types.u256_from_u64(1),
			gas_limit = 21000,
			to = enc_addr(0x11),
			input = large,
		},
		Eip2930_Tx{
			chain_id = 1,
			gas_limit = 21000,
			to = enc_addr(0x22),
			input = large,
			access_list = access_items,
		},
		Eip1559_Tx{
			chain_id = 1,
			gas_limit = 21000,
			to = enc_addr(0x33),
			input = large,
			access_list = access_items,
		},
		Eip7702_Tx{
			chain_id = 1,
			gas_limit = 21000,
			to = enc_addr(0x44),
			input = large,
			access_list = access_items,
			authorization_list = auth_list,
		},
	}
	big_signed := []Signed_Tx{
		{
			tx = Legacy_Tx{
				chain_id = 1,
				gas_price = types.u256_from_u64(1),
				gas_limit = 21000,
				to = enc_addr(0x11),
				input = large,
			},
			signature = sig,
		},
		{
			tx = Eip2930_Tx{
				chain_id = 1,
				gas_limit = 21000,
				to = enc_addr(0x22),
				input = large,
				access_list = access_items,
			},
			signature = sig,
		},
		{
			tx = Eip1559_Tx{
				chain_id = 1,
				gas_limit = 21000,
				to = enc_addr(0x33),
				input = large,
				access_list = access_items,
			},
			signature = sig,
		},
		{
			tx = Eip7702_Tx{
				chain_id = 1,
				gas_limit = 21000,
				to = enc_addr(0x44),
				input = large,
				access_list = access_items,
				authorization_list = auth_list,
			},
			signature = sig,
		},
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)

	buf := make([]u8, len(large) + 32768)
	defer delete(buf)
	for tx_case in big_unsigned {
		want := enc_ref_unsigned(tx_case)
		defer delete(want)
		testing.expect(t, len(want) > len(large))
		mem.tracking_allocator_reset(&track)
		owned, err := tx_encode_unsigned(tx_case, tracked)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(owned, want))
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, track.total_memory_allocated, i64(len(owned)))
		delete(owned, tracked)
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		mem.tracking_allocator_reset(&track)
		old_alloc := context.allocator
		context.allocator = tracked
		out, berr := tx_encode_unsigned_buf(tx_case, buf[:])
		context.allocator = old_alloc
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xA5))
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		context.allocator = tracked
		short, serr := tx_encode_unsigned_buf(tx_case, buf[:len(want) - 1])
		context.allocator = old_alloc
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
		testing.expect(t, short == nil)
		testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
		testing.expect_value(t, track.total_allocation_count, i64(0))
		testing.expect_value(t, track.total_memory_allocated, i64(0))
	}
	for signed_case in big_signed {
		want := enc_ref_signed(signed_case)
		defer delete(want)
		mem.tracking_allocator_reset(&track)
		owned, err := signed_tx_encode(signed_case, tracked)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, enc_bytes_eq(owned, want))
		testing.expect_value(t, track.total_allocation_count, i64(1))
		testing.expect_value(t, track.total_memory_allocated, i64(len(owned)))
		delete(owned, tracked)
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		mem.tracking_allocator_reset(&track)
		old_alloc := context.allocator
		context.allocator = tracked
		out, berr := signed_tx_encode_buf(signed_case, buf[:])
		context.allocator = old_alloc
		testing.expect_value(t, berr, Error.None)
		testing.expect(t, enc_bytes_eq(out, want))
		testing.expect(t, enc_all_sentinel(buf[len(want):], 0xA5))
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		context.allocator = tracked
		short, serr := signed_tx_encode_buf(signed_case, buf[:len(want) - 1])
		context.allocator = old_alloc
		testing.expect_value(t, serr, Error.Buffer_Too_Small)
		testing.expect(t, short == nil)
		testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
		testing.expect_value(t, track.total_allocation_count, i64(0))
		testing.expect_value(t, track.total_memory_allocated, i64(0))
	}
	large_raw := enc_ref_signed(big_signed[2])
	defer delete(large_raw)
	decoded, derr := signed_tx_decode(large_raw)
	testing.expect_value(t, derr, Error.None)
	if dtx, is_1559 := decoded.tx.(Eip1559_Tx); is_1559 {
		testing.expect(t, enc_bytes_eq(dtx.input, large))
		testing.expect_value(t, len(dtx.access_list), 16)
	} else {
		testing.expect(t, false)
	}
	signed_tx_destroy(&decoded)
	testing.expect_value(t, track.current_memory_allocated, i64(0))
}

@(private)
enc_fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	_ = data
	_ = size
	_ = alignment
	_ = old_memory
	_ = old_size
	_ = loc
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		return nil, .Out_Of_Memory
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_encode_failures_and_buffer_errors :: proc(t: ^testing.T) {
	f: Enc_Fixtures
	enc_fixtures_init(&f)
	bad_sig := types.Signature{
		r = types.u256_from_u64(1),
		s = types.u256_from_u64(2),
		y_parity = 2,
	}
	bad_signed := []Signed_Tx{
		{tx = Legacy_Tx{gas_limit = 21000}, signature = bad_sig},
		{tx = Eip2930_Tx{chain_id = 1, gas_limit = 21000}, signature = bad_sig},
		{tx = Eip1559_Tx{chain_id = 1, gas_limit = 21000}, signature = bad_sig},
		{tx = Eip7702_Tx{chain_id = 1, gas_limit = 21000, to = enc_addr(0x11)}, signature = bad_sig},
	}
	bad_auth := f.auth_list[0]
	bad_auth.signature.y_parity = 2
	bad_auth_list := []Signed_Authorization{bad_auth}
	bad_7702 := Eip7702_Tx{
		chain_id = 1,
		gas_limit = 21000,
		to = enc_addr(0x11),
		authorization_list = bad_auth_list,
	}
	chain_overflow := Signed_Tx{
		tx = Legacy_Tx{chain_id = max(u64), gas_limit = 21000},
		signature = types.Signature{r = types.u256_from_u64(1), s = types.u256_from_u64(2), y_parity = 0},
	}

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	buf: [256]u8
	for signed_case in bad_signed {
		mem.tracking_allocator_reset(&track)
		out, err := signed_tx_encode(signed_case, tracked)
		testing.expect_value(t, err, Error.Invalid_V)
		testing.expect(t, out == nil)
		testing.expect_value(t, track.total_allocation_count, i64(0))
		for i in 0 ..< len(buf) {
			buf[i] = 0xA5
		}
		bout, berr := signed_tx_encode_buf(signed_case, buf[:])
		testing.expect_value(t, berr, Error.Invalid_V)
		testing.expect(t, bout == nil)
		testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
	}
	mem.tracking_allocator_reset(&track)
	uout, uerr := tx_encode_unsigned(bad_7702, tracked)
	testing.expect_value(t, uerr, Error.Invalid_V)
	testing.expect(t, uout == nil)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	for i in 0 ..< len(buf) {
		buf[i] = 0xA5
	}
	ubuf, uerr2 := tx_encode_unsigned_buf(bad_7702, buf[:])
	testing.expect_value(t, uerr2, Error.Invalid_V)
	testing.expect(t, ubuf == nil)
	testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
	unil, unil_err := tx_encode_unsigned_buf(bad_7702, nil)
	testing.expect_value(t, unil_err, Error.Invalid_V)
	testing.expect(t, unil == nil)
	mem.tracking_allocator_reset(&track)
	cout, cerr := signed_tx_encode(chain_overflow, tracked)
	testing.expect_value(t, cerr, Error.Invalid_Chain_Id)
	testing.expect(t, cout == nil)
	testing.expect_value(t, track.total_allocation_count, i64(0))
	for i in 0 ..< len(buf) {
		buf[i] = 0xA5
	}
	cbuf, cerr2 := signed_tx_encode_buf(chain_overflow, buf[:])
	testing.expect_value(t, cerr2, Error.Invalid_Chain_Id)
	testing.expect(t, cbuf == nil)
	testing.expect(t, enc_all_sentinel(buf[:], 0xA5))
	cnil, cnil_err := signed_tx_encode_buf(chain_overflow, nil)
	testing.expect_value(t, cnil_err, Error.Invalid_Chain_Id)
	testing.expect(t, cnil == nil)

	// Allocation failure propagates as Alloc_Failed with no owned result.
	fail_alloc := mem.Allocator{procedure = enc_fail_alloc_proc}
	out, oerr := signed_tx_encode(f.signed[0], fail_alloc)
	testing.expect_value(t, oerr, Error.Alloc_Failed)
	testing.expect(t, out == nil)
	uout2, oerr2 := tx_encode_unsigned(f.unsigned[0], fail_alloc)
	testing.expect_value(t, oerr2, Error.Alloc_Failed)
	testing.expect(t, uout2 == nil)
}
