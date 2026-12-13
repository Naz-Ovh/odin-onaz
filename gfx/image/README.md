# onaz:gfx/image

PNG/JPEG bytes in, premultiplied-ARGB canvas image out, plus
high-quality area-average thumbnails. Import as
`import gfx_image "onaz:gfx/image"` (the package is named
`gfx_image` because `core:image` already owns `image`).
OS-agnostic: pure `core:image/png` + `core:image/jpeg` decoding,
no `foreign`, no OS files, no new dependencies.

## Usage

```odin
import gfx_image "onaz:gfx/image"

// One-call thumbnail: 480x360 JPEG -> 96x64 (48x32 at scale 2).
thumb, derr := gfx_image.decode_thumbnail(jpeg_bytes, 96, 64, .Cover)
if derr == .None {
    defer gfx_image.image_free(&thumb)
}
```

For a rounded download-list tile, draw the 1:1 thumbnail through
the canvas's rounded scaled blit (its corner mask matches
`fill_rounded_rect_corners` exactly):

```odin
canvas.blit_scaled_rounded(&c, {x, y, thumb.width, thumb.height},
    canvas.corners_all(6),
    thumb.pixels, thumb.width, thumb.height, thumb.width,
    {0, 0, thumb.width, thumb.height}, .Nearest)
```

To keep the full-size image instead, call `decode` and scale
later with `thumbnail`.

## API

- `decode(data, allocator = context.allocator, options = {}) ->
  (Canvas_Image, Decode_Error)`: sniff (magic bytes), read the
  declared dimensions from the PNG IHDR or the first JPEG SOF
  segment, reject over-limit or malformed headers before any
  decoding, then decode with alpha added and convert to packed
  premultiplied ARGB (`alpha<<24 | red<<16 | green<<8 | blue`,
  premultiplied through `canvas.rgba` — the exact canvas layout,
  no parallel image type). Grayscale, palette and tRNS PNGs
  expand to RGBA inside the decoder; 16-bit samples narrow by
  high byte. CMYK/YCCK JPEGs are rejected as `Unsupported_Image`
  (their samples are not RGBA). Corrupt/truncated input returns
  `Decode_Failed`; nothing panics on untrusted bytes.
- `Decode_Options{max_width, max_height}`: per-axis ceilings;
  zero per axis = the 4096 default (`DEFAULT_MAX_WIDTH/HEIGHT`).
- `thumbnail(src, dst_w, dst_h, mode = .Fit, allocator)`: exact
  area-averaging (box) downscale in premultiplied space with
  integer-exact fractional weights — the same scheme as
  `canvas.scale_bitmap`, extended with crops. Checkerboards
  average flat; no aliasing/shimmer. `Fit` returns the largest
  aspect-preserving size inside the request (upscaling small
  sources to fill); `Cover` returns exactly `dst_w x dst_h`
  from a centred crop.
- `decode_thumbnail(...)`: `decode` + `thumbnail`, freeing the
  full-size intermediate.
- `Canvas_Image{pixels, width, height}`: packed, stride == width;
  zero value valid. `image_free(&img, allocator)` releases and
  zeroes it; every success path must be paired with it.
- `sniff_format(data) -> Format{Unknown, PNG, JPEG}`.
- `Decode_Error{None, Empty_Input, Unsupported_Format,
  Dimensions_Too_Large, Invalid_Dimensions, Decode_Failed,
  Unsupported_Image, Invalid_Destination, Out_Of_Memory}`.

All allocating procs are `@(require_results)` with an explicit
allocator; decoder allocations are released on every path
(covered by the tracking allocator in tests, alongside a
truncation/bit-flip fuzz sweep).

## Performance

Measured on this machine (release build, best of 20):
480x360 baseline JPEG (16 KB) -> 96x64 Cover takes ~2.0 ms
total (~1.6 ms decode, ~0.4 ms thumbnail). Decode is
`core:image` bound; the thumbnail pass is O(source pixels)
with one destination allocation and no scratch buffer.

## Files

- `image.odin`: sniffing, header dimension limits, decode,
  premultiplied conversion, `image_free`.
- `thumbnail.odin`: Fit/Cover geometry and the area-average
  scaler, `decode_thumbnail`.
- `image_test.odin`: in-test PNG/JPEG fixtures (baseline +
  progressive), dimension limits, checkerboard averaging,
  Cover crop proof, corrupt-input fuzz.