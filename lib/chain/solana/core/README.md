# onaz:chain/solana/core

Pure-Odin Solana core: the Solana equivalents of `chain/evm/{types,tx,signer}`
kept small. It provides `Pubkey` / `Signature` / `Hash` Base58 codecs,
Ed25519 keypairs from seeds, SLIP-0010 accounts, BIP-39 mnemonics and Solana
CLI id.json arrays, raw message signing, program derived addresses, strict
compact-u16, legacy and v0 message compilation/serialization, signed
transactions with verification, and System, ComputeBudget, Memo, SPL Token
TransferChecked and associated-token-address helpers. All code is pure Odin
over `core:` and `onaz:` packages (no `foreign`, no OS APIs).

Import it as `import core "onaz:chain/solana/core"` with `-collection:onaz=.`.

## High-level API

- Types: `Pubkey`, `Signature`, `Hash` (distinct fixed arrays), `Error`,
  `Keypair`, `Instruction`, `Account_Meta`, `Message`, `Message_V0`,
  `Versioned_Message`, `Transaction`, `Address_Lookup_Table`.
- Keys and signing: `keypair_from_seed` (32-byte seed), `keypair_from_slip10`
  / `keypair_from_solana_account` (SLIP-0010 `m/44'/501'/account'/0'`),
  `keypair_from_mnemonic`, `keypair_from_cli_json` / `keypair_from_json`
  (64-byte id.json `[n,n,...]` array), `keypair_from_bytes`,
  `keypair_public`, `keypair_to_bytes`, `keypair_destroy`,
  `sign_message`, `signature_verify`.
- Transactions: `transaction_new` (legacy),
  `transaction_new_v0` (with lookup tables), `transaction_sign`,
  `transaction_serialize`, `transaction_deserialize`, `transaction_verify`,
  `transaction_destroy`.
- Built-in program helpers (return an owned `Instruction`; free it with
  `instruction_destroy`): `system_transfer` (`transfer`), `system_create_account`
  (`create_account`), `system_advance_nonce_account` (`advance_nonce_account`),
  `set_compute_unit_limit`, `set_compute_unit_price`, `memo`,
  `spl_token_transfer_checked` (`transfer_checked`),
  `get_associated_token_address` and
  `get_associated_token_address_with_program_id`.

```odin
core "onaz:chain/solana/core"

kp, _ := core.keypair_from_mnemonic(
    "test test test test test test test test test test test junk", "", 0,
)
defer core.keypair_destroy(&kp)
ix, _ := core.system_transfer(kp.pubkey, recipient, 1_000_000)
defer core.instruction_destroy(&ix)
instructions := [1]core.Instruction{ix}
tx, _ := core.transaction_new(instructions[:], kp.pubkey, blockhash)
defer core.transaction_destroy(&tx)
keypairs := [1]core.Keypair{kp}
defer core.keypair_destroy(&keypairs[0])
_ = core.transaction_sign(&tx, keypairs[:])
raw, _ := core.transaction_serialize(tx) // caller deletes raw
defer delete(raw)
decoded, _ := core.transaction_deserialize(raw)
defer core.transaction_destroy(&decoded)
ok := core.transaction_verify(decoded)
```

Run `odin run chain/solana/core/example -collection:onaz=.` for a runnable
program showing the high-level route, the same result through low-level
message compilation and signing, and PDA/ATA derivation.

## Low-level API

- Base58 (`types.odin`): `pubkey_from_base58` / `pubkey_to_base58`,
  `pubkey_to_string_buf` / `pubkey_to_base58_buf` (zero allocation),
  `signature_from_base58` / `signature_to_base58` /
  `signature_to_string_buf`, `hash_from_base58` / `hash_to_base58` /
  `hash_to_string_buf`, plus program-id constants (`SYSTEM_PROGRAM_ID`,
  `COMPUTE_BUDGET_PROGRAM_ID`, `MEMO_PROGRAM_ID`, `SPL_TOKEN_PROGRAM_ID`,
  `ASSOCIATED_TOKEN_PROGRAM_ID`, `RECENT_BLOCKHASHES_SYSVAR_ID`).
- Compact-u16 (`shortvec.odin`): `shortvec_encoded_len`,
  `shortvec_encode_into`, `shortvec_encode`, `shortvec_decode` (strict:
  rejects non-canonical, truncated, overflowing and >3-byte encodings).
- Curve and PDA (`curve.odin`, `pda.odin`): `pubkey_is_on_curve` / `is_on_curve`
  (Ed25519 point decode via `core:crypto/_edwards25519`),
  `create_program_address`, `find_program_address` (bump search 255 down to 1).
- Messages (`message.odin`, `message_compile.odin`, `message_encode.odin`,
  `message_codec.odin`): `message_compile`, `message_compile_v0`,
  `message_serialize` (proc group for `Message`, `Message_V0`,
  `Versioned_Message`; also explicit `*_legacy`, `*_v0`, `*_versioned`),
  `message_serialized_size_*`, `message_deserialize` (auto-detects version),
  `message_deserialize_legacy`, `message_deserialize_v0`, `message_validate`
  (proc group), `message_destroy` (proc group). Account ordering follows
  solana-program's `CompiledKeys`: fee payer first, then writable signers,
  readonly signers, writable non-signers, readonly non-signers, sorted by
  Pubkey bytes within each group; duplicates merge signer/writable flags.
  v0 compilation drains eligible non-signer, non-invoked keys into lookup
  tables in table order.

## Ownership and security

- Every allocating procedure takes `allocator := context.allocator`;
  returned message, transaction, instruction and byte slices are owned by the
  caller and released with the matching `*_destroy` / `delete(result, allocator)`.
  `transaction_sign` borrows keypairs; `keypair_from_seed` / mnemonic / SLIP-10
  / CLI JSON wipe intermediate secret copies on every exit path.
- `keypair_destroy` zeroes the keypair with `mem.zero_explicit`.
  `keypair_to_bytes` and `sign_message`/`keypair_public` value forms keep
  secret copies local and wipe them.
- `transaction_verify` checks message sanitization, signature count, and every
  required Ed25519 signature over the serialized message.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | Error enum, primitive distinct types, program ids, Base58 codecs and zero-alloc buffers. |
| `shortvec.odin` | Strict compact-u16 encode/decode. |
| `curve.odin` | Ed25519 on-curve check using the stdlib point decode. |
| `pda.odin` | `create_program_address` and `find_program_address`. |
| `keypair.odin` | Keypair constructors, JSON/bytes id.json, signing, wiping. |
| `instruction.odin` | `Account_Meta`, `Instruction` and allocation helpers. |
| `programs.odin` | System, ComputeBudget, Memo, SPL Token and ATA helpers. |
| `message.odin` | Message types, destroyed/ownership helpers. |
| `message_compile.odin` | Legacy/v0 key compilation and instruction indexing. |
| `message_encode.odin` | Exact sizes and serialization. |
| `message_codec.odin` | Strict reader, deserialization and sanitization. |
| `transaction.odin` | Transaction constructors, signing, wire codec, verification. |
| `*_test.odin` | Package tests and shared test helpers. |
| `example/main.odin` | Runnable high-level then low-level demo. |

## Tests

`odin test chain/solana/core -collection:onaz=. -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
(with the repository vet flags) covers 34 tests: the `test test ... junk`
mnemonic account 0 pubkey pinned in `crypto/slip10`, seed/SLIP-10/CLI JSON
keypairs, raw Ed25519 message signing vector, Base58 error cases, system
program id `11111111111111111111111111111111`, shortvec edge cases (0, 127,
128, 16383, 16384, 65535 and non-canonical/overflow forms), official
solana-program `create_program_address` vectors and on-curve rejection,
`find_program_address` bump search, official `@solana/spl-token` ATA vectors,
legacy/v0 message ordering and lookup-table compilation, a 215-byte hand-built
transfer transaction layout checked byte-for-byte plus its Ed25519 signature,
and sign -> serialize -> deserialize -> verify round trips for legacy and v0.

## Credits

Semantics and official vectors follow Solana's `solana-program` / Agave SDK
(Apache-2.0): `sdk/program/src/pubkey.rs` (`test_create_program_address`),
`sdk/program/src/message/{compiled_keys,legacy,versions/v0/mod}.rs`,
`sdk/src/signer/keypair.rs`, `sdk/src/compute_budget.rs` and
`sdk/program/src/system_instruction.rs`. SPL Token and associated-token-account
instruction layouts and ATA unit-test vectors come from
`solana-program/token` and the historical `solana-labs/solana-program-library`
`spl-token` JS unit tests (Apache-2.0). The transfer transaction byte layout
and signature were independently computed from the Solana wire spec with
Python `cryptography` (Ed25519) and are pinned with byte-level comments in
`transaction_test.odin`. Ed25519 point decoding and signing use Odin's
`core:crypto/ed25519` and `core:crypto/_edwards25519`.
