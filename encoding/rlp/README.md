# onaz:encoding/rlp

A fast, zero-dependency, pure-Odin Ethereum Recursive Length Prefix (RLP)
encoder and strict canonical decoder, following Ethereum Yellow Paper
Appendix B and `alloy-rlp` semantics and edge cases. Integer zero encodes
as the empty string (`0x80`), never as the single byte `0x00`.

Import it as `import "onaz:encoding/rlp"` with `-collection:onaz=.` from
`packages/onaz`. It uses only Odin builtins (no `core:` or `vendor:`
imports) and is fully platform-independent. It deliberately does not
import `onaz:evm/types`: a 256-bit integer crosses the boundary as
little-endian `[4]u64` limbs (`limbs[0]` least significant), so
`evm/tx`-style callers can compose both packages without a cycle.

## Example

```odin
import "onaz:encoding/rlp"

e: rlp.Encoder
if err := rlp.encoder_init(&e, 128); err != .None {
	return err
}
defer rlp.encoder_destroy(&e)
mark := rlp.list_begin(&e)
rlp.encode_string(&e, "cat")
rlp.encode_string(&e, "dog")
rlp.list_end(&e, mark)
// encoder_bytes(&e) is now c8 83 63 61 74 83 64 6f 67.

d := rlp.decoder_init(rlp.encoder_bytes(&e))
child, err := rlp.decode_list(&d)
if err == .None {
	cat, _ := rlp.decode_string(&child)
	_ = cat
}
```

## API

- `MAX_DEPTH` (64) — maximum accepted nested list depth. Exactly 64 nested
  lists are valid; one more yields `Max_Depth_Exceeded` in `decode_list`
  and `validate`.
- `Error` — `None` (zero value, success), `Input_Too_Short`,
  `Trailing_Bytes`, `Non_Canonical_Single_Byte`, `Non_Canonical_Size`,
  `Non_Canonical_Int`, `Unexpected_List`, `Unexpected_String`,
  `Length_Overflow`, `Int_Overflow`, `Max_Depth_Exceeded`,
  `Buffer_Too_Small`, `Alloc_Failed`. Every fallible or allocating proc is
  `@(require_results)`.
- `Header` — `is_list`, `payload_len` (payload bytes only, prefix excluded).
- `Decoder` — borrowed cursor `{data, pos, depth}`; the zero value is an
  empty cursor. `decoder_init(data)`, `decoder_remaining(d)`,
  `decoder_is_empty(d)`.
- `Encoder` — `{buf: [dynamic]u8}`; the zero value is valid and first use
  allocates with `context.allocator`.

Header and length helpers (`rlp.odin`):

- `bytes_encoded_len(data)`, `u64_encoded_len(v)`,
  `u128_encoded_len(v)`, `u256_limbs_encoded_len(limbs)` — total encoded
  lengths (integer zero counts 1 byte, `0x80`).
- `list_header_len(payload_len)` — list prefix length (0 for negative).
- `header_encode_buf(h, out) -> (n, Error)` — canonical prefix into a
  caller buffer (`Buffer_Too_Small` if short, `Length_Overflow` if the
  payload length is negative). A one-byte string payload writes `0x81`;
  the single-byte form below `0x80` is written by `encode_bytes`, since a
  header alone does not know the byte.
- `header_decode(input) -> (Header, consumed, Error)` — strict: rejects
  `0x81 <0x80`, long form for payloads below 56, and length-of-lengths with
  a leading zero byte. A payload exceeding the remaining input (like a
  length overflowing `int`) is `Length_Overflow`; a missing or truncated
  prefix is `Input_Too_Short`.

Encoding (`encode.odin`):

- `encoder_init(e, cap_hint = 0, allocator)` / `encoder_destroy(e)` /
  `encoder_reset(e)` / `encoder_bytes(e)` (borrowed view, invalidated by
  later encodes).
- `encode_bytes`, `encode_string`, `encode_bool` (`false` -> `0x80`,
  `true` -> `0x01`), `encode_raw` (verbatim, unvalidated).
- `encode_u8`, `encode_u16`, `encode_u32`, `encode_u64`, `encode_u128`,
  `encode_u256_limbs` — minimal big-endian integers; 0 is `0x80`.
- Lists two ways: `encode_list_header(e, payload_len)` when the payload
  length is precomputed (zero-move fast path), or `list_begin(e)` /
  `list_end(e, mark)` for unknown lengths. `list_begin` reserves a one-byte
  slot and returns `-1` if that reservation fails; `list_end` fills the
  slot in place below 56 payload bytes and otherwise shifts the payload
  right once. Marks close last-in-first-out and nest arbitrarily.
- One-shot allocating helpers `encode_bytes_alloc(data, allocator)`,
  `encode_u64_alloc(v, allocator)`, and
  `encode_list_items_alloc(items, allocator)`, where each item is already
  RLP-encoded and only the list prefix is added. Results are caller-owned:
  release with `delete(result, allocator)` using the same allocator.

Decoding (`decode.odin`) — all zero-copy, none allocate, and every decode
leaves the cursor unchanged on error:

- `decode_header(d)` — consumes and returns the prefix only (advances past
  it, not the payload). Use `header_decode(decoder_remaining(d))` to peek
  without advancing; do not follow `decode_header` with a payload decode
  of the same item.
- `decode_bytes(d)` / `decode_string(d)` — zero-copy payload views
  (`Unexpected_List` on a list).
- `decode_fixed(d, out)` — exact-length copy (20-byte address, 32-byte
  hash); any length mismatch is `Length_Overflow` and leaves `out` and the
  cursor untouched.
- `decode_bool(d)` — `0x80` false, `0x01` true, anything else
  `Non_Canonical_Int` (a list is `Unexpected_List`).
- `decode_u8`, `decode_u16`, `decode_u32`, `decode_u64`, `decode_u128`,
  `decode_u256_limbs` — reject a leading `0x00` payload byte with
  `Non_Canonical_Int` (checked before width, so `82 00 01` decoded as
  `u8` reports canonicality, not overflow) and oversize payloads with
  `Int_Overflow`. The same payload stays valid as bytes.
- `decode_list(d)` — bounded child cursor over the list payload with
  `depth + 1`; the parent advances past the whole list.
- `decode_raw_item(d)` — exact encoded slice of the next item (outer
  header validated only; inner contents are not).
- `validate(data)` — whole-payload strict validation: one canonical item,
  depth bound, no trailing bytes.

## Memory and error model

Decoding borrows the input: returned bytes, strings, child cursors, and raw
items alias `Decoder.data` and stay valid only while the caller's input
lives. Decoding never allocates. Encoding owns one `[dynamic]u8`; growth
goes through the encoder's allocator, a failed append or resize reports
`Alloc_Failed` and may leave partial bytes (discard the result), and
every `encoder_init` should be paired with `encoder_destroy` (destroying
a zeroed encoder is a no-op, and a destroyed encoder can be
re-initialised). All length arithmetic is
checked against the remaining input before any addition to a cursor
position, so hostile length prefixes cannot wrap `pos`.

## Limits

List/string payloads of any length that fits in memory and in `int` are
supported (long forms up to 8 length bytes). Integer payloads are capped at
their target widths (1/2/4/8/16/32 bytes). Decode and validation recurse
only to `MAX_DEPTH` (64), so hostile nesting is rejected before deep
recursion.

## Tests

`odin test encoding/rlp` covers the Yellow Paper vectors (`dog`, `cat`/`dog`,
empty string/list, nested empty lists, the 56-byte long string, 1024), the
55/56-byte and multi-byte length boundaries for strings and lists through
both list styles, `u64`/`u128`/`u256_limbs` boundaries (0, 1, `0x7f`, `0x80`,
max), zero-copy aliasing, and the strict rejections (`0x81 0x00`/`0x7f`,
long form for 55, leading-zero lengths, `0x00`/`82 00 01` as integers,
truncation, 8-byte length overflow, depth 64 vs 65, trailing bytes).

## Credits

Encoding rules: Ethereum Yellow Paper, Appendix B (Recursive Length
Prefix). Semantics and canonicality edge cases follow `alloy-rlp`
(MIT / Apache-2.0), reimplemented independently in Odin for this package.