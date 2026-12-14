# EVM signer

The signer is the boundary between EVM payloads and local, derived, or external signing keys. It delegates EIP-191 and EIP-712 hashing to `eip712` and transaction and authorization hashing to `tx`. External callbacks are synchronous and may block. Callbacks and input slices are borrowed. A signed transaction borrows the original transaction's slices; encode it with `tx.signed_tx_encode` before sending its bytes to RPC.

Native-only API: none — the whole package builds for js/wasm (`from_keystore`
takes an in-memory JSON string, not a file).

## High-level API

- `from_secret`, `from_hex`, `from_keystore`, `random`, `from_mnemonic`, `hd_account` construct owned signers. HD accounts use `m/44'/60'/0'/0/i` with a non-hardened index. BIP-39 input is ASCII only, as in `crypto/bip39`.
- `signer_address`, `signer_sign_hash`, `signer_sign_message`, `signer_sign_typed_data`, `signer_sign_tx`, `signer_sign_authorization`, `signer_destroy` dispatch through the `Signer` union.
- Set `Local_Signer.chain_id` (or `Hd_Signer.local.chain_id`) to fill an absent legacy chain ID and reject a conflicting ID. Typed transaction IDs must match. Without one, the transaction's own ID controls signing.
- `External_Signer` requires `sign_hash` for fallback; optional transaction and typed-data callbacks receive the complete payload.

```odin
hd, err := signer.from_mnemonic(phrase, "")
if err == .None {
    s: signer.Signer = hd
    defer signer.signer_destroy(&s)
    signature, sign_err := signer.signer_sign_message(&s, message)
    // Check sign_err before using signature.
}
```

## Low-level API and ownership

`sign_digest_recoverable`, `address_from_secret`, `local_sign_hash`, `hd_sign_hash`, `external_sign_hash`, and `local_destroy` expose the primitives. `hd_account` returns a separately owned local signer. Signers contain secrets and owning context handles: treat them as move-only, do not copy or destroy two aliases. Destroy every constructed signer exactly once. Inputs, including passwords and phrases, remain caller-owned and must be wiped by their owner. `signer_destroy` wipes its union storage; `local_destroy` wipes a standalone local signer.

Errors map underlying failures to names prefixed with their source package and never contain secrets. A callback must return a valid canonical Ethereum signature; transaction signing checks validity and low-S before returning.

| File | Purpose |
| --- | --- |
| `signer.odin` | Constructors, lifecycle and signing dispatch |
| `errors.odin` | Underlying error mappings |
| `signer_test.odin` | Account, recovery, envelope, keystore and wiping tests |
| `example/main.odin` | High-level and digest-level signing |

Tests cover Anvil account zero, EIP-191 recovery, EIP-712 Mail, EIP-155 and EIP-1559 decoding/recovery, EIP-7702 authority recovery, callback fallback, keystore round trip and wiping. Ideas for the signer boundary and default mnemonic derivation path were informed by [alloy](https://github.com/alloy-rs/alloy) (MIT OR Apache-2.0); the Mail example is from [EIP-712](https://eips.ethereum.org/EIPS/eip-712) (CC0-1.0).
