# onaz:nimage/ico

Pure-Odin, WASM-safe Windows ICO and CUR container codec in package `ico`.
It reads and writes multi-resolution icon directories with uncompressed
1/4/8/24/32-bit DIB entries (including AND transparency masks) and embedded
PNG entries through `core:image/png`.

## Usage

```odin
import ico "onaz:nimage/ico"

kind, total, err := ico.probe(data, entries_buffer[:]) // zero allocations
img, err := ico.decode_best(data, 32)                  // closest entry >= 32px
defer ico.image_destroy(&img)

encoded, err := ico.encode(.Cursor, []ico.Encode_Entry{{
	pixels = img.pixels,
	width = img.width,
	height = img.height,
	hotspot_x = img.hotspot_x,
	hotspot_y = img.hotspot_y,
	format = .Auto,
}})
defer delete(encoded)
```

## API overview

| Proc | Purpose |
| --- | --- |
| `probe(data, out_entries)` | Validate header/directory and fill entry descriptors with no heap allocations. |
| `list_entries(data, allocator)` | Return one flat allocated entry slice. |
| `select_best_index(entries, target_size)` | Pick the smallest resolution at least `target_size`, preferring higher bpp. |
| `decode_entry(entry, max_dim, allocator)` | Decode one BMP or PNG entry into top-down packed RGBA8. |
| `decode_best(data, target_size, max_dim, allocator)` | Probe, select and decode in one call. |
| `encode(kind, entries, allocator)` | Build an ICO or CUR file from RGBA8 entries. |
| `image_destroy(&img)` | Release decoded pixels and reset to the zero value. |

## Format behavior

- `ICONDIR` width/height byte `0` maps to `256`.
- DIB entries accept `BITMAPINFOHEADER` (40+ bytes) and `BITMAPCOREHEADER`
  (12 bytes), with bottom-up rows and 4-byte-aligned XOR and AND strides.
- A DIB `biHeight` of `2 * height` means an XOR bitmap followed by an AND
  mask; `height` means no mask. Dimensions are checked against `max_dim`
  before any pixel allocation.
- 1/4/8-bit entries expand their palette to RGBA8; 24-bit entries take
  opacity from the AND mask. 32-bit entries use per-pixel alpha when any
  alpha is non-zero, and otherwise fall back to the AND mask as Windows
  shells do.
- Embedded PNG entries are sniffed by signature and decoded with
  `core:image/png`, limited to `max_dim` from the IHDR chunk before full
  decoding.
- `encode` supports `Encode_Format.Auto` (BMP at 48px and below, PNG from
  64px up), `.Bmp` (32-bit BGRA + derived AND mask, height `2 * height`)
  and `.Png` (RGBA8 PNG payload).

## Safety

Every directory offset, payload range, palette size, row stride and
allocation size uses checked arithmetic and explicit bounds checks. Non-test
code does not import `core:os` or use `context.temp_allocator`, so the
package builds for Windows, macOS, Linux and `js_wasm32`.
