# onaz:encoding/bcs

Pure-Odin Binary Canonical Serialization (BCS) for Sui and Aptos, following
the [diem/bcs](https://github.com/diem/bcs) specification and the semantics
of Mysten's `@mysten/bcs` and the Rust `bcs` crate.

BCS is a non-self-describing, canonical binary format: booleans and option
tags are one byte (`0x00`/`0x01`), fixed-width integers are little-endian
(two's complement when signed), sequence lengths and enum variant indices are
canonical ULEB128 `u32` values, fixed arrays are concatenated with no length
prefix, and variable sequences/strings are ULEB128-length-prefixed. Every
value has exactly one valid encoding; non-minimal ULEB128, invalid booleans,
invalid option tags, invalid UTF-8, overflowing lengths, trailing bytes, and
excessively nested containers are rejected.

`U256` is a local `[4]u64` alias with `limbs[0]` least significant, encoded
as 32 little-endian bytes. It does not import `onaz:chain/evm/types`, so the
package stays dependency-free; an EVM `types.U256` converts directly through
its `.limbs` field.

## Example

```odin
import "onaz:encoding/bcs"

Value :: struct {
    urgent: bool,
    amount: u64,
    memo:   string,
    parent: Maybe(u64),
}

v := Value{true, 0x1234, "sui", u64(7)}
data, err := bcs.marshal(v)          // caller frees with delete(data)
defer delete(data)

var got: Value
err = bcs.unmarshal(data, &got)      // caller frees got.memo
defer delete(got.memo)

// The same bytes through the low-level building blocks:
e: bcs.Encoder
_ = bcs.encoder_init(&e)
defer bcs.encoder_destroy(&e)
_ = bcs.put_bool(&e, true)
_ = bcs.put_u64(&e, 0x1234)
_ = bcs.put_string(&e, "sui")
_ = bcs.put_option_tag(&e, true)
_ = bcs.put_u64(&e, 7)

d := bcs.decoder_init(bcs.encoder_bytes(&e))
flag, _ := bcs.get_bool(&d)
```

Run `odin run encoding/bcs/example -collection:onaz=.` for a complete
runnable high-level then low-level demo.

## API

### High level (`[high]`, reflection)

- `marshal(v: any, allocator := context.allocator) -> ([]u8, Error)` —
  encodes Odin structs (fields in declaration order), slices and dynamic
  arrays (ULEB128 length prefix), fixed arrays (raw concatenation, with a
  byte fast path for `[N]u8`), `Maybe(T)` (BCS `Option`: `0x00`, or `0x01`
  followed by `T`), multi-variant unions (BCS enum: ULEB128 variant index
  followed by payload), strings (validated UTF-8), booleans, fixed-width
  signed/unsigned integers, and C-style Odin enums (encoded as their backing
  integer). The result is caller-owned.
- `unmarshal(data: []u8, ptr: ^$T, allocator := context.allocator) -> Error`
  — decodes into `ptr^` and strictly requires all input to be consumed
  (`Trailing_Bytes` otherwise). Strings, slices, and dynamic arrays are
  allocated with `allocator` and owned by the caller. On any error, every
  partial allocation is freed and the destination is zeroed before returning.
- Union variant order is the order of `runtime.Type_Info_Union.variants`,
  which matches Odin union declaration order; the first variant is BCS enum
  index `0`. A single-variant nullable union is a `Maybe(T)` (`Option`), not
  a BCS enum.
- Container depth is capped at `MAX_DEPTH` (500) for structs and unions,
  matching diem/bcs `MAX_CONTAINER_DEPTH`. Sequences, strings, options, and
  fixed arrays do not add depth.
- Pointer types, maps, floats, runes, cstrings, and raw unions are
  unsupported and yield `Unsupported_Type`. `Maybe(^T)` is not supported
  because pointers are rejected.

### Low level (`[low]`, explicit buffer and cursor)

Encoding (`encode.odin`):

- `Encoder{buf: [dynamic]u8}` — zero value is valid; `encoder_init(e,
  cap_hint := 0, allocator := context.allocator)`, `encoder_destroy(e)`,
  `encoder_reset(e)`, `encoder_bytes(e)` (borrowed view). Buffer growth is
  the only allocation; integer and byte writes use stack temporaries.
- `put_bool`, `put_u8`, `put_u16`, `put_u32`, `put_u64`, `put_u128`,
  `put_u256`, `put_i8`, `put_i16`, `put_i32`, `put_i64`, `put_i128` —
  little-endian fixed-width integers (`U256` is four little-endian `u64`
  limbs).
- `put_uleb128(e, v: u32)` — canonical ULEB128, rejecting nothing on write
  since any `u32` has a canonical form.
- `put_seq_len(e, length: int)` — ULEB128 sequence length, rejecting lengths
  below 0 or above `MAX_SEQUENCE_LENGTH` (2^31 - 1) with `Sequence_Too_Long`.
- `put_variant(e, index: u32)` — ULEB128 enum variant index.
- `put_option_tag(e, present: bool)` — one byte (`0x00`/`0x01`).
- `put_bytes(e, data: []u8)` — ULEB128 length-prefixed variable byte vector.
  `put_raw(e, data: []u8)` appends raw bytes with no prefix (fixed arrays).
- `put_string(e, s: string)` — validates UTF-8 (`Invalid_UTF8` on failure)
  and writes a length-prefixed byte sequence.

Decoding (`decode.odin`) — zero-copy and allocation-free; every getter leaves
the cursor unchanged on error:

- `Decoder{data, pos, depth}`; `decoder_init(data)`, `remaining(d)`,
  `decoder_remaining(d)`, `remaining_len(d)`, `decoder_is_empty(d)`,
  `finish(d)` (strict `Trailing_Bytes` check), `decoder_enter_container(d)`
  / `decoder_leave_container(d)` (depth cap `MAX_DEPTH`).
- `get_bool` (`Invalid_Boolean` for any byte other than 0/1),
  `get_u8`/`get_u16`/`get_u32`/`get_u64`/`get_u128`/`get_u256`,
  `get_i8`/`get_i16`/`get_i32`/`get_i64`/`get_i128`.
- `get_uleb128` — rejects non-minimal encodings (`Non_Canonical_ULEB128`)
  and values above `u32` max (`ULEB128_Overflow`).
- `get_seq_len` — rejects lengths above `MAX_SEQUENCE_LENGTH`.
- `get_variant`, `get_option_tag` (`Invalid_Option_Tag` for bytes other than
  0/1).
- `get_raw(d, n)` / `get_fixed(d, out)` — raw fixed bytes; `get_bytes(d)` —
  zero-copy length-prefixed byte vector; `get_string(d)` — zero-copy valid
  UTF-8 string (`Invalid_UTF8` on bad input).
- `Error` enum: `None`, `Input_Too_Short`, `Trailing_Bytes`,
  `Invalid_Boolean`, `Invalid_Option_Tag`, `Invalid_UTF8`, `Invalid_Variant`,
  `Non_Canonical_ULEB128`, `ULEB128_Overflow`, `Sequence_Too_Long`,
  `Length_Overflow`, `Max_Depth_Exceeded`, `Buffer_Too_Small`, `Alloc_Failed`,
  `Unsupported_Type`, `Missing_Value`, `Invalid_Target`. Every fallible or
  allocating proc is `@(require_results)`.

## Files

| File | Purpose |
| --- | --- |
| [bcs.odin](bcs.odin) | Constants (`MAX_DEPTH`, `MAX_SEQUENCE_LENGTH`), `U256`, and `Error`. |
| [encode.odin](encode.odin) | `Encoder` and low-level `put_*` primitives. |
| [decode.odin](decode.odin) | Zero-copy `Decoder` and low-level `get_*` primitives. |
| [marshal.odin](marshal.odin) | Reflection-based high-level `marshal`. |
| [unmarshal.odin](unmarshal.odin) | Reflection-based high-level `unmarshal` with allocation rollback. |
| [low_level_test.odin](low_level_test.odin) | Specification vectors, ULEB128 edges, integer byte order, strings/options, depth. |
| [high_level_test.odin](high_level_test.odin) | Spec struct/enum examples, options, nested two-tier round trip, Sui fragment, negative cases, rollback, depth. |
| [example/main.odin](example/main.odin) | Runnable high-level then low-level demo. |

## Tests

Run:

```sh
odin test encoding/bcs -collection:onaz=. \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref \
  -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```

The tests cover the diem/bcs README struct, enum, option, fixed/variable
sequence, string, and integer examples; ULEB128 boundaries (`0`, `127`, `128`,
`2^32-1`, non-canonical `0x80 0x00`, overflow, truncation, sequence cap);
u128/u256 byte order; option encodings; a nested struct round trip through
both tiers with byte-identical output; a hand-computed Sui ObjectRef-like
`TransactionData` fragment (32-byte sender, 32-byte object id, little-endian
`u64` version, 32-byte digest, little-endian `u64` gas budget); and negative
cases for truncated input, trailing bytes, invalid booleans/option tags,
invalid UTF-8, invalid union variants, unsupported floats, partial-allocation
rollback, and depth 500 vs 501.

Reference projects and vectors: [diem/bcs](https://github.com/diem/bcs)
specification and README examples (Apache-2.0); MystenLabs `@mysten/bcs` and
Rust `bcs` crate semantics (Apache-2.0); Sui `ObjectRef`/transaction layout
concept from MystenLabs/sui (Apache-2.0). The implementation is independent
Odin code, written with the house style of `onaz:encoding/rlp`.
