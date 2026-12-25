package evm_frame_tx

import "core:mem"
import "core:testing"

@(private)
Fail_State :: struct {
	track:   ^mem.Tracking_Allocator,
	fail_at: int,
	used:    int,
}

@(private)
fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		if st.used >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		st.used += 1
	}
	return mem.tracking_allocator_proc(st.track, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
make_fail_allocator :: proc(st: ^Fail_State) -> mem.Allocator {
	return mem.Allocator{procedure = fail_alloc_proc, data = st}
}

@(private)
expect_decode_error :: proc(t: ^testing.T, raw: []u8, want: Error, name: string) {
	_, err := decode(raw)
	if err != want {
		testing.expectf(t, false, "%s: decode got %v want %v", name, err, want)
	}
}

@(test)
test_decode_structure_errors :: proc(t: ^testing.T) {
	valid := test_valid_decode_raw(context.allocator)
	defer delete(valid)
	tx, err := decode(valid)
	if err != .None {
		testing.expectf(t, false, "valid decode: %v", err)
		return
	}
	testing.expect_value(t, validate(&tx), Error.None)
	destroy(&tx)
	expect_decode_error(t, nil, .Invalid_Rlp, "decode")
	bad_type := make([]u8, len(valid), context.allocator)
	defer delete(bad_type)
	copy(bad_type, valid)
	bad_type[0] = 0x05
	expect_decode_error(t, bad_type, .Invalid_Tx_Type, "decode")
	with_tail := make([]u8, len(valid) + 1, context.allocator)
	defer delete(with_tail)
	copy(with_tail, valid)
	with_tail[len(valid)] = 0x00
	expect_decode_error(t, with_tail, .Trailing_Bytes, "decode")
	for cut in 0 ..< len(valid) {
		_, cerr := decode(valid[:cut])
		if cerr == .None {
			testing.expectf(t, false, "accepted truncated input at %d", cut)
		}
	}
	noncanon_items := [2][]u8{{0x81, 0x01}, {0x82, 0x00, 0x01}}
	for item in noncanon_items {
		raw := test_raw_from_parts(Raw_Parts{nonce = item}, context.allocator)
		_, nerr := decode(raw)
		if nerr != .Invalid_Rlp {
			testing.expectf(t, false, "noncanonical nonce: %v", nerr)
		}
		delete(raw)
	}
	fee0: [9]u8 = ---
	fee1: [9]u8 = ---
	fee2: [9]u8 = ---
	fee_items := [3][]u8{
		test_write_u64_item(fee0[:], 0),
		test_write_u64_item(fee1[:], 0),
		test_write_u64_item(fee2[:], 0),
	}
	fees_buf: [16]u8 = ---
	fees_list := test_write_list_raw(fees_buf[:], fee_items[:])
	raw_fees := test_raw_from_parts(Raw_Parts{fees = fees_list}, context.allocator)
	defer delete(raw_fees)
	expect_decode_error(t, raw_fees, .Invalid_Item_Count, "decode")
	frame_extra := [10]u8{0xc9, 0x80, 0x80, 0x80, 0xc2, 0x80, 0x80, 0x80, 0x80, 0x80}
	frame_list_buf: [16]u8 = ---
	frame_list := test_write_list_raw(frame_list_buf[:], [][]u8{frame_extra[:]})
	raw_frame := test_raw_from_parts(Raw_Parts{frames = frame_list}, context.allocator)
	defer delete(raw_frame)
	expect_decode_error(t, raw_frame, .Invalid_Item_Count, "decode")
}

@(test)
test_decode_field_bounds :: proc(t: ^testing.T) {
	big: [33]u8
	for i in 0 ..< len(big) {
		big[i] = u8(i + 1)
	}
	chain_buf: [40]u8 = ---
	chain_item := test_write_bytes_item(chain_buf[:], big[:])
	raw_chain := test_raw_from_parts(Raw_Parts{chain = chain_item}, context.allocator)
	expect_decode_error(t, raw_chain, .Integer_Overflow, "decode")
	delete(raw_chain)
	nonempty_keys := [2]u8{0xc1, 0x80}
	raw_keys := test_raw_from_parts(Raw_Parts{nonce_keys = nonempty_keys[:]}, context.allocator)
	expect_decode_error(t, raw_keys, .Non_Empty_Nonce_Keys, "decode")
	delete(raw_keys)
	sender19: [19]u8
	sender_buf: [22]u8 = ---
	raw_sender := test_raw_from_parts(
		Raw_Parts{sender = test_write_bytes_item(sender_buf[:], sender19[:])},
		context.allocator,
	)
	expect_decode_error(t, raw_sender, .Invalid_Address, "decode")
	delete(raw_sender)
	value_zero_buf: [9]u8 = ---
	value_zero := test_write_u64_item(value_zero_buf[:], 0)
	frame_buf: [128]u8 = ---
	target19: [19]u8
	frame := test_write_frame_item(frame_buf[:], 0, 0, target19[:], 0, 0, value_zero, nil)
	frame_list_buf: [140]u8 = ---
	frame_list := test_write_list_raw(frame_list_buf[:], [][]u8{frame})
	raw_target := test_raw_from_parts(Raw_Parts{frames = frame_list}, context.allocator)
	expect_decode_error(t, raw_target, .Invalid_Address, "decode")
	delete(raw_target)
	value_big_buf: [40]u8 = ---
	value_big := test_write_bytes_item(value_big_buf[:], big[:])
	frame2 := test_write_frame_item(frame_buf[:], 0, 0, nil, 0, 0, value_big, nil)
	frame_list2 := test_write_list_raw(frame_list_buf[:], [][]u8{frame2})
	raw_value := test_raw_from_parts(Raw_Parts{frames = frame_list2}, context.allocator)
	expect_decode_error(t, raw_value, .Integer_Overflow, "decode")
	delete(raw_value)
	hash31: [31]u8
	blobs_buf: [40]u8 = ---
	blobs := test_one_blob_list(blobs_buf[:], hash31[:])
	raw_blob := test_raw_from_parts(Raw_Parts{blobs = blobs}, context.allocator)
	expect_decode_error(t, raw_blob, .Invalid_Rlp, "decode")
	delete(raw_blob)
	frame_bytes := test_minimal_frame_bytes()
	build_frames_item :: proc(buf: []u8, count: int, frame: [9]u8) -> []u8 {
		w := Writer{buf = buf}
		w_header(&w, true, count * 9)
		f := frame
		for _ in 0 ..< count {
			w_bytes_raw(&w, f[:])
		}
		return buf[:w.pos]
	}
	frames_buf: [640]u8 = ---
	frames64 := build_frames_item(frames_buf[:], 64, frame_bytes)
	raw64 := test_raw_from_parts(Raw_Parts{frames = frames64}, context.allocator)
	tx64, err64 := decode(raw64)
	if err64 != .None {
		testing.expectf(t, false, "64 frames decode: %v", err64)
	} else {
		testing.expect_value(t, len(tx64.frames), 64)
		destroy(&tx64)
	}
	delete(raw64)
	frames65 := build_frames_item(frames_buf[:], 65, frame_bytes)
	raw65 := test_raw_from_parts(Raw_Parts{frames = frames65}, context.allocator)
	expect_decode_error(t, raw65, .Too_Many_Frames, "decode")
	delete(raw65)
}

@(test)
test_decode_mutation_fuzz :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	tracked := mem.tracking_allocator(&track)
	base := test_valid_decode_raw(context.allocator)
	defer delete(base)
	buf := make([]u8, len(base), context.allocator)
	defer delete(buf)
	rng: u64 = 0x9E3779B97F4A7C15
	accepted := 0
	for _ in 0 ..< 20_000 {
		copy(buf, base)
		n := len(base)
		rng = rng * 6364136223846793005 + 1442695040888963407
		mutations := int(rng % 3) + 1
		for _ in 0 ..< mutations {
			rng = rng * 6364136223846793005 + 1442695040888963407
			pos := int(rng % u64(n))
			rng = rng * 6364136223846793005 + 1442695040888963407
			buf[pos] = u8(rng >> 24)
		}
		rng = rng * 6364136223846793005 + 1442695040888963407
		if rng % 5 == 0 {
			n = int(rng % u64(len(base) + 1))
		}
		tx, err := decode(buf[:n], tracked)
		if err == .None {
			accepted += 1
			size, serr := encoded_len(&tx)
			if serr != .None || size != n {
				testing.expectf(t, false, "accepted sizes %d/%d err %v", size, n, serr)
			} else {
				out: [1024]u8 = ---
				got, werr := encode_buf(&tx, out[:])
				if werr != .None {
					testing.expectf(t, false, "reencode: %v", werr)
				} else {
					expect_bytes(t, got, buf[:n], "fuzz reencode")
				}
			}
			destroy(&tx, tracked)
		}
		if track.current_memory_allocated != 0 {
			testing.expectf(t, false, "leak after fuzz iteration: %d", track.current_memory_allocated)
			break
		}
	}
	testing.expect(t, accepted > 0)
}

@(test)
test_allocation_failure_sweeps :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	raw := test_valid_decode_raw(context.allocator)
	defer delete(raw)
	saw_oom := false
	saw_ok := false
	for fail_at in 0 ..< 8 {
		mem.tracking_allocator_reset(&track)
		st := Fail_State{track = &track, fail_at = fail_at}
		fa := make_fail_allocator(&st)
		tx, err := decode(raw, fa)
		if err == .None {
			saw_ok = true
			destroy(&tx, fa)
		} else if err == .Alloc_Failed {
			saw_oom = true
		} else {
			testing.expectf(t, false, "decode OOM unexpected %v at %d", err, fail_at)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		if saw_ok {
			break
		}
	}
	testing.expect(t, saw_oom)
	testing.expect(t, saw_ok)
	opts := base_options(addr_fill(0x11))
	call_data := [4]u8{1, 2, 3, 4}
	opts.calls = []Call{{target = addr_fill(0x22), data = call_data[:], execution_gas = 10_000}}
	saw_builder_oom := false
	saw_builder_ok := false
	for fail_at in 0 ..< 16 {
		mem.tracking_allocator_reset(&track)
		st := Fail_State{track = &track, fail_at = fail_at}
		fa := make_fail_allocator(&st)
		built, berr := build_secp256k1(opts, fa)
		if berr == .None {
			saw_builder_ok = true
			builder_destroy(&built, fa)
		} else if berr == .Alloc_Failed {
			saw_builder_oom = true
		} else {
			testing.expectf(t, false, "builder OOM unexpected %v at %d", berr, fail_at)
		}
		testing.expect_value(t, track.current_memory_allocated, i64(0))
		if saw_builder_ok {
			break
		}
	}
	testing.expect(t, saw_builder_oom)
	testing.expect(t, saw_builder_ok)
	mem.tracking_allocator_reset(&track)
	st := Fail_State{track = &track, fail_at = 0}
	fa := make_fail_allocator(&st)
	tx_ok, ok_err := build_secp256k1(opts, context.allocator)
	if ok_err == .None {
		defer builder_destroy(&tx_ok)
		_, enc_err := encode(&tx_ok, fa)
		testing.expect_value(t, enc_err, Error.Alloc_Failed)
		testing.expect_value(t, track.current_memory_allocated, i64(0))
	}
}
