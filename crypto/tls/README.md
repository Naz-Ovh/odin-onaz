# onaz:crypto/tls

A pure-Odin, OS-agnostic, sans-I/O TLS 1.3 client core built on
`core:crypto`. It owns no sockets, threads or OS handles. Callers feed it
received bytes and flush the bytes it writes. This fits both blocking
drivers and `onaz:net/loop` async drivers.

## Usage

```odin
import "onaz:crypto/tls"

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
HelloRetryRequest with cookie and a ClientHello2 key share.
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
- `tls_test.odin`, `tls_loopback_test.odin` — RFC 8448 vectors, padding,
  overflow, corrupt-record fuzz and in-memory responder tests.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| `odin check crypto/tls` (vet flags) | pass 2026-12-17 | pass 2026-12-17 (cross-check) | pass 2026-12-17 (cross-check) | `-target:windows_amd64`, `-target:darwin_arm64` |
| Unit tests (`odin test`, bad-memory define) | pass 2026-12-17 | not run | not run | RFC 8448 key schedule and record vectors; padding, overflow, fuzz |
| Loopback responder handshake | pass 2026-12-17 | not run | not run | X25519, HRR/P-256, ALPN, KeyUpdate, exporter, close_notify |
| Interop: OpenSSL 4.0.3 `openssl s_server` | pass 2026-12-17 | not run | not run | manual ad-hoc driver, not an automated test: AES-128/256, ChaCha20, X25519, P-256 HRR, Ed25519, ECDSA P-256/P-384, RSA-PSS, ALPN |
| Benchmark vs reference | not run | not run | not run | low tier is caller-buffer sans-I/O; no benchmark yet |
| Fuzz: corrupt records | 300 iterations in unit test, 0 panics | n/a | n/a | long-running fuzz not run |
