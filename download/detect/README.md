# onaz:download/detect

Pure-Odin media manifest parsers and video detection/menu building,
ported from the Rust `crates/fdm-media` (HLS/DASH parsers) and
`crates/fdm-detect` (generic detector helpers, DASH menu, X/Twitter
handler). No `foreign`, no OS APIs, no network I/O: callers fetch
manifest bodies and own the displayed choices.

Import it as `import "onaz:download/detect"` with `-collection:onaz=<repo>/packages`.

## API

- HLS (`hls.odin`): `parse_hls_playlist(base, text, allocator) -> (Playlist, Error)`
  — `Playlist` is a `Master_Playlist` (variants + `#EXT-X-MEDIA`
  renditions) or a `Media_Playlist` (segments, `#EXT-X-MAP` init,
  byte ranges with the IDM fallback correction, `#EXT-X-KEY` AES-128
  key/IV, sequences). Helpers: `hls_choices`, `audio_rendition_index`,
  `best_variant_index`, `media_duration`, `media_container_ext`,
  `media_is_protected`, `media_is_fmp4`, `iv_for`, `master_subtitles`.
  Bare segment names inherit the playlist query (CDN tokens), as in Rust.
- DASH (`dash.odin`, `dash_addressing.odin`, `dash_entries.odin`,
  `xml.odin`): `parse_mpd(manifest, text, allocator) -> (Mpd, Error)`
  with Period/AdaptationSet/Representation, BaseURL chains and
  SegmentTemplate (timelines, `$Number%05d$`...), SegmentList and
  SegmentBase addressing. Helpers: `dash_choices`, `entry_url` /
  `parse_entry_url` (`#selected_id=`), `looks_like_mpd`,
  `sidx_segments`, `parse_duration_iso`, `fill_template`,
  `mpd_representation`, `mpd_default_audio`, `mpd_best`,
  `mpd_track_ids`, `rep_container_ext`, `rep_menu_ext`, `rep_is_av1`.
- Detector/menu (`detect.odin`, `patterns.odin`): sniffing
  (`is_media_url`, `is_hls_url`, `is_dash_url`, `is_subtitle_url`,
  `is_manifest_url`, `media_kind_of_url`, `is_chunk_url`), panel
  gating (`Panel_Config`, `panel_shows`, `panel_big_enough`,
  `panel_excluded`, `host_matches`), segment patterns
  (`segment_patterns`, `dash_segment_patterns`, `pattern_matches`,
  `is_segment_url`), and builders `build_hls_menu` (single-codec
  variants hidden when renditions/multi-codec variants exist, as in
  Rust), `build_media_playlist_option`, `build_dash_menu`
  (protected/non-panel entries filtered), `make_direct_option` for
  direct files. Menus are sorted largest WxH first and deduplicated;
  sizes are estimated from duration x bandwidth.
- Facebook/Instagram/TikTok (`facebook_handler.odin`,
  `instagram_handler.odin`, `tiktok_handler.odin`,
  `site_dispatch.odin`, `site_streams.odin`): page-data JSON
  (`facebook_videos`, `instagram_videos`, `tiktok_videos`) with
  progressive files, inline DASH manifests (best stream per size +
  default audio pair), story/caption/author titles, host/sniff
  helpers (`is_facebook_host`, `is_instagram_cdn_host`,
  `is_tiktok_cdn_host`, `tiktok_video_id_from_url`,
  `facebook_ignores`/`instagram_ignores`/`tiktok_ignores`) and
  per-site menus (`facebook_menus`, `instagram_menus`,
  `tiktok_menus`). Unified entry points: `detect_page_menus`
  (all videos for a page, target filters for Instagram/TikTok/X)
  and `detect_page_scripts` (first menu) dispatch by page host
  like the Rust service (Instagram, TikTok, X, else Facebook);
  `detect_media_body` turns an HLS master/media playlist or a
  static DASH manifest body into a menu.
- X/Twitter (`x_handler.odin`): `x_videos(scripts)` parses click-time
  JSON payloads (`core:encoding/json`) into direct MP4 variants plus
  HLS master variants and subtitle tracks; `x_entries` gives one row
  per WxH (largest first, progressive MP4 preferred, HLS rates for
  size estimates); `x_build_menus` builds offers for one target id;
  `parse_x_size_from_url` reads `/vid/.../WxH/` segments;
  `format_x_title` strips `t.co` links and trailing hashtags;
  `is_x_host`, `is_x_url`, `is_x_cdn_host`, `X_REFERER`.

Every allocating type has a `*_destroy` proc taking the allocator it
was built with (`playlist_destroy`, `mpd_destroy`,
`video_menu_destroy`, `x_menus_destroy`, ...); `T{}` is always a
valid zero state. Errors are the `Error` union (`Detect_Error` or
`runtime.Allocator_Error`); segment counts are capped at
`MAX_SEGMENTS` and all arithmetic on untrusted values is checked or
saturating.

## Behaviour and limits

- Playlist/menu order helpers (`hls_choices`, `dash_choices`) keep
  document order; the `build_*_menu` builders sort largest frame
  first (the contract for this port).
- No fetching, redirects, async holds or per-tab state: the Rust
  `Detector`'s timers/body refetch stay with the app layer, which
  combines `candidate_offerable`, `is_segment_url` and the builders.
- URL resolution covers absolute, scheme-relative, absolute-path,
  query-only and relative references with dot-segment removal;
  non-http(s) absolute references (e.g. `skd://` keys) pass through.

## Tests

`odin test` on this package runs ported Rust unit vectors for HLS,
DASH (templates, timelines, SegmentBase/List, sidx), XML, URL
resolution, panel gating, segment patterns, dash/HLS menus and the
X handler (payloads, titles, MP4-vs-HLS promotion, PSCP broadcasts).
No network needed.
