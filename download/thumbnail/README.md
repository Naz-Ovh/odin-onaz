# onaz:download/thumbnail

Site-thumbnail data path for video downloads: derive a stable
thumbnail URL from a page URL, fetch it once (size-capped) with
`onaz:net/http`, decode and shrink it to the 96x64 Cover tile with
`onaz:gfx/image`, and cache the decoded pixels crash-safe on disk
so the UI never decodes JPEG/PNG at paint time. Import as
`import thumbnail "onaz:download/thumbnail"`. OS-agnostic: pure
`core:os` file IO, no `foreign`, no new dependencies.

## Usage

```odin
import thumbnail "onaz:download/thumbnail"

// Derive (YouTube today; "" when none can be derived natively):
url, err := thumbnail.derive_thumbnail_url(page_url, allocator)

// Background thread (blocking; never call on the UI thread):
if ferr := thumbnail.fetch_and_store(cache_dir, download_id, url, allocator); ferr == .None {
    // cached
}

// On demand, window open only:
img, found, lerr := thumbnail.load_thumbnail(cache_dir, download_id, allocator)
if found {
    defer gfx_image.image_free(&img, allocator)
}

// When the download is removed:
_ = thumbnail.delete_thumbnail(cache_dir, download_id, allocator)
```

## API

- `derive_thumbnail_url(page_url, allocator) -> (string, Error)`:
  YouTube only today — `watch?v=`, `/shorts/`, `/embed/`,
  `/live/` and `youtu.be/<id>` on youtube.com/youtube-nocookie.com
  hosts map to `https://i.ytimg.com/vi/<id>/hqdefault.jpg`. Other
  sites return `""` (no error): the extension's native messages
  (`Download_Info`, page-scripts payloads) carry no poster URL for
  TikTok/Facebook/Instagram/X or generic sites, and no stable
  derivation is known natively, so those downloads simply have no
  thumbnail until a poster is supplied by a future extension field.
- `fetch_and_store(cache_dir, download_id, url, allocator) -> Error`:
  no-op when a cache file already exists (fetch once); otherwise
  fetches with redirects followed and the decoded body capped at
  `MAX_FETCH_BYTES` (1 MiB), decodes to `THUMB_WIDTH x THUMB_HEIGHT`
  (96x64) Cover via `gfx_image.decode_thumbnail`, and stores
  crash-safe (temp file in the cache dir, write, sync, rename).
  Corrupt/oversized/non-2xx input stores nothing.
- `store_thumbnail_bytes(cache_dir, download_id, data, allocator)`:
  the decode+store half without fetching (tests, other sources).
- `load_thumbnail(cache_dir, download_id, allocator) ->
  (Canvas_Image, bool, Error)`: missing file is `({}, false, None)`;
  a corrupt cache file is `Corrupt_Cache` (caller falls back to a
  type tile). `thumbnail_cached(...)` stats without reading.
- `delete_thumbnail(cache_dir, download_id, allocator) -> Error`:
  removes the cache file (missing is ok).
- `encode_image` / `decode_cached`: the cache format — 16-byte
  header (magic `FDMTMB01`, width/height u32 LE) followed by
  little-endian premultiplied ARGB u32 pixels (the exact
  `onaz:gfx/canvas` layout). Fixed size for the tile:
  16 + 96*64*4 = 24,592 bytes. Raw was chosen over PNG: no
  unpremultiply/encode step on write, no decode at paint time, and
  the fixed size bounds cache growth exactly (24.6 KB/download).
  Decoding validates magic, dimensions, exact length and the
  premultiplied invariant; corrupt input never panics.
- `cache_path(cache_dir, download_id, allocator)`:
  `<cache_dir>/<id>.fdmthumb` (decimal id).
- `Error`: `None, Bad_Url, Http, Http_Status, Too_Large,
  Decode_Failed, Unsupported_Format, Dimensions_Too_Large,
  Invalid_Dimensions, Corrupt_Cache, Not_Found, Io,
  Out_Of_Memory` — http/image/os failures are mapped onto it.

All allocating procs are `@(require_results)` with an explicit
allocator. The caller owns returned strings/images/bytes.

## FDM wiring

`src/service/thumbnail.odin` owns the background queue (at most
two fetches in flight, reaped from the existing drain/tick paths),
records each download's `thumbnail_url` in downloads.json (derived
in `downloads_add` from the page URL when not supplied), deletes
the cache file in `downloads_delete`, and exposes
`download_thumbnail_pixels(list, id, allocator)` to the UI model.
Nothing pixel-sized is resident in the tray process.

## Tests

Loopback only: a one-shot 127.0.0.1 HTTP server serves an in-test
JPEG fixture (480p-class gradient via `core:image/jpeg` encode).
Covers derivation table, fetch+cap+decode+store+reload+delete,
oversized body, 404 status, corrupt image and corrupt cache file.
No live internet.
