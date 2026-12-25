package evm_frame_tx

// EXPERIMENTAL: Ethereum EIP-8141 frame transactions.
//
// This package implements the Draft specification pinned at commit
// ab15ef231550cb202792fa99e16e821ba10fbc7b (2026-12-24). The draft can still
// change, so only isolated experimental code should depend on it. The payload
// has type 0x06 and carries a series of frames with two-dimensional gas
// limits. Proof frames hold the verifier address, key, message and proof as
// plain data, so any signature scheme, including post-quantum ones, fits
// without callbacks. secp256k1 is built in; leanSPHINCS contributes sizes
// only. See README.md and lib/chain/evm/tx for the sibling envelopes.

import types "onaz:chain/evm/types"

// Frame_Mode selects how a frame executes.
Frame_Mode :: enum u8 {
	Default = 0,
	Verify  = 1,
	Sender  = 2,
	Proof   = 3,
}

// Frame_Flag names the eight flag bit positions of a frame.
Frame_Flag :: enum u8 {
	Approve_Payment   = 0,
	Approve_Execution = 1,
	Atomic_Batch      = 2,
	Reserved_3        = 3,
	Reserved_4        = 4,
	Reserved_5        = 5,
	Elided_Proof      = 6,
	Reserved_7        = 7,
}

// Frame_Flags is the raw flags byte of a frame as a bit set.
Frame_Flags :: bit_set[Frame_Flag; u8]

// Limits are the per-frame execution and state gas budgets.
Limits :: struct {
	execution: u64,
	state:     u64,
}

// Frame is one call in a frame transaction. A nil target is encoded as an
// empty string and resolves to the sender. data is borrowed by the holding
// Frame_Tx; see ownership notes on decode and build_secp256k1.
Frame :: struct {
	mode:   Frame_Mode,
	flags:  Frame_Flags,
	target: Maybe(types.Address),
	limits: Limits,
	value:  types.U256,
	data:   []u8,
}

// Frame_Tx is the EIP-8141 payload. chain_id, fees and blob hashes are the
// exact types of the EIP. frames and blob_versioned_hashes are owned slices
// after decode; frame data borrows the decoded input bytes.
Frame_Tx :: struct {
	chain_id:                 types.U256,
	nonce:                    u64,
	sender:                   types.Address,
	frames:                   []Frame,
	max_fee:                  types.U256,
	max_priority_fee_per_gas: types.U256,
	blob_versioned_hashes:    []types.Hash,
}

// Sig_Hashes carries the 32-byte canonical signature hash and the 40-byte
// wide signature hash. The canonical hash is also the transaction hash.
Sig_Hashes :: struct {
	sig_hash:      types.Hash,
	wide_sig_hash: [WIDE_SIG_HASH_LEN]u8,
}

// Fee_Budget is the worst-case base fee and the amount collected on approval
// for one including block.
Fee_Budget :: struct {
	blob_gas:         u64,
	required_max_fee: types.U256,
	max_cost:         types.U256,
}

// Call is one SENDER frame for build_secp256k1.
Call :: struct {
	target:         Maybe(types.Address),
	value:          types.U256,
	data:           []u8,
	execution_gas:  u64,
	state_gas:      u64,
}

// Build_Options configures build_secp256k1. Start from default_build_options
// so the approval scope and standard gas limits are filled in.
Build_Options :: struct {
	chain_id:                 types.U256,
	nonce:                    u64,
	sender:                   types.Address,
	max_fee:                  types.U256,
	max_priority_fee_per_gas: types.U256,
	blob_versioned_hashes:    []types.Hash,
	calls:                    []Call,
	expiry:                   Maybe(u64),
	atomic_batch:             bool,
	approval_scope:           Frame_Flags,
	proof_execution_gas:      u64,
	verify_execution_gas:     u64,
	verify_state_gas:         u64,
	expiry_execution_gas:     u64,
	pre_verify_frames:        []Frame,
	post_frames:              []Frame,
}

@(private, require_results)
flags_raw :: #force_inline proc(flags: Frame_Flags) -> u8 {
	return transmute(u8)flags
}

@(private, require_results)
flags_from_raw :: #force_inline proc(raw: u8) -> Frame_Flags {
	return transmute(Frame_Flags)raw
}
