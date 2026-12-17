# onaz:nimage/webp

Pure-Odin, WASM-safe WebP decoder and lossless encoder. No OS calls, no
`foreign` imports and no dependency outside Odin's `core:` packages.

- RIFF/WebP container demuxer for `VP8 `, `VP8L`, `VP8X` + `ALPH`, `ICCP`,
  `EXIF`, `XMP `, `ANIM`/`ANMF` detection. `probe` borrows the input slices
  and performs zero allocations.
- Full VP8L lossless decode: subtract-green, all 14 predictor modes, color
  transform, color indexing (1/2/4/8-bit packing), LZ77 backward references,
  color cache, meta prefix codes and 2-level flat Huffman LUTs.
- Fast VP8L lossless encode: subtract-green, predictor modes on 16x16 blocks,
  LZ77 hash-chain matches, canonical Huffman coding with simple/normal code
  descriptors.
- Full VP8 lossy keyframe decode: RFC 6386 boolean decoder, frame header and
  probability updates, macroblock modes, token decoding, WHT/IDCT, intra
  prediction (16x16, 8x8 chroma, 10 4x4 modes), normal/simple loop filter,
  fixed-point BT.601 YUV420 to RGBA conversion with `core:simd`, and raw or
  VP8L-compressed `ALPH` planes with unfiltering.
- Pre-decode dimension ceilings and checked `u64` pixel byte arithmetic
  reject decompression bombs before allocation.

## Usage

```odin
import "onaz:nimage/webp"

info, perr := webp.probe(data) // zero allocations
if perr != webp.Error.None {
    // handle
}

img, derr := webp.decode_rgba(data, webp.Decode_Options{max_width = 8192}, context.allocator)
if derr == webp.Error.None {
    defer webp.image_destroy(&img)
    // img.pixels is row-major RGBA8, img.stride == img.width * 4
}

out, eerr := webp.encode_lossless_rgba(
    rgba_pixels, u32(width), u32(height),
    webp.DEFAULT_ENCODE_OPTIONS, context.allocator,
)
if eerr == webp.Error.None {
    defer delete(out, context.allocator)
}

// Decode directly into caller storage with minimal scratch.
info, ierr := webp.decode_rgba_into(dst_rgba, data)
```

`Decode_Options` zero fields default to `16384 x 16384`. `Image` and all
other public types have valid zero values. `Error.Buffer_Too_Small` reports a
short `decode_rgba_into` or encoder input buffer; `Dimensions_Too_Large`
reports a declared size over the caller's ceiling or checked-size overflow.

## Design

| File | Responsibility |
| --- | --- |
| `types.odin` | Public types/errors, dimension checks, packed pixel helpers, bit reader and shared inverse transforms. |
| `riff.odin` | Zero-copy RIFF container parsing, `probe`, decode dispatch. |
| `huffman.odin` | VP8L Huffman table builder/decoder and canonical encoder tables/headers. |
| `vp8l_decode.odin` | VP8L image-stream parsing, meta Huffman groups, pixel/LZ/color-cache decode. |
| `vp8l_encode.odin` | VP8L transform selection, tokenization/LZ77 and RIFF output. |
| `vp8_decode.odin` | VP8 boolean decoder, keyframe header, modes, token decode, MB reconstruction loop. |
| `vp8_idct.odin` | VP8 probability/dequant tables, WHT/IDCT and intra prediction. |
| `vp8_yuv.odin` | YUV planes, loop filter, ALPH decode/unfilter and SIMD YUV to RGBA. |
| `webp_test.odin` | Offline fixtures, round-trips, ALPH filters, bomb limits, fuzz sweep and leak checks. |

Hot paths use flat Huffman LUTs (8-bit root plus secondary table), a 32-bit
chunked LSB-first bit-reader, SIMD subtract-green inverse and SIMD fixed-point
YUV conversion. All library code uses explicit allocators; no
`context.temp_allocator` is used in library files. Tables and transform
helpers are shared inside the package.

## Differences and choices

- Animation is detected by `probe` (`has_animation`) but animated playback is
  out of scope; `decode_rgba` returns `Unsupported_Feature`.
- Interframe VP8, VP8 scaling factors and non-zero VP8 color-space bits are
  unsupported; still WebP keyframes decode bit-exact in the YUV domain against
  libwebp for the tested fixtures.
- The lossless encoder does not emit cross-color or color-indexing transforms
  or a color cache; its output is standard RIFF/WebP lossless and was verified
  bit-exact through both this decoder and libwebp/Pillow.
- YUV-to-RGBA uses simple (nearest) chroma replication with libwebp's
  fixed-point BT.601 coefficients; reference libwebp RGB output differs only by
  small chroma-upsampling rounding.

## Verification

Run on 2026-12-18 (Linux, Odin `dev-2026-12-nightly:709b1cf`):

- `odin test lib/nimage/webp -collection:onaz=lib $VET -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
  passed 7 tests: VP8L round-trips (gradients, flat runs, checkerboards,
  alpha, palettes, noise, 1x1), embedded VP8L palette/gradient/alpha fixtures
  from libwebp, lossy VP8 and VP8X+ALPH fixtures (YUV bit-exact on the tested
  lossy fixtures, RGB mean error ~1), raw ALPH filters 0..3, zero-allocation
  `probe`, metadata slice borrowing, bomb ceiling rejection, animation
  rejection, encoder validation, and a truncation/mutation fuzz sweep with
  leak tracking.
- `odin check` with the full vet flag set passed for host, `windows_amd64`,
  `darwin_arm64` and `js_wasm32`.

## Benchmarks

Release build (`-o:speed`), 512x512 structured RGBA image, same input files
measured through the package and through system libwebp (`libwebp.so.7`,
C benchmark, `gcc -O2`):

| Operation | onaz | libwebp C |
| --- | ---: | ---: |
| VP8L lossless encode | 45.3 MP/s | 3.2 MP/s |
| VP8L lossless decode | 71.2 MP/s | 329.1 MP/s |
| VP8 lossy decode | 40.3 MP/s | 89.3 MP/s |

On this fixture the onaz lossless encoder produced 15,830 bytes versus
libwebp's 3,162 bytes (libwebp's higher-effort compression is much denser).
Scratch benchmark files were kept in `/tmp` and removed after measurement.
