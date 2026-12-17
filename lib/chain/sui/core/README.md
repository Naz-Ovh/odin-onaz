# onaz:chain/sui/core

Pure-Odin Sui core primitives: Ed25519 keypairs, Bech32 `suiprivkey1...`
encoding, `0x`-hex addresses, Sui intent-message signing/verification, and
BCS `TransactionData` V1 encoding/decoding with a `pay_sui` builder and
Base58 transaction digests.

It is built over `onaz:encoding/bcs`, `onaz:encoding/base58`,
`onaz:crypto/bip39`, `onaz:crypto/slip10`, `core:crypto/ed25519`,
`core:crypto/blake2b`, and `core:encoding/base64`. No OS APIs, no network,
no files, and no `foreign` code; it builds identically on Linux, Windows,
and macOS.

Semantics and wire formats follow MystenLabs/sui `sui-types` and
`@mysten/sui` (`MystenLabs/ts-sdks`):

- `Address :: distinct [32]u8`, rendered as `0x` + 64 lowercase hex digits;
  short input forms are left-padded. Address = BLAKE2b-256(`0x00` flag ||
  Ed25519 public key).
- Bech32 (BIP-173, classic checksum) `suiprivkey1...` payload is 33 bytes:
  `0x00` Ed25519 flag || 32-byte seed.
- Sui intent message = intent `[scope, version=0, app_id=0]` || BCS bytes;
  the 32-byte digest is BLAKE2b-256(intent message) and is signed with
  Ed25519. Scope 0 is TransactionData; scope 3 is PersonalMessage, whose
  message is wrapped as BCS `vector<u8>`.
- Serialized signature is base64 of `flag 0x00 || sig(64) || pubkey(32)`
  (97 bytes).
- TransactionData V1 BCS layout and enum variant order mirror
  `crates/sui-types/src/transaction.rs`, `type_input.rs`, and
  `packages/sui/src/bcs/{bcs,transactions}.ts`. Note that `ObjectDigest`
  serializes as BCS serde bytes (length `0x20` prefix + 32 bytes), and
  `Command::MakeMoveVec` has enum tag 5 (`Publish` occupies tag 4).
- Transaction digest = Base58(BLAKE2b-256(`"TransactionData::"` || BCS
  TransactionData)).

## Example

```odin
import sui "onaz:chain/sui/core"

kp, err := sui.keypair_from_mnemonic(mnemonic, "")
defer sui.keypair_wipe(&kp)

addr := sui.keypair_address(kp)
addr_text := sui.address_to_hex(addr) // caller frees
defer delete(addr_text)

tx, tx_err := sui.pay_sui(sender, recipient, 1_000, gas_coins, 1_000, 1_000_000)
defer sui.transaction_data_destroy(&tx)

tx_bytes, bytes_err := sui.transaction_bytes(tx) // caller frees
defer delete(tx_bytes)
digest, digest_err := sui.transaction_digest(tx) // caller frees
defer delete(digest)
sig, sig_err := sui.sign_transaction(kp, tx_bytes) // base64, caller frees
defer delete(sig)
ok, verify_err := sui.verify_transaction_signature(kp.public_key, tx_bytes, sig)
```

Run `odin run chain/sui/core/example -collection:onaz=.` for a runnable
program showing the high-level call and the same result through the
low-level building blocks.

## API

### High level (`[high]`)

- Key management:
  - `keypair_from_mnemonic(mnemonic, passphrase, account = 0)` — BIP-39
    phrase to Ed25519 Sui keypair at `m/44'/784'/account'/0'/0'`.
  - `keypair_from_seed(seed: [32]u8)` — raw 32-byte seed to keypair.
  - `keypair_from_suiprivkey(s, allocator)` — Bech32 `suiprivkey1...` to
    keypair.
  - `keypair_to_suiprivkey(kp, allocator)` — keypair to Bech32 string
    (secret: wipe before freeing).
  - `keypair_address(kp)`, `keypair_wipe(kp)` — address access and explicit
    secret clearing.
- Addresses:
  - `address_from_hex(s)` — accepts optional `0x`/`0X`, full 64 digits or
    short 1..64 digits left-padded; rejects empty and >64 digits.
  - `address_to_hex(addr, allocator)`, `address_to_hex_buf(addr, buf)` —
    always full 66-byte `0x` + 64 lowercase hex.
  - `address_from_pubkey(pubkey)` — BLAKE2b-256(flag || pubkey).
- Signing:
  - `sign_transaction(kp, tx_bytes, allocator)` — scope 0, base64
    serialized signature.
  - `sign_personal_message(kp, msg, allocator)` — scope 3 with BCS
    `vector<u8>` wrapping, base64 serialized signature.
  - `verify_transaction_signature(pubkey, tx_bytes, signature)`,
    `verify_personal_message_signature(pubkey, msg, signature)`.
- Transactions:
  - `pay_sui(sender, recipient, amount, gas_coins, gas_price, gas_budget,
    allocator) -> (Transaction_Data, Error)` — builds a one-recipient SUI
    payment: `Pure(u64 amount)` and `Pure(address)` inputs,
    `SplitCoins(GasCoin, [Input(0)])` and
    `TransferObjects([NestedResult(0, 0)], Input(1))` commands, gas payment
    owned by sender, `None` expiration.
  - `transaction_bytes(tx, allocator)` — BCS `TransactionData` V1 bytes.
  - `transaction_digest_bytes(tx, allocator)`,
    `transaction_digest(tx, allocator)` — `"TransactionData::"` digest and
    its Base58 string.

### Low level (`[low]`)

- Types (`types.odin`): `Address`, `Object_Digest`, `Object_Ref`,
  `Shared_Object_Mutability`, `Object_Arg`, `Call_Arg`, `Type_Input`,
  `Argument`, `Programmable_Move_Call`, all seven `Command` variants
  (`MoveCall`, `TransferObjects`, `SplitCoins`, `MergeCoins`, `Publish`,
  `MakeMoveVec`, `Upgrade`), `Programmable_Transaction`, `Transaction_Kind`,
  `Gas_Data`, `Transaction_Expiration` (`None`/`Epoch`), `Transaction_Data`.
  Union declaration order matches the Sui enum tag order.
- BCS codecs: `address_encode/decode`, `object_digest_encode/decode`,
  `object_ref_encode/decode`, `shared_object_mutability_encode/decode`,
  `object_arg_encode/decode`, `call_arg_encode/decode`,
  `type_input_encode/decode`, `argument_encode/decode`,
  `programmable_move_call_encode/decode`, `command_encode/decode`,
  `programmable_transaction_encode/decode`,
  `transaction_kind_encode/decode`, `gas_data_encode/decode`,
  `transaction_expiration_encode/decode`,
  `transaction_data_encode/decode`, and
  `transaction_data_from_bytes(data, allocator)` (strict, rejects trailing
  bytes).
- Memory: `transaction_data_destroy`, `programmable_transaction_destroy`,
  `command_destroy`, `programmable_move_call_destroy`, `call_arg_destroy`,
  `type_input_destroy`, `gas_data_destroy` release decoded/builder values.
- Signing primitives: `Intent_Scope`, `intent_digest(scope, payload)`,
  `transaction_message_digest(tx_bytes)`,
  `personal_message_digest(msg)`, `sign_digest(kp, digest)`,
  `serialized_signature_bytes(kp, sig)`,
  `serialized_signature_encode(kp, sig, allocator)`,
  `serialized_signature_decode(s)`,
  `verify_digest_signature(pubkey, digest, Serialized_Signature)`,
  `verify_digest(pubkey, digest, base64_signature)`.
- Hex helpers: `address_bytes`, `address_from_bytes`.

All fallible/allocating procs are `@(require_results)`. Returned slices,
strings, and decoded transaction values own their allocations; free them
with the matching destroy proc or `delete(..., allocator)`. Bech32 decoding
allocates temporary buffers and wipes decoded secret payloads on all paths;
keypair error paths leave zeroed keypairs. Note `Keypair` is passed by
value in the signing helpers, so callee frames hold copies cleared only
by their internal wipes plus stack reuse — wipe the caller's copy with
`keypair_wipe` when done.

## Files

| File | Purpose |
| --- | --- |
| [address.odin](address.odin) | `Address` hex parsing/formatting and pubkey-to-address derivation. |
| [bech32.odin](bech32.odin) | Private BIP-173 Bech32 codec used by `suiprivkey`. |
| [errors.odin](errors.odin) | Package `Error` enum and mappings for BCS/BIP-39/SLIP-0010. |
| [keypair.odin](keypair.odin) | `Keypair`, seed/mnemonic/Bech32 constructors, export and wipe. |
| [sign.odin](sign.odin) | Intent digests, Ed25519 signing, serialized signatures, verify. |
| [types.odin](types.odin) | Sui transaction types and Sui enum-order documentation. |
| [bcs_encode.odin](bcs_encode.odin) | Explicit BCS encoders for every transaction type. |
| [bcs_decode.odin](bcs_decode.odin) | Decoders for transaction/command/argument/expiration types. |
| [bcs_decode_basic.odin](bcs_decode_basic.odin) | Decoders for address/object/call-arg and allocation helpers. |
| [destroy.odin](destroy.odin) | Recursive destroy procs for decoded/built transaction values. |
| [tx.odin](tx.odin) | `pay_sui`, `transaction_bytes`, transaction digests, decode helper. |
| [bech32_test.odin](bech32_test.odin) | BIP-173 valid/invalid vectors, checksum/padding/case negatives. |
| [address_test.odin](address_test.odin) | Full/short/case address forms and negative cases. |
| [keypair_test.odin](keypair_test.odin) | Published mnemonic/suiprivkey/address vectors and bad flags. |
| [sign_test.odin](sign_test.odin) | Published personal/transaction signature vectors and negatives. |
| [tx_test.odin](tx_test.odin) | Hand-annotated `pay_sui` BCS/digest, all command tags, TypeInput, negatives. |
| [test_helpers_test.odin](test_helpers_test.odin) | Shared test helpers (`bytes_hex`, wipe/address checks). |
| [example/main.odin](example/main.odin) | Runnable high-level then low-level demo. |

## Tests

```sh
odin test chain/sui/core -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

Coverage includes:

- BIP-173 Bech32 valid/invalid vectors (BSD-2-Clause, Bitcoin BIPs) plus
  mixed-case, length, and checksum-corruption negatives.
- `@mysten/sui` `ed25519-keypair.test.ts` mnemonic → `suiprivkey` →
  address vectors (three), `suiprivkey` round trips, `VALID_SECRET_KEY` →
  public key, and `publickey.test.ts` public key → address.
- Rust `sui` `keytool_tests.rs` private-key import/export vector.
- `@mysten/sui` `keypair.test.ts` published Ed25519 personal-message and
  transaction signatures, verified both ways and reproduced from low-level
  digest/sign/serialize primitives.
- A byte-level hand-annotated `pay_sui` TransactionData BCS expectation
  (219 bytes) and its Base58 digest, plus round-trip and negative cases
  (bad flag, bad address length, bad Bech32 checksum, bad digest length,
  unknown command/version tags, trailing bytes).

## Credits

- Semantics, enum ordering, and test vectors from
  [MystenLabs/sui](https://github.com/MystenLabs/sui) (`sui-types`,
  `shared-crypto`) and
  [MystenLabs/ts-sdks](https://github.com/MystenLabs/ts-sdks)
  (`@mysten/sui`), Apache-2.0.
- Bech32 specification and vectors from
  [BIP-173](https://github.com/bitcoin/bips/blob/master/bip-0173.mediawiki),
  BSD-2-Clause.
- House style and BCS/base58/bip39/slip10 foundations from the sibling
  `onaz` packages.
