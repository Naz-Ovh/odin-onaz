# onaz:chain/wallet

`onaz:chain/wallet` is the multi-chain wallet core for Onaz: it holds
locked/unlocked state, account metadata, derivation, signing and the
encrypted wallet file. It has no network access; RPC clients stay in the
chain packages. It composes `crypto/{bip39,bip32,slip10,vault}`,
`chain/evm/{types,tx,eip712,signer}`, `chain/solana/core`,
`chain/sui/core` and `chain/hedera/core`.

Import it as `import wallet "onaz:chain/wallet"` with
`-collection:onaz=.`.

## Chains and derivation paths

`Chain :: enum u8 { Evm, Solana, Sui, Hedera_Ed25519, Hedera_Ecdsa }`.
Each path is checked against the merged chain package:

| Chain | Path | Source in chain/crypto packages |
| --- | --- | --- |
| `Evm` | `m/44'/60'/0'/0/i` | `chain/evm/signer/signer.odin` (`Hd_Signer.path_base` + non-hardened index) and `crypto/bip32/path.odin` (`evm_account_key`, `m/44'/60'/0'/0/index`). |
| `Solana` | `m/44'/501'/i'/0'` | `chain/solana/core/keypair.odin` (`keypair_from_slip10`) and `crypto/slip10/path.odin` (`solana_account`). |
| `Sui` | `m/44'/784'/i'/0'/0'` | `chain/sui/core/keypair.odin` (`keypair_from_mnemonic`) and `crypto/slip10/path.odin` (`sui_account`). |
| `Hedera_Ed25519` | `m/44'/3030'/0'/0'/i'` | `chain/hedera/core/keys.odin` (`ed25519_key_from_mnemonic`, all hardened). |
| `Hedera_Ecdsa` | `m/44'/60'/0'/0/i` | Hedera SDK default secp256k1 derivation (as specified for this package); `chain/hedera/core` implements only the Ed25519 mnemonic shortcut, so this package derives the key with `crypto/bip32` (`evm_account_key`, same path) and wraps it as `hedera.Ecdsa_Key`. |

`i` must fit the non-hardened range (`<= 0x7FFF_FFFF`). Native address
formats: EIP-55 `0x...` hex (EVM), Base58 (Solana), `0x` + 64 lowercase
hex (Sui), and raw public key lowercase hex (Hedera: 64 chars Ed25519,
66 chars compressed ECDSA), or a mapped Hedera account id when one is
set with `hedera_id_set`.

## Storage format and the metadata choice

One versioned file is written crash-safely through `vault.save_file`:

```
magic "OWAL" (4) | version 1 (1) | flags 0 (1) | metadata_len u32le (4)
metadata (accounts + Hedera account-id mappings)
metadata MAC (32) = HMAC-SHA256(wallet secret, prefix || metadata || vault blob)
secret blob = crypto/vault binary blob (ONZV, Argon2id + XChaCha20-Poly1305)
file checksum (32) = SHA-256 of every preceding byte
```

The only plaintext copy of the seed (or imported key) is inside the
vault's authenticated ciphertext, sealed with the password. Metadata
(account list, labels, addresses, Hedera mappings) is stored in the
header, **not encrypted**, so `account_list` works without the password
even on a locked loaded wallet.

The tradeoff: metadata is readable by anyone holding the file (chain
kinds, indices, labels, public addresses); only secrets are confidential.
Integrity protection is two-layered: the trailing SHA-256 detects byte
flips and truncation at load time without the password, and the
secret-keyed MAC is verified on unlock and refreshed on every metadata
change. A malicious rewrite that also recomputes the unkeyed checksum is
still rejected on unlock as `.Corrupt`. **Until unlock, metadata is not
authenticated**: someone who can write the file could swap the addresses
that `account_list` / `account_address` show on a locked wallet. Apps must
unlock (which verifies the MAC) before showing a receive address or
signing, and should label locked-state addresses as unverified. Keeping metadata encrypted
instead (the alternative in the brief) would hide labels/addresses and
be simpler, but would require unlocking before `account_list` and would
need the password at save time to update the vault blob after
`account_add`/`account_remove`. Wrong password returns
`.Invalid_Password`; a tampered or truncated file returns `.Corrupt`.

`Wallet` is move-only: destroy it with `wallet_destroy`. While unlocked it
holds the seed (or imported key) in memory plus the password-sealed vault
blob used by `wallet_unlock`; `wallet_lock` wipes the seed and imported
key with `mem.zero_explicit`. Every derived account secret is wiped
immediately after use; the unlocked seed is the only long-lived secret.
Created/imported wallets are returned unlocked.

### Portable wallet bytes

`wallet_bytes_size(w) -> (int, Error)` and `wallet_bytes_encode(w, dst: []u8) -> (int, Error)`
expose the exact OWAL container as caller-owned bytes for every target. Encoding
into a caller buffer is zero-heap; `dst` may be larger than required (the tail is
untouched), short buffers fail before any write, and `dst` must be disjoint from
all wallet-owned storage. `wallet_to_bytes(w, allocator) -> ([]u8, Error)` returns
owned bytes with one output allocation. `wallet_from_bytes(data, allocator) ->
(Wallet, Error)` borrows input, copies metadata and the vault blob into a locked
wallet, and keeps metadata unverified until `wallet_unlock` verifies the MAC.

Both directions enforce `WALLET_BYTES_MAX :: 1 << 20`, matching the native
`vault.load_file` 1 MiB file cap; `WALLET_BYTES_MIN` includes the 8-byte
metadata floor (account count + Hedera-id count).
Encoding rejects an oversized wallet or a short output buffer with `.Invalid_Payload`.
Decoding rejects out-of-range lengths, malformed data and checksum mismatches
with `.Corrupt`. The checksum alone cannot authenticate the contents. Metadata is
plaintext and must be treated as unverified until unlock. Native `wallet_save` and
`wallet_load` live in `storage_file.odin` (`#+build !js`), keep their signatures and
crash-safe `vault.save_file`/`vault.load_file` path, and share this codec. Saving a
container over 1 MiB returns `.Invalid_Payload`. In js/wasm, call `wallet_bytes_size(w)`,
provide a scratch slice of at least that size to `wallet_bytes_encode(w, dst)`,
and copy the returned prefix to
caller storage synchronously; no browser persistence is implicit and unlocked
secrets must never be stored.

## API

### [high]

- `wallet_create(password, word_count, allocator, params := DEFAULT_KDF) -> (Wallet, mnemonic, Error)` — fresh BIP-39 phrase (show once, caller wipes), seed sealed, unlocked wallet with no accounts.
- `wallet_import_mnemonic(phrase, passphrase, password, allocator, params := DEFAULT_KDF) -> (Wallet, Error)`.
- `wallet_import_key(chain, secret, password, allocator, params := DEFAULT_KDF) -> (Wallet, Error)` — single-key account (`index = 0`, label `Imported`), no seed.
- `wallet_unlock(w, password) -> Error`, `wallet_lock(w)`, `wallet_change_password(w, old, new) -> Error`.
- `account_add(w, chain, index, label) -> (Account_Handle, Error)`, `account_list(w) -> []Account` (borrowed), `account_remove(w, handle) -> Error`, `account_address(w, handle) -> (string, Error)` (borrowed).
- `hedera_id_set(w, handle, account_id) -> Error`, `hedera_id_get(w, handle) -> (string, bool)` — optional Hedera account-id mapping; `account_address` returns the id when mapped.
- `sign_message(w, handle, msg, allocator) -> (Message_Signature, Error)` — EIP-191, Solana raw, Sui personal-message intent, Hedera raw (Ed25519/ECDSA keccak256). `message_signature_destroy` frees the Sui base64 string.
- `sign_transaction(w, handle, payload: Tx_Payload, allocator) -> (Signed_Transaction, Error)` — dispatches EVM `tx.Tx`, Solana `Transaction`/`Versioned_Message`, Sui `TransactionData` bytes, Hedera body bytes; `signed_transaction_destroy` frees the result.
- `wallet_save(w, path) -> Error`, `wallet_load(path, allocator) -> (Wallet, Error)`.
- `wallet_bytes_size(w) -> (int, Error)`, `wallet_bytes_encode(w, dst: []u8) -> (int, Error)`, `wallet_to_bytes(w, allocator) -> ([]u8, Error)`, `wallet_from_bytes(data: []u8, allocator) -> (Wallet, Error)` — portable OWAL byte codec capped at 1 MiB; caller encode is zero-heap, `dst` must be disjoint from wallet-owned bytes, and `from_bytes` returns a locked wallet.
- `wallet_destroy(w)`, `wallet_unlocked(w)`, `wallet_has_chain(w, chain)`.
- Types/constants: `Chain`, `Account`, `Account_Handle`, `Hedera_Account_Id`, `Wallet`, `Error`, `Tx_Payload`, `Message_Signature`, `Signed_Transaction`, `DEFAULT_KDF`, `LIGHT_KDF` (tests/examples only), `IMPORTED_LABEL`, `WALLET_BYTES_MAX`.

### [low]

- `derive_secret(seed, chain, index) -> ([32]u8, Error)` — BIP-39 seed slice to account secret (caller wipes).
- `public_key_of(chain, secret) -> ([33]u8, n, Error)` — compact public key bytes.
- `address_of(chain, secret, allocator) -> (string, Error)` and `address_from_public(chain, pub, allocator) -> (string, Error)`.
- Per-chain message signing: `sign_message_evm`, `sign_message_solana`, `sign_message_sui`, `sign_message_hedera_ed25519`, `sign_message_hedera_ecdsa`, plus `sign_message_with_secret`.
- Per-chain transaction signing: `sign_transaction_evm`, `sign_transaction_solana`, `sign_solana_message`, `sign_transaction_sui`, `sign_transaction_hedera`, plus `sign_transaction_with_secret`.
- `message_signature_destroy`, `signed_transaction_destroy`.

All fallible or allocating procs are `@(require_results)`.

## Usage

```odin
import wallet "onaz:chain/wallet"

w, phrase, create_err := wallet.wallet_create("password", .W12, context.allocator)
if create_err != .None { return }
defer wallet.wallet_destroy(&w)
// Show phrase once; wipe the caller's copy afterwards.

handle, add_err := wallet.account_add(&w, .Evm, 0, "main")
if add_err == .None {
	address, _ := wallet.account_address(&w, handle)
	sig, sign_err := wallet.sign_message(&w, handle, transmute([]u8)string("hello"))
	if sign_err == .None {
		// verify/recover with chain/evm packages
		wallet.message_signature_destroy(&sig)
	}
	_ = wallet.wallet_save(&w, "wallet.owal")
}
```

Run `odin run chain/wallet/example -collection:onaz=.` for a runnable
high-level + low-level example using `LIGHT_KDF` and a temporary directory.

## Files

| File | Purpose |
| --- | --- |
| `wallet.odin` | Public types/errors, wallet lifecycle (create/import/unlock/lock/change password/destroy) and high-level sign entry points. |
| `accounts.odin` | Account metadata add/list/remove/address and Hedera account-id mapping. |
| `derive.odin` | `derive_secret`, `public_key_of`, `address_of`, `address_from_public`. |
| `sign.odin` | `Tx_Payload`/signature unions, per-chain message and transaction signers, wallet dispatch. |
| `storage.odin` | OWAL metadata size/write/serialize, metadata parse, MAC and MAC verification. |
| `storage_file.odin` | Native-only (`#+build !js`) `wallet_save` and `wallet_load` file wrappers. |
| `storage_bytes.odin` | Portable checksum, size, encode, `to_bytes`/`from_bytes` codec and caps. |
| `wallet_test.odin` | Vector, round-trip, tamper, locked-operation, wiping and per-chain verification tests. |
| `storage_bytes_test.odin` | Old native fixture compatibility, byte encode allocation/tail/short/disjoint contracts, locked/unlocked round trips and native parity tests. |
| `storage_bytes_bounds_test.odin` | 1 MiB exact bounds, malformed header/metadata/MAC checks, allocation-failure cleanup and measured allocation costs. |
| `example/main.odin` | Runnable high-level then low-level demo in the temp dir. |

## Tests

```sh
odin test chain/wallet -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

Test coverage:

- `test test ... junk` mnemonic account 0 for all five chains: pinned
  secrets/addresses (EVM Anvil #0, Solana/Sui account 0 vectors from
  `crypto/slip10` and `chain/{solana,sui}/core` tests, Hedera Ed25519 /
  ECDSA values cross-checked with `chain/hedera/core`), plus the Hedera
  `inmate flip ...` SDK vector from `chain/hedera/core/keys_test.odin`.
- Create → add account → sign → lock → save → load → unlock → sign →
  change password → reload round trip in the temp directory with
  `LIGHT_KDF`; locked operations fail with `.Locked`; struct inspection
  confirms seed/imported-key zeroing after lock.
- Wrong password (`Invalid_Password`), tampered metadata/ciphertext byte
  and truncation (`Corrupt`), imported-key wallet round trip.
- Per-chain message signatures verified with each chain's verify proc:
  EVM sender recovery over EIP-191, Solana raw Ed25519, Sui personal
  message intent, Hedera Ed25519 and ECDSA.
- Transaction dispatch: EVM legacy sign/decode/recover, Solana
  transaction sign/deserialize/verify and message signature, Sui
  TransactionData signature verification, Hedera body/outer transaction
  verification, and payload/chain mismatch rejection.
- u32 length bound (`fits_u32`, `read_bytes`) rejects a fake length just over
  `max(u32)` without allocating 4 GiB, and stays correct on 32-bit int.
- Portable byte codec: pre-change 436-byte native fixture byte-for-byte
  decode/re-encode and unlock, caller-buffer zero-heap/larger-tail/short-before-
  write/disjoint-overlap contracts, one-allocation owned encode, locked/unlocked
  and borrowed-input round trips, native save/load byte parity, exact 1 MiB
  boundary (bytes and native file path), malformed checksum/header/metadata/MAC
  rejection, and allocation failure at every load point plus encode/save OOM.
- Duplicate account/Hedera keys reject with `.Corrupt`; metadata loading
  sorts keys and uses a small stack buffer for typical wallets, with a
  regression test guarding linear-log growth on large crafted metadata.

## Credits

- BIP-39, BIP-32, SLIP-0010, EIP-191, secp256k1 and Argon2id/XChaCha20-Poly1305
  primitives from the sibling Onaz packages (`crypto/*`, `chain/*`) or Odin
  core (BSD 3-Clause).
- Key derivation paths and edge-case ideas follow alloy-rs (`alloy-signer-local`),
  `coins-bip39`/`coins-bip32` (MIT / Apache-2.0), and the
  [satoshilabs/slips](https://github.com/satoshilabs/slips) SLIP-0010 spec.
- Hedera Ed25519 mnemonic path and vectors: `hiero-sdk-java` / Hedera SDK
  references (Apache-2.0). Solana/Sui vectors: Solana Agave SDK and
  MystenLabs Sui / `@mysten/sui` (Apache-2.0).
