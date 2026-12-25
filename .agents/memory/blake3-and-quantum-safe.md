# BLAKE3 and quantum-safe cryptography (owner decisions, 2026-12-25)

- **BLAKE3:** yes. New package `lib/crypto/blake3`, pure Odin. For files, caches and content addressing; Ethereum accepts only Keccak.
- **Quantum-safe HTTPS (X25519MLKEM768 in `crypto/tls`):** incoming HTTPS is handled by the owner's reverse proxy (nginx), so no server work. The TLS client gets it for outgoing connections (HTTP, WebSocket, databases, mail), proposed after BLAKE3, waiting for the owner's yes.
- **Ethereum:** prepare the frame transaction type (EIP-8141, planned for the Hegota upgrade) and a signer slot for new signature schemes. Do not implement leanSPHINCS until its parameters are final.
- **Already there:** SSH uses `mlkem768x25519-sha256`; Odin's core library has ML-KEM and ML-DSA, so do not write our own.
