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
helper. It sizes a temporary encoder to `src`, so a small input costs little:

- It keeps no history window, because the whole input is at hand.
- The literal, sequence and block buffers fit one block of `src`.
- Up to 32 KiB the hash tables have about one slot per input byte (at least
  256). The output can then differ by a few bytes from a reusable `Encoder`.
  Above 32 KiB both write the same bytes.

For 1 KiB it requests about 15 KiB of memory at levels 1-2 and 23 KiB at
levels 3-4, output included. Nothing is kept between calls.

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
| `encode_sizing.odin` | Table and buffer sizes for a reusable encoder and for a one-shot input. |
| `encode_match.odin` | Fast single-hash and dfast dual-hash match finders, repeat-offset tracking and block emission (RLE/Raw/Compressed). |
| `encode_entropy.odin` | Backward bit writer, predefined-FSE sequence encoding, FSE-compressed Huffman weight encoding and Raw/RLE literal header helpers. |
| `encode_huf.odin` | Huffman length/code construction, direct and FSE weight trees, treeless repeat-tree reuse and 1/4-stream literal emission. |
| `encode_test.odin` | Encoder unit tests, live `zstd` CLI round trips, full-alphabet/repeat-tree tests, streaming/error tests and zero-allocation reuse checks. |
| `encode_sizing_test.odin` | One-shot round trips at every size up to 2,048 bytes and around each sizing step, `zstd` CLI samples, equality with a reusable `Encoder` above 32 KiB and the small-input memory limit. |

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
  shift rule. Level 1 and levels 3-4 use the tuned skip shift 6 (level 2 uses 7).
  Level 4 adds a one-position lazy check for short matches (length 4..8), which
  improves ratio slightly at a small speed cost; match-dense inputs can still
  produce identical output at levels 3 and 4.
- Blocks with all identical bytes become RLE blocks. Compressed blocks are
  used only when they beat the raw block size; otherwise the encoder emits a
  Raw block and restores the repeat-offset state so later blocks stay in sync.
  Literal sections use Raw, RLE or Huffman over the full `0..255` byte
  alphabet. Huffman tree descriptions use direct 4-bit weights up to symbol
  128 and FSE-compressed weights (accuracy log 6) above that, per RFC 8878
  section 4.2.1.2. A block may reuse the previous Huffman tree (literals block
  type 3) when that is no larger than sending a new tree, and the previous
  tree persists across blocks within a frame. Sequence encoding uses the
  predefined LL/OF/ML FSE tables.
- Once `encoder_init` returns, `compress_into` and streaming calls allocate
  nothing; all hash tables, history, literal/sequence scratch and emit buffers
  are owned by `Encoder` and reused across calls. The high-tier `compress`
  allocates a temporary encoder sized to its input and the output buffer, and
  destroys the encoder before it returns.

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
- Dictionary encoding is not implemented (the decoder accepts formatted and
  raw dictionaries). FSE-compressed Huffman weights and treeless repeat
  Huffman trees are emitted and covered by CLI interop tests.
- Encoder window_log is clamped to 17..23 (128 KiB..8 MiB) because emitted
  blocks are fixed at up to 128 KiB.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Unit tests | pass 2026-12-17 | not run | not run | `odin test compress/zstd` with vet flags and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (15 tests; decoder unit/fuzz/dict/stream/corpus + encoder input matrix, full 0..255 Huffman interop, repeat-tree reuse, checksum, streaming chunks, partial writes, config clamping, zero-init and zero-allocation reuse) |
| Interop: zstd CLI 1.5.7 | pass 2026-12-17 | not run | not run | Decoder: `/usr/bin/zstd` levels 1/3/9/19, checksum and `--no-check`, multi-frame, skippable, raw/RLE, repetitive, incompressible, >256 KiB, streaming chunks 1/7/64/4096, formatted and raw dictionaries, full-alphabet FSE-weight frames. Encoder: Odin levels 1..4, checksum on/off, empty/1-byte/RLE/text/JSON/code/binary/ASCII/full 0..255 alphabet/repeat-tree/multi-block/≥512 KiB/>1 MiB, streaming chunks 1/7/64/4096, both directions verified with `zstd -d` |
| Fuzz: decoder inputs | pass 2026-12-17 | n/a | n/a | 120,000 deterministic mutated/truncated/crafted frames during campaign plus 27-file regression corpus in `testdata/fuzz` (6.2 KiB total, every file <= 4 KiB) loaded by `test_fuzz_corpus_regression`; zero crashes, hangs or leaks |
| check-cross | pass 2026-12-17 | pass | pass | `odin check` with vet flags on `compress/zstd` and `tools/bench_zstd` for `windows_amd64` and `darwin_arm64` |
| Benchmark vs zstd CLI | measured 2026-12-17 | not run | not run | 4 MiB varied synthetic corpus, Intel i3-10100, Odin dev-2026-12-nightly, zstd 1.5.7; see Benchmarks |

## Benchmarks

Measured 2026-12-17 on Linux, Intel Core i3-10100 @ 3.60 GHz, Odin
`dev-2026-12-nightly` with `-o:speed`, and zstd CLI 1.5.7. Run
`odin run tools/bench_zstd -collection:onaz=. -o:speed` to reproduce the
comparison table: a deterministic 4 MiB mixed corpus (1 MiB each of synthetic
text, JSON records, source-code records and mixed binary) with checksum
enabled at levels 1, 3 and 4. Odin numbers are medians of 20 in-memory
low-tier calls after one warm-up (reused `Encoder`/`Decoder`); CPU time is
process/child CPU from `CLOCK_PROCESS_CPUTIME_ID`/`getrusage`; MB/s is
wall-clock throughput. Peak RSS is VmHWM of the Odin benchmark process
(corpus, output buffers and codec state) and GNU `time %M` for the zstd CLI
process (process startup and file I/O included). Numbers vary with host load.

| Level | Tool | Encode CPU ms | Encode MB/s | Decode CPU ms | Decode MB/s | Ratio | Peak RSS MB |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | onaz | 246.23 | 340.5 | 103.57 | 810.0 | 0.2485 | 11.7 |
| 1 | zstd CLI | 11.15 | 444.7 | 3.93 | 1132.9 | 0.2218 | 9.6 |
| 3 | onaz | 286.09 | 293.2 | 96.64 | 868.0 | 0.2424 | 14.6 |
| 3 | zstd CLI | 14.05 | 317.0 | 4.42 | 976.5 | 0.2206 | 10.4 |
| 4 | onaz | 288.79 | 290.4 | 101.87 | 823.4 | 0.2420 | 14.6 |
| 4 | zstd CLI | 15.45 | 287.0 | 4.58 | 921.0 | 0.2206 | 11.9 |

The full 0..255 Huffman coder with FSE-compressed weights and repeat-tree reuse
narrows the compressed-size gap to ~9-12% above zstd CLI on this mixed corpus
(the remaining gap is mainly the fixed predefined LL/OF/ML sequence tables and
the simple hash-chain-free match finder). Decode stays above ~800 MB/s. Level
1 encode is around 340 MB/s; levels 3-4 are ~290 MB/s on this host (run-to-run
variance a few percent), near the ~300 MB/s target. Peak RSS is ~2-4 MiB above
the zstd CLI process here; the Odin benchmark process holds the 4 MiB corpus
and output buffers in memory, while the encoder state itself is about 2-2.6 MiB.

`bench_zstd small` prints only the small-input rows: 256 B to 1 MiB of JSON
records at levels 1-4, one-shot with the heap and with an arena, and with a
reused `Encoder`.
