# onaz:net/ssh — Phase 1: transport and keys

Pure-Odin, OS-agnostic, sans-I/O SSH transport core and OpenSSH key-file
support. There is no socket, thread, clock or foreign call in the package.
Bytes go in through `transport_feed`, bytes come out into caller-owned
buffers, and events borrow from the receive buffer.

## Transport API

```odin
cfg := ssh.Transport_Config{
	role            = .Client,
	ident           = "SSH-2.0-MyClient_1.0", // default: SSH-2.0-OnazSSH_1.0
	host_key        = nil,                    // server: ^Private_Key
	verify_host_key = verify_cb,              // client callback; nil accepts
	max_packet_size = 35000,                  // default: 35000
}
```

- `transport_init(t, cfg)` validates the config and wipes/resets `t`.
  Algorithm overrides (`kex_algorithms`, `host_key_algorithms`, `ciphers`,
  `macs`) are optional; empty means the defaults. `user_data` is passed to
  `verify_host_key`.
- `transport_start(t, send_buf)` writes the version banner and the first
  `SSH_MSG_KEXINIT`. Both client and server call it; send both sides'
  output to each other.
- `transport_feed(t, recv_buf, send_buf)` consumes packets, runs the KEX
  state machine, and returns `(consumed, send_written, ev, err)`.
  - `err == .Need_More_Data` is non-fatal: no event/output yet. `consumed`
    may still be nonzero (version lines, internal KEXINIT, ignored packets);
    discard those bytes and feed the remainder with more input.
  - `ev.kind == .Need_Flush`: flush `send_buf[:send_written]`, then call
    `transport_feed` again with the unconsumed input.
  - `ev.kind == .KEX_Complete`: the handshake (or re-key) finished and the
    new cipher is active; `ev.payload` is empty.
  - `ev.kind == .Packet`: application packet; `ev.msg_type` is the first
    message byte and `ev.payload` is the remaining bytes, borrowed from
    `recv_buf` until the next feed call.
  - `ev.kind == .Disconnect`: `ev.disconnect_code` is the parsed reason
    code and `ev.payload` is the message bytes after the type byte.
- `transport_write_packet(t, send_buf, payload)` frames one complete SSH
  message payload (the first byte is the message type, for example
  `SSH_MSG_IGNORE` or an application message).
- `transport_rekey(t, send_buf)` starts a new key exchange on an idle
  established transport. Receiving a peer KEXINIT while idle starts one
  automatically. The initial exchange hash becomes the session id and is
  kept across re-keys.
- `transport_reset(t)` zeroes every secret and leaves the zero value.

## Algorithms

| Kind | Implemented in Phase 1 |
| --- | --- |
| KEX | `mlkem768x25519-sha256`, `curve25519-sha256`, `ecdh-sha2-nistp256` |
| Host/user keys | `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `rsa-sha2-512`, `rsa-sha2-256` |
| Ciphers | `chacha20-poly1305@openssh.com`, `aes256-gcm@openssh.com`, `aes128-gcm@openssh.com`, `aes256-ctr`, `aes128-ctr` |
| MACs | `hmac-sha2-512-etm@openssh.com`, `hmac-sha2-256-etm@openssh.com` (encrypt-then-MAC, required with CTR) |
| Compression | `none` only in this phase |
| Strict KEX | `kex-strict-c-v00@openssh.com` / `kex-strict-s-v00@openssh.com` |
| Extension markers | `ext-info-c` / `ext-info-s` advertised in the initial KEXINIT |

`mlkem768x25519-sha256` follows the hybrid draft: client value is ML-KEM-768
encapsulation key (1184) plus X25519 public key (32); server reply is
ML-KEM-768 ciphertext (1088) plus X25519 public key (32); the shared secret
is `SHA-256(K_PQ || K_CL)` encoded as an SSH string in the exchange hash.
Strict KEX is negotiated from the initial KEXINIT markers, rejects non-KEX
messages during the initial exchange (including IGNORE/DEBUG/UNIMPLEMENTED),
checks that the peer KEXINIT arrived as the first packet, and resets send
and receive sequence numbers after each NEWKEYS. `chacha20-poly1305@openssh.com`
uses the OpenSSH two-key construction (length encrypted with the header key,
payload and Poly1305 key with the main key at counters 0 and 1), not RFC 8439
AEAD. AES-GCM keeps the 4-byte length as AAD and increments the last 8 bytes
of the 12-byte IV as a big-endian counter after each packet. AEAD/ETM padding
aligns the encrypted portion (the 4-byte clear length is excluded), matching
OpenSSH.

## Keys API

- `parse_openssh_public_key(line, allocator)` parses an authorized_keys or
  `.pub` line, including option prefixes; `public_key_from_blob` and
  `public_key_serialize` handle SSH wire key blobs.
- `parse_openssh_private_key(pem_data, passphrase, allocator)` parses
  OpenSSH `PROTOCOL.key` PEM files for `none`, `aes256-ctr`,
  `aes128-ctr`, `aes256-gcm@openssh.com`, `aes128-gcm@openssh.com` and
  `chacha20-poly1305@openssh.com`, using `onaz:crypto/bcrypt_pbkdf`.
  Check words, deterministic padding, outer/inner public key equality and
  private scalar/point agreement are verified. `private_key_destroy` zeroes
  all key material; both key structs have a valid zero value.
- `private_key_public(priv)` derives the public key; `sign` writes a
  complete SSH signature blob (`algorithm string + signature string`) and
  `verify` checks one against the expected algorithm. Supported: Ed25519,
  ECDSA P-256/P-384 (SHA-256/SHA-384), RSA PKCS#1 v1.5 SHA-256/SHA-512.
- `fingerprint_sha256(pub, out)` writes `SHA256:<unpadded base64>` into
  `out` and returns a string borrowed from `out`.
- `parse_known_hosts_line(line, host)` matches plain hostnames, comma lists
  and `*`/`?` globs (case-insensitive), `!` negations, `@cert-authority` /
  `@revoked` markers, and `|1|salt|hash` HMAC-SHA1 hashed hostnames. On a
  match, `key_blob` is the base64 key field borrowed from `line` (callers
  decode it or pass it to `base64.decode`).
- Library files: `wire.odin`, `keys.odin`, `keys_private.odin`,
  `known_hosts.odin`, `cipher.odin`, `kex.odin`, `kex_algo.odin`,
  `transport.odin`, `transport_kex.odin`.

## Phase 1 limits

Authentication, connection channels, forwarding, agent protocol, certificates
and PEM/PKCS#8 non-OpenSSH key files are later phases. P-521 is left out
because `core:crypto` has no P-521 curve. Non-ETM HMAC modes and zlib
compression are left out of this phase.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests (`odin test net/ssh ...`) | pass 2026-12-17 | not run | not run | 11 tests: wire, keys, known_hosts, full handshake matrix, strict KEX, re-key, corrupt-input fuzz, live ssh-keygen |
| Built-in OpenSSH key vectors | pass 2026-12-17 | n/a | n/a | ssh-keygen keys: ed25519/ecdsa/rsa, none + AES-CTR/AES-GCM/ChaCha20-Poly1305; fingerprints match |
| Live ssh-keygen encrypted key test | pass 2026-12-17 | not run | not run | skips cleanly if `ssh-keygen` is absent; temp files removed with `defer` |
| Interop: OpenSSH 10.5p1 client (loopback) | pass 2026-12-17 | not run | not run | manual loopback server over `core:net` (outside package): mlkem/curve25519/ecdh-p256, all ciphers, both ETM MACs, all host keys; no automated live sshd test yet |
| Fuzz: packet/key parser | short randomized run 2026-12-17 | n/a | n/a | corrupt wire/KEXINIT/known_hosts/private key mutations and random transport input; no crashes; long campaign/corpus not run |
| Benchmark vs reference | not run | not run | not run | Phase 1 has no benchmark yet |
| `check-cross` (`odin check -target:windows_amd64`, `darwin_arm64`) | pass 2026-12-17 | pass | pass | vet flags from task |
