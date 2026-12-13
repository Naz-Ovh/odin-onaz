# onaz:download/detect/youtube

Pure-Odin port of `crates/fdm-youtube`: YouTube URL/video-ID parsing,
watch-page and player-response extraction, the InnerTube client chain,
the itag table and menu building, captions, Google Drive playback
answers, and the JS challenge (`s`/`n`) solver script builder.

100% OS-agnostic, zero `foreign` imports. HTTP goes through `onaz:net/http`.

Import it as `import "onaz:download/detect/youtube"` with `-collection:onaz=<repo>/packages`.

## JS solver seam

```odin
Js_Eval_Hook :: proc(ctx: rawptr, script: string, allocator: runtime.Allocator) -> (result: string, ok: bool)
Solver_Context :: struct { ctx: rawptr, eval: Js_Eval_Hook }
```

`solve_batch` scans the player with IDM's regex shapes, builds the
patched-player script (stub + `with (__fdmScope)` + exports +
`fdmBatch` epilogue, exactly as in `crates/fdm-youtube/src/solver/`),
appends one `fdmBatch(...)` call, and hands the single script to the
hook. For a ready-made hook on `onaz:js` (QuickJS-ng) with memory
and time limits on every eval, import the separate
`download/detect/youtube/jsdecipher` subpackage and install
`jsdecipher.make_context(solver)`; importing this package alone
never links QuickJS.

## Main entry

`resolve_video(page, options, allocator) -> (Yt_Video, Youtube_Error)`
mirrors the Rust `resolve`: page response first, then IDM's InnerTube
steps (embed page, player POSTs, HLS last) until a video+audio pair
exists, merging streams per itag. `options.origin` defaults to
`https://www.youtube.com` and can point at a mirror or loopback server;
`options.player_js` injects player source directly.

## Tests

Offline unit tests ported from the Rust crate's test files, plus a
mock-`Js_Eval_Hook` loopback HTTP test of `resolve_video`. No internet.