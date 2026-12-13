# onaz:crypto/tls12

A TLS 1.2 client in pure Odin on `core:crypto`, for servers that do not
speak TLS 1.3. It mirrors the `core:crypto/tls` socket shape
(handshake over an already-connected TCP socket, then send/recv/close)
so callers can try TLS 1.3 first and fall back to this package.

Import it as `import "onaz:crypto/tls12"` with `-collection:onaz=<repo>/packages`.

## Example

```odin
import "onaz:crypto/tls12"
import "core:net"

// tcp is an already-connected, blocking TCP socket.
sock: tls12.Socket
if err := tls12.client_handshake(&sock, tcp, "example.com", nil, allocator); err != nil {
	net.close(tcp)
	return err
}
defer tls12.close(&sock)
n, err := tls12.send(&sock, request_bytes)
rn, rerr := tls12.recv(&sock, buf)
```

## API

- `Socket` — the zero value is a valid closed socket. After a
  successful handshake it must never be copied. Fields:
  `cipher_suite` (the negotiated `Cipher_Suite`), `negotiated_alpn`
  (owned string, `"http/1.1"` when the server selected ALPN, freed by
  `close`).
- `client_handshake(socket, tcp, host_name, store = nil, allocator) -> Error`
  — runs the handshake on an already-connected blocking TCP socket.
  `host_name` is used for SNI (omitted for IP literals) and for
  certificate hostname verification. `store == nil` verifies against
  the operating system roots (`core:crypto/cert_store`); a non-nil
  store trusts only its roots. Certificate verification (chain,
  hostname, validity dates) is always on. On error the TCP socket is
  NOT closed: the caller closes it (or calls `close`) and zeroes the
  `Socket`. On success `close(socket)` must be called.
- `send(socket, buf) -> (n, Error)`, `recv(socket, buf) -> (n, Error)`
  — application data; recv returns `Protocol_Error.Close_Notify` with
  `n == 0` after the peer's close_notify.
- `close(socket)` — sends close_notify, closes the TCP socket, wipes
  key material and frees the ALPN string. Idempotent.
- `Error` — `runtime.Allocator_Error | net.TCP_Send_Error |
  net.TCP_Recv_Error | General_Error | Protocol_Error`.

## Suites and limits

ECDHE-ECDSA and ECDHE-RSA with AES-128-GCM-SHA256,
AES-256-GCM-SHA384 and ChaCha20-Poly1305-SHA256; groups X25519 and
P-256; extended master secret (RFC 7627) when the server accepts it;
ALPN `http/1.1`; secure renegotiation refused (an empty
`renegotiation_info` is sent, post-handshake messages are rejected).
No CBC, RC4, RSA key exchange, compression, client certificates
(an empty Certificate is sent when the server asks) or session
resumption. Handshake flights are capped at 256 KiB, plaintext
records at 16384 bytes, certificate chains at 32 certificates; every
length read from the wire is checked before use.

## Tests

`odin test` on this package runs known-answer tests (TLS PRF, master
secret and key block, EMS, Finished, AES-GCM and ChaCha20-Poly1305
records), a loopback handshake against a TLS 1.2 server built in the
test file from the same primitives (three suites/groups, EMS on and
off, wrong-host and bad-signature rejection), and — behind
`-define:TLS12_LIVE_TESTS=true` — live checks against
`tls-v1-2.badssl.com:1012` (fetch `/`) plus rejection checks for
`expired.badssl.com` and `wrong.host.badssl.com`.