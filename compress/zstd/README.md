# onaz:compress/zstd

Pure-Odin Zstandard (RFC 8878) decoder. No foreign imports, no OS-specific
files, and no dependency outside Odin's `core:` packages. The package
currently implements decoding; encoding and dictionary training are out of
scope for this part.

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
```

Low tier (caller owns the output buffer; reusable `Decoder`):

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

Streaming uses chunked input and output slices:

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

## Design

| File | Responsibility |
| --- | --- |
| `zstd.odin` | Public types, errors, frame header, skippable frames, checksum, one-shot and high-tier APIs. |
| `bitstream.odin` | Bounds-checked forward and backward bit readers. |
| `fse.odin` | FSE table description parser, table builder, predefined LL/OF/ML tables, RLE tables and FSE decoders. |
| `huffman.odin` | Huffman weights (direct and FSE-compressed), canonical table builder, 1- and 4-stream decoders. |
| `block.odin` | Raw/RLE/compressed blocks, literals, sequence decoding/execution, repeat offsets (1/4/8) and match copy. |
| `dict.odin` | Raw and formatted dictionary parsing, validation and per-frame setup. |
| `stream.odin` | Incremental input/output state machine and reusable stage/window buffers. |

Implementation notes:

- Tables live inline in `Decoder` as fixed flat arrays; no table allocation
  per frame or block. The literals buffer, streaming stage, input staging
  buffer and optional window ring are allocated lazily through the decoder
  allocator and reused across frames.
- Repeat offsets follow RFC 8878 section 3.1.1.5, including the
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
  Overlapping matches use a periodic doubling copy; non-overlapping matches
  use a single copy.

### Differences and choices

- RFC 8878 limits Huffman code length to 11 bits; the decoder enforces 11
  bits and the RFC limit of 6 bits for FSE-compressed Huffman weights.
  (The libzstd runtime has a higher internal table-log ceiling, but emitted
  RFC streams use the specified limits.)
- `frame_content_size` returns `known = false` for skippable frames because
  they have no decompressed content size.
- Empty input is reported as `Error.Truncated` by the one-shot low-tier
  entry point. Skippable-only input is valid and produces zero output.
- `decompress_into` returns `Error.Output_Too_Small` when the caller's
  destination is too short. `decompress_stream` instead buffers a decoded
  block in its stage buffer and reports partial writes, so small chunks do
  not fail the stream.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | `odin test compress/zstd` with vet flags and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (6 tests) |
| Interop: zstd CLI 1.5.7 | pass 2026-12-17 | not run | not run | `/usr/bin/zstd`: levels 1/3/9/19, checksum and `--no-check`, multi-frame, skippable, raw/RLE, repetitive, incompressible, >256 KiB, streaming chunks 1/7/64/4096, formatted and raw dictionaries |
| Fuzz: decoder inputs | pass 2026-12-17 | n/a | n/a | deterministic malformed mutations, random garbage, truncations; 240 iterations per test run, no crashes or leaks |
| check-cross | pass 2026-12-17 | pass | pass | `odin check` with vet flags; cross-checks build `windows_amd64` and `darwin_arm64` |
| Benchmark vs zstd CLI | measured 2026-12-17 | not run | not run | 4 MiB synthetic text, Intel i3-10100, Odin dev-2026-12-nightly; low-tier ~328 MB/s avg (~338 best), high-tier ~316 MB/s avg; `zstd -d -c` ~460 MB/s avg including process startup/file I/O. Still below native libzstd throughput; correctness work comes first. |

### Quick benchmark note

The comparison is a rough wall-clock check, not a library-to-library
measurement: `zstd -d -c` includes process startup and stdout discard, while
the Odin timings decode an in-memory buffer. Both used the same 4 MiB input
compressed at level 3. Numbers vary with CPU load.
