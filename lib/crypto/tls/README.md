# onaz:crypto/tls

A pure-Odin, OS-agnostic, sans-I/O TLS 1.3 client core built on
`core:crypto` (package name `onaz_tls` so callers can also import
stdlib `core:crypto/tls` in the same binary without colliding). It owns
no sockets, threads or OS handles. Callers feed it received bytes and
flush the bytes it writes. This fits both blocking drivers and
`onaz:net/loop` async drivers.

## Usage

```odin
import tls "onaz:crypto/tls"

protocols := [2]string{"h2", "http/1.1"}
client: tls.Client
cfg := tls.Client_Config{
	server_name = "example.com",
	alpn = protocols[:],
	// Leave insecure_skip_verify false. Supply verify_cert for a custom
	// trust policy; otherwise core:crypto/cert_store system roots are used.
}
if err := tls.client_init(&client, cfg); err != .None {
	return err
}
defer tls.client_reset(&client) // zeroes all keys and secrets

send_buf: [tls.MAX_CIPHERTEXT_RECORD]u8
n, err := tls.client_start_handshake(&client, send_buf[:])
// write send_buf[:n] to the transport

// recv_buf holds unconsumed received bytes. Keep its tail compacted:
// after each feed, copy recv_buf[consumed:recv_len] to the front.
recv_buf: [32768]u8
recv_len := 0
for tls.client_state(&client) != .Connected {
	rn, rerr := recv_some(transport, recv_buf[recv_len:])
	recv_len += rn
	consumed, written, event, ferr := tls.client_feed(&client, recv_buf[:recv_len], send_buf[:])
	// event.data borrows recv_buf until the next feed call.
	if consumed > 0 {
		copy(recv_buf[:recv_len - consumed], recv_buf[consumed:recv_len])
		recv_len -= consumed
	}
	if written > 0 {
		write_all(transport, send_buf[:written])
	}
	if event.kind == .Handshake_Complete {
		break
	}
	// err == .Need_More_Data is normal while waiting for more bytes.
	// Any other error has a fatal alert in send_buf[:written] when it fits.
}

// Encrypt one ApplicationData record, then write it.
n, err = tls.client_encrypt(&client, send_buf[:], plaintext)
// Feed received records; event.kind may be .Application_Data,
// .Alert, .Close_Notify, .Need_Flush, or .None.

// Close gracefully with an encrypted close_notify alert.
n, err = tls.client_close_notify(&client, send_buf[:])
```

`client_feed` rules:

- `recv_buf` starts with the next unconsumed record. `consumed` is the
  number of prefix bytes processed this call; compact those bytes out before
  the next receive. A partial record returns `consumed == 0` and
  `.Need_More_Data`.
- `Event.data` is a borrowed slice into `recv_buf` and is valid only until
  the next `client_feed` call.
- `send_buf` should be at least 512 bytes; `MAX_CIPHERTEXT_RECORD` is the
  safe size for every reply. `.Output_Too_Small` is returned before
  consuming input when the reply does not fit.
- Every record returned in `send_buf[:send_written]` must be sent.
  `.Need_Flush` means a handshake reply (ClientHello2 after
  HelloRetryRequest or a KeyUpdate response) is ready; `.Handshake_Complete`
  carries the client Finished flight. Fatal errors return `.Alert` with a
  best-effort alert recorded in `send_buf`.

## API

- `Client_Config` — `server_name` (SNI and hostname verification),
  `alpn`, `insecure_skip_verify` (off by default), optional
  `verify_cert(certs_der, server_name, user_data)`, and `verify_user_data`.
  `hybrid` takes caller-owned X25519MLKEM768 state. Use
  `client_hybrid_state_alloc(allocator)` /
  `client_hybrid_state_free(client, state, allocator)` to allocate, detach
  and wipe it around one handshake; read the result with
  `client_negotiated_group(client)`.
  When `verify_cert` is nil and `insecure_skip_verify` is false, the
  leaf chain is parsed with `core:crypto/x509` and verified against the
  system roots through `core:crypto/cert_store`, including hostname,
  validity window and server-auth EKU checks.
- `client_init(client, cfg) -> Error`, `client_reset(client)` —
  installation and full key/secret wipe.
- `client_start_handshake(client, out) -> (written, Error)` — writes the
  ClientHello record; retryable if `out` is too small.
- `client_feed(client, recv_buf, send_buf) -> (consumed, written, Event, Error)`
  — record pump, in-place AEAD decryption, handshake state machine and alert
  handling.
- `client_encrypt(client, dst, plaintext) -> (written, Error)` — one
  encrypted TLS 1.3 ApplicationData record; plaintext longer than 16384
  bytes returns `.Record_Overflow`.
- `client_close_notify(client, dst) -> (written, Error)` — encrypted
  close_notify; idempotent after Closing/Closed.
- `client_state(client) -> State`, `client_negotiated_cipher(client)`,
  `client_negotiated_alpn(client)`.
- `client_channel_binding_exporter(client, dst) -> Error` — RFC 9266
  `tls-exporter` channel binding.

Supported suites are `TLS_AES_128_GCM_SHA256`,
`TLS_AES_256_GCM_SHA384` and `TLS_CHACHA20_POLY1305_SHA256`. Key exchange
uses X25519 (primary key share) and secp256r1, including
HelloRetryRequest with cookie and a ClientHello2 key share; with
`Client_Config.hybrid` set it offers X25519MLKEM768 (group 0x11EC) first
and falls back to X25519 in the same ClientHello.
CertificateVerify accepts Ed25519, ECDSA P-256/P-384 and RSA-PSS.
Middlebox ChangeCipherSpec records and post-handshake NewSessionTicket
messages are ignored; KeyUpdate is processed and a requested update is
answered. The handshake hot path uses caller-owned buffers with no heap
allocation; certificate verification and certificate parsing may allocate
with `context.allocator` on the cold handshake path.

## Files

- `tls.odin` — public types, errors, constants, Client struct and API.
- `record.odin` — record framing, in-place AEAD, padding strip, alert and
  feed pump.
- `key_schedule.odin` — HKDF-Expand-Label, secret schedule, KeyUpdate and
  exporter derivation.
- `handshake.odin` — ClientHello, HRR, ServerHello, EncryptedExtensions and
  message dispatch.
- `handshake_messages.odin` — Certificate, CertificateVerify, Finished,
  CertificateRequest and post-handshake messages.
- `tls_test.odin`, `tls_loopback_test.odin` — RFC 8448 vectors,
  padding, overflow, in-memory responder tests and fuzz-corpus replay.
- `openssl_interop_test.odin` — opt-in (`ONAZ_LIVE_TLS_INTEROP=1`)
  loopback `openssl s_server` interop test with a temporary self-signed cert.
- `testdata/fuzz/` — 24 compact deterministic regression seeds (723 bytes).

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check crypto/tls` (vet flags) | pass 2026-12-17 | pass 2026-12-17 (cross-check) | pass 2026-12-17 (cross-check) | `-target:windows_amd64`, `-target:darwin_arm64` |
| Unit tests (`odin test`, bad-memory define) | pass 2026-12-17 | not run | not run | RFC 8448 key schedule and record vectors; padding, overflow, loopback and fuzz-corpus regression |
| Loopback responder handshake | pass 2026-12-17 | not run | not run | X25519, HRR/P-256, ALPN, KeyUpdate, exporter, close_notify |
| Interop: OpenSSL 4.0.3 `openssl s_server` | pass 2026-12-17 | not run | not run | automated opt-in test `ONAZ_LIVE_TLS_INTEROP=1`: AES-128-GCM, AES-256-GCM, ChaCha20-Poly1305, X25519, P-256 HRR, ALPN, `tls-exporter`, HTTP app data over loopback with temp self-signed cert in `/tmp`; self-skips when unset |
| Fuzz: record and handshake parsers | pass 2026-12-17 | n/a | n/a | 100,000 deterministic mutated/truncated/crafted inputs during campaign plus 24-seed regression corpus in `testdata/fuzz` (723 B total) replayed by `test_fuzz_corpus_regression`; zero panics, hangs or leaks |
| `odin check tools/bench_tls` (vet flags) | pass 2026-12-17 | pass 2026-12-17 (cross-check) | pass 2026-12-17 (cross-check) | program checked without `-no-entry-point`; `-target:windows_amd64`, `-target:darwin_arm64` |
| Benchmark (`tools/bench_tls -o:speed`) | measured 2026-12-17 | not run | not run | 16 KiB in-place AEAD records and full in-memory X25519 / P-256 HRR handshakes; Intel i3-10100, Odin dev-2026-12-nightly; see Benchmarks |
| Benchmark vs C reference | not run | not run | not run | low tier is caller-buffer sans-I/O; no TLS C reference benchmark yet |

## Benchmarks

Measured 2026-12-17 on Linux 7.3.0, Intel Core i3-10100 @ 3.60 GHz, Odin
`dev-2026-12-nightly:709b1cf`, built with `-o:speed`. Reproduce with
`odin run tools/bench_tls -collection:onaz=. -o:speed`.

AEAD rows encrypt 8192 records of 16384-byte plaintext via `client_encrypt`
and decrypt 512-record batches through `client_feed` for 7 measured passes
after one warmup pass (56 MiB measured per suite). Handshake rows run 200
iterations after 10 warmups against an in-memory Ed25519 responder with
TLS_AES_128_GCM_SHA256 (P-256 requires HelloRetryRequest because the client
offers X25519 first). CPU is process CPU from `CLOCK_PROCESS_CPUTIME_ID`;
handshake latency is average wall milliseconds per full handshake. Peak RSS is
VmHWM of the benchmark process (the ~8 MiB decrypt batch buffer dominates).
Numbers vary with host load.

| Suite | Enc CPU ms | Enc MB/s | Dec CPU ms | Dec MB/s | VmHWM KiB |
| --- | --- | --- | --- | --- | --- |
| TLS_AES_128_GCM_SHA256 | 45.04 | 2980.0 | 21.01 | 2796.3 | 11240 |
| TLS_AES_256_GCM_SHA384 | 54.05 | 2483.3 | 24.51 | 2397.1 | 11244 |
| TLS_CHACHA20_POLY1305_SHA256 | 131.84 | 1018.0 | 56.60 | 1037.7 | 11244 |

| Handshake mode | Wall ms/handshake | CPU ms/handshake | Iterations | VmHWM KiB |
| --- | --- | --- | --- | --- |
| X25519 | 0.421 | 0.421 | 200 | 11244 |
| P-256 HRR | 0.899 | 0.899 | 200 | 11244 |

Overall peak RSS (VmHWM): 11244 KiB (10.98 MiB).
