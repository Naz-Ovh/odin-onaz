#+build js
package main

// Opt-in real Brave MV3 end-to-end WASM sample for onaz:chain/wallet and
// onaz:chain/wallet/browser. It uses only the public dummy test mnemonic and
// LIGHT_KDF. Phase 1 creates a locked OWAL wallet, commits it with revision 0
// -> 1, and checks the adapter's single-flight/CAS/cancel/failure contracts.
// Phase 2 reruns after a browser restart on the same temp profile, reloads the
// OWAL bytes as a locked wallet, checks wrong/correct unlock, and rederives
// the known public EVM address. No network, live credentials or polling.

import "base:runtime"
import "core:fmt"
import "core:mem"
import wallet "onaz:chain/wallet"
import wallet_browser "onaz:chain/wallet/browser"

foreign import sample_lib "wallet_sample"

foreign sample_lib {
	sample_signal_done :: proc "contextless" (
		ok: i32,
		phase: i32,
		completed: i32,
		failed: i32,
		error_code: i32,
	) ---
}

TEST_PHRASE :: "test test test test test test test test test test test junk"
TEST_PASSWORD :: "correct horse battery staple"
EXPECTED_EVM_ADDRESS :: "0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266"

DB_MAIN :: "onaz-wallet-browser-r3"
DB_FAULT :: "onaz-wallet-browser-r3-fault"
SLOT_MAIN :: "wallet.owal"
SLOT_CANCEL :: "cancel.owal"
SLOT_TOO_LARGE :: "too-large.owal"
SLOT_FAULT :: "wallet.owal"

Check_Id :: enum i32 {
	None = 0,
	MainInit,
	MainInitialLoadStart,
	Phase1WalletImport,
	Phase1AccountAdd,
	Phase1AccountAddress,
	Phase1DeriveSecret,
	Phase1Lock,
	Phase1Encode,
	Phase1SecretLeak,
	MainFirstSaveStart,
	MainBusyLoad,
	MainBusySave,
	MainFirstSaveEvent,
	MainStaleSaveStart,
	MainStaleConflictEvent,
	MainVerifyLoadStart,
	MainVerifyLoadEvent,
	CancelAdapterInit,
	CancelSaveStart,
	CancelLoadAdapterInit,
	CancelLoadStart,
	CancelLoadEvent,
	CancelCallbackLeak,
	TooLargeAdapterInit,
	TooLargeSave,
	TooLargePending,
	FaultAdapterInit,
	FaultBaselineStart,
	FaultBaselineEvent,
	FaultWriteStart,
	FaultWriteEvent,
	FaultLoadStart,
	FaultLoadEvent,
	Phase2LoadEvent,
	Phase2FromBytes,
	Phase2LockedFlag,
	Phase2LockedOperation,
	Phase2WrongPassword,
	Phase2CorrectPassword,
	Phase2UnlockedFlag,
	Phase2DeriveSecret,
	Phase2DerivedAddress,
	Phase2StoredAddress,
	Phase2SecretLeak,
	UnexpectedEvent,
}

Step :: enum u8 {
	Idle,
	MainInitialLoad,
	MainFirstSave,
	MainStaleSave,
	MainVerifyLoad,
	CancelCheckLoad,
	FaultBaselineSave,
	FaultWrite,
	FaultLoad,
}

Sample :: struct {
	allocator:     runtime.Allocator,
	phase:         i32,
	step:          Step,
	completed:     int,
	failed:        int,
	error_code:    int,
	done:          bool,
	blob:          []u8,
	main:          wallet_browser.Wallet_Storage,
	cancel:        wallet_browser.Wallet_Storage,
	check:         wallet_browser.Wallet_Storage,
	aux:           wallet_browser.Wallet_Storage,
	fault:         wallet_browser.Wallet_Storage,
	cancel_events: int,
}

sample_state: Sample

bytes_equal :: proc(a, b: []u8) -> bool {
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

contains_secret_bytes :: proc(haystack, needle: []u8) -> bool {
	if len(needle) == 0 || len(needle) > len(haystack) {
		return false
	}
	last := len(haystack) - len(needle)
	for i in 0 ..= last {
		ok := true
		for j in 0 ..< len(needle) {
			if haystack[i + j] != needle[j] {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

contains_secret_text :: proc(haystack: []u8, needle: string) -> bool {
	if len(needle) == 0 || len(needle) > len(haystack) {
		return false
	}
	last := len(haystack) - len(needle)
	for i in 0 ..= last {
		ok := true
		for j in 0 ..< len(needle) {
			if haystack[i + j] != needle[j] {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

owal_contains_secret :: proc(data: []u8, seed_snapshot: []u8, secret: []u8) -> bool {
	return contains_secret_text(data, TEST_PHRASE) ||
		contains_secret_text(data, TEST_PASSWORD) ||
		contains_secret_bytes(data, seed_snapshot) ||
		contains_secret_bytes(data, secret)
}

cleanup :: proc(s: ^Sample) {
	wallet_browser.wallet_storage_destroy(&s.main)
	wallet_browser.wallet_storage_destroy(&s.cancel)
	wallet_browser.wallet_storage_destroy(&s.check)
	wallet_browser.wallet_storage_destroy(&s.aux)
	wallet_browser.wallet_storage_destroy(&s.fault)
	if len(s.blob) > 0 {
		delete(s.blob, s.allocator)
		s.blob = nil
	}
}

finish :: proc(s: ^Sample) {
	if s == nil || s.done {
		return
	}
	s.done = true
	cleanup(s)
	sample_signal_done(
		1 if s.failed == 0 else 0,
		s.phase,
		i32(s.completed),
		i32(s.failed),
		i32(s.error_code),
	)
}

fail :: proc(s: ^Sample, code: Check_Id) {
	if s == nil || s.done {
		return
	}
	s.failed += 1
	s.error_code = int(code)
	finish(s)
}

ok :: proc(s: ^Sample) {
	s.completed += 1
}

main_event :: proc(user: rawptr, event: wallet_browser.Wallet_Storage_Event) {
	s := (^Sample)(user)
	if s == nil || s.done {
		return
	}
	switch s.step {
	case .Idle:
		fail(s, .UnexpectedEvent)
	case .MainInitialLoad:
		if event.status == .NotFound {
			if event.revision != 0 || len(event.bytes) != 0 {
				fail(s, .MainInitialLoadStart)
				return
			}
			ok(s)
			s.phase = 1
			run_phase1_setup(s)
			return
		}
		if event.status == .Ok {
			if event.revision != 1 || len(event.bytes) == 0 {
				fail(s, .Phase2LoadEvent)
				return
			}
			ok(s)
			s.phase = 2
			run_phase2_verify(s, event.bytes)
			return
		}
		fail(s, .MainInitialLoadStart)
	case .MainFirstSave:
		if event.status != .Ok || event.revision != 1 || len(event.bytes) != 0 {
			fail(s, .MainFirstSaveEvent)
			return
		}
		ok(s)
		s.step = .MainStaleSave
		_, status := wallet_browser.wallet_storage_save(&s.main, s.blob, 0)
		if status != .Ok {
			fail(s, .MainStaleSaveStart)
		}
	case .MainStaleSave:
		if event.status != .Conflict || event.revision != 0 || len(event.bytes) != 0 {
			fail(s, .MainStaleConflictEvent)
			return
		}
		ok(s)
		s.step = .MainVerifyLoad
		_, status := wallet_browser.wallet_storage_load(&s.main)
		if status != .Ok {
			fail(s, .MainVerifyLoadStart)
		}
	case .MainVerifyLoad:
		if event.status != .Ok || event.revision != 1 || !bytes_equal(event.bytes, s.blob) {
			fail(s, .MainVerifyLoadEvent)
			return
		}
		ok(s)
		run_cancel_and_fault_tests(s)
	case .CancelCheckLoad:
		if event.status != .NotFound || event.revision != 0 || len(event.bytes) != 0 {
			fail(s, .CancelLoadEvent)
			return
		}
		if s.cancel_events != 0 {
			fail(s, .CancelCallbackLeak)
			return
		}
		ok(s)
		wallet_browser.wallet_storage_destroy(&s.check)
		s.step = .FaultBaselineSave
		run_too_large_test(s)
		if s.done {
			return
		}
		fault_opts := wallet_browser.Wallet_Storage_Options{
			database = DB_FAULT,
			slot     = SLOT_FAULT,
			user     = s,
			on_event = fault_event,
		}
		fault, fstatus := wallet_browser.wallet_storage_init(fault_opts, s.allocator)
		if fstatus != .Ok {
			fail(s, .FaultAdapterInit)
			return
		}
		s.fault = fault
		_, save_status := wallet_browser.wallet_storage_save(&s.fault, s.blob, 0)
		if save_status != .Ok {
			fail(s, .FaultBaselineStart)
		}
	case .FaultBaselineSave, .FaultWrite, .FaultLoad:
		fail(s, .UnexpectedEvent)
	case:
		fail(s, .UnexpectedEvent)
	}
}

cancel_event :: proc(user: rawptr, event: wallet_browser.Wallet_Storage_Event) {
	s := (^Sample)(user)
	if s != nil {
		s.cancel_events += 1
	}
}

fault_event :: proc(user: rawptr, event: wallet_browser.Wallet_Storage_Event) {
	s := (^Sample)(user)
	if s == nil || s.done {
		return
	}
	switch s.step {
	case .FaultBaselineSave:
		if event.status != .Ok || event.revision != 1 || len(event.bytes) != 0 {
			fail(s, .FaultBaselineEvent)
			return
		}
		ok(s)
		s.step = .FaultWrite
		_, status := wallet_browser.wallet_storage_save(&s.fault, s.blob, 1)
		if status != .Ok {
			fail(s, .FaultWriteStart)
		}
	case .FaultWrite:
		if event.status != .Io_Failed || event.revision != 0 || len(event.bytes) != 0 {
			fail(s, .FaultWriteEvent)
			return
		}
		ok(s)
		s.step = .FaultLoad
		_, status := wallet_browser.wallet_storage_load(&s.fault)
		if status != .Ok {
			fail(s, .FaultLoadStart)
		}
	case .FaultLoad:
		if event.status != .Ok || event.revision != 1 || !bytes_equal(event.bytes, s.blob) {
			fail(s, .FaultLoadEvent)
			return
		}
		ok(s)
		if s.cancel_events != 0 {
			fail(s, .CancelCallbackLeak)
			return
		}
		wallet_browser.wallet_storage_destroy(&s.fault)
		finish(s)
	case .Idle, .MainInitialLoad, .MainFirstSave, .MainStaleSave,
		.MainVerifyLoad, .CancelCheckLoad:
		fail(s, .UnexpectedEvent)
	}
}

run_phase1_setup :: proc(s: ^Sample) {
	w, ierr := wallet.wallet_import_mnemonic(
		TEST_PHRASE,
		"",
		TEST_PASSWORD,
		s.allocator,
		wallet.LIGHT_KDF,
	)
	if ierr != .None {
		fail(s, .Phase1WalletImport)
		return
	}
	defer wallet.wallet_destroy(&w)
	handle, herr := wallet.account_add(&w, .Evm, 0, "main")
	if herr != .None {
		fail(s, .Phase1AccountAdd)
		return
	}
	address, aerr := wallet.account_address(&w, handle)
	if aerr != .None || address != EXPECTED_EVM_ADDRESS {
		fail(s, .Phase1AccountAddress)
		return
	}
	ok(s)
	seed_snapshot := w.seed
	secret, derr := wallet.derive_secret(seed_snapshot[:], .Evm, 0)
	if derr != .None {
		mem.zero_explicit(&seed_snapshot, size_of(seed_snapshot))
		fail(s, .Phase1DeriveSecret)
		return
	}
	defer {
		mem.zero_explicit(&seed_snapshot, size_of(seed_snapshot))
		mem.zero_explicit(&secret, size_of(secret))
	}
	wallet.wallet_lock(&w)
	if wallet.wallet_unlocked(&w) {
		fail(s, .Phase1Lock)
		return
	}
	ok(s)
	owal, oerr := wallet.wallet_to_bytes(&w, s.allocator)
	if oerr != .None || len(owal) == 0 || u64(len(owal)) > wallet.WALLET_BYTES_MAX {
		if len(owal) > 0 {
			delete(owal, s.allocator)
		}
		fail(s, .Phase1Encode)
		return
	}
	s.blob = owal
	if owal_contains_secret(s.blob, seed_snapshot[:], secret[:]) {
		fail(s, .Phase1SecretLeak)
		return
	}
	ok(s)
	s.step = .MainFirstSave
	_, save_status := wallet_browser.wallet_storage_save(&s.main, s.blob, 0)
	if save_status != .Ok {
		fail(s, .MainFirstSaveStart)
		return
	}
	if _, busy_load := wallet_browser.wallet_storage_load(&s.main); busy_load != .Busy {
		fail(s, .MainBusyLoad)
		return
	}
	ok(s)
	if _, busy_save := wallet_browser.wallet_storage_save(&s.main, s.blob, 0); busy_save != .Busy {
		fail(s, .MainBusySave)
		return
	}
	ok(s)
}

run_cancel_and_fault_tests :: proc(s: ^Sample) {
	cancel_opts := wallet_browser.Wallet_Storage_Options{
		database = DB_MAIN,
		slot     = SLOT_CANCEL,
		user     = s,
		on_event = cancel_event,
	}
	cancel_adapter, cstatus := wallet_browser.wallet_storage_init(cancel_opts, s.allocator)
	if cstatus != .Ok {
		fail(s, .CancelAdapterInit)
		return
	}
	s.cancel = cancel_adapter
	_, save_status := wallet_browser.wallet_storage_save(&s.cancel, s.blob, 0)
	if save_status != .Ok {
		fail(s, .CancelSaveStart)
		return
	}
	wallet_browser.wallet_storage_destroy(&s.cancel)

	check_opts := wallet_browser.Wallet_Storage_Options{
		database = DB_MAIN,
		slot     = SLOT_CANCEL,
		user     = s,
		on_event = main_event,
	}
	check_adapter, kstatus := wallet_browser.wallet_storage_init(check_opts, s.allocator)
	if kstatus != .Ok {
		fail(s, .CancelLoadAdapterInit)
		return
	}
	s.check = check_adapter
	s.step = .CancelCheckLoad
	_, load_status := wallet_browser.wallet_storage_load(&s.check)
	if load_status != .Ok {
		fail(s, .CancelLoadStart)
	}
}

run_too_large_test :: proc(s: ^Sample) {
	aux_opts := wallet_browser.Wallet_Storage_Options{
		database  = DB_MAIN,
		slot      = SLOT_TOO_LARGE,
		max_bytes = 16,
		user      = s,
		on_event  = cancel_event,
	}
	aux_adapter, astatus := wallet_browser.wallet_storage_init(aux_opts, s.allocator)
	if astatus != .Ok {
		fail(s, .TooLargeAdapterInit)
		return
	}
	s.aux = aux_adapter
	big: [32]u8
	_, save_status := wallet_browser.wallet_storage_save(&s.aux, big[:], 0)
	if save_status != .Too_Large {
		fail(s, .TooLargeSave)
		return
	}
	if wallet_browser.wallet_storage_pending(&s.aux) {
		fail(s, .TooLargePending)
		return
	}
	ok(s)
	wallet_browser.wallet_storage_destroy(&s.aux)
}

run_phase2_verify :: proc(s: ^Sample, data: []u8) {
	w, berr := wallet.wallet_from_bytes(data, s.allocator)
	if berr != .None {
		fail(s, .Phase2FromBytes)
		return
	}
	defer wallet.wallet_destroy(&w)
	if wallet.wallet_unlocked(&w) {
		fail(s, .Phase2LockedFlag)
		return
	}
	ok(s)
	msg_buf: [4]u8
	sig, locked_err := wallet.sign_message(&w, wallet.Account_Handle(0), msg_buf[:], s.allocator)
	if locked_err != .Locked {
		if locked_err == .None {
			wallet.message_signature_destroy(&sig)
		}
		fail(s, .Phase2LockedOperation)
		return
	}
	ok(s)
	if wallet.wallet_unlock(&w, "definitely wrong password") != .Invalid_Password {
		fail(s, .Phase2WrongPassword)
		return
	}
	ok(s)
	if wallet.wallet_unlock(&w, TEST_PASSWORD) != .None {
		fail(s, .Phase2CorrectPassword)
		return
	}
	if !wallet.wallet_unlocked(&w) {
		fail(s, .Phase2UnlockedFlag)
		return
	}
	ok(s)
	seed_snapshot := w.seed
	secret, derr := wallet.derive_secret(seed_snapshot[:], .Evm, 0)
	if derr != .None {
		mem.zero_explicit(&seed_snapshot, size_of(seed_snapshot))
		fail(s, .Phase2DeriveSecret)
		return
	}
	defer {
		mem.zero_explicit(&seed_snapshot, size_of(seed_snapshot))
		mem.zero_explicit(&secret, size_of(secret))
	}
	derived_addr, aerr := wallet.address_of(.Evm, secret, s.allocator)
	if aerr != .None || derived_addr != EXPECTED_EVM_ADDRESS {
		if aerr == .None && len(derived_addr) > 0 {
			delete(derived_addr, s.allocator)
		}
		fail(s, .Phase2DerivedAddress)
		return
	}
	ok(s)
	delete(derived_addr, s.allocator)
	stored_addr, serr := wallet.account_address(&w, wallet.Account_Handle(0))
	if serr != .None || stored_addr != EXPECTED_EVM_ADDRESS {
		fail(s, .Phase2StoredAddress)
		return
	}
	ok(s)
	if owal_contains_secret(data, seed_snapshot[:], secret[:]) {
		fail(s, .Phase2SecretLeak)
		return
	}
	ok(s)
	finish(s)
}

main :: proc() {
	fmt.println("wallet_browser: starting js_wasm32 sample")
	sample_state = Sample{allocator = context.allocator}
	s := &sample_state
	opts := wallet_browser.Wallet_Storage_Options{
		database = DB_MAIN,
		slot     = SLOT_MAIN,
		user     = s,
		on_event = main_event,
	}
	main_adapter, status := wallet_browser.wallet_storage_init(opts, s.allocator)
	if status != .Ok {
		fail(s, .MainInit)
		return
	}
	s.main = main_adapter
	s.step = .MainInitialLoad
	_, load_status := wallet_browser.wallet_storage_load(&s.main)
	if load_status != .Ok {
		fail(s, .MainInitialLoadStart)
	}
}
