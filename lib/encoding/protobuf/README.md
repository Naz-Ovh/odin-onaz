# onaz:encoding/protobuf

A pure-Odin Protocol Buffers proto3 **wire-format** codec with no
`.proto` compiler. Messages such as Hedera's `TransactionBody` and
`SignedTransaction` are hand-built on the low-level tier, or mapped
from Odin structs with `pb:"n"` tags on the high-level tier. It
follows the protobuf encoding specification (protobuf.dev,
"Encoding").

Import it as `import "onaz:encoding/protobuf"` with
`-collection:onaz=.` from `packages/onaz`. It depends only on Odin's
`core:` libraries plus `onaz:encoding/codec` (shared reflection
helpers: integer read/store with range checks, nullable unwrapping,
sequence views), and is fully platform-independent.

## Example

```odin
import "onaz:encoding/protobuf"

Account_ID :: struct {
	shard: i64 `pb:"1"`,
	realm: i64 `pb:"2"`,
	num:   i64 `pb:"3"`,
}
Account_Amount :: struct {
	account_id: Account_ID `pb:"1"`,
	amount:     i64        `pb:"2,sint"`,
}
Crypto_Transfer :: struct {
	transfers: []Account_Amount `pb:"1"`,
}

body := Crypto_Transfer{
	transfers = []Account_Amount{
		{account_id = Account_ID{num = 2}, amount = -100},
	},
}
wire, err := protobuf.marshal(body)   // caller deletes wire
defer delete(wire)

back: Crypto_Transfer                // zero-initialised target
err = protobuf.unmarshal(wire, &back)
defer delete(back.transfers)
```

Run `odin run encoding/protobuf/example -collection:onaz=.` for a
runnable high-then-low demonstration producing identical bytes both
ways (`0a070a02180210c701...`).

## API

### [low] Wire codec (`encode.odin`, `encode_field.odin`, `decode.odin`)

Wire types: `Wire_Type.Varint` (int32/int64 with 10-byte negatives,
uint32/64, sint32/64 zigzag, bool, enum), `.I64` (fixed64, sfixed64,
double), `.Len` (bytes, string, embedded messages, packed repeated),
`.I32` (fixed32, sfixed32, float). The deprecated groups (wire types
3/4) are rejected on encode and decode, as are wire types 6/7.

Encoding. `Encoder` is a single `[dynamic]u8`; the zero value is
valid. `encoder_init(e, cap_hint, allocator)` / `encoder_destroy` /
`encoder_reset` / `encoder_bytes` (borrowed view) manage it.

- `put_tag(e, field, wire)` — validates the field number
  (1..=536870911, excluding the .proto-reserved 19000..19999 range,
  which the encoder rejects; see Decoding) and wire type.
- `put_varint(e, v)` — bare unsigned varint, no tag (packed elements).
  The encoder always writes minimal (canonical) varints.
- Tagged puts: `put_uint64`, `put_uint32`, `put_int64`, `put_int32`
  (sign-extended, so negatives take 10 bytes), `put_sint64`,
  `put_sint32`, `put_bool`, `put_enum`, `put_fixed64`, `put_sfixed64`,
  `put_double`, `put_fixed32`, `put_sfixed32`, `put_float`,
  `put_bytes`, `put_string` (UTF-8 validated), `put_message`
  (pre-encoded payload).
- Proto3 default-omission helpers `put_*_field(e, field, value)` skip
  zero/false/empty values entirely. `put_message_field(e, field,
  payload, present)` keeps explicit message presence: it writes even
  an empty payload when `present` is true.
- Nested messages without a double pass (the chosen strategy):
  `message_begin(e, field) -> (mark, err)` writes the tag and
  reserves one byte for the length varint; `message_end(e, mark)`
  backfills the real length, shifting the payload right exactly once
  only when it needs a wider varint. Marks close last-in-first-out.
  `packed_begin` / `packed_end` are the same discipline for packed
  fields, and one-shot slice helpers exist for every packable kind:
  `put_packed_uint64`, `put_packed_uint32`, `put_packed_int32`,
  `put_packed_int64`, `put_packed_sint32`, `put_packed_sint64`,
  `put_packed_bool`, `put_packed_enum`, `put_packed_fixed32`,
  `put_packed_sfixed32`, `put_packed_float`, `put_packed_fixed64`,
  `put_packed_sfixed64`, `put_packed_double` (plus `*_field`
  variants that skip empty slices).

Decoding. `Decoder` is a zero-copy cursor over borrowed bytes;
`decoder_init(data)`, `decoder_remaining(d)`, `decoder_is_empty(d)`.
By default it reads what other conforming encoders write: non-minimal
(padded) varint encodings are accepted up to 10 bytes, as the spec
allows parsers to do and protoc/upb/prost readers do — set
`Decoder.strict_varint = true` for canonical-only decoding (the flag
is inherited by `sub_decoder` children). Field numbers 19000..19999
are reserved only in `.proto` definitions; on the wire they are legal
field numbers, so the decoder returns them like any other field
(unknown ones are then skipped).

- `next_field(d) -> (field, wire, ok, err)` reads a tag and leaves the
  cursor at the value. `ok=false, err=.None` means end of input.
- `get_uint64`, `get_uint32`, `get_int64`, `get_int32`, `get_enum`,
  `get_sint64`, `get_sint32`, `get_bool`, `get_fixed64`,
  `get_sfixed64`, `get_double`, `get_fixed32`, `get_sfixed32`,
  `get_float`, `get_bytes` / `get_message`, `get_string` consume the
  current field, failing with `Wrong_Wire_Type` on a mismatch.
  `get_varint` / `read_varint` expose the raw unsigned form.
- `skip(d)` discards the current field by wire type (unknown fields).
- `sub_decoder(d)` consumes a Len field and returns a bounded child
  cursor (depth + 1) for embedded messages and packed payloads.
- Packed iteration: `packed_read_varint`, `packed_read_fixed32`,
  `packed_read_fixed64` over a sub-decoder.
- `validate(data)` walks a whole message checking every tag/value
  bounds (Len payloads are bounds-checked, not recursed into).
- Size helpers: `varint_len`, `tag_value`, `tag_len`, `len_len`,
  `zigzag32/64_encode`, `zigzag32/64_decode`.

Strict errors (`Error`): `Truncated`, `Overlong_Varint` (>10-byte
varints in both modes, plus non-minimal encodings when
`strict_varint` is set; a 10th byte above `0x01` is `Int_Overflow`),
`Invalid_Field_Number` (0 or >2^29-1; on encode also the
.proto-reserved 19000..19999 range), `Invalid_Wire_Type` (groups, 6,
7), `Length_Overflow`, `Max_Depth_Exceeded` (nesting beyond 100 via
`sub_decoder`), `Wrong_Wire_Type`, `Invalid_Utf8`, `Int_Overflow`,
`Invalid_Tag`, `Unsupported_Type`, `Alloc_Failed`. Every fallible
proc is `@(require_results)` and leaves the decoder cursor unchanged
on error.

### [high] Reflection marshal/unmarshal (`marshal.odin`, `unmarshal.odin`, `reflect.odin`)

- `marshal(v, allocator) -> ([]u8, Error)` — one call; caller deletes
  the result. `v` is a struct value or pointer to one. Fields are
  written in field-number order.
- `marshal_into(e, v)` — appends a struct's encoding to an existing
  `Encoder` (compose a message into a larger buffer with no copy).
- `unmarshal(data, &target, allocator) -> Error` — target is a
  pointer to a zero-initialised struct (or one previously filled by
  `unmarshal` with the same allocator).

Struct tags: `` `pb:"1"` ``, `` `pb:"2,sint"` ``,
`` `pb:"3,fixed"` ``, `` `pb:"4,packed"` ``, `` `pb:"-"` `` to skip.
Options: `sint`, `fixed`, `fixed32`, `fixed64`, `sfixed`,
`sfixed32`, `sfixed64`, `packed`, `unpacked`, `float`, `double`,
`int`, `uint`. The default kind comes from the type: signed integers
are int varints, unsigned are uint varints, `f32`/`f64` are
float/double, `string` is string, `[]u8` (also `[dynamic]u8`,
`[N]u8`) is bytes, structs are embedded messages, other
slices/dynamic arrays are repeated. Untagged fields are skipped;
`using` struct fields are flattened. Duplicate or malformed tags are
`Invalid_Tag`.

Semantics: plain scalars/strings/bytes follow proto3 implicit
presence (defaults omitted); `Maybe(T)` and pointer fields have
explicit presence (present zero values encode, absent/nil encode
nothing); direct struct fields always encode, even when empty.
Repeated scalar fields encode unpacked unless tagged `packed`, but
unmarshaling accepts both packed and unpacked forms for any repeated
numeric field (as the spec requires of parsers). Repeated
string/bytes/message elements always encode, including empty ones.
Singular fields are last-one-wins except embedded messages, which
merge. Enums travel as int32 (or fixed with a `fixed` option) and
unknown numeric enum values are preserved. Maps, f16, unions other
than `Maybe(T)`, and packed string/bytes/message fields are
`Unsupported_Type`.

Ownership: `unmarshal` allocates strings, bytes, slices, dynamic
arrays, and presence inners with the given allocator; they are owned
by the target (contract: zero-initialised target). Replacing a
singular string/bytes value frees the previous allocation made
through the same allocator. Errors may leave the target partially
filled; its set fields still own their allocations.

## Files

| File | Contents |
|---|---|
| `protobuf.odin` | Wire types, errors, Encoder/Decoder types, sizes, zigzag |
| `encode.odin` | Encoder lifecycle, `put_*`, `message_begin/end`, packed puts |
| `encode_field.odin` | Proto3 `put_*_field` default-omission helpers |
| `decode.odin` | `next_field`, `get_*`, `skip`, `sub_decoder`, packed reads, `validate` |
| `reflect.odin` | `pb` tag parsing, field collection, kind resolution |
| `marshal.odin` | [high] struct marshaling |
| `unmarshal.odin` | [high] struct unmarshaling |
| `protobuf_test.odin` | Low-tier tests |
| `marshal_test.odin` | High-tier tests (incl. Hedera-shaped message) |
| `example/main.odin` | Runnable high-then-low demo |

## Tests

`odin test encoding/protobuf -collection:onaz=.` covers the
protobuf.dev encoding-spec examples (field 1 = 150 `08 96 01`, the
`testing` string `12 07 ...`, packed field 4 `22 06 03 8e 02
9e a7 05`), zigzag edges (including int32/int64 min/max), int32 -1 as
10 bytes, fixed/float/double wire bytes, default omission, unknown
-field skipping, nested-message backfill equivalence (including the
length-varint shift path) with zero-copy aliasing, non-minimal
varints accepted by default and rejected with `strict_varint` (value,
tag, and length forms), field 19000 accepted and skipped on decode
while the encoder still rejects it, and the negative cases
(truncated varint/string/fixed/tag, field 0, overflowing field
numbers, wire types 3 and 6, varints over 10 bytes, a 10th byte above
`0x01`, length overruns, invalid UTF-8, wrong wire type, and a
150-deep nesting bomb capped at 100). The high tier is
checked against a Hedera-like `CryptoTransfer` body
(`AccountID{shard, realm, num}`, `AccountAmount{accountID, amount
sint64}`, repeated transfers) byte-for-byte against both hand-computed
bytes and the low-level builder, plus round-trips for all scalar
kinds, `Maybe` presence, packed/unpacked acceptance in both
directions, enums (including unknown values), and pointer messages.

## Credits

Wire rules and examples: the Protocol Buffers encoding
specification, protobuf.dev ("Encoding"). Design ideas (zero-copy
cursor decoding, packed-field handling, strictness choices) follow
the `prost` crate (MIT) and the `quick-protobuf` crate (MIT),
reimplemented independently in Odin idiom; no code was copied.
