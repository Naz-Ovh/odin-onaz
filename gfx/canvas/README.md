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
- `path.odin`: `stroke_path` over `Path_Subpath` contours, plus the
  `Icon_Cache` mask cache. Filling lives in `raster.odin` (below);
  `fill_path` keeps its original signature there.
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

## Transforms (C1)

`transform.odin`: `Affine{a, b, c, d, e, f}` maps `(x, y)` to
`(a*x + c*y + e, b*x + d*y + f)`, with `transform_identity`,
`transform_translate`, `transform_scale`, `transform_rotate`
(positive = clockwise on screen, y-down), `transform_skew`,
`transform_multiply` (apply the right operand first),
`transform_apply`, `transform_determinant`,
`transform_scale_factor`, `transform_is_finite` and
`transform_invert -> (Affine, bool)`.

The canvas carries a transform stack (depth
`TRANSFORM_STACK_MAX = 32`): `canvas_current_transform`,
`canvas_set_transform`, `canvas_reset_transform`,
`canvas_concat_transform`, `canvas_translate`, `canvas_scale`,
`canvas_rotate`, `canvas_skew`, `canvas_push_transform` /
`canvas_pop_transform` (aliases `canvas_save` / `canvas_restore`;
push/pop return false without changing state on overflow/underflow).
Composition post-multiplies: ops act in the current user space, so
`canvas_translate` then `canvas_rotate` rotates about the
translated origin.

Path drawing honors the current transform: `fill_path`,
`fill_path_rule`, `fill_path_builder` and `stroke_path` map
user-space points by it (stroke width stays in device pixels), and
with any non-identity transform `fill_rect`, `fill_triangle`,
`fill_circle` and `fill_rounded_rect_corners` route through the
rasterizer as transformed outlines. With the identity transform
every one of those keeps its exact legacy implementation (aliases
and SDF), so existing pixel output is unchanged there.
`clear`, clips and the blit family are device-space and ignore
the transform. A hand-built `Canvas{}` reads as identity until a
transform is set.

## Path builder and scanline rasterizer (C2)

`path_builder.odin`: `Path_Builder` accumulates `Path_Segment`s
(`Move_To`, `Line_To`, `Quad_To`, `Cubic_To`, `Close`) in
user space. The zero builder is valid; `path_builder_init(b,
allocator)` binds storage up front, `path_builder_free` /
`path_builder_clear` release/reset. Verbs are
`path_move_to` / `path_line_to` / `path_quad_to` /
`path_cubic_to` / `path_close` (all `-> bool`,
`@(require_results)`: false on allocation failure or non-finite
input; a first line/curve with no current point acts as a move),
plus `path_rect(x, y, w, h)`, `path_arc_to(center, radius,
start_angle, end_angle, clockwise)` (stored as <=90-degree cubic
segments; sweep normalized to one turn, so 0 -> 2*pi is a full
circle) and `path_circle(center, radius)`. Arcs connect from the
current point with a line when needed.

`path_builder_flatten(b, tolerance, allocator) -> (Flattened_Path,
bool)` adaptive-subdivides curves (de Casteljau, deviation bounded
by tolerance, depth-capped) into one shared points array sliced by
`Path_Subpath`s; `flattened_path_free` releases it with the same
allocator. `path_builder_walk` is the rasterizer's input: it
emits flattened device-space edges (transform first, then subdivide
against a device-pixel tolerance) and implicitly closes open
contours.

`raster.odin` fills by sparse scanline cell accumulation (the
tiny-skia/font-rs approach): edges are clipped to each scanline,
split at pixel boundaries, and accumulated as signed dy / dy*mid-x
per cell, giving exact area coverage per pixel. `Fill_Rule{Nonzero,
Even_Odd}` selects the rule (even-odd folds the signed coverage
with period 2). Entry points: `fill_path_rule(c, subpaths, color,
rule)`, legacy `fill_path` (= `.Nonzero`, same signature), and
`fill_path_builder(c, b, color, rule, tolerance =
PATH_DEFAULT_TOLERANCE)` (alias `fill_builder`). All fill the
canvas clip; open contours close implicitly. Fills and strokes
allocate nothing: cells come from `canvas_set_raster_scratch`
(caller-owned, must outlive the fill) or a fixed 1024-cell stack
buffer, and scanlines wider than the buffer are windowed (re-walked
per window) instead of growing. `canvas_set_damage(c, d)` attaches
a `Damage` that path fills and strokes report their painted
bounds to.

Hooks left for later tasks: stroking is still the SDF union in
`stroke_path` (C3 replaces it), there are no gradients (C4) and
no blend/clip-to-path (C5); `raster_add_segment` /
`Raster_Sink` are the seams those will build on.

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
