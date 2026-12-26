# onaz:net/ssh — transport, keys, auth, channels, agent and blocking driver

Pure-Odin SSH implementation. The protocol core (transport, keys, userauth,
channels, forwarding requests and ssh-agent codec) is OS-agnostic and
sans-I/O: no socket, thread, clock or foreign call lives there. Bytes go in
through `transport_feed`, bytes come out into caller-owned buffers, and
events borrow from the receive buffer. Blocking and loop drivers on `core:net`
live in `driver_blocking.odin`, `driver_loop.odin` and `driver_loop_server.odin`.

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
  `channel_events.odin`, `agent.odin`, `driver_blocking.odin`,
  `driver_loop.odin`, `driver_loop_send.odin`, `driver_loop_server.odin`.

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

## Async driver API (Phase 3, `onaz:net/loop`)

The async driver runs entirely on a caller-owned `onaz:net/loop` loop. It
creates no threads inside `net/ssh`, takes no locks and shares no mutable
state between loops. Each `Async_Session` owns one reusable receive buffer and
one reusable send buffer sized from the negotiated maximum packet size, plus
one `Transport` and one `Channel_Manager`; the normal packet path allocates
nothing. Callbacks run on the loop owner thread.

```odin
cbs := ssh.Async_Callbacks{
	on_kex_complete  = proc(s: ^ssh.Async_Session, ud: rawptr) {},
	on_authenticated = proc(s: ^ssh.Async_Session, user: string, ud: rawptr) {},
	on_channel_event = proc(s: ^ssh.Async_Session, ev: ssh.Channel_Event, ud: rawptr) {},
	on_disconnect    = proc(s: ^ssh.Async_Session, code: u32, ud: rawptr) {},
	on_error         = proc(s: ^ssh.Async_Session, err: ssh.Error, ud: rawptr) {},
	on_close         = proc(s: ^ssh.Async_Session, ud: rawptr) {},
	user_data        = ctx,
}
```

- Client: `async_connect_tcp(s, l, ep, transport_cfg, chan_cfg, cbs, allocator)`
  and `async_connect_unix(s, l, path, transport_cfg, chan_cfg, cbs, allocator)`.
  `Async_Session_State` tracks lifecycle; `kex_done`, `authenticated` and the
  last requested auth user are available on the session.
- Server: `async_server_init(srv, l, host_key, auth_cbs, chan_cfg, session_cbs,
  max_sessions, allocator)` preallocates a fixed session pool (including
  buffers and channel tables) at init. `async_server_listen_tcp(srv, ep,
  reuse_port)` and `async_server_listen_unix(srv, path)` bind the listener;
  `async_server_local_port` reports the bound TCP port; `async_server_close`
  closes the listener and active sessions; `async_server_destroy` releases the
  pool. Buffers are reused across accepted connections on the owner thread,
  and excess connections are closed when the pool is full.
- Non-blocking send helpers (`driver_loop_send.odin`):
  `async_session_send_packet`, `async_session_auth_password`,
  `async_session_auth_pubkey`, `async_session_open_session`,
  `async_session_send_channel_data`, `async_session_send_channel_ext_data`,
  `async_session_send_channel_eof`, `async_session_send_channel_close`,
  `async_session_send_channel_exit_status`, `async_session_send_exec`,
  `async_session_reply_request`, `async_session_accept_channel`,
  `async_session_close` and `async_session_destroy`.
- Driver channel handling: incoming `Data`/`Extended_Data` events trigger an
  automatic window adjust after the event is delivered, so multi-packet
  streams refill the local receive window without application bookkeeping.
  On server sessions, incoming channel opens are accepted and channel requests
  with `want_reply` are answered success before `on_channel_event`; incoming
  channel closes are acknowledged automatically. Applications can still use
  the lower-level helpers for custom rejection/replies.
- Multi-core serving: start one `onaz:net/loop` and one `Async_Server` per
  thread, all calling `async_server_listen_tcp(..., reuse_port = true)` on the
  same endpoint. `SO_REUSEPORT` hashes new connections to listeners; it spreads
  connections by count, not load. Long-lived SSH sessions can therefore make
  one loop busier than the others; there is deliberately no rebalancer.

## Limits

Host-based authentication, OpenSSH certificates, PEM/PKCS#8 non-OpenSSH key
files, agent forwarding/socket plumbing, X11 and `tun@openssh.com` forwarding
are not implemented. Forwarding helpers speak the protocol opens and global
requests; callers own the actual listener/socket data pumps. P-521 is left out
because `core:crypto` has no P-521 curve. Non-ETM HMAC modes and zlib
compression are left out too. The blocking driver is synchronous and does not
pump multiple channels concurrently.

## Benchmarks

Measured 2026-12-17 on Linux x86_64, Intel Core i3-10100 @ 3.60 GHz, Odin
`dev-2026-12-nightly:709b1cf`, release build (`-o:speed`) via
`odin build tools/bench_ssh -collection:onaz=. -o:speed -out:/tmp/bench_ssh`.
Transport packet throughput uses 16 KiB payloads, 4,096 encrypt iterations
and 1,792 pre-encrypted decrypt packets per cipher; MB/s counts payload bytes
and includes SSH padding (random padding bytes for encrypt) and authentication
tags. The in-memory handshake table averages 200 full client/server exchanges
(plus 10 warmup) with each named KEX and the default Ed25519 host key, from
`transport_start` through both sides' `KEX_Complete`.

| Transport cipher (16 KiB packets) | Enc CPU ms | Enc MB/s | Dec CPU ms | Dec MB/s | VmHWM KiB |
| --- | --- | --- | --- | --- | --- |
| `aes256-gcm@openssh.com` | 28.06 | 2391.8 | 12.21 | 2407.5 | 11172 |
| `chacha20-poly1305@openssh.com` | 72.27 | 928.6 | 29.92 | 982.0 | 11164 |
| `aes256-ctr` + `hmac-sha2-256-etm@openssh.com` | 290.43 | 231.1 | 127.05 | 231.1 | 11308 |

| In-memory full handshake | Wall ms/hs | CPU ms/hs | Iterations | VmHWM KiB |
| --- | --- | --- | --- | --- |
| `mlkem768x25519-sha256` | 0.533 | 0.533 | 200 | 3384 |
| `curve25519-sha256` | 0.327 | 0.327 | 200 | 3404 |
| `ecdh-sha2-nistp256` | 0.790 | 0.790 | 200 | 3468 |

The async driver scaling row starts 1 or 4 `onaz:net/loop` server threads,
each with its own `Async_Server` bound to the same loopback endpoint with
`SO_REUSEPORT` (session pool 64). Four client loops concurrently open real
SSH connections doing KEX, password auth, session open, one 16 KiB encrypted
echo round-trip, and teardown for 2.001 s. Payload MB/s counts the 16 KiB
echoed payload once. Zero client or server errors occurred.

| Server loops | Client loops | Connections | Handshakes/s | Payload MB/s | Errors | Wall s | VmHWM KiB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 4 | 5317 | 2657.3 | 43.5 | 0 | 2.001 | 10200 |
| 4 | 4 | 7198 | 3597.7 | 58.9 | 0 | 2.001 | 24012 |

Overall process peak RSS (`VmHWM`): 24,012 KiB (23.45 MiB). On non-Linux
platforms the benchmark skips the `/proc/self/status` reading cleanly and
reports n/a.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests (`odin test net/ssh ...`) | pass 2026-12-17 | not run | not run | 24 tests: wire, keys, known_hosts, handshake matrix, strict KEX, re-key, Phase 2 auth/channels/flow control/forwarding/agent/blocking-driver loopback, Phase 3 async loop TCP/Unix/SO_REUSEPORT echo + window refill with leak tracking, corrupt-input fuzz, fuzz corpus replay, fuzz campaign, live ssh-keygen |
| Built-in OpenSSH key vectors | pass 2026-12-17 | n/a | n/a | ssh-keygen keys: ed25519/ecdsa/rsa, none + AES-CTR/AES-GCM/ChaCha20-Poly1305; fingerprints match |
| Live ssh-keygen encrypted key test | pass 2026-12-17 | not run | not run | skips cleanly if `ssh-keygen` is absent; temp files removed with `defer` |
| Interop: OpenSSH 10.5p1 client (loopback) | pass 2026-12-17 | not run | not run | Phase 1 manual loopback server: mlkem/curve25519/ecdh-p256, all ciphers, both ETM MACs, all host keys; Phase 2 live sshd/OpenSSH client interop not yet run |
| Fuzz: packet/key/auth/channel/agent parser | short randomized run 2026-12-17 | n/a | n/a | corrupt wire/KEXINIT/known_hosts/private key, random transport input, corrupt auth replies, server auth requests and channel/agent frames; no crashes |
| Fuzz corpus + 100,000-iteration campaign | pass 2026-12-17 | n/a | n/a | 30 seeds in `testdata/fuzz/*.seed` (malformed banners, packet lengths/padding, strict-KEX ignore, KEXINIT/reply, userauth, channel open/data/request/window, agent frames, PROTOCOL.key envelope, known_hosts) replayed cleanly; deterministic `ONAZ_FUZZ_SSH_ITERS=100000` campaign passed in 1.03 s with zero crashes/leaks |
| Core cipher/KEX benchmarks (`-o:speed`) | done 2026-12-17 | not run | not run | `tools/bench_ssh`: aes256-gcm 2392/2408 MB/s enc/dec, chacha20-poly1305 929/982 MB/s, aes256-ctr+hmac-sha2-256-etm 231/231 MB/s; KEX 0.533/0.327/0.790 ms for mlkem768x25519/curve25519/ecdh-p256 (see Benchmarks) |
| Loop scaling benchmarks (`-o:speed`) | done 2026-12-17 | not run | not run | `SO_REUSEPORT` server: 1 loop 2657.3 handshakes/s / 43.5 MB/s vs 4 loops 3597.7 handshakes/s / 58.9 MB/s, 0 errors, overall VmHWM 24,012 KiB |
| Benchmark vs reference | not run | not run | not run | OpenSSH/libssh comparison not run yet; 1-loop vs N-loop SSH server scaling covered by `tools/bench_ssh` |
| `check-cross` (`odin check -target:windows_amd64`, `darwin_arm64`) | pass 2026-12-17 | pass | pass | vet flags from task; blocking driver uses portable `core:net` and benchmark CPU/RSS helpers guard OS-specific code |
