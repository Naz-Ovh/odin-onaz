# EVM frame transactions (EIP-8141, EXPERIMENTAL)

`onaz:chain/evm/frame_tx` (package `evm_frame_tx`) implements the Draft
EIP-8141 frame transaction type (`0x06`) from the snapshot pinned at commit
`ab15ef231550cb202792fa99e16e821ba10fbc7b` (2026-12-24).

This package is **EXPERIMENTAL**. The EIP is a Draft: its type byte, verifier
addresses, gas costs, limits, encodings and default-code rules may still
change. Stable packages such as `tx`, `client` and `rpc` do not import this
package. All provisional numbers live in `constants.odin`.

## What it covers

- `Frame_Tx`, `Frame`, `Frame_Mode`, `Frame_Flags`, `Limits`.
- Strict `decode` (canonical RLP, exact item counts, no trailing bytes,
  bounds, 64-frame cap), checked `encoded_len`, `encode_buf` and `encode`.
- `validate` with one named error per static EIP constraint, including gas
  caps; `sig_hashes`, `tx_hash`, `payload_hash`, `intrinsic_gas`,
  `calldata_floor_gas`, `required_max_fee` and `fee_budget`.
- Proof frames as plain data: `claim_length`, `claim_resolve_buf`,
  `claim_resolve`, `claim_address_key`, `proof_data_reserve`, `set_proof`.
- Built-in secp256k1: `sign_secp256k1`, `verify_secp256k1`,
  `verify_secp256k1_frame` (low-s, `v` 0 or 1).
- `build_secp256k1` for an ordinary account sending one or more calls, with
  optional expiry, extra frames and atomic batches. `builder_destroy` frees
  its owned result. Decoded transactions borrow the input bytes; release
  their lists with `destroy`.
- Warning helpers for default-code operations: `set_delegate_data`,
  `set_key_data`, `vouch_data`. The set-delegate and set-key operations can
  lock an account for good; show them to the user and prefer an atomic batch.
- Sizes and constants for leanSPHINCS only; no implementation is provided,
  because its parameters are not final.

## Signing flow (any scheme)

Proof bytes are elided from the signature hash, so their exact length is
reserved before signing. Signing then fills the reserved bytes; the hash does
not change.

```odin
import "onaz:chain/evm/frame_tx"

// a. Reserve the proof length in the proof frame.
data, err := frame_tx.proof_data_reserve(key, zero32[:], proof_len)
// b. Ask for both signing hashes (32 and 40 bytes).
hashes, err := frame_tx.sig_hashes(&tx)
// c. Sign outside: hashes.sig_hash or hashes.wide_sig_hash.
// d. Write the proof; a wrong length is an error and the hash is unchanged.
err = frame_tx.set_proof(&tx, 0, proof_bytes)
```

For secp256k1, `build_secp256k1` + `sign_secp256k1` do the common flow:

```odin
opts := frame_tx.default_build_options(1, nonce, sender, max_fee, tip)
opts.calls = []frame_tx.Call{{target = to, value = value, execution_gas = 10_000}}
tx, err := frame_tx.build_secp256k1(opts)
defer frame_tx.builder_destroy(&tx)
err = frame_tx.sign_secp256k1(&ctx, &tx, 0, secret)
raw, err := frame_tx.encode(&tx)
```

## What may still change

The EIP draft can change the type byte, addresses, gas constants, maximum
frame count, flag bits, default-code encodings and hash inputs. Treat this
package as isolated experimental code and keep its output away from stable
wallet and RPC paths until the specification is final.
