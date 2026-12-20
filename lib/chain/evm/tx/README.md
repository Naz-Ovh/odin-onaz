# onaz:chain/evm/tx

Full Ethereum transaction envelopes in Odin: EIP-2718 typed encoding and
strict decoding, signing-preimage and transaction hashes, local
secp256k1 signing, and sender recovery for Legacy (pre-EIP-155 and
EIP-155), EIP-2930 (`0x01`), EIP-1559 (`0x02`), and EIP-7702 (`0x04`,
Set-Code), including EIP-7702 authorization signing/recovery.
Semantics and edge cases follow `alloy-consensus`, EIP-155, EIP-2718,
EIP-2930, EIP-1559, and EIP-7702.

Import it as `import "onaz:chain/evm/tx"` with `-collection:onaz=.`
from `packages/onaz`.

## Example

```odin
import tx "onaz:chain/evm/tx"
import types "onaz:chain/evm/types"
import secp256k1 "onaz:crypto/secp256k1"

ctx, _ := secp256k1.context_create()
defer secp256k1.context_destroy(&ctx)

t := tx.Eip1559_Tx{
    chain_id = 1,
    nonce = 0,
    max_priority_fee_per_gas = types.u256_from_u64(1_000_000_000),
    max_fee_per_gas = types.u256_from_u64(20_000_000_000),
    gas_limit = 21000,
    to = recip,
    value = types.u256_from_u64(1_000_000_000_000_000_000),
}
signed, _ := tx.tx_sign(&ctx, t, seckey)
raw, _ := tx.signed_tx_encode(signed) // caller deletes raw
sender, _ := tx.signed_tx_recover_sender(&ctx, signed)
decoded, _ := tx.signed_tx_decode(raw)
defer tx.signed_tx_destroy(&decoded)
```

## API

Types (`tx.odin`): `Tx_Type` (`Legacy=0x00`, `Eip_2930=0x01`,
`Eip_1559=0x02`, `Eip_7702=0x04`), `Error`, `Access_List_Item`,
`Authorization`, `Signed_Authorization`, `Legacy_Tx`, `Eip2930_Tx`,
`Eip1559_Tx`, `Eip7702_Tx`, the `Tx` union, and `Signed_Tx`.
`tx_type(t)` maps a `Tx` to its `Tx_Type`.

Encoding and hashing (`encode.odin`, `encode_writer.odin`):

- `tx_encode_unsigned(t, allocator)` — exact signing preimage:
  `rlp([...])` for Legacy (6 fields pre-EIP-155; plus
  `[chain_id, 0, 0]` for EIP-155), `type_byte || rlp([...])` typed.
  Validates and computes the exact checked length first, then makes one
  exact-size allocation and writes directly into it.
- `tx_encode_unsigned_buf(t, dst)` — same bytes written into caller
  storage with zero allocations; returns the written prefix. A short
  destination yields `.Buffer_Too_Small` without touching `dst`.
- `tx_signing_hash(t, allocator)` — `keccak256(tx_encode_unsigned(t))`.
- `signed_tx_encode(stx, allocator)` — raw EIP-2718 bytes for
  `eth_sendRawTransaction` (Legacy `v` is `27/28` pre-EIP-155 or
  `chain_id*2+35+parity` EIP-155; typed `y_parity` is `0` or `1`).
  Makes one exact-size allocation after validation and the length pass.
- `signed_tx_encode_buf(stx, dst)` — zero-allocation caller-buffer form;
  returns the written prefix, leaves bytes past the prefix untouched,
  and returns `.Buffer_Too_Small` without touching `dst` when short.
- `signed_tx_hash(stx, allocator)` — `keccak256(signed_tx_encode(stx))`.
- Every returned `[]u8` from an allocating form is caller-owned: release
  with `delete(result, allocator)` using the same allocator. The `_buf`
  forms return a borrowed prefix of `dst`. Keep `dst` disjoint from all
  input slices, including calldata, access lists and authorizations.

Decoding (`decode.odin`):

- `signed_tx_decode(raw, allocator)` — dispatches on the first byte
  (`>= 0xc0` Legacy, `0x01`/`0x02`/`0x04` typed, else
  `.Unsupported_Tx_Type`). Enforces canonical RLP, no trailing bytes,
  valid `v`/`y_parity` and `r`/`s` ranges, EIP-7702 non-empty `to`
  (20 bytes) and non-empty `authorization_list`. `to` empty bytes
  decode to `nil`; any other non-20-byte length is `.Invalid_Address`.
  The returned `Signed_Tx` owns all its slices.
- `signed_tx_destroy` / `tx_destroy(t, allocator)` — release owned
  slices; safe on zero values and nil pointers.

Signing and recovery (`sign.odin`):

- `tx_sign(ctx, t, seckey, allocator)` — signs `tx_signing_hash(t)`
  via `secp256k1.sign_recoverable`, normalizes low-S, verifies
  `recovery_id <= 1`.
- `signed_tx_recover_sender(ctx, stx, allocator, enforce_low_s = true)`
  — validates the signature, enforces EIP-2 low-S by default
  (`.High_S`), recovers via `secp256k1.recover_xy`.
- `authorization_signing_hash(auth, allocator)` —
  `keccak256(0x05 || rlp([chain_id, address, nonce]))`.
- `authorization_sign(ctx, auth, seckey, allocator)` and
  `authorization_recover_authority(ctx, sa, allocator)` (low-S enforced).

All fallible/allocating procs are `@(require_results)` and return this
package\'s `Error`.

## Ownership rules

- `signed_tx_decode` output owns its memory: free it exactly once with
  `signed_tx_destroy` (same allocator). Error paths return the zero
  `Signed_Tx` and keep nothing.
- **`tx_sign` borrows**: `Signed_Tx.tx` shares the caller\'s slices
  (`input`, `access_list`, `authorization_list`); it does not clone.
  Keep the source `Tx` alive, and do not call `signed_tx_destroy` on a
  `tx_sign` result unless you first cloned the `Tx` into
  allocator-owned slices and handed ownership over.
- Encoding results (`tx_encode_unsigned`, `signed_tx_encode`) are
  caller-owned `[]u8`; delete them with the same allocator. Their `_buf`
  counterparts borrow the caller's destination and allocate nothing.
- The `secp256k1.Context` is borrowed; create/destroy it with
  `secp256k1.context_create/destroy`.

## Imports

`onaz:chain/evm/types` (`Address`, `Hash`, `U256`, `Signature`,
keccak-256, EIP-155/EIP-2 helpers), `onaz:encoding/rlp` (canonical RLP
codec), `onaz:crypto/secp256k1` (recoverable signing/recovery).

## Tests

`odin test chain/evm/tx -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
covers the official EIP-155 vector (unsigned RLP and signing hash),
pre-EIP-155 and EIP-155 Legacy (including contract creation),
EIP-2930 with a multi-item access list, EIP-1559 (normal, zero-fee,
creation), EIP-7702 authorization hash/sign/recover plus a full
round-trip, and adversarial decodes (unsupported type bytes, trailing
bytes, truncation, `y_parity=27`, `v` in {2, 29, 34}, 19/21-byte `to`,
`r=0`, empty EIP-7702 `to`/authorization list, high-S recovery), sign
and encode rejections (zero key, `y_parity=2`, EIP-155 chain overflow),
with zero leaks including error paths. `encode_ref_test.odin`,
`encode_fixtures_test.odin`, `encode_test.odin`, and
`encode_contract_test.odin` check canonical byte fixtures and round-trips
for every envelope, hand-derived literal known-answer wire vectors for
signed and unsigned EIP-2930/EIP-1559/EIP-7702 transactions, one
exact-size allocation for owned forms, zero allocations and
dirty/short-buffer semantics for `_buf` forms, adjacent disjoint
calldata/destination slices sharing one backing allocation with input
preservation, large payloads with multi-byte RLP lengths,
validation-before-write ordering, and allocation failure with no leaks.

## Credits

Semantics follow Paradigm\'s `alloy-consensus` / `alloy-rlp` (MIT /
Apache-2.0) and the EIP-155, EIP-2718, EIP-2930, EIP-1559, and EIP-7702
specifications, reimplemented idiomatically in Odin.
