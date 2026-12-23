package wallet

import "base:runtime"
import "core:mem"
import "core:testing"

@(private)
Wallet_OOM_Alloc_State :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
}

@(private)
wallet_oom_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]u8, runtime.Allocator_Error) {
	st := (^Wallet_OOM_Alloc_State)(allocator_data)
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
wallet_oom_allocator :: proc(st: ^Wallet_OOM_Alloc_State) -> runtime.Allocator {
	return runtime.Allocator{procedure = wallet_oom_alloc_proc, data = st}
}

// wallet_oom_fixture builds a deterministic unlocked wallet with Evm (0),
// Hedera_Ed25519 (1) and Hedera_Ecdsa (2) accounts. Account 1 always has a
// Hedera id; account 2 has one only when with_ecdsa_id is set.
@(private)
wallet_oom_fixture :: proc(
	allocator: runtime.Allocator,
	with_ecdsa_id: bool,
) -> (w: Wallet, err: Error) {
	w, err = wallet_import_mnemonic(TEST_PHRASE, "", TEST_PASSWORD, allocator, LIGHT_KDF)
	if err != .None {
		return {}, err
	}
	_, err = account_add(&w, .Evm, 0, "evm")
	if err != .None {
		wallet_destroy(&w)
		return {}, err
	}
	_, err = account_add(&w, .Hedera_Ed25519, 0, "hed-ed")
	if err != .None {
		wallet_destroy(&w)
		return {}, err
	}
	_, err = account_add(&w, .Hedera_Ecdsa, 0, "hed-ec")
	if err != .None {
		wallet_destroy(&w)
		return {}, err
	}
	err = hedera_id_set(&w, Account_Handle(1), "0.0.1001")
	if err != .None {
		wallet_destroy(&w)
		return {}, err
	}
	if with_ecdsa_id {
		err = hedera_id_set(&w, Account_Handle(2), "0.0.2002")
		if err != .None {
			wallet_destroy(&w)
			return {}, err
		}
	}
	return w, .None
}

@(private)
wallet_oom_bytes_equal :: proc(a, b: []u8) -> bool {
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

// wallet_oom_verify_recovery proves the wallet still serializes identically
// to its pre-failure snapshot, saves to OWAL, reloads and unlocks with a
// valid metadata MAC, and round-trips to the same bytes.
@(private)
wallet_oom_verify_recovery :: proc(t: ^testing.T, w: ^Wallet, before_bytes: []u8) {
	after_bytes, aerr := wallet_to_bytes(w, context.allocator)
	testing.expect_value(t, aerr, Error.None)
	if aerr != .None {
		return
	}
	defer delete(after_bytes, context.allocator)
	testing.expect(t, wallet_oom_bytes_equal(before_bytes, after_bytes))

	dir, path := temp_wallet_path(t)
	defer cleanup_temp_path(dir, path)
	testing.expect_value(t, wallet_save(w, path), Error.None)
	loaded, lerr := wallet_load(path, context.allocator)
	testing.expect_value(t, lerr, Error.None)
	if lerr != .None {
		return
	}
	defer wallet_destroy(&loaded)
	testing.expect_value(t, wallet_unlock(&loaded, TEST_PASSWORD), Error.None)
	loaded_bytes, lberr := wallet_to_bytes(&loaded, context.allocator)
	testing.expect_value(t, lberr, Error.None)
	if lberr != .None {
		return
	}
	defer delete(loaded_bytes, context.allocator)
	testing.expect(t, wallet_oom_bytes_equal(before_bytes, loaded_bytes))
}

@(private)
wallet_oom_count_remove :: proc(t: ^testing.T) -> int {
	state := Wallet_OOM_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := wallet_oom_allocator(&state)
	w, err := wallet_oom_fixture(alloc, true)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return 0
	}
	defer wallet_destroy(&w)
	state.count = 0
	testing.expect_value(t, account_remove(&w, Account_Handle(1)), Error.None)
	return state.count
}

@(test)
test_account_remove_oom_restores_wallet :: proc(t: ^testing.T) {
	total := wallet_oom_count_remove(t)
	testing.expect(t, total > 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := Wallet_OOM_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = -1}
	fail_alloc := wallet_oom_allocator(&fail_state)
	w, err := wallet_oom_fixture(fail_alloc, true)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	before_bytes, berr := wallet_to_bytes(&w, context.allocator)
	testing.expect_value(t, berr, Error.None)
	if berr != .None {
		wallet_destroy(&w)
		return
	}
	defer delete(before_bytes, context.allocator)
	before_mac := w.metadata_mac
	before_live := track.current_memory_allocated
	before_live_count := len(track.allocation_map)

	fail_state.count = 0
	fail_state.fail_at = total - 1
	testing.expect_value(t, account_remove(&w, Account_Handle(1)), .Out_Of_Memory)
	fail_state.fail_at = -1

	testing.expect(t, w.metadata_mac == before_mac)
	testing.expect_value(t, len(w.accounts), 3)
	testing.expect_value(t, len(w.hedera_ids), 2)
	testing.expect_value(t, w.accounts[1].label, "hed-ed")
	id1, has1 := hedera_id_get(&w, Account_Handle(1))
	testing.expect(t, has1 && id1 == "0.0.1001")
	id2, has2 := hedera_id_get(&w, Account_Handle(2))
	testing.expect(t, has2 && id2 == "0.0.2002")
	testing.expect_value(t, track.current_memory_allocated, before_live)
	testing.expect_value(t, len(track.allocation_map), before_live_count)

	wallet_oom_verify_recovery(t, &w, before_bytes)
	wallet_destroy(&w)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
wallet_oom_count_replace :: proc(t: ^testing.T) -> int {
	state := Wallet_OOM_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := wallet_oom_allocator(&state)
	w, err := wallet_oom_fixture(alloc, true)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return 0
	}
	defer wallet_destroy(&w)
	state.count = 0
	testing.expect_value(t, hedera_id_set(&w, Account_Handle(1), "0.0.9999"), Error.None)
	return state.count
}

@(test)
test_hedera_id_set_replace_oom_restores_wallet :: proc(t: ^testing.T) {
	total := wallet_oom_count_replace(t)
	testing.expect(t, total > 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := Wallet_OOM_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = -1}
	fail_alloc := wallet_oom_allocator(&fail_state)
	w, err := wallet_oom_fixture(fail_alloc, true)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	before_bytes, berr := wallet_to_bytes(&w, context.allocator)
	testing.expect_value(t, berr, Error.None)
	if berr != .None {
		wallet_destroy(&w)
		return
	}
	defer delete(before_bytes, context.allocator)
	before_mac := w.metadata_mac
	before_live := track.current_memory_allocated
	before_live_count := len(track.allocation_map)

	fail_state.count = 0
	fail_state.fail_at = total - 1
	testing.expect_value(t, hedera_id_set(&w, Account_Handle(1), "0.0.9999"), .Out_Of_Memory)
	fail_state.fail_at = -1

	testing.expect(t, w.metadata_mac == before_mac)
	testing.expect_value(t, len(w.hedera_ids), 2)
	id1, has1 := hedera_id_get(&w, Account_Handle(1))
	testing.expect(t, has1 && id1 == "0.0.1001")
	id2, has2 := hedera_id_get(&w, Account_Handle(2))
	testing.expect(t, has2 && id2 == "0.0.2002")
	testing.expect_value(t, track.current_memory_allocated, before_live)
	testing.expect_value(t, len(track.allocation_map), before_live_count)

	wallet_oom_verify_recovery(t, &w, before_bytes)
	wallet_destroy(&w)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private)
wallet_oom_count_append :: proc(t: ^testing.T) -> int {
	state := Wallet_OOM_Alloc_State{backing = context.allocator, fail_at = -1}
	alloc := wallet_oom_allocator(&state)
	w, err := wallet_oom_fixture(alloc, false)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return 0
	}
	defer wallet_destroy(&w)
	state.count = 0
	testing.expect_value(t, hedera_id_set(&w, Account_Handle(2), "0.0.3333"), Error.None)
	return state.count
}

@(test)
test_hedera_id_set_append_oom_restores_wallet :: proc(t: ^testing.T) {
	total := wallet_oom_count_append(t)
	testing.expect(t, total > 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fail_state := Wallet_OOM_Alloc_State{backing = mem.tracking_allocator(&track), fail_at = -1}
	fail_alloc := wallet_oom_allocator(&fail_state)
	w, err := wallet_oom_fixture(fail_alloc, false)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	before_bytes, berr := wallet_to_bytes(&w, context.allocator)
	testing.expect_value(t, berr, Error.None)
	if berr != .None {
		wallet_destroy(&w)
		return
	}
	defer delete(before_bytes, context.allocator)
	before_mac := w.metadata_mac
	before_live := track.current_memory_allocated
	before_live_count := len(track.allocation_map)

	fail_state.count = 0
	fail_state.fail_at = total - 1
	testing.expect_value(t, hedera_id_set(&w, Account_Handle(2), "0.0.3333"), .Out_Of_Memory)
	fail_state.fail_at = -1

	testing.expect(t, w.metadata_mac == before_mac)
	testing.expect_value(t, len(w.hedera_ids), 1)
	id1, has1 := hedera_id_get(&w, Account_Handle(1))
	testing.expect(t, has1 && id1 == "0.0.1001")
	_, has2 := hedera_id_get(&w, Account_Handle(2))
	testing.expect(t, !has2)
	testing.expect_value(t, track.current_memory_allocated, before_live)
	testing.expect_value(t, len(track.allocation_map), before_live_count)

	wallet_oom_verify_recovery(t, &w, before_bytes)
	wallet_destroy(&w)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
