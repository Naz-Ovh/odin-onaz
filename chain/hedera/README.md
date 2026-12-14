# onaz:chain/hedera

Hedera chain packages for Onaz, grouped like `chain/evm/*` (chain
packages live under `chain/`, never at the `packages/onaz` root).

| Package | Contents |
|---|---|
| `core` (`chain/hedera/core`, `package hedera_core`) | Hedera keys (Ed25519 + ECDSA secp256k1, DER, mnemonic derivation), account IDs with HIP-15 checksums, hand-built `CryptoTransfer` transactions: build, sign, hash (SHA-384), parse and verify. See `core/README.md`. |

Planned siblings (not yet present): RPC/client, token transactions,
queries, and wallet integration under `chain/wallet/`.
