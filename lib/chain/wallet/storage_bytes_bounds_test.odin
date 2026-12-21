package wallet

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"
import vault "onaz:crypto/vault"

@(private)
Storage_Fail_Alloc_State :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
}

@(private)
storage_fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Storage_Fail_Alloc_State)(allocator_data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := st.count
		st.count += 1
		if st.fail_at >= 0 && idx >= st.fail_at {
			return nil, .Out_Of_Memory
		}
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	case .Free, .Free_All, .Query_Features, .Query_Info:
		return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, location)
	}
	return nil, .Mode_Not_Implemented
}

@(private)
storage_fail_allocator :: proc(st: ^Storage_Fail_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = storage_fail_alloc_proc, data = st}
}

@(private)
storage_build_empty_fixture :: proc(bytes: []u8) -> bool {
	if len(bytes) < WALLET_BYTES_MIN || len(bytes) > WALLET_BYTES_MAX {
		return false
	}
	for i in 0 ..< len(bytes) {
		bytes[i] = 0
	}
	metadata_len := METADATA_MIN_SIZE
	copy(bytes[:4], MAGIC)
	bytes[4] = VERSION
	bytes[5] = 0
	put_u32(bytes, 6, u32(metadata_len))
	blob_off := FILE_PREFIX_SIZE + metadata_len + METADATA_MAC_SIZE
	blob := bytes[blob_off:len(bytes) - FILE_CHECKSUM_SIZE]
	if len(blob) < MIN_BLOB_SIZE {
		return false
	}
	header := vault.Header{params = LIGHT_KDF}
	if vault.header_encode(header, blob[:vault.BLOB_HEADER_SIZE]) != .None {
		return false
	}
	sum := file_checksum(bytes[:len(bytes) - FILE_CHECKSUM_SIZE])
	copy(bytes[len(bytes) - FILE_CHECKSUM_SIZE:], sum[:])
	return true
}

@(private)
storage_rechecksum :: proc(data: []u8) {
	body_end := len(data) - FILE_CHECKSUM_SIZE
	sum := file_checksum(data[:body_end])
	copy(data[body_end:], sum[:])
}

@(private)
storage_clone_bytes :: proc(src: []u8, allocator := context.allocator) -> ([]u8, bool) {
	out, err := make([]u8, len(src), allocator)
	if err != nil {
		return nil, false
	}
	copy(out, src)
	return out, true
}

@(private)
storage_expect_corrupt :: proc(t: ^testing.T, data: []u8) {
	w, err := wallet_from_bytes(data, context.allocator)
	if err == Error.None {
		wallet_destroy(&w)
	}
	testing.expect_value(t, err, Error.Corrupt)
}

@(test)
test_wallet_bytes_min_metadata_floor_boundary :: proc(t: ^testing.T) {
	floor_size, floor_err := metadata_size(&Wallet{})
	testing.expect_value(t, floor_err, Error.None)
	testing.expect_value(t, floor_size, METADATA_MIN_SIZE)
	testing.expect_value(
		t,
		WALLET_BYTES_MIN,
		FILE_PREFIX_SIZE + METADATA_MIN_SIZE + METADATA_MAC_SIZE + MIN_BLOB_SIZE + FILE_CHECKSUM_SIZE,
	)

	min_bytes := make([]u8, WALLET_BYTES_MIN, context.allocator)
	defer delete(min_bytes, context.allocator)
	testing.expect(t, storage_build_empty_fixture(min_bytes))
	loaded, lerr := wallet_from_bytes(min_bytes, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	if lerr == Error.None {
		testing.expect(t, !wallet_unlocked(&loaded))
		testing.expect_value(t, len(account_list(&loaded)), 0)
		testing.expect_value(t, len(loaded.secret_blob), MIN_BLOB_SIZE)
		wallet_destroy(&loaded)
	}
	storage_expect_corrupt(t, min_bytes[:WALLET_BYTES_MIN - 1])

	blob := make([]u8, MIN_BLOB_SIZE, context.allocator)
	defer delete(blob, context.allocator)
	sw := Wallet{secret_blob = blob}
	size, serr := wallet_bytes_size(&sw)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, size, WALLET_BYTES_MIN)
}

@(test)
test_wallet_bytes_exact_max_boundary :: proc(t: ^testing.T) {
	max_bytes := make([]u8, WALLET_BYTES_MAX, context.allocator)
	defer delete(max_bytes, context.allocator)
	testing.expect(t, storage_build_empty_fixture(max_bytes))

	loaded, lerr := wallet_from_bytes(max_bytes, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	expected_blob := WALLET_BYTES_MAX - (FILE_PREFIX_SIZE + METADATA_MIN_SIZE + METADATA_MAC_SIZE + FILE_CHECKSUM_SIZE)
	if lerr == Error.None {
		testing.expect(t, !wallet_unlocked(&loaded))
		testing.expect_value(t, len(account_list(&loaded)), 0)
		testing.expect_value(t, len(loaded.secret_blob), expected_blob)
		wallet_destroy(&loaded)
	}

	too_big := make([]u8, WALLET_BYTES_MAX + 1, context.allocator)
	defer delete(too_big, context.allocator)
	copy(too_big, max_bytes)
	storage_expect_corrupt(t, too_big)

	// Exact maximum also works through the native file path.
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	testing.expect_value(t, vault.save_file(path, max_bytes), vault.Error.None)
	file_loaded, flerr := wallet_load(path, context.allocator)
	testing.expect_value(t, flerr, Error.None)
	if flerr == Error.None {
		testing.expect_value(t, len(file_loaded.secret_blob), expected_blob)
		wallet_destroy(&file_loaded)
	}
}

@(test)
test_wallet_bytes_encode_max_boundary :: proc(t: ^testing.T) {
	required_blob := WALLET_BYTES_MAX - (FILE_PREFIX_SIZE + METADATA_MIN_SIZE + METADATA_MAC_SIZE + FILE_CHECKSUM_SIZE)
	blob := make([]u8, required_blob, context.allocator)
	defer delete(blob, context.allocator)
	sw := Wallet{secret_blob = blob}
	size, serr := wallet_bytes_size(&sw)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, size, WALLET_BYTES_MAX)
	out := make([]u8, WALLET_BYTES_MAX, context.allocator)
	defer delete(out, context.allocator)
	n, eerr := wallet_bytes_encode(&sw, out)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, n, WALLET_BYTES_MAX)

	blob_big := make([]u8, required_blob + 1, context.allocator)
	defer delete(blob_big, context.allocator)
	sw_big := Wallet{secret_blob = blob_big}
	big_size, big_serr := wallet_bytes_size(&sw_big)
	testing.expect_value(t, big_size, 0)
	testing.expect_value(t, big_serr, .Invalid_Payload)
	sentinel := [16]u8{0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c,
		0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c, 0x3c}
	big_n, big_err := wallet_bytes_encode(&sw_big, sentinel[:])
	testing.expect_value(t, big_n, 0)
	testing.expect_value(t, big_err, .Invalid_Payload)
	for b in sentinel {
		testing.expect_value(t, b, u8(0x3c))
	}

	// Nil and undersized secret blobs preserve encode errors.
	_, nil_err := wallet_bytes_size(nil)
	testing.expect_value(t, nil_err, .Invalid_Account)
	short_wallet := Wallet{secret_blob = blob[:MIN_BLOB_SIZE - 1]}
	_, short_err := wallet_bytes_size(&short_wallet)
	testing.expect_value(t, short_err, .Corrupt)
}

@(test)
test_wallet_bytes_reject_malformed_and_bounds :: proc(t: ^testing.T) {
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)

	storage_expect_corrupt(t, fixture[:WALLET_BYTES_MIN - 1])
	storage_expect_corrupt(t, nil)
	_, nil_w_err := wallet_bytes_encode(nil, nil)
	testing.expect_value(t, nil_w_err, .Invalid_Account)

	work, _ := storage_clone_bytes(fixture)
	defer delete(work, context.allocator)
	copy(work, fixture)
	work[len(work) - 1] ~= 0x01
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	work[0] ~= 0x01
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	work[4] = 2
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	work[5] = 1
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	put_u32(work, 6, u32(len(work)))
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	metadata_len := int(put_test_get_u32(work, 6))
	blob_off := FILE_PREFIX_SIZE + metadata_len + METADATA_MAC_SIZE
	work[blob_off] ~= 0x55
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	copy(work, fixture)
	put_u32(work, 10, 1)
	storage_rechecksum(work)
	storage_expect_corrupt(t, work)

	// Valid checksum/header but tampered metadata MAC stays unverified while
	// locked and fails unlock with .Corrupt.
	copy(work, fixture)
	mac_off := FILE_PREFIX_SIZE + metadata_len
	work[mac_off] ~= 0x01
	storage_rechecksum(work)
	tampered_mac, terr := wallet_from_bytes(work, context.allocator)
	testing.expect_value(t, terr, Error.None)
	if terr == Error.None {
		testing.expect(t, !wallet_unlocked(&tampered_mac))
		testing.expect_value(t, wallet_unlock(&tampered_mac, TEST_PASSWORD), .Corrupt)
		wallet_destroy(&tampered_mac)
	}
}

@(private)
put_test_get_u32 :: proc(data: []u8, offset: int) -> u32 {
	v: u32
	v = u32(data[offset]) |
		u32(data[offset + 1]) << 8 |
		u32(data[offset + 2]) << 16 |
		u32(data[offset + 3]) << 24
	return v
}

@(test)
test_wallet_bytes_oom_and_cleanup :: proc(t: ^testing.T) {
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)

	// Count healthy allocations, then fail each allocation point in turn.
	count_state := Storage_Fail_Alloc_State{backing = context.allocator, fail_at = -1}
	count_alloc := storage_fail_allocator(&count_state)
	healthy, herr := wallet_from_bytes(fixture, count_alloc)
	testing.expect_value(t, herr, Error.None)
	wallet_destroy(&healthy)
	total_allocs := count_state.count
	testing.expect(t, total_allocs > 0)
	for fail_idx in 0 ..< total_allocs {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fail_state := Storage_Fail_Alloc_State{
			backing = mem.tracking_allocator(&track),
			fail_at = fail_idx,
		}
		fail_alloc := storage_fail_allocator(&fail_state)
		w, err := wallet_from_bytes(fixture, fail_alloc)
		if err == Error.None {
			wallet_destroy(&w)
		}
		testing.expectf(t, err == Error.Out_Of_Memory, "from_bytes fail_at=%d got %v", fail_idx, err)
		testing.expect_value(t, len(track.allocation_map), 0)
		mem.tracking_allocator_destroy(&track)
	}

	// Owned encode OOM leaves no output or leak.
	loaded, lerr := wallet_from_bytes(fixture, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := Storage_Fail_Alloc_State{
		backing = mem.tracking_allocator(&track),
		fail_at = 0,
	}
	fail_alloc := storage_fail_allocator(&fail_state)
	none_bytes, oerr := wallet_to_bytes(&loaded, fail_alloc)
	testing.expect_value(t, oerr, .Out_Of_Memory)
	testing.expect_value(t, len(none_bytes), 0)
	testing.expect_value(t, len(track.allocation_map), 0)
	fail_state.fail_at = 1
	fail_state.count = 0
	ok_bytes, ok_err := wallet_to_bytes(&loaded, fail_alloc)
	testing.expect_value(t, ok_err, Error.None)
	if ok_err == Error.None {
		storage_expect_same_bytes(t, ok_bytes, fixture)
		delete(ok_bytes, fail_alloc)
	}
	testing.expect_value(t, len(track.allocation_map), 0)

	// Native save OOM preserves error and writes no target file.
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	save_fail := Storage_Fail_Alloc_State{backing = context.allocator, fail_at = 0}
	orig_alloc := loaded.allocator
	loaded.allocator = storage_fail_allocator(&save_fail)
	save_err := wallet_save(&loaded, path)
	loaded.allocator = orig_alloc
	testing.expect_value(t, save_err, .Out_Of_Memory)
	_, missing_err := vault.load_file(path, context.allocator)
	testing.expect(t, missing_err != vault.Error.None)
}

@(test)
test_wallet_bytes_measured_costs :: proc(t: ^testing.T) {
	fixture, ok := storage_hex_decode(OLD_WALLET_FIXTURE_HEX)
	testing.expect(t, ok)
	defer delete(fixture, context.allocator)
	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	loaded, lerr := wallet_from_bytes(fixture, alloc)
	testing.expect_value(t, lerr, Error.None)
	defer wallet_destroy(&loaded)
	from_bytes_allocs := track.total_allocation_count
	from_bytes_live := len(track.allocation_map)
	testing.expect_value(t, from_bytes_live > 0, true)

	before_to := track.total_allocation_count
	owned, oerr := wallet_to_bytes(&loaded, alloc)
	testing.expect_value(t, oerr, Error.None)
	to_bytes_allocs := track.total_allocation_count - before_to
	storage_expect_same_bytes(t, owned, fixture)
	delete(owned, alloc)
	testing.expect_value(t, to_bytes_allocs, i64(1))

	before_save_live := len(track.allocation_map)
	before_save_count := track.total_allocation_count
	testing.expect_value(t, wallet_save(&loaded, path), Error.None)
	save_allocs := track.total_allocation_count - before_save_count
	save_live_delta := len(track.allocation_map) - before_save_live
	testing.expect_value(t, save_allocs, i64(1))
	testing.expect_value(t, save_live_delta, 0)

	before_file_live := len(track.allocation_map)
	before_file_count := track.total_allocation_count
	file_loaded, flerr := wallet_load(path, alloc)
	testing.expect_value(t, flerr, Error.None)
	file_load_allocs := track.total_allocation_count - before_file_count
	file_load_live := len(track.allocation_map) - before_file_live
	wallet_destroy(&file_loaded)
	fmt.printfln(
		"wallet bytes costs: encode_allocs=0 to_bytes_allocs=%d from_bytes_allocs=%d " +
		"from_bytes_live=%d save_allocs=%d save_live_delta=%d file_load_allocs=%d file_load_live=%d",
		to_bytes_allocs, from_bytes_allocs, from_bytes_live, save_allocs, save_live_delta,
		file_load_allocs, file_load_live,
	)
}
