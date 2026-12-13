# onaz:bittorrent/bencode

Strict bencode (BEP 3) plus .torrent metainfo and magnet links, in pure
Odin over `core:` only. Decoded values own their bytes; dict/list
values keep the raw encoded span so info hashes are always computed
over the exact bytes from the file, never a re-encoding.

## Files

| file | contents |
| --- | --- |
| `bencode.odin` | Decoder (strict ints/lengths, duplicate keys rejected, depth cap 64) and canonical encoder (dict keys sorted). `decode`, `decode_prefix`, `encode`, `encode_into`, `find_raw_dict_value`. |
| `metainfo.odin` | `parse_torrent`, `parse_info_bytes` (v1 SHA-1 check), `parse_info_bytes_v2` (SHA-256 check) -> `Metainfo` (`info_hash`, `info_hash_v2`/`has_v2`, `meta_version`, `hybrid`, `piece_hashes`, `files`, tracker tiers, web seeds). `metainfo_destroy`. |
| `v2.odin` | BEP 52: file-tree flattening, per-file merkle roots over 16 KiB SHA-256 blocks, piece-layers validation, hybrid file alignment consistency, `info_hash_v2_truncated` (20-byte wire form), `metainfo_v2_piece_count`, `metainfo_is_hybrid`. |
| `create.odin`, `create_build.odin` | `create_torrent` one-shot and the streaming builder (`create_torrent_builder_init` / `create_torrent_feed` / `create_torrent_finish` / `create_torrent_builder_destroy`): caller feeds file bytes in order, no callbacks. v1, v2, or hybrid output (BEP 47 padding files between files in hybrid), tiers, web seeds, private flag, comment, creation date. Output is canonical bencode. |
| `magnet.odin` | `parse_magnet` / `magnet_to_uri` / `magnet_destroy`: `urn:btih` hex/base32 and `urn:btmh:1220` SHA-256 multihash; hybrid magnets carry both xt values. |
| `urls.odin`, `sanitize.odin`, `helpers.odin` | Tracker-tier/web-seed cleaning, cross-platform path sanitizing, shared codecs. |

## V2 / hybrid rules enforced on parse

- `meta version` must be 2 when present; piece length must be a power
  of two and at least 16 KiB.
- The file tree is required. Non-empty files need a 32-byte
  `pieces root`; piece layers (required at the torrent root) must
  reduce to those roots, and unknown layer entries are rejected.
  V2-only torrents have an empty v1 `piece_hashes`; use
  `metainfo_v2_piece_count`.
- Hybrid torrents must have matching v1 `pieces` + `files`/`length`:
  same non-padding files in the same order, and every non-empty file
  piece-aligned in the v1 stream (BEP 47 pads). `files` then includes
  the padding entries, and each real file carries its `pieces_root`.
- Info bytes fetched by magnet (`parse_info_bytes*`) cannot validate
  piece layers (they are outside the info dict) and skip that check.

Differences from the previous v1-only parser: v2-only torrents are
accepted instead of rejected with `V2_Only` (the error kind remains for
compatibility), and hybrid magnets now round-trip both hashes.