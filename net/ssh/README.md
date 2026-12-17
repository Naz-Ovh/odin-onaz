# onaz:net/ssh — transport, keys, auth, channels, agent and blocking driver

Pure-Odin SSH implementation. The protocol core (transport, keys, userauth,
channels, forwarding requests and ssh-agent codec) is OS-agnostic and
sans-I/O: no socket, thread, clock or foreign call lives there. Bytes go in
through `transport_feed`, bytes come out into caller-owned buffers, and
events borrow from the receive buffer. A thin blocking driver on `core:net`
lives in `driver_blocking.odin` and is the only file that imports `core:net`.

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
  `transport.odin`, `transport_kex.odin`, `auth.odin`,
  `auth_server.odin`, `channel.odin`, `channel_request.odin`,
  `channel_events.odin`, `agent.odin`, `driver_blocking.odin`.

## Auth API (Phase 2)

All request writers frame packets through `transport_write_packet` into the
caller's `send_buf` and allocate nothing:
`auth_request_service`, `auth_try_none`, `auth_try_password`,
`auth_try_pubkey_query`, `auth_try_pubkey_sign`,
`auth_try_keyboard_interactive` and `auth_reply_kbd_interactive`.
`auth_parse_reply(msg_type, payload, &reply)` parses server replies into a
borrowed `Auth_Reply` (success, failure with method list, publickey PK_OK,
keyboard-interactive prompts and banners). `Auth_Method` and `Auth_State`
name the methods and states.

Server userauth is `Server_Auth` driven by `server_auth_init(sa, callbacks)`
and `server_auth_handle_packet(sa, t, msg_type, payload, send_buf)`.
`Server_Auth_Callbacks` holds `check_password`, `check_pubkey`,
`kbd_interactive` and the explicit `allow_none` opt-in. The package never
spawns a shell or performs OS authentication itself; every decision comes
from those callbacks. Server handlers verify the signed userauth prefix
against the transport session id before accepting a public key.

## Channels, requests and forwarding API (Phase 2)

`Channel_Manager` owns a fixed caller-sized table of generational handles
(`Channel_Handle`, `Channel_Config{max_channels, initial_window,
max_packet_size}`; defaults: 16 slots, 24576-byte window, 32768-byte max
packet). `channel_manager_init` allocates the table and one reusable scratch
buffer once; `channel_manager_destroy` releases it. No packet path allocates.
Channel events carry borrowed slices valid until the next
`channel_handle_packet` call.

- Open: `channel_open_session`, `channel_open_direct_tcpip`,
  `channel_open_direct_streamlocal`, plus server replies
  `channel_accept_open` and `channel_reject_open`.
- Data and flow control: `channel_send_data`, `channel_send_ext_data`,
  `channel_send_window_adjust`, `channel_send_eof`, `channel_send_close`.
  Outgoing data is checked strictly against the remote window and maximum
  packet size before sending; incoming data is bounded by our local window;
  window-adjust additions reject `u32` wraparound.
- Requests: `channel_send_exec`, `channel_send_shell`, `channel_send_pty`,
  `channel_send_env`, `channel_send_subsystem`, `channel_send_signal`,
  `channel_send_eow`, `channel_send_exit_status`, and
  `channel_reply_request` for server success/failure replies.
- Incoming packets: `channel_handle_packet(m, msg_type, payload)` returns one
  `Channel_Event` (`Open_Request`, `Open_Confirm`, `Open_Failure`, `Data`,
  `Extended_Data`, `Window_Adjust`, `EOF`, `Close`, `Request`,
  `Request_Success`, `Request_Failure`).
- Global forwarding helpers: `global_request_tcpip_forward` and
  `global_request_cancel_tcpip_forward`.
- Inspection: `channel_get_info` returns a channel's state and window/limit
  snapshot.

## Agent API (Phase 2)

Sans-I/O OpenSSH ssh-agent client wire codec (length-prefixed messages):
`agent_write_request_identities`, `agent_parse_identities_answer`,
`agent_write_sign_request` and `agent_parse_sign_response`. Parsed
identities and signatures borrow the input message; RSA SHA-2 sign flags are
`SSH_AGENT_RSA_SHA2_256` and `SSH_AGENT_RSA_SHA2_512`.

## Blocking driver API (Phase 2, `core:net`)

`Conn` wraps one blocking TCP socket, a `Transport` and a
`Channel_Manager`.

- Low tier: `dial_tcp(ep, cfg, allocator)` and
  `accept_tcp(listener, cfg, allocator)` complete transport key exchange;
  `conn_close` releases socket, buffers and tables. Auth and session steps:
  `conn_authenticate_none`, `conn_authenticate_pubkey`,
  `conn_authenticate_password`, `conn_open_session`, `conn_exec`,
  `conn_write_channel` (chunked by remote limits) and `conn_read_channel`
  (returns data, stderr, EOF, close, request replies and exit status in a
  `Channel_Read_Result`; oversized chunks are buffered).
- High tier: `run(ep, user, auth, verify_host_key, cmd, allocator,
  insecure_skip_host_key_check, verify_user_data)` dials, authenticates with
  `Client_Auth`, runs `cmd` on one session channel and returns
  `Run_Result{stdout, stderr, exit_status, has_exit_status}`. A nil
  `verify_host_key` is rejected with `Host_Key_Rejected` unless the explicit
  `insecure_skip_host_key_check = true` opt-in is passed. Output slices are
  owned by the caller (`allocator`).

## Limits

Host-based authentication, OpenSSH certificates, PEM/PKCS#8 non-OpenSSH key
files, agent forwarding/socket plumbing, X11 and `tun@openssh.com` forwarding
are not implemented. Forwarding helpers speak the protocol opens and global
requests; callers own the actual listener/socket data pumps. P-521 is left out
because `core:crypto` has no P-521 curve. Non-ETM HMAC modes and zlib
compression are left out too. The blocking driver is synchronous and does not
pump multiple channels concurrently.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests (`odin test net/ssh ...`) | pass 2026-12-17 | not run | not run | 19 tests: wire, keys, known_hosts, handshake matrix, strict KEX, re-key, Phase 2 auth/channels/flow control/forwarding/agent/blocking-driver loopback, corrupt-input fuzz, live ssh-keygen |
| Built-in OpenSSH key vectors | pass 2026-12-17 | n/a | n/a | ssh-keygen keys: ed25519/ecdsa/rsa, none + AES-CTR/AES-GCM/ChaCha20-Poly1305; fingerprints match |
| Live ssh-keygen encrypted key test | pass 2026-12-17 | not run | not run | skips cleanly if `ssh-keygen` is absent; temp files removed with `defer` |
| Interop: OpenSSH 10.5p1 client (loopback) | pass 2026-12-17 | not run | not run | Phase 1 manual loopback server: mlkem/curve25519/ecdh-p256, all ciphers, both ETM MACs, all host keys; Phase 2 live sshd/OpenSSH client interop not yet run |
| Fuzz: packet/key/auth/channel/agent parser | short randomized run 2026-12-17 | n/a | n/a | corrupt wire/KEXINIT/known_hosts/private key, random transport input, corrupt auth replies, server auth requests and channel/agent frames; no crashes; long campaign/corpus not run |
| Benchmark vs reference | not run | not run | not run | No benchmark yet |
| `check-cross` (`odin check -target:windows_amd64`, `darwin_arm64`) | pass 2026-12-17 | pass | pass | vet flags from task; blocking driver uses portable `core:net` |
