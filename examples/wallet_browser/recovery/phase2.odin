#+build js
package main

import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import "core:strings"
import wallet_browser "onaz:chain/wallet/browser"

receipt_params_builder :: proc(user: rawptr, b: ^strings.Builder) {
	p := (^Receipt_Params)(user)
	rpc.param_hash(b, p.hash)
}

start_phase2_chain_check :: proc(s: ^Sample) {
	id, berr := browser.fetch_adapter_begin(&s.fetch, "eth_chainId")
	if berr != nil {
		destroy_rpc_error(berr, s.allocator)
		fail(s, .Phase2ChainStart)
		return
	}
	s.chain_request_id = id
	s.step = .Phase2ChainCheck
}

phase2_initial_load_ok :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.revision != 1 || len(event.bytes) == 0 ||
		len(event.bytes) > len(s.record_buf) {
		fail(s, .InitialLoadEvent)
		return
	}
	ok_check(s)
	copy(s.record_buf[:len(event.bytes)], event.bytes)
	s.record_len = len(event.bytes)
	s.phase = 2
	start_phase2_chain_check(s)
}

run_phase2_restore :: proc(s: ^Sample) {
	attempt, uerr := client.async_tx_recovery_unknown(
		&s.evm_client,
		s.caller,
		CHAIN_ID,
		s.record_buf[:s.record_len],
	)
	if uerr != nil {
		destroy_client_error(uerr, s.allocator)
		fail(s, .Phase2Unknown)
		return
	}
	if attempt.hash != s.expected_hash || attempt.chain_id != CHAIN_ID ||
		attempt.signer != s.sender || attempt.nonce != NONCE ||
		attempt.origin != ORIGIN {
		fail(s, .Phase2UnknownFields)
		return
	}
	s.attempt_hash = attempt.hash
	ok_check(s)
	stale := [?]u8{0x53, 0x54, 0x41, 0x4c, 0x45}
	_, stale_status := wallet_browser.wallet_storage_save(&s.storage, stale[:], 0)
	if stale_status != .Ok {
		fail(s, .Phase2StaleStart)
		return
	}
	s.step = .Phase2StaleConflict
}

phase2_stale_conflict_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.status != .Conflict || event.revision != 0 || len(event.bytes) != 0 {
		fail(s, .Phase2StaleEvent)
		return
	}
	ok_check(s)
	_, load_status := wallet_browser.wallet_storage_load(&s.storage)
	if load_status != .Ok {
		fail(s, .Phase2VerifyConflictLoad)
		return
	}
	s.step = .Phase2PostConflictLoad
}

start_phase2_receipt_lookup :: proc(s: ^Sample) {
	s.receipt_params.hash = s.attempt_hash
	id, berr := browser.fetch_adapter_begin_builder(
		&s.fetch,
		"eth_getTransactionReceipt",
		&s.receipt_params,
		receipt_params_builder,
	)
	if berr != nil {
		destroy_rpc_error(berr, s.allocator)
		fail(s, .Phase2ReceiptStart)
		return
	}
	s.receipt_request_id = id
	s.step = .Phase2ReceiptWait
}

phase2_post_conflict_load_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.status != .Ok || event.revision != 1 ||
		!bytes_equal(event.bytes, s.record_buf[:s.record_len]) {
		fail(s, .Phase2VerifyConflictLoad)
		return
	}
	ok_check(s)
	wrong_hash := s.attempt_hash
	wrong_hash[0] ~= 0x01
	_, cerr := client.async_tx_recovery_cleanup(
		&s.evm_client,
		s.caller,
		CHAIN_ID,
		s.record_buf[:s.record_len],
		1,
		wrong_hash,
	)
	if cerr == nil {
		fail(s, .Phase2WrongCleanup)
		return
	}
	destroy_client_error(cerr, s.allocator)
	ok_check(s)
	start_phase2_receipt_lookup(s)
}

receipt_matches :: proc(s: ^Sample, receipt: ^rpc.Receipt) -> bool {
	block_hash, has_block_hash := receipt.block_hash.?
	block_number, has_block_number := receipt.block_number.?
	status, has_status := receipt.status.?
	to, has_to := receipt.to.?
	return receipt.transaction_hash == s.attempt_hash &&
		receipt.transaction_hash == s.expected_hash &&
		has_block_hash && block_hash == s.expected_receipt_block_hash &&
		has_block_number && block_number == EXPECTED_RECEIPT_BLOCK_NUMBER &&
		has_status && status == 1 &&
		receipt.from == s.sender && has_to && to == s.recipient
}

handle_receipt_reply :: proc(s: ^Sample, event: browser.Adapter_Event) {
	s.receipt_request_id = 0
	if event.err != nil {
		fail(s, .Phase2ReceiptEvent)
		return
	}
	maybe_receipt, derr := rpc.decode_result_receipt(event.result, s.allocator)
	if derr != nil {
		destroy_rpc_error(derr, s.allocator)
		fail(s, .Phase2ReceiptDecode)
		return
	}
	receipt, has_receipt := maybe_receipt.?
	if !has_receipt {
		fail(s, .Phase2ReceiptMissing)
		return
	}
	defer rpc.receipt_destroy(&receipt, s.allocator)
	if receipt.transaction_hash != s.attempt_hash {
		fail(s, .Phase2ReceiptHash)
		return
	}
	if !receipt_matches(s, &receipt) {
		fail(s, .Phase2ReceiptIdentity)
		return
	}
	cleanup_token, cerr := client.async_tx_recovery_cleanup(
		&s.evm_client,
		s.caller,
		CHAIN_ID,
		s.record_buf[:s.record_len],
		1,
		receipt.transaction_hash,
	)
	if cerr != nil {
		destroy_client_error(cerr, s.allocator)
		fail(s, .Phase2Cleanup)
		return
	}
	if cleanup_token.revision != 1 || cleanup_token.hash != s.attempt_hash ||
		!bytes_equal(cleanup_token.record, s.record_buf[:s.record_len]) {
		fail(s, .Phase2CleanupFields)
		return
	}
	ok_check(s)
	empty: [0]u8
	_, save_status := wallet_browser.wallet_storage_save(&s.storage, empty[:], 1)
	if save_status != .Ok {
		fail(s, .Phase2TombstoneStart)
		return
	}
	s.step = .Phase2Tombstone
}

handle_chain_reply :: proc(s: ^Sample, event: browser.Adapter_Event) {
	s.chain_request_id = 0
	if event.err != nil {
		fail(s, .Phase2ChainEvent)
		return
	}
	chain, derr := rpc.decode_result_u64(event.result, s.allocator)
	if derr != nil {
		destroy_rpc_error(derr, s.allocator)
		fail(s, .Phase2ChainValue)
		return
	}
	if chain != CHAIN_ID {
		fail(s, .Phase2ChainValue)
		return
	}
	s.evm_client.chain_id = chain
	ok_check(s)
	run_phase2_restore(s)
}

phase2_tombstone_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.status != .Ok || event.revision != 2 || len(event.bytes) != 0 {
		fail(s, .Phase2TombstoneEvent)
		return
	}
	ok_check(s)
	_, load_status := wallet_browser.wallet_storage_load(&s.storage)
	if load_status != .Ok {
		fail(s, .Phase2VerifyTombstoneLoad)
		return
	}
	s.step = .Phase2VerifyLoad
}

phase2_verify_load_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.status != .Ok || event.revision != 2 || len(event.bytes) != 0 {
		fail(s, .Phase2VerifyTombstoneLoad)
		return
	}
	ok_check(s)
	empty: [0]u8
	_, uerr := client.async_tx_recovery_unknown(
		&s.evm_client,
		s.caller,
		CHAIN_ID,
		empty[:],
	)
	if uerr == nil {
		fail(s, .Phase2EmptyRecordAccepted)
		return
	}
	destroy_client_error(uerr, s.allocator)
	ok_check(s)
	_, save_status := wallet_browser.wallet_storage_save(
		&s.storage,
		s.record_buf[:s.record_len],
		1,
	)
	if save_status != .Ok {
		fail(s, .Phase2StaleTombstoneStart)
		return
	}
	s.step = .Phase2StaleTombstone
}

phase2_stale_tombstone_event :: proc(s: ^Sample, event: wallet_browser.Wallet_Storage_Event) {
	if event.status != .Conflict || event.revision != 0 || len(event.bytes) != 0 {
		fail(s, .Phase2StaleTombstoneEvent)
		return
	}
	succeed_phase2(s)
}
