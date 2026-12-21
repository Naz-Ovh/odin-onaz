#+build js
package main

import "base:runtime"
import browser "onaz:chain/evm/rpc/browser"
import client "onaz:chain/evm/client"
import rpc "onaz:chain/evm/rpc"
import signer "onaz:chain/evm/signer"
import types "onaz:chain/evm/types"
import wallet_browser "onaz:chain/wallet/browser"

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

destroy_client_error :: proc(err: client.Error, allocator: runtime.Allocator) {
	if err != nil {
		err_copy := err
		client.error_destroy(&err_copy, allocator)
	}
}

destroy_rpc_error :: proc(err: rpc.Error, allocator: runtime.Allocator) {
	if err != nil {
		err_copy := err
		rpc.error_destroy(&err_copy, allocator)
	}
}

cleanup :: proc(s: ^Sample) {
	if s == nil {
		return
	}
	if s.has_recovery {
		client.async_tx_recovery_destroy(&s.recovery)
		s.has_recovery = false
	}
	client.async_tx_destroy(&s.tx)
	wallet_browser.wallet_storage_destroy(&s.storage)
	browser.fetch_adapter_destroy(&s.fetch)
	if s.has_permissions {
		client.origin_permissions_destroy(&s.permissions)
		s.has_permissions = false
	}
	if s.has_client {
		client.client_destroy(&s.evm_client)
		s.has_client = false
	}
}

fail :: proc(s: ^Sample, code: Check_Id) {
	if s == nil || s.done {
		return
	}
	s.failed += 1
	s.error_code = int(code)
	s.done = true
	cleanup(s)
	sample_signal_done(0, s.phase, i32(s.completed), i32(s.failed), i32(s.error_code))
}

succeed_phase2 :: proc(s: ^Sample) {
	if s == nil || s.done {
		return
	}
	s.completed += 1
	s.done = true
	cleanup(s)
	sample_signal_done(1, 2, i32(s.completed), 0, 0)
}

ok_check :: proc(s: ^Sample) {
	s.completed += 1
}

signal_phase1_handoff :: proc(s: ^Sample) {
	if s == nil || s.done {
		return
	}
	s.completed += 1
	s.done = true
	// Keep the fetch adapter and its pending loopback send alive until the
	// runner kills this browser process.
	sample_signal_done(1, 1, i32(s.completed), 0, 0)
}

init_state :: proc(s: ^Sample) -> bool {
	s.session_token = sample_session_token()
	if s.session_token == 0 {
		fail(s, .ConfigUrl)
		return false
	}
	sender, sender_err := types.address_from_hex(SENDER_HEX)
	recipient, recipient_err := types.address_from_hex(RECIPIENT_HEX)
	expected, hash_err := rpc.parse_data_hash(EXPECTED_HASH_HEX)
	receipt_block, block_err := rpc.parse_data_hash(EXPECTED_RECEIPT_BLOCK_HASH_HEX)
	if sender_err != .None || recipient_err != .None || hash_err != nil || block_err != nil {
		destroy_rpc_error(hash_err, context.allocator)
		destroy_rpc_error(block_err, context.allocator)
		fail(s, .SignerInit)
		return false
	}
	s.sender = sender
	s.recipient = recipient
	s.expected_hash = expected
	s.expected_receipt_block_hash = receipt_block
	local, lerr := signer.from_hex(KEY_HEX)
	if lerr != .None {
		fail(s, .SignerInit)
		return false
	}
	sgn: signer.Signer = local
	s.evm_client = client.client_init(rpc.client_init(rpc.Mock_Transport{}), sgn, s.allocator)
	s.has_client = true
	ok_check(s)

	s.permissions = client.origin_permissions_init(s.allocator)
	s.has_permissions = true
	if gerr := client.origin_permissions_grant(&s.permissions, ORIGIN, sender); gerr != nil {
		destroy_client_error(gerr, s.allocator)
		fail(s, .Grant)
		return false
	}
	s.caller = client.Wallet_Caller{origin = ORIGIN, permissions = &s.permissions}
	ok_check(s)

	scratch := client.Async_Tx_Recovery_Scratch{
		origin = s.origin_buf[:],
		record = s.record_buf[:],
	}
	if rerr := client.async_tx_recovery_init(
		&s.evm_client,
		&s.tx,
		&s.recovery,
		s.caller,
		scratch,
	); rerr != nil {
		destroy_client_error(rerr, s.allocator)
		fail(s, .RecoveryInit)
		return false
	}
	s.has_recovery = true
	ok_check(s)
	return true
}
