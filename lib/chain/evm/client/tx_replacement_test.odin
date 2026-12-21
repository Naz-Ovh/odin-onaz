package client

import "core:mem"
import "core:testing"
import rpc "onaz:chain/evm/rpc"
import types "onaz:chain/evm/types"

@(private)
TX_REPL_TEST_ORIGIN :: "https://r5.example"
@(private)
TX_REPL_REPLACED_HASH :: "0x1111111111111111111111111111111111111111111111111111111111111111"

@(private)
Tx_Repl_Env :: struct {
	attempt: Async_Tx_Attempt,
	perms:   Origin_Permissions,
	caller:  Wallet_Caller,
	block:   rpc.Block_Header,
	tx:      rpc.Transaction_Info,
	receipt: rpc.Receipt,
	hashes:  [4]types.Hash,
	address: types.Address,
}

@(private)
tx_repl_env_init :: proc(env: ^Tx_Repl_Env, tx_hash: types.Hash) -> bool {
	env.attempt = Async_Tx_Attempt{
		version  = ASYNC_TX_ATTEMPT_VERSION,
		hash     = must_hash(SEND_TX_HASH),
		chain_id = 1,
		signer   = must_addr(ANVIL0_HEX),
		nonce    = 7,
		origin   = TX_REPL_TEST_ORIGIN,
	}
	env.perms = origin_permissions_init()
	if origin_permissions_grant(&env.perms, TX_REPL_TEST_ORIGIN, env.attempt.signer) != nil {
		return false
	}
	env.caller = Wallet_Caller{origin = TX_REPL_TEST_ORIGIN, permissions = &env.perms}
	block_hash := must_hash("0xabababababababababababababababababababababababababababababababab")
	env.address = must_addr(ANVIL1_HEX)
	env.hashes[3] = tx_hash
	env.block = rpc.Block_Header{
		number             = 100,
		hash               = block_hash,
		transaction_hashes = env.hashes[:],
	}
	env.tx = rpc.Transaction_Info{
		hash              = tx_hash,
		from              = env.attempt.signer,
		to                = env.address,
		nonce             = env.attempt.nonce,
		value             = types.u256_from_u64(1),
		gas               = 21000,
		input             = nil,
		block_number      = 100,
		block_hash        = block_hash,
		transaction_index = 3,
		tx_type           = 2,
		chain_id          = 1,
	}
	env.receipt = rpc.Receipt{
		transaction_hash  = tx_hash,
		transaction_index = 3,
		block_hash        = block_hash,
		block_number      = 100,
		from              = env.attempt.signer,
		to                = env.address,
		status             = 1,
	}
	return true
}

@(private)
tx_repl_env_destroy :: proc(env: ^Tx_Repl_Env) {
	origin_permissions_destroy(&env.perms)
}

@(private)
tx_repl_expect :: proc(
	t: ^testing.T,
	env: ^Tx_Repl_Env,
	want: Tx_Replacement_Status,
) -> Tx_Replacement_Observation {
	obs := tx_replacement_observe(
		env.attempt, env.caller, env.attempt.chain_id, &env.block, &env.tx, &env.receipt,
	)
	testing.expect_value(t, obs.status, want)
	return obs
}

@(test)
test_tx_replacement_original_reverted_and_replaced :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(SEND_TX_HASH)))
	defer tx_repl_env_destroy(&env)
	obs := tx_repl_expect(t, &env, .Original_Mined)
	testing.expect(t, !obs.reverted && !obs.possible_cancellation_pattern)
	testing.expect(t, obs.hash == env.tx.hash && obs.block_number == 100 && obs.transaction_index == 3)

	receipt_reverted := env.receipt
	receipt_reverted.status = 0
	rev := tx_replacement_observe(
		env.attempt, env.caller, 1, &env.block, &env.tx, &receipt_reverted,
	)
	testing.expect_value(t, rev.status, .Original_Mined)
	testing.expect(t, rev.reverted)

	tx_repl_env_destroy(&env)
	replacement := must_hash(TX_REPL_REPLACED_HASH)
	testing.expect(t, tx_repl_env_init(&env, replacement))
	rep := tx_repl_expect(t, &env, .Replaced)
	testing.expect(t, rep.hash == replacement && !rep.reverted && !rep.possible_cancellation_pattern)
}

@(test)
test_tx_replacement_cancellation_shape_exclusions :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(TX_REPL_REPLACED_HASH)))
	defer tx_repl_env_destroy(&env)
	self := env.tx
	self.to = self.from
	self.value = {}
	self.input = nil
	self.tx_type = 2
	rec := env.receipt
	rec.to = self.to
	obs := tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect_value(t, obs.status, .Replaced)
	testing.expect(t, obs.possible_cancellation_pattern)

	self.tx_type = 4
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
	self.tx_type = 3
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
	self.tx_type = 0
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, obs.possible_cancellation_pattern)
	self.tx_type = 1
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, obs.possible_cancellation_pattern)
	self.tx_type = nil
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
	self.tx_type = 2
	self.value = types.u256_from_u64(1)
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
	self.value = {}
	self.input = []u8{0x01}
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
	self.input = nil
	self.to = env.address
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &self, &rec)
	testing.expect(t, !obs.possible_cancellation_pattern)
}

@(test)
test_tx_replacement_scope_and_null_insufficient :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(SEND_TX_HASH)))
	defer tx_repl_env_destroy(&env)
	bad_caller := env.caller
	bad_caller.origin = "https://other.example"
	testing.expect_value(t, tx_replacement_observe(env.attempt, bad_caller, 1, &env.block, &env.tx, &env.receipt).status, .Insufficient)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 2, &env.block, &env.tx, &env.receipt).status, .Insufficient)
	testing.expect(t, origin_permissions_revoke(&env.perms, TX_REPL_TEST_ORIGIN))
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &env.receipt).status, .Insufficient)
	testing.expect(t, origin_permissions_grant(&env.perms, TX_REPL_TEST_ORIGIN, env.attempt.signer) == nil)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, nil, &env.tx, &env.receipt).status, .Insufficient)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, nil, &env.receipt).status, .Insufficient)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, nil).status, .Insufficient)

	pending := env.tx
	pending.block_hash = nil
	pending.block_number = nil
	pending.transaction_index = nil
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &pending, &env.receipt).status, .Insufficient)
	empty_block := env.block
	empty_block.transaction_hashes = nil
	empty_block.transactions = nil
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &empty_block, &env.tx, &env.receipt).status, .Insufficient)
	bad_attempt := env.attempt
	bad_attempt.version = 0
	testing.expect_value(t, tx_replacement_observe(bad_attempt, env.caller, 1, &env.block, &env.tx, &env.receipt).status, .Insufficient)
	// EIP-2681: nonce 2^64-1 cannot be included.
	max_nonce_attempt := env.attempt
	max_nonce_attempt.nonce = ~u64(0)
	max_tx := env.tx
	max_tx.nonce = ~u64(0)
	testing.expect_value(t, tx_replacement_observe(max_nonce_attempt, env.caller, 1, &env.block, &max_tx, &env.receipt).status, .Insufficient)
}

@(test)
test_tx_replacement_spoofed_fields_and_membership :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(SEND_TX_HASH)))
	defer tx_repl_env_destroy(&env)
	bad_tx := env.tx
	bad_tx.from = must_addr(ANVIL1_HEX)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &bad_tx, &env.receipt).status, .Insufficient)
	bad_tx = env.tx
	bad_tx.nonce += 1
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &bad_tx, &env.receipt).status, .Insufficient)
	bad_tx = env.tx
	bad_tx.chain_id = nil
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &bad_tx, &env.receipt).status, .Insufficient)
	bad_tx = env.tx
	bad_tx.chain_id = 2
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &bad_tx, &env.receipt).status, .Insufficient)

	bad_receipt := env.receipt
	bad_receipt.from = must_addr(ANVIL1_HEX)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &bad_receipt).status, .Insufficient)
	bad_receipt = env.receipt
	bad_receipt.block_hash = env.block.hash
	bad_receipt.block_number = 101
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &bad_receipt).status, .Insufficient)
	bad_receipt = env.receipt
	bad_receipt.transaction_index += 1
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &bad_receipt).status, .Insufficient)
	bad_receipt = env.receipt
	bad_receipt.status = nil
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &bad_receipt).status, .Insufficient)
	bad_receipt.status = 2
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &bad_receipt).status, .Insufficient)

	bad_block := env.block
	bad_block.transaction_hashes = nil
	members: [4]rpc.Transaction_Info
	members[3] = env.tx
	bad_block.transactions = members[:]
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &bad_block, &env.tx, &env.receipt).status, .Original_Mined)
	members[3].nonce += 1
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &bad_block, &env.tx, &env.receipt).status, .Insufficient)
	members[3] = env.tx
	bad_block.transaction_hashes = env.hashes[:]
	env.hashes[3] = must_hash(TX_REPL_REPLACED_HASH)
	testing.expect_value(t, tx_replacement_observe(env.attempt, env.caller, 1, &bad_block, &env.tx, &env.receipt).status, .Insufficient)
	env.hashes[3] = env.tx.hash
}

@(test)
test_tx_replacement_reorg_and_no_heap :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(SEND_TX_HASH)))
	defer tx_repl_env_destroy(&env)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	defer context.allocator = old
	context.allocator = mem.tracking_allocator(&track)

	obs := tx_replacement_observe(env.attempt, env.caller, 1, &env.block, &env.tx, &env.receipt)
	testing.expect_value(t, obs.status, .Original_Mined)
	stale_block := env.block
	stale_receipt := env.receipt
	stale_block.hash = must_hash(TX_REPL_REPLACED_HASH)
	stale_receipt.block_hash = stale_block.hash
	// Reorged block contains a different member at the same height/index.
	stale_block.transaction_hashes = nil
	members: [4]rpc.Transaction_Info
	members[3] = env.tx
	members[3].hash = must_hash(TX_REPL_REPLACED_HASH)
	stale_block.transactions = members[:]
	stale_obs := tx_replacement_observe(
		env.attempt, env.caller, 1, &stale_block, &env.tx, &stale_receipt,
	)
	testing.expect_value(t, stale_obs.status, .Insufficient)
	testing.expect(t, env.tx.block_hash.? == env.block.hash.?)
	testing.expect(t, env.receipt.block_hash.? == env.block.hash.?)
	testing.expect(t, env.tx.nonce == env.attempt.nonce)
	testing.expect_value(t, track.total_allocation_count, 0)
}

@(test)
test_tx_replacement_conflicting_member_receipt_type_and_counts :: proc(t: ^testing.T) {
	env: Tx_Repl_Env
	testing.expect(t, tx_repl_env_init(&env, must_hash(SEND_TX_HASH)))
	defer tx_repl_env_destroy(&env)
	members: [5]rpc.Transaction_Info
	members[3] = env.tx
	block := env.block
	block.transaction_hashes = nil
	block.transactions = members[:4]
	obs := tx_replacement_observe(env.attempt, env.caller, 1, &block, &env.tx, &env.receipt)
	testing.expect_value(t, obs.status, .Original_Mined)

	check_bad :: proc(t: ^testing.T, env: ^Tx_Repl_Env, block: ^rpc.Block_Header, tx: ^rpc.Transaction_Info, receipt: ^rpc.Receipt) {
		got := tx_replacement_observe(env.attempt, env.caller, 1, block, tx, receipt)
		testing.expect_value(t, got.status, .Insufficient)
	}
	members[3] = env.tx
	members[3].block_hash = must_hash(TX_REPL_REPLACED_HASH)
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].block_hash = nil
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].block_number = 101
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].transaction_index = 2
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].to = env.tx.from
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].value = types.u256_from_u64(2)
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].input = []u8{0x01}
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].tx_type = 0
	check_bad(t, &env, &block, &env.tx, &env.receipt)
	members[3] = env.tx
	members[3].block_number = nil
	check_bad(t, &env, &block, &env.tx, &env.receipt)

	// Full-member and hash-list representations must have equal counts when both exist.
	members[3] = env.tx
	block.transactions = members[:]
	block.transaction_hashes = env.hashes[:]
	check_bad(t, &env, &block, &env.tx, &env.receipt)

	// Receipt type must agree when both receipt and tx types are known.
	good_block := env.block
	receipt_typed := env.receipt
	receipt_typed.tx_type = 2
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &good_block, &env.tx, &receipt_typed)
	testing.expect_value(t, obs.status, .Original_Mined)
	receipt_typed.tx_type = 0
	check_bad(t, &env, &good_block, &env.tx, &receipt_typed)
	tx_untyped := env.tx
	tx_untyped.tx_type = nil
	receipt_typed.tx_type = 2
	obs = tx_replacement_observe(env.attempt, env.caller, 1, &good_block, &tx_untyped, &receipt_typed)
	testing.expect_value(t, obs.status, .Original_Mined)
}
