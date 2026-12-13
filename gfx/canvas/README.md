# onaz:gfx/canvas

Premultiplied-ARGB software canvas: clipped rects, rounded rects,
antialiased strokes and shapes, mask/bitmap blitting, simple icons,
and bounded damage accumulation for partial redraw. The rasterizer
is adapted from opaste (`clipboard-manager/src/render/`).

Import as `import "onaz:gfx/canvas"` with `-collection:onaz=packages`.
OS-agnostic: no `foreign`, no OS files; the pixel buffer and the
damage-rect storage are both caller-owned.

## Raster API

- `Canvas{pixels, width, height, stride, clip}`; `canvas_make` wraps a
  caller buffer with a full-canvas clip. Every draw intersects the clip
  and then the canvas bounds, so no write can leave the buffer.
- Colours: `Color` is a premultiplied `u32`; `rgba(r,g,b,a)` builds one.
- `clear`, `fill_rect`, `fill_rounded_rect`, `fill_rounded_rect_corners`,
  `set_clip`, `reset_clip`, `intersect`.
- `shape.odin`: `stroke_line`, `stroke_polyline`, `stroke_circle`,
  `fill_circle`, `fill_triangle`, `stroke_rounded_rect`,
  `stroke_rounded_rect_corners`.
- `corners.odin`: `Corner_Radii{tl, tr, br, bl}` and the `corners_all`,
  `corners_left`, `corners_right`, `corners_top`, `corners_bottom`
  constructors for per-corner rounded rects.
- `path.odin`: `fill_path`, `stroke_path` over `Path_Subpath` contours,
  plus the `Icon_Cache` mask cache.
- `blit.odin`: `blend_mask` (A8 glyph masks), `blend_bitmap`,
  `fit_size`, `scale_image`, `scale_bitmap`.
- `blit_scaled.odin`: `blit_scaled`, `blit_scaled_rounded`,
  `Sample_Mode{Bilinear, Nearest}` — zero-allocation scaled copies
  of a clamped `src_rect` into a destination rect, clipped by the
  canvas clip/bounds, composited with `over`. `blit_scaled_rounded`
  intersects the same `Corner_Radii` mask as
  `fill_rounded_rect_corners`, so a uniform source matches that fill
  pixel-for-pixel. Degenerate inputs are a safe no-op.
- `icon.odin`: `draw_icon` placeholder glyphs.

`fill_rounded_rect` and `stroke_rounded_rect` are the uniform-radius
cases of the per-corner procs (`corners_all`). Negative per-corner radii
become 0; oversized radii scale down proportionally per edge (the CSS
border-radius rule), so adjacent corners never overlap.

`Canvas{}` is not usable until `canvas_make` wraps a real buffer.

`Rect{x, y, w, h}` (defined in `canvas.odin`) is the one shared pixel
rectangle for the whole package: a half-open `[x,x+w) by [y,y+h)`
rect, with `w <= 0` or `h <= 0` describing an empty rect. The damage
API below reuses this same `Rect`.

## Damage API

Clipped dirty-rect accumulation for partial redraw: no allocation,
no global state — the caller owns the rect storage and the surface.

| proc | meaning |
| --- | --- |
| `rect_clip(r, width, height) -> (Rect, bool)` | intersect with surface, i64 edge math |
| `damage_init(d, storage, width, height) -> Damage_Error` | bind caller storage + surface size |
| `damage_add(d, r) -> Damage_Error` | clip, merge, accumulate |
| `damage_reset(d) -> Damage_Error` | clear for the next frame |
| `damage_rects(d) -> []Rect` | live disjoint rects to repaint |
| `damage_is_empty(d) / damage_full(d) -> bool` | state queries |

Errors: `Damage_Error{None, Bad_Input, Not_Initialized}`; fallible
procs are `@(require_results)`. The zero `Damage` is valid but
unusable until `damage_init` succeeds; re-init is `Bad_Input`.

## Clipping and coverage

- Rects are half-open `[x,x+w) by [y,y+h)`; `w<=0`/`h<=0` or fully
  outside is empty. All edge math is i64, so i32-extreme inputs
  (e.g. `x` near `MAX_I32`) cannot wrap `x+w`.
- Stored rects are always clipped inside the surface and pairwise
  pixel-disjoint: painting each once never double-paints.
- Overlapping rects merge to their bounding box; that box may
  repaint clean pixels inside it (conservative overdraw), but no
  dirty pixel is ever missed.
- Touching rects merge only when the union is itself a rectangle
  (shared full edge, same y/h or x/w) — zero added overdraw.
  Corner touches and partial edge touches stay separate.
- At capacity, damage falls back conservatively to one full-
  surface rect with `damage_full(d) == true`: repaint everything,
  never drop damage. Adding while full is a no-op.

Runnable usage: `example_paint_only_damage` in `example_test.odin`
paints each damage rect into a caller-owned pixel buffer once.
`test_damage_clips_canvas_draw_outside_untouched` drives the real
rasterizer through `set_clip` per damage rect and verifies pixels
outside every damage rect keep their sentinel value. Tests in
`damage_test.odin` check every sequence against an independent
per-pixel mask oracle.
