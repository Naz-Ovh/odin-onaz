# onaz:chain/hedera/core

Hedera primitive keys, account IDs (with HIP-15 checksums) and
hand-built `CryptoTransfer` transactions over
`onaz:encoding/protobuf` — the Hedera equivalent of
`chain/evm/{types,tx,signer}`. Field numbers come from
`hashgraph/hedera-protobufs` `services/basic_types.proto` at commit
`8c27786cec93abab974309074feaef9b48a695b7` (Apache-2.0, synced with
`hiero-consensus-node` v0.62.2); each message cites its `.proto` file
in the source. `AccountID` is `shardNum=1`, `realmNum=2`, oneof
`account { accountNum=3, alias=4 }` — a 20-byte EVM address is carried
in `alias=4`, there is no field 5. The same file defines `ContractID`
as `shardNum=1`, `realmNum=2`, oneof `contract { contractNum=3,
evm_address=4 }` (not modeled here). No network access: this package
builds, signs, parses and verifies transaction bytes.

Import it as `import hedera "onaz:chain/hedera/core"` with
`-collection:onaz=.` from `packages/onaz`. Dependencies:
`onaz:encoding/protobuf`, `core:crypto/ed25519`,
`core:crypto/legacy/keccak`, `core:crypto/sha2`,
`onaz:crypto/secp256k1`, `onaz:crypto/slip10`, `onaz:crypto/bip39`.

## Example

```odin
import hedera "onaz:chain/hedera/core"

body, _ := hedera.transfer_hbar(
	hedera.Account_Id{num = 1234}, hedera.Account_Id{num = 5678}, 1000,
	hedera.Account_Id{num = 3}, hedera.Timestamp{seconds = 1700000000},
	100000, "hi")
defer hedera.transaction_body_destroy(&body)
body_bytes, _ := hedera.body_to_bytes(body)     // caller deletes
defer delete(body_bytes)
key := hedera.key_from_ed25519_seed(seed32)
defer hedera.key_wipe(&key)
stx, _ := hedera.sign_body(body_bytes, []hedera.Key{key})
defer hedera.signed_transaction_destroy(&stx)
raw, _ := hedera.transaction_to_bytes(stx)      // caller deletes
defer delete(raw)
hash := hedera.transaction_hash(raw)            // SHA-384, 48 bytes
ok := hedera.transaction_verify(raw)            // parse + verify
```

Run `odin run chain/hedera/core/example -collection:onaz=.` for the
same flow plus the low-level path producing identical bytes.

## API

### [high] Whole-job calls (`transfer.odin`, `keys.odin`, `ids.odin`)

- `transfer_hbar(from, to, tinybars, node, valid_start, fee, memo,
  allocator) -> Transaction_Body` — balanced two-entry transfer
  body (valid duration 120s). Owns its allocations; destroy with
  `transaction_body_destroy`.
- `body_to_bytes(body, allocator) -> []u8`
- `sign_body(body_bytes, keys, allocator) -> Signed_Transaction` —
  full raw public key as `pubKeyPrefix`; duplicate keys rejected.
- `transaction_to_bytes(stx, allocator) -> []u8` — outer
  `Transaction{signedTransactionBytes}`.
- `transaction_hash(bytes) -> Transaction_Hash` — SHA-384.
- `transaction_inspect(bytes, allocator) -> (Signed_Transaction,
  Transaction_Body, Error)` and `transaction_verify(bytes) -> bool`.
- `(ed25519|ecdsa)_key_from_mnemonic` / `key_from_mnemonic` —
  standard Hedera Ed25519 derivation `m/44'/3030'/0'/0'/i'`
  (SLIP-0010 over the BIP-39 seed).
- `key_from_der` / `public_key_from_der`, `key_to_der` /
  `public_key_to_der`, `key_to_hex`, `key_sign`, `key_verify`,
  `key_public_key`, `key_wipe`.
- `account_id_parse` / `account_id_format` /
  `account_id_format_with_checksum` / `account_id_checksum` —
  HIP-15, `ledger_id` as bytes-in-string (`MAINNET_LEDGER_ID` =
  `"\x00"`, `TESTNET_LEDGER_ID` = `"\x01"`,
  `PREVIEWNET_LEDGER_ID` = `"\x02"`).

### [low] Building blocks (`tx.odin`, `signed.odin`, `*_decode.odin`, `ids_proto.odin`, `keys.odin`)

One `*_encode(e, msg)` (append fields to a `pb.Encoder`),
`*_to_bytes(msg, allocator)` and `*_from_bytes(data, allocator)`
triple per message: `Timestamp`, `Duration`, `Account_Id`,
`Transaction_Id`, `Account_Amount`, `Transfer_List`,
`Crypto_Transfer_Body`, `Transaction_Body` (via `body_to_bytes`),
`Signature_Pair`, `Signature_Map`, `Signed_Transaction`,
`Transaction` (`transaction_encode` / `transaction_from_bytes`;
`transaction_to_bytes` is the [high] signed wrapper).
Plus: `account_id_validate`, `account_id_equal`,
`account_id_is_numeric`, `account_id_from_evm_address`,
`account_id_evm_address` (long-zero synthesis),
`timestamp_validate`, per-key DER encode/parse at fixed sizes,
`ed25519_sign/verify`, `ecdsa_sign/verify` (keccak256 pre-hash),
`signature_pair_verify`, `signed_transaction_verify`, and a
`*_destroy` proc per owning struct.

## Ownership & secrets

- `*_from_bytes` and `transfer_hbar` outputs **own** their slices
  and strings: free them once with the matching `*_destroy` proc
  and the same allocator. Hand-built literals **borrow**: encode
  them, never destroy them.
- Key values are plain copies. Wipe every copy with `key_wipe` /
  `mem.zero_explicit` when done; procs here wipe their internal
  secret copies on every path. Because `Key`/`Ed25519_Key`/
  `Ecdsa_Key` are passed by value, callee frames also hold copies
  that only the caller's wipe discipline (plus stack reuse) clears —
  keep live copies few and wipe each one. ECDSA procs create and destroy a
  libsecp256k1 context per call (deterministic RFC 6979 signing,
  matching the Java SDK vector modulo low-S normalization, which
  libsecp256k1 applies and BouncyCastle does not; `r` is identical
  and both forms verify).

## Files

| File | Contents |
|---|---|
| `hedera_core.odin` | Errors, ledger/DER constants, shared helpers |
| `ids.odin` | `Account_Id`, `Transaction_Id`, `Timestamp`, `Duration`, HIP-15 parse/format/checksum |
| `ids_proto.odin` | Protobuf encode/decode for the ID messages |
| `keys.odin` | `Key` union, Ed25519/ECDSA, DER, hex, mnemonic derivation |
| `tx.odin` | Transfer/body types, destroys, encode, `body_to_bytes` |
| `tx_decode.odin` | Transfer/body decode |
| `signed.odin` | `Signature_Pair/Map`, `Signed_Transaction`, `Transaction`, encode |
| `signed_decode.odin` | Signature/signed/transaction decode |
| `transfer.odin` | [high] `transfer_hbar`, `sign_body`, `transaction_to_bytes`, `transaction_hash`, inspect/verify |
| `ids_test.odin` / `keys_test.odin` / `tx_test.odin` | Tests |
| `example/main.odin` | Runnable high-then-low demo |

## Tests

`odin test chain/hedera/core -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
(20 tests, 0 leaks) covers:

- HIP-15 vectors: published mainnet and `0xa1ff01` rows, plus
  testnet/previewnet rows computed from the same published
  algorithm; bad-checksum and malformed-format rejections.
- Ed25519 SDK vector (secret → public → signature of a fixed
  message), DER round-trips and bad-DER/truncated cases.
- ECDSA Java SDK vector (secret → compressed public key →
  deterministic signature of `"hello world"`, low-S mirror noted),
  generator-point vector, DER round-trips.
- SLIP-0010 mnemonic derivation vectors from the Hedera SDK
  reference (index 0 and 2147483647).
- A `CryptoTransfer` body byte-for-byte against a hand-annotated
  encoding (see `tx_test.odin`), sign → decode → verify for both
  key types and both together, tamper rejection, and hash
  known-answers (SHA-384 of `"abc"` and of empty).

## Credits

Field numbers and message shapes: `hashgraph/hedera-protobufs`
(Apache-2.0). Checksum algorithm and vectors: HIP-15 (Hiero
improvement proposals, Apache-2.0) and its Java reference
implementation. Key/mnemonic vectors: `hiero-sdk-java`
`PrivateKeyTest` (Apache-2.0), `hedera-sdk-rust-client` `crypto`
tests (Apache-2.0), and hedera-sdk-reference issue #73 standard
derivation vectors. Signing semantics follow the Hedera
Rust/Java/Go SDKs; reimplemented in Odin idiom.
