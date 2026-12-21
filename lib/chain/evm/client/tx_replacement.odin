package client

import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

// Optional replacement observation over borrowed RPC values. The host must
// supply a canonical block it has independently verified for the attempt's
// chain and apply its own finality/reorg policy before acting. Null, pending,
// missing, mismatched or reorg-stale evidence is Insufficient, never dropped.
// This helper performs no RPC, deduplication, retirement, cleanup or signing.

Tx_Replacement_Status :: enum u8 {
	Insufficient,
	Original_Mined,
	Replaced,
}

// Tx_Replacement_Observation reports only verified membership. reverted is
// receipt status 0. possible_cancellation_pattern is a shape heuristic only:
// zero-value, empty-input self-send for known types 0/1/2; it excludes EIP-7702,
// does not inspect account code/delegation designators, and never proves intent.
Tx_Replacement_Observation :: struct {
	status:                       Tx_Replacement_Status,
	reverted:                     bool,
	possible_cancellation_pattern: bool,
	hash:                         types.Hash,
	block_hash:                   types.Hash,
	block_number:                 u64,
	transaction_index:            u64,
}

@(private, require_results)
tx_replacement_scope_ok :: proc(
	attempt: Async_Tx_Attempt,
	caller: Wallet_Caller,
	verified_chain_id: u64,
) -> bool {
	if !async_tx_attempt_is_valid(attempt) || verified_chain_id != attempt.chain_id {
		return false
	}
	if caller.permissions == nil || caller.origin != attempt.origin {
		return false
	}
	granted, has_grant := origin_permissions_lookup(caller.permissions, caller.origin)
	return has_grant && granted == attempt.signer
}

@(private, require_results)
tx_replacement_same_optional_address :: proc(a, b: Maybe(types.Address)) -> bool {
	av, aok := a.?
	bv, bok := b.?
	if aok != bok {
		return false
	}
	return !aok || av == bv
}

@(private, require_results)
tx_replacement_same_optional_u64 :: proc(a, b: Maybe(u64)) -> bool {
	av, aok := a.?
	bv, bok := b.?
	if aok != bok {
		return false
	}
	return !aok || av == bv
}

@(private, require_results)
tx_replacement_same_optional_hash :: proc(a, b: Maybe(types.Hash)) -> bool {
	av, aok := a.?
	bv, bok := b.?
	if aok != bok {
		return false
	}
	return !aok || av == bv
}

@(private, require_results)
tx_replacement_bytes_equal :: proc(a, b: []u8) -> bool {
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

@(private, require_results)
tx_replacement_receipt_matches :: proc(
	receipt: ^rpc.Receipt,
	tx: ^rpc.Transaction_Info,
	block_hash: types.Hash,
	block_number: u64,
	index: u64,
) -> (reverted: bool, ok: bool) {
	if receipt == nil || receipt.transaction_hash != tx.hash ||
		receipt.transaction_index != index || receipt.from != tx.from {
		return false, false
	}
	r_hash, has_hash := receipt.block_hash.?
	r_number, has_number := receipt.block_number.?
	if !has_hash || !has_number || r_hash != block_hash || r_number != block_number {
		return false, false
	}
	if !tx_replacement_same_optional_address(receipt.to, tx.to) {
		return false, false
	}
	status, has_status := receipt.status.?
	if !has_status || status > 1 {
		return false, false
	}
	if receipt_type, receipt_has_type := receipt.tx_type.?; receipt_has_type {
		if tx_type, tx_has_type := tx.tx_type.?; tx_has_type && receipt_type != tx_type {
			return false, false
		}
	}
	return status == 0, true
}

@(private, require_results)
tx_replacement_block_member_matches :: proc(
	member: ^rpc.Transaction_Info,
	tx: ^rpc.Transaction_Info,
) -> bool {
	if member.hash != tx.hash || member.from != tx.from || member.nonce != tx.nonce ||
		!tx_replacement_same_optional_u64(member.chain_id, tx.chain_id) ||
		!tx_replacement_same_optional_u64(member.block_number, tx.block_number) ||
		!tx_replacement_same_optional_hash(member.block_hash, tx.block_hash) ||
		!tx_replacement_same_optional_u64(member.transaction_index, tx.transaction_index) ||
		!tx_replacement_same_optional_address(member.to, tx.to) ||
		!tx_replacement_same_optional_u64(member.tx_type, tx.tx_type) ||
		!types.u256_eq(member.value, tx.value) ||
		!tx_replacement_bytes_equal(member.input, tx.input) {
		return false
	}
	return true
}

@(private, require_results)
tx_replacement_block_contains :: proc(
	block: ^rpc.Block_Header,
	tx: ^rpc.Transaction_Info,
	index: u64,
) -> bool {
	if len(block.transaction_hashes) > 0 && len(block.transactions) > 0 &&
		len(block.transaction_hashes) != len(block.transactions) {
		return false
	}
	has_evidence := false
	if len(block.transaction_hashes) > 0 {
		if index >= u64(len(block.transaction_hashes)) {
			return false
		}
		if block.transaction_hashes[int(index)] != tx.hash {
			return false
		}
		has_evidence = true
	}
	if len(block.transactions) > 0 {
		if index >= u64(len(block.transactions)) {
			return false
		}
		member := &block.transactions[int(index)]
		if !tx_replacement_block_member_matches(member, tx) {
			return false
		}
		has_evidence = true
	}
	return has_evidence
}

@(private, require_results)
tx_replacement_is_cancellation_pattern :: proc(tx: ^rpc.Transaction_Info) -> bool {
	tx_type, has_type := tx.tx_type.?
	if !has_type || (tx_type != 0 && tx_type != 1 && tx_type != 2) {
		return false
	}
	if !types.u256_is_zero(tx.value) || len(tx.input) != 0 {
		return false
	}
	to, has_to := tx.to.?
	return has_to && to == tx.from
}

// tx_replacement_observe classifies one borrowed tx/receipt/canonical block
// tuple. It requires exact caller origin/grant, signer, chain, block membership
// and matching tx/receipt identity; anything else returns Insufficient.
@(require_results)
tx_replacement_observe :: proc(
	attempt: Async_Tx_Attempt,
	caller: Wallet_Caller,
	verified_chain_id: u64,
	block: ^rpc.Block_Header,
	tx: ^rpc.Transaction_Info,
	receipt: ^rpc.Receipt,
) -> Tx_Replacement_Observation {
	if !tx_replacement_scope_ok(attempt, caller, verified_chain_id) ||
		block == nil || tx == nil || receipt == nil ||
		attempt.nonce == ~u64(0) || tx.nonce == ~u64(0) {
		return {}
	}
	block_hash, has_block_hash := block.hash.?
	block_number, has_block_number := block.number.?
	if !has_block_hash || !has_block_number || block_hash == (types.Hash{}) ||
		tx.hash == (types.Hash{}) || tx.from != attempt.signer || tx.nonce != attempt.nonce {
		return {}
	}
	tx_chain, has_chain := tx.chain_id.?
	if !has_chain || tx_chain != verified_chain_id {
		return {}
	}
	tx_block_hash, has_tx_block_hash := tx.block_hash.?
	tx_block_number, has_tx_block_number := tx.block_number.?
	index, has_index := tx.transaction_index.?
	if !has_tx_block_hash || !has_tx_block_number || !has_index ||
		tx_block_hash != block_hash || tx_block_number != block_number ||
		!tx_replacement_block_contains(block, tx, index) {
		return {}
	}
	reverted, receipt_ok := tx_replacement_receipt_matches(
		receipt, tx, block_hash, block_number, index,
	)
	if !receipt_ok {
		return {}
	}
	status := Tx_Replacement_Status.Original_Mined
	if tx.hash != attempt.hash {
		status = .Replaced
	}
	pattern := false
	if status == .Replaced {
		pattern = tx_replacement_is_cancellation_pattern(tx)
	}
	return Tx_Replacement_Observation{
		status                        = status,
		reverted                      = reverted,
		possible_cancellation_pattern = pattern,
		hash                          = tx.hash,
		block_hash                    = block_hash,
		block_number                  = block_number,
		transaction_index             = index,
	}
}
