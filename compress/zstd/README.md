# onaz:compress/zstd

Pure-Odin Zstandard (RFC 8878) decoder and encoder. No foreign imports, no
OS-specific files, and no dependency outside Odin's `core:` packages. The
package implements decoding (including raw and formatted dictionaries) and
encoding at levels 1-4 (`fast` and `dfast` strategies). Dictionary training is
out of scope.

## Usage

High tier (allocates the output with the supplied allocator):

```odin
import "onaz:compress/zstd"

data, err := zstd.decompress(compressed, context.allocator)
if err != zstd.Error.None {
    // handle error
}
defer delete(data, context.allocator)

// Frames that reference a raw or formatted dictionary:
plain, derr := zstd.decompress_with_dict(compressed, dict, context.allocator)
if derr == zstd.Error.None {
    defer delete(plain, context.allocator)
}

packed, cerr := zstd.compress(text, zstd.DEFAULT_LEVEL, checksum = false, allocator = context.allocator)
if cerr == zstd.Error.None {
    defer delete(packed, context.allocator)
}
```

Low tier (caller owns the output buffer; reusable `Decoder`/`Encoder`):

```odin
d: zstd.Decoder
zstd.decoder_init(&d, allocator = context.allocator)
defer zstd.decoder_destroy(&d)

// Optional: raw dictionary (>= 8 bytes) or formatted dictionary.
// decoder_set_dict copies the dictionary; empty slice clears it.
_ = zstd.decoder_set_dict(&d, dictionary)

dst := make([]u8, expected_size, context.allocator)
defer delete(dst, context.allocator)
written, err := zstd.decompress_into(&d, dst, compressed)
```

`decompress_into` decodes one or more concatenated Zstandard frames and
skips skippable frames (`0x184D2A50..0x184D2A5F`). `frame_content_size`
reads the Frame_Content_Size from the first frame header. A `Decoder{}`
zero value is usable; the allocator defaults to `context.allocator` on the
first allocation.

Streaming decode uses chunked input and output slices:

```odin
read, written, done, err := zstd.decompress_stream(&d, out_chunk, in_chunk)
```

`read` bytes were consumed from `in_chunk`, and `written` bytes were
produced in `out_chunk`. Advance by both counts and keep calling until
`done` is true, passing an empty `in_chunk` to drain pending output.
For concatenated frames, keep feeding input while compressed bytes remain;
`done` reports the end of the currently supplied input at a frame boundary.
Errors are terminal for the current stream; call `decoder_reset` for a new
stream. `decoder_reset` keeps the configuration, dictionary and reusable
buffers, and clears frame state.

### Encoding

`Encoder_Config` holds `level: int`, `checksum: bool` and `window_log: u8`.
`level == 0` selects `DEFAULT_LEVEL` (3); levels outside `MIN_LEVEL..MAX_LEVEL`
(1-4) clamp to that range. `window_log == 0` selects 20 (1 MiB), and values
outside 17-23 clamp to that range (128 KiB to 8 MiB). The minimum is 128 KiB
because encoded blocks are at most 128 KiB and a frame window must cover them.

```odin
e: zstd.Encoder
zstd.encoder_init(&e, zstd.Encoder_Config{level = 3, checksum = true}, context.allocator)
defer zstd.encoder_destroy(&e)

out := make([]u8, zstd.compress_bound(len(src)), context.allocator)
defer delete(out, context.allocator)
n, err := zstd.compress_into(&e, out, src) // reusable Encoder: no per-call heap allocation
```

`compress_bound(len)` returns a worst-case output size for one frame (0 on
overflow). `compress_into` writes one complete frame and returns the written
length; if the destination is too small it returns `Error.Output_Too_Small`.
A zero-value `Encoder` starts with defaults on first use, using
`context.allocator`; call `encoder_destroy` when done to release its tables.

Streaming encode uses caller slices:

```odin
n, err := zstd.compress_stream_begin(&e, out, u64(len(src)), true)
for pos := 0; pos < len(src); {
    read, written, werr := zstd.compress_stream_write(&e, out[total:], src[pos:pos + chunk])
    // advance pos by read and total by written; werr may be Output_Too_Small
}
m, err := zstd.compress_stream_end(&e, out[total:])
```

`compress_stream_begin` writes the frame header and accepts an optional
content size (`has_content_size`). `compress_stream_write` buffers input in
the encoder's reusable history and emits 128 KiB blocks. If `dst` fills while
a block is pending, it returns `Error.Output_Too_Small`, keeps the pending
block, and reports the input `read` so far; retry with a larger slice (or an
empty source to drain) and the same stream. `compress_stream_end` flushes pending
output, verifies the declared content size when one was supplied, emits the
last block and optional checksum, and marks the stream finished.
`encoder_reset` clears per-frame state while keeping tables; the next
`compress_into` or `compress_stream_begin` also clears the hash tables.
`compress(src, level, checksum, allocator)` is the allocating high-tier
helper built only on the public low-tier API.

## Design

| File | Responsibility |
| --- | --- |
| `zstd.odin` | Public types, errors, frame header, skippable frames, checksum, one-shot and high-tier APIs. |
| `bitstream.odin` | Bounds-checked forward and backward bit readers, including the backward fast path. |
| `fse.odin` | FSE table description parser, table builder, predefined LL/OF/ML tables, RLE tables and FSE decoders. |
| `huffman.odin` | Huffman weights (direct and FSE-compressed), canonical table builder, 1- and 4-stream decoders with interleaved fast loop. |
| `block.odin` | Raw/RLE/compressed blocks, literals, sequence decoding/execution, repeat offsets (1/4/8) and match copy. |
| `dict.odin` | Raw and formatted dictionary parsing, validation and per-frame setup. |
| `stream.odin` | Incremental input/output state machine and reusable stage/window buffers. |
| `encode.odin` | Encoder types/config, frame header, checksum, low/high APIs, streaming and bound calculation. |
| `encode_match.odin` | Fast single-hash and dfast dual-hash match finders, repeat-offset tracking and block emission (RLE/Raw/Compressed). |
| `encode_entropy.odin` | Backward bit writer, predefined-FSE sequence encoding, Huffman literal coding and Raw/RLE literal fallback. |
| `encode_test.odin` | Encoder unit tests, live `zstd` CLI round trips, streaming/error tests and zero-allocation reuse checks. |

Implementation notes:

- Decoder tables live inline in `Decoder` as fixed flat arrays; no table allocation
  per frame or block. The literals buffer, streaming stage, input staging
  buffer and optional window ring are allocated lazily through the decoder
  allocator and reused across frames.
- Decoder repeat offsets follow RFC 8878 section 3.1.1.5, including the
  `literal_length == 0` shift and the `rep1 - 1` case.
- Repeat Huffman trees and repeat FSE tables persist within a frame (starting
  from a formatted dictionary when present) and reset at every new frame.
- Content checksums use `core:hash/xxhash` XXH64 with seed 0 and compare its
  low 32 bits.
- Every untrusted length, table size, offset and output range is checked with
  explicit bounds and overflow guards. Library code never uses
  `context.temp_allocator`.
- Low-tier `decompress_into` writes directly into the caller's destination
  and allocates nothing once the reusable literals buffer is large enough.
  Hot paths use a bounds-checked backward bit reader fast path, inlined
  four-stream Huffman decoding and a direct-frame match copy path.
- The encoder emits valid RFC 8878 frames: magic `0xFD2FB528`, frame header
  descriptor, optional Frame_Content_Size (1/2/4/8 bytes selected by size),
  window descriptor when not single-segment, 128 KiB max blocks (Raw, RLE or
  Compressed) and optional XXH64 low-32 checksum.
- Levels 1-2 use the single 4-byte hash `fast` matcher; levels 3-4 use the dual
  4/8-byte hash `dfast` matcher. Both check the three repeat offsets first and
  track repeat offsets `1, 4, 8` accurately including the `literal_length == 0`
  shift rule. Level 4 differs from level 3 only in its miss skip step, so
  match-dense inputs can produce identical output at both levels.
- Blocks with all identical bytes become RLE blocks. Compressed blocks are
  used only when they beat the raw block size; otherwise the encoder emits a
  Raw block and restores the repeat-offset state so later blocks stay in sync.
  Literal sections use Raw, RLE or Huffman; Huffman tree descriptions use
  direct weights, which covers literal byte values `0..128`. Sections whose
  largest byte is above 128 fall back to Raw/RLE literals. Sequence encoding
  uses the predefined LL/OF/ML FSE tables.
- Once `encoder_init` returns, `compress_into` and streaming calls allocate
  nothing; all hash tables, history, literal/sequence scratch and emit buffers
  are owned by `Encoder` and reused across calls. The high-tier `compress`
  allocates only its output buffer and destroys its temporary encoder.

### Differences and choices

- RFC 8878 limits Huffman code length to 11 bits; the decoder enforces 11
  bits and the RFC limit of 6 bits for FSE-compressed Huffman weights.
  (The libzstd runtime has a higher internal table-log ceiling, but emitted
  RFC streams use the specified limits.)
- `frame_content_size` returns `known = false` for skippable frames because
  they have no decompressed content size.
- Empty input is reported as `Error.Truncated` by the one-shot low-tier
  decode entry point. Skippable-only input is valid and produces zero output.
  The encoder produces a valid empty frame for zero-length input.
- `decompress_into` returns `Error.Output_Too_Small` when the caller's
  destination is too short. `decompress_stream` instead buffers a decoded
  block in its stage buffer and reports partial writes, so small chunks do
  not fail the stream.
- Encoder Huffman tree descriptions are direct-weight only (max symbol 128).
  Dictionary encoding and FSE-compressed Huffman weights are not implemented;
  the decoder accepts them.
- Encoder window_log is clamped to 17..23 (128 KiB..8 MiB) because emitted
  blocks are fixed at up to 128 KiB.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | `odin test compress/zstd` with vet flags and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (12 tests; decoder unit/fuzz/dict/stream + encoder input matrix, checksum, streaming chunks, partial writes, config clamping, zero-init and zero-allocation reuse) |
| Interop: zstd CLI 1.5.7 | pass 2026-12-17 | not run | not run | Decoder: `/usr/bin/zstd` levels 1/3/9/19, checksum and `--no-check`, multi-frame, skippable, raw/RLE, repetitive, incompressible, >256 KiB, streaming chunks 1/7/64/4096, formatted and raw dictionaries. Encoder: Odin levels 1..4, checksum on/off, empty/1-byte/RLE/text/JSON/code/binary/ASCII/≥512 KiB/>1 MiB, streaming chunks 1/7/64/4096, both directions verified with `zstd -d`; also a 297-case varied/random/streaming probe and 4 MiB corpus round-trip |
| Fuzz: decoder inputs | pass 2026-12-17 | n/a | n/a | deterministic malformed mutations, random garbage, truncations; 240 iterations per test run, no crashes or leaks |
| check-cross | pass 2026-12-17 | pass | pass | `odin check` with vet flags; cross-checks build `windows_amd64` and `darwin_arm64` |
| Benchmark vs zstd CLI | measured 2026-12-17 | not run | not run | 4 MiB varied corpus, Intel i3-10100, Odin dev-2026-12-nightly, zstd 1.5.7; decoder ≥500 MB/s; see Benchmarks |

## Benchmarks

Measured 2026-12-17 on Linux, Intel Core i3-10100 @ 3.60 GHz, Odin
`dev-2026-12-nightly` with `-o:speed`, and zstd CLI 1.5.7. The corpus is a
deterministic 4 MiB mixed input (1 MiB each of synthetic text, JSON records,
source-code records and mixed runs/binary), compressed with checksum enabled at
levels 1, 3 and 4. Odin numbers are medians of 5x10 in-memory low-tier calls
(reused `Encoder`/`Decoder`); zstd CLI numbers are medians of 7 runs including
process startup and file read, with stdout sent to `/dev/null` (`-T1`).
Numbers vary with host load.

| Level | Odin ratio | zstd ratio | Odin encode | zstd encode | Odin decode | zstd decode |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 0.1545 | 0.1064 | 331 MB/s | 379 MB/s | 833 MB/s | 845 MB/s |
| 3 | 0.1422 | 0.1055 | 297 MB/s | 292 MB/s | 884 MB/s | 817 MB/s |
| 4 | 0.1422 | 0.1055 | 317 MB/s | 272 MB/s | 916 MB/s | 813 MB/s |

The decoder is faster than the previous in-memory synthetic 4 MiB text
benchmark (~330 MB/s): the same corpus now decodes at ~590-615 MB/s
(`zstd -d` ratio 0.144). On the varied corpus above, decode throughput is
above 800 MB/s at all three levels, exceeding the zstd CLI wall-clock number
even before accounting for CLI process overhead. The encoder emits ~10-45%
larger frames than zstd CLI at these levels (a known trade-off of the simple
fast/dfast match finders and direct-weight Huffman tree limit).
