package evm_frame_tx

import types "onaz:chain/evm/types"

// Every provisional number of EIP-8141 lives here: the type byte, verifier
// addresses, gas costs, selectors, data lengths and limits. The snapshot is
// commit ab15ef231550cb202792fa99e16e821ba10fbc7b (2026-12-24, Draft).

EIP_8141_COMMIT :: "ab15ef231550cb202792fa99e16e821ba10fbc7b"

// Transaction envelope and frame bounds.
FRAME_TX_TYPE :: u8(0x06)
MAX_FRAMES :: 64
MAX_PROOF_LEN :: u64(0xFFFF_FFFF)

// Sizes of signatures, claims and protocol verifier proofs.
SIG_HASH_LEN :: 32
WIDE_SIG_HASH_LEN :: 40
CLAIM_KEY_MIN :: 32
CLAIM_KEY_MAX :: 64
CLAIM_MSG_MIN :: 32
CLAIM_MSG_MAX :: 64
CLAIM_LENGTH_BYTES :: 2
CLAIM_MIN :: CLAIM_LENGTH_BYTES + CLAIM_KEY_MIN + CLAIM_MSG_MIN
CLAIM_MAX :: CLAIM_LENGTH_BYTES + CLAIM_KEY_MAX + CLAIM_MSG_MAX
SECP256K1_PROOF_LEN :: 65
LEANSPHINCS_KEY_LEN :: 40
LEANSPHINCS_MSG_LEN :: 40
LEANSPHINCS_SIGNATURE_LEN :: 6772

// Gas costs and limits.
FRAME_TX_INTRINSIC_COST :: u64(9000)
FRAME_TX_PER_FRAME_COST :: u64(475)
PROOF_FLOOR_GAS_PER_BYTE :: u64(48)
FLOOR_GAS_PER_BYTE :: u64(64)
STANDARD_TOKEN_COST :: u64(4)
TOTAL_COST_FLOOR_PER_TOKEN :: u64(16)
TX_MAX_GAS_LIMIT :: u64(16_777_216)
TX_MAX_TOTAL_GAS_LIMIT :: u64(4_294_967_295)
TX_VALUE_COST :: u64(6_000)
CPSB :: u64(1_530)
STATE_BYTES_PER_NEW_ACCOUNT :: u64(120)
STATE_BYTES_PER_AUTH_BASE :: u64(23)
SETSELFDELEGATE_WRITE_GAS :: u64(9_000)
VOUCH_GAS :: u64(100)
MAX_REFUND_QUOTIENT :: u64(5)
GAS_PER_BLOB :: u64(131_072)
SECP256K1_VERIFIER_GAS :: u64(3000)
LEANSPHINCS_VERIFIER_GAS :: u64(23_500)
VERSIONED_HASH_VERSION_KZG :: u8(0x01)

// Mempool validation-prefix budgets (policy, not block validity).
MAX_VERIFY_GAS :: u64(100_000)
MAX_VERIFY_STATE_GAS :: u64(500_000)

// Flags and approval scopes.
APPROVE_NONE :: u8(0x0)
APPROVE_PAYMENT :: u8(0x1)
APPROVE_EXECUTION :: u8(0x2)
APPROVE_EXECUTION_AND_PAYMENT :: u8(0x3)
APPROVE_SCOPE_MASK :: u8(0x3)
ATOMIC_BATCH_FLAG :: u8(0x4)
ELIDED_FLAG :: u8(0x40)

// Default code selectors and fixed data lengths.
EXPIRY_DATA_LENGTH :: 8
SET_DELEGATE_SELECTOR :: u8(0x00)
SET_DELEGATE_DATA_LENGTH :: 21
SET_KEY_SELECTOR :: u8(0x01)
SET_KEY_DATA_MIN :: 1 + 20 + CLAIM_KEY_MIN
SET_KEY_DATA_MAX :: 1 + 20 + CLAIM_KEY_MAX
VOUCH_SELECTOR :: u8(0x02)
VOUCH_DATA_LENGTH :: 65

// Reserved protocol addresses (provisional devnet assignments).
ENTRY_POINT :: types.Address{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xaa,
}
SECP256K1_VERIFIER :: types.Address{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x81, 0xa1,
}
LEANSPHINCS_VERIFIER :: types.Address{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x81, 0xa3,
}
DEFAULT_ACCOUNT :: types.Address{
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x81, 0x41,
}
EXPIRY_VERIFIER :: types.Address{
	0x81, 0x41, 0x3f, 0x0c, 0xf1, 0x2e, 0x9b, 0x6a, 0x49, 0xb1,
	0xd0, 0x43, 0x9e, 0x08, 0x1c, 0x57, 0x7d, 0x57, 0xff, 0xff,
}

// KEY_SLOT is the EIP-7201 slot of namespace eip8141.key.
KEY_SLOT :: types.Hash{
	0x4c, 0xf1, 0x10, 0xaf, 0x06, 0x14, 0xb7, 0xab,
	0xfd, 0xf5, 0xbf, 0xd6, 0x05, 0x16, 0xd2, 0xaf,
	0x65, 0x41, 0xbc, 0x1d, 0x8b, 0xea, 0x93, 0x8b,
	0x41, 0x79, 0xb8, 0xd8, 0xc4, 0x95, 0xc5, 0x00,
}

// Defaults used by default_build_options for the common secp256k1 flow.
DEFAULT_PROOF_EXECUTION_GAS :: u64(3100)
DEFAULT_VERIFY_EXECUTION_GAS :: u64(50_000)
DEFAULT_EXPIRY_EXECUTION_GAS :: u64(30_000)
