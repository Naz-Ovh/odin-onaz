# onaz:net/ws/codec

A pure-Odin RFC 6455 + RFC 7692 (permessage-deflate) WebSocket codec with
no I/O: bytes go in, events come out. The same codec serves the blocking
client, the event-loop client and the server; the caller owns transport,
buffers and the handshake byte stream. Frame, UTF-8 and handshake logic
lives here and is shared by the sibling `onaz:net/ws` client, its async
server and other transports.
Design ideas (zero-copy fast path, in-place unmasking, shared vs
dedicated deflate state) follow uWebSockets, see Credits.

## API

High-level (one call does the common job):

- `decode_whole(data, max_message) -> (consumed, ev, err)` — a server's
  fast path without a codec: one masked frame that is complete in `data`
  (unfragmented and uncompressed data, or a control frame). `consumed == 0`
  means that a codec must take the bytes. Do not call it while a
  fragmented message is open.
- `codec_init(c, role, opts, allocator) -> Error` / `codec_destroy(c)`
  — `Role.Client` rejects masked frames, `Role.Server` rejects
  unmasked ones. `Options{max_message, permessage_deflate, deflate}`;
  `OPTS_DEFAULT` is the zero value (16 MiB cap, deflate off).
- `feed(c, data) -> (consumed, ev, err)` — advance the caller's buffer
  by `consumed` and repeat until `err == .Need_More` with
  `consumed == len(data)`. `data` is mutable: masked payloads are
  unmasked in place. Events are `Message | Ping | Pong | Close`
  (union). A whole unfragmented frame returns a slice of the caller's
  buffer (zero-copy); only fragmented, partial or compressed frames are
  copied into the bounded fragment buffer (`max_message`, plus a 64 KiB
  slack for compressed assembly; decompressed output is capped at
  `max_message`). Event slices stay valid until the next `feed` call
  that reuses the storage. Errors are fatal: destroy the codec.
- `encode_message(c, dst, kind, data, mask_key, compress)` — one
  complete frame; with `compress` (negotiated) it permessage-deflate
  compresses with RSV1 set. Masking follows the role: clients always
  mask (key from `generate_mask_key()`; any key including zeros is
  valid), servers never mask and ignore the key.
- `encode_close(dst, code, reason, masked = false, mask_key = {})` — one Close frame.
- `compress_permessage(data, allocator)` /
  `decompress_permessage(data, max_output, allocator)` — stateless
  one-shot deflate pair (no context takeover).

Low-level building blocks (compose your own path):

- `encode_frame(dst, opcode, payload, fin, masked, mask_key)` —
  masking is explicit; a zero key is valid when masked. `encode_frame_ex`
  is the same plus RSV1 for compressed frames.
- `encode_message_header(dst, opcode, payload_len, fin, rsv1, mask_key,
  masked)` (alias `encode_frame_header`) — header only, for
  writev-style sending.
- `frame_header_decode(src)` — header parse; reports RSV1, rejects the
  rest of the strict rules (unknown opcode, non-canonical lengths,
  fragmented/oversized control frames).
- `mask_apply(data, key, offset)`, `generate_mask_key()`,
  `encode_close_payload(dst, code, reason)`.
- `utf8_validate`, `utf8_validate_stream`, `utf8_validate_finish`,
  `close_code_valid`, `UTF8_State`. Validation uses SIMD, 32 bytes a
  step, with a byte by byte path for CPUs without it.
  `unmask_validate_text(data, key)` unmasks and validates in one pass.
- `codec_idle(c)`, `codec_reuse(c, role, max_message)`,
  `codec_trim(c, keep)` — for a server that keeps few codecs.
- `Inflate_Scratch`, `codec.shared_inflate`, `inflate_scratch_destroy` —
  codecs that are never fed at the same time share the inflate buffers.
- Permessage-deflate negotiation: `Permessage_Deflate`,
  `Deflate_Caps`, `deflate_params_parse`, `deflate_params_format` /
  `deflate_params_write`, `deflate_negotiate_server`,
  `deflate_response_check`. Window-bits fields: 0 absent, -1 present
  without value, else 8..15.
- Handshake on parsed `[]Header{name, value}` slices:
  `header_find`, `status_line_is_101`, `accept_key`,
  `client_request_write`, `client_response_validate`,
  `server_request_validate`, `server_response_write`.

```odin
import wc "onaz:net/ws/codec"

cli: wc.Codec
wc.codec_init(&cli, .Client, wc.Options{permessage_deflate = true})
defer wc.codec_destroy(&cli)

frame: [4096]u8
n, _ := wc.encode_message(&cli, frame[:], .Text,
	transmute([]u8)string("hello"), wc.generate_mask_key(), true)
// ... write frame[:n] to the transport ...
n2, ev, err := wc.feed(&cli, rx) // rx is mutable; unmasked in place
if msg, ok := ev.(wc.Message); ok {
	// msg.data is zero-copy for unfragmented frames
}
```

## Deviations and notes

- Masking is explicit everywhere: `encode_frame(..., masked, mask_key)`
  and `encode_close(..., masked, mask_key)`. A zero mask key with
  `masked = true` is legal (mask bit set, payload unchanged).
  `encode_message` derives masking from the codec role instead.
- Deflate window bits: the stdlib streaming compressor always uses a
  32 KiB window, so an outbound `*_max_window_bits` below 15 cannot be
  honoured and is never agreed: a server declines offers limiting its
  outbound window (unless no-context takeover removes it), a client
  rejects responses limiting its outbound window, and `codec_init`
  rejects agreed parameters that do so. Inbound limits below 15 are
  accepted and bound the receive history kept.
- `core:compress/deflate` has raw streams and a sync-flush Writer, but
  no message-boundary inflate for sync-flushed streams (its Reader only
  completes at a final block). The missing piece lives in this package:
  inflation appends the stripped `00 00 ff ff` plus one empty final
  stored block and inflates through a fresh Reader seeded with the
  previous plaintext history when context takeover applies.
- Empty messages are never compressed (sent uncompressed, RSV1 clear).
- Unknown permessage-deflate parameters are ignored; malformed known
  ones are handshake errors. Response parameters must have been offered.

## Files

- `types.odin` — public types, options, codec state.
- `frame.odin` — frame header codec, whole-frame encode, mask_apply.
- `utf8.odin` — incremental UTF-8 validation, close-code ranges.
- `utf8_simd.odin` — the SIMD validator and the one-pass unmask.
- `whole.odin` — `decode_whole` and the codec reuse calls.
- `scratch.odin` — shared inflate buffers and `codec_trim`.
- `codec.odin` — init/destroy and the feed state machine.
- `deflate.odin` — negotiation parse/format, compress/inflate state,
  stateless helpers, `encode_message`.
- `handshake.odin` — accept key, client/server writers and validators.
- `utf8_simd_test.odin`, `whole_test.odin` — each fast path against the
  plain path on random input.
- `codec_test.odin`, `deflate_test.odin` — RFC vectors, split-point
  equivalence, rejections, zip-bomb cap, negotiation, handshake checks.
- `example/main.odin` — offline in-memory loopback demo.
- `tools/bench_ws/main.odin` (repo root) — header-only parse rows
  report frames/s (zero-copy never touches payload bytes); GB/s is
  reported only where payload bytes are touched (unmask rows use a
  ring of frame copies toggled in place, no per-iteration memcpy);
  deflate rows report round trips/sec.

## Tests

```sh
odin test lib/net/ws/codec -collection:onaz=lib -vet -vet-style -vet-semicolon \
  -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized \
  -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
odin run lib/net/ws/codec/example -collection:onaz=lib
odin run tools/bench_ws -collection:onaz=lib
```

Covered: RFC 6455 section 5.7 examples (masked/unmasked Hello,
fragmented, Ping/Pong, 256-byte and 64 KiB length forms); RFC 7692
section 7.2.3 examples (single block, context takeover, stored block,
BFINAL block); every chunk size of a multi-frame stream gives identical
events; control frames interleaved between fragments; invalid UTF-8
split across fragments; every rejection rule (mask by role, RSV bits,
bad opcode, non-canonical lengths, control rules, fragment order,
close codes, UTF-8, message cap); zip-bomb cap; 0 leaks.

## Credits

- RFC 6455 and RFC 7692 (IETF, RFC Editor terms) — protocol and test
  vectors.
- uWebSockets (Apache-2.0) — zero-copy/in-place unmask design and
  shared/dedicated deflate modes, via WebSocketProtocol.h and
  PerMessageDeflate.h.
- Odin core:crypto (SHA-1, base64, rand), core:compress/deflate.
- Sibling `onaz:net/ws` — the moved frame/UTF-8/handshake logic.
