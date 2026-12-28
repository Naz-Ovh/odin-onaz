# onaz:net/ws

A pure-Odin RFC 6455 WebSocket **client** for `ws://` and `wss://` URLs.
It owns the WebSocket handshake, frame codec, client masking, message
reassembly, UTF-8 validation, automatic Pong handling and close handshake.
Transport setup and URL parsing are reused from `onaz:net/http` (which
uses `onaz:net/dial` for TCP Happy Eyeballs and `onaz:crypto/tls12` for
TLS 1.2 fallback). The package is OS-agnostic: no `foreign` imports and
no OS files.

## API

High-level (`connect`, send, receive, close):

- `connect(url, opts := CONNECT_DEFAULT, allocator) -> (Conn, Error)` —
  parses `ws://`/`wss://`, dials through `onaz:net/http`, sends the
  opening handshake with a random 16-byte `Sec-WebSocket-Key`, verifies
  `101` and `Sec-WebSocket-Accept` (SHA-1 + base64), and returns a ready
  connection. `wss://` reuses the net/http TLS 1.3/1.2 path, whose
  `core:crypto/tls` offers X25519MLKEM768 by default and uses it when the
  server supports it.
- `Connect_Options{subprotocols, headers, max_message_size, connect_timeout,
  read_timeout, write_timeout, tls_root_store, permessage_deflate}` — zero values take
  defaults (`DEFAULT_MAX_MESSAGE_SIZE` = 16 MiB, net/http 30 s timeouts;
  a negative timeout disables that socket window). Extra headers are
  validated and may not override handshake-critical headers.
- `CONNECT_DEFAULT` — the zero options value.
- `send_text(c, s) -> Error` — one masked Text frame; invalid UTF-8
  returns `Error.UTF8` before writing.
- `send_binary(c, b) -> Error` — one masked Binary frame.
- `send_ping(c, payload := nil) -> Error` — optional masked Ping helper.
- `recv(c, allocator := context.allocator) -> (Message, Error)` — reads
  until a complete Text/Binary/Close message arrives. Pings are answered
  with Pong automatically, Pongs are ignored, fragments are reassembled,
  text is UTF-8 validated across fragment boundaries, and max message
  size and server-frame rules are enforced. `Message.data` is allocated
  with the supplied allocator and owned by the caller (`delete(msg.data,
  allocator)`); a Close message carries the reason in `data` and the
  status code in `close_code` (1005 when the peer sent no code).
- `close(c, code := 1000, reason := "") -> Error` — sends a masked Close
  frame, waits for the peer's Close reply while answering Pings, then
  closes the transport. Idempotent.
- `conn_destroy(c)` — closes the transport if needed and frees all
  connection-owned buffers and the selected subprotocol; leaves a valid
  zero `Conn`.
- `selected_subprotocol(c) -> string` — subprotocol chosen by the server.
- `Message{kind, data, close_code}`, `Message_Kind{Text, Binary, Close}`,
  `Header` (alias of `onaz:net/http.Header`), `Error`.

Low-level building blocks (compose your own path):

- `frame_encode(dst, opcode, payload, mask_key, fin, masked := true) ->
  (n, Error)` — writes one complete frame (masked by default; pass
  `masked = false` for unmasked test/server frames).
- `frame_header_decode(src) -> (Frame_Header, consumed, Error)` — parses
  the header only; rejects reserved bits, bad opcodes, non-canonical
  lengths, 64-bit lengths with the high bit set, fragmented control
  frames and control payloads over 125 bytes. Returns `Error.Need_More`
  for a short buffer.
- `mask_apply(data, key, offset := 0)` — in-place 8-byte-at-a-time XOR
  mask with key phase offset.
- `encode_frame_header(dst, opcode, payload_len, mask_key, fin, masked)
  -> (n, Error)` — header-only writer used by streaming sends.
- `accept_key(key_b64, out) -> (n, Error)` — RFC 6455
  `Sec-WebSocket-Accept` into a caller buffer (at least 28 bytes).
- `handshake_request_write(builder, Handshake_Request) -> Error` —
  writes a validated HTTP/1.1 upgrade request.
- `handshake_response_check(response, key) -> (Handshake_Response,
  Error)` — validates `101`, `Upgrade`, `Connection`,
  `Sec-WebSocket-Accept`, rejects unexpected extensions, returns any
  selected subprotocol (borrowed from `response`).
- `utf8_validate_stream(state, data) -> bool`,
  `utf8_validate_finish(state) -> bool`, `utf8_validate(data) -> bool` —
  incremental and one-shot strict UTF-8 validation.
- `close_code_valid(code) -> bool` — wire-valid close status check.
- `Frame_Header`, `Opcode`, `Handshake_Request`, `Handshake_Response`,
  `UTF8_State`, `Error`.

`Error` is a plain enum: `None`, `Transport`, `TLS`, `Handshake`,
`Protocol`, `Too_Large`, `Closed`, `UTF8`, `Out_Of_Memory`, `Bad_Url`,
`Unsupported_Scheme`, `Need_More`, `Buffer_Too_Small`.

## Example

```odin
import "onaz:net/ws"

conn, err := ws.connect("wss://example.com/socket", ws.Connect_Options{
	subprotocols = []string{"chat"},
})
if err != .None {
	return
}
defer ws.conn_destroy(&conn)

if werr := ws.send_text(&conn, "hello"); werr != .None {
	return
}
msg, rerr := ws.recv(&conn, context.allocator)
if rerr == .None {
	defer delete(msg.data, context.allocator)
	// msg.kind, msg.data, msg.close_code
}
_ = ws.close(&conn, 1000, "bye")
```

`net/ws/example/main.odin` runs offline and demonstrates the low-level
frame encode/decode round trip with the RFC 6455 masked "Hello" vector.

## Files

- `types.odin` — public types, constants, `Error`, `Message`, options.
- `utf8.odin` — UTF-8 validation and close codes, delegating to `onaz:net/ws/codec`.
- `frame.odin` — frame codec wrappers over `onaz:net/ws/codec` (the low-level decoder still rejects RSV1, as before).
- `handshake.odin` — request writer, accept key, response checker over the codec plus `onaz:net/http/parse`.
- The codec itself lives in `onaz:net/ws/codec`; the async server and client on `onaz:net/loop` are in `onaz:net/ws/server`.
- `transport.odin` — URL scheme mapping via net/http, error mapping,
  fixed buffered reader and connection/transport helpers.
- `connection.odin` — `Conn`, `connect`, send/recv over the codec feed
  state machine (auto pong, fragmentation, permessage-deflate when
  `Connect_Options.permessage_deflate` is set), close handshake and
  `conn_destroy`.
- `frame_test.odin`, `handshake_test.odin`, `ws_test.odin` — offline
  unit, RFC vector and loopback server tests.
- `live_test.odin` — optional `#config(WS_TEST_URL, "")` live smoke test.
- `example/main.odin` — offline low-level codec example.

## Tests

Run from the repository root:

```sh
odin test lib/net/ws -collection:onaz=lib -vet -vet-style -vet-semicolon \
  -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

Covered offline: RFC 6455 §5.7 frame examples (masked and unmasked
"Hello", fragmented, Ping/Pong, 256-byte and 64 KiB length forms);
`Sec-WebSocket-Accept` for `dGhlIHNhbXBsZSBub25jZQ==` ->
`s3pPLMBiTxaQ9kYGzzhZRbK+xOo=`; invalid headers/frames; streaming UTF-8
across every split point plus invalid overlong/surrogate/out-of-range
sequences; close-code ranges; handshake request/response checks; and a
loopback echo server on `127.0.0.1` covering subprotocol, extra headers,
fragmented UTF-8 text, binary, auto-Pong, server- and client-initiated
close, masked/RSV/bad-opcode/oversized-control/invalid-close-code/
invalid-UTF8/too-large server cases.

The live test is disabled unless compiled with
`-define:WS_TEST_URL=wss://...`.

## Credits

- RFC 6455 (The WebSocket Protocol) §4, §5.2–§5.7 and the §5.7 test
  vectors; IANA WebSocket close status code registry. RFC text is
  available under the IETF Trust copyright terms.
- Odin's `core:crypto/legacy/sha1`, `core:encoding/base64` and
  `core:crypto` random bytes for the handshake primitives.
- `onaz:net/http`, `onaz:net/dial` and `onaz:crypto/tls12` are this
  repository's own packages (LICENSE in the repository root).
