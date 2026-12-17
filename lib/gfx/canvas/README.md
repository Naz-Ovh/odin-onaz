# onaz:gfx/canvas

Premultiplied-ARGB software canvas: clipped rects, rounded rects,
antialiased strokes (outlined, C3) and shapes, gradient fills
(C4), blend modes and mask clipping (C5), mask/bitmap blitting, simple icons,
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
- `path.odin`: legacy `stroke_path` over `Path_Subpath` contours
  (now the C3 stroker with round joins/caps, see below), plus the
  `Icon_Cache` mask cache. Filling lives in `raster.odin`/`paint.odin`
  (below); `fill_path` keeps its original signature there.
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

The `shape.odin`/`corners.odin` strokes and circle/triangle fills
visit only candidate bands (straight edge bands plus
radius+width+1 corner boxes for rounded strokes; per-row capsule,
circle and triangle-slice intervals for the shape fills) and
evaluate the exact SDF only there, deciding the compositing
state once per shape call. Output is pixel-identical to the
previous full-rectangle scans (`stroke_band_test.odin` keeps
copies of those scans as references); interior pixels are skipped.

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
user-space points by it (stroke width is in user units and
gradient coordinates are user space; see C3/C4 below), and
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

## Stroker (C3)

`stroke.odin`, `stroke_outline.odin` and `stroke_dash.odin` turn a
path into outline polygons in user space and fill them with the
scanline rasterizer. `Stroke_Style{width, join, cap, miter_limit,
dash, dash_offset}` with `Line_Join{Miter, Round, Bevel}` and
`Line_Cap{Butt, Square, Round}`; `stroke_style_make(width, join,
cap, miter_limit)` builds a solid style. Entry points:
`stroke_path_paint(c, subpaths, style, paint)` and
`stroke_path_builder_paint(c, b, style, paint, allocator)` (the
builder variant flattens with the given allocator and frees the
flattening before returning; the subpath variant allocates
nothing). Legacy `stroke_path(c, subpaths, width, color)` keeps
its signature and delegates with round joins/caps.

- Width is in user units under the canvas transform (outline
  points are generated in user space, then transformed).
- Miter limit (default 4, zero/non-finite means 4, clamped to
  at least 1) is the SVG ratio miter-length/stroke-width =
  `1/sin(theta/2)`; exceeding it falls back to bevel.
- Dashes are alternating on/off lengths along the path with
  `dash_offset` wrapping over the pattern total; an odd-length
  array repeats as its own inverse phase, and any non-positive
  or non-finite entry makes the stroke solid. A dash run that
  crosses a closed path's seam point is merged into one run.
- Hairlines: width 0 is a 1-device-pixel line (converted to
  user units via the transform scale factor); widths in
  (0, 1) stay fractional and get exact proportional coverage
  (a centred 0.5px line covers its row by half). Negative or
  non-finite widths draw nothing. Legacy `stroke_path` /
  `stroke_polyline` are the exception: width 0 draws nothing
  there, as before (hairline-at-0 is `stroke_path_paint` only).
- Zero-length subpaths draw a dot with round/square caps
  (nothing for butt). Solid closed paths stroke as two
  opposite-winding loops (ring with the centre unfilled).
- Repeated points are zero-length segments and are merged
  before the joins are computed, so a closed contour whose
  final point repeats the first (`M a ... L a Z`, common in
  SVG output) and a repeated interior point stroke exactly like
  the same path without the duplicate, seam joins included.
  A solid closed contour with fewer than three distinct
  vertices has no loop and strokes as the single line between
  its two distinct points (caps apply); a contour of identical
  points follows the dot rule above.
- The outline is streamed into the rasterizer (forward left
  side + end cap, reverse right side + start cap), never
  materialized, so stroking subpaths allocates nothing at any
  path size. Reversal (180-degree) joins fall back to bevel.

## Paints and gradients (C4)

`paint.odin`: `Paint{kind, color, ...}` with
`Paint_Kind{Solid, Linear, Radial}`, built by `paint_solid(color)`,
`paint_linear(x0, y0, x1, y1, stops, spread)`,
`paint_radial(cx, cy, radius, stops, spread)` and
`paint_radial_focal(cx, cy, radius, fx, fy, stops, spread)`
(t=0 circle collapses to the focal point; the focal point is
clamped inside the end circle). `Gradient_Stop{offset, color}`
lists are caller-owned, borrowed and expected in ascending
offset order (equal offsets are hard transitions); `stops` is
never copied. `Spread_Mode{Pad, Repeat, Reflect}` folds the
gradient parameter before stop lookup. Interpolation between
stops is premultiplied. `paint_eval(paint, user_point)` samples
a paint directly.

Fill and stroke accept paints: `fill_path_paint`,
`fill_path_rule_paint(c, subpaths, paint, rule)`,
`fill_path_builder_paint`, `fill_rect_paint` and
`stroke_path_paint` (above). Gradient coordinates are user
space: each painted device pixel is mapped through the inverse
of the transform in effect for that fill. Evaluating a paint
allocates nothing.

## Blend modes, global alpha, layers and clipping (C5)

`blend.odin`: `Blend_Mode{Source_Over, Source, Clear, Multiply,
Screen, Overlay, Darken, Lighten, Plus, Difference,
Destination_In, Destination_Out}` (Plus is additive), set
with `canvas_set_blend_mode` / `canvas_blend_mode`, plus
`canvas_set_global_alpha` / `canvas_global_alpha` (255 when
never set) and `canvas_reset_global_alpha`. Hot loops (blits,
`fill_rect`, rasterizer spans) check the default state once per
call and keep their inline legacy arithmetic there; non-default
state funnels through one composite path (coverage × clip-mask
× global alpha, then the blend mode), covering path fills and
strokes, rect/shape fills, rounded corners and blits, with
identical results in the default state. Separable modes follow the W3C compositing
formulas; Clear/Destination_In/Destination_Out act on the
destination by the effective coverage factor, so even a
transparent source clears where the shape covers.

Alpha layers are cheap here and implemented:
`canvas_save_layer(c, layer_pixels, alpha)` redirects drawing
into a caller-owned pixel buffer (zeroed over the canvas area,
at least `stride*height` pixels) and
`canvas_restore_layer(c)` composites it back with the layer
alpha and the blend mode/state saved at push (depth
`LAYER_STACK_MAX = 8`).

`clip.odin`: the canvas carries a clip stack (depth
`CLIP_STACK_MAX = 32`). Each mask level is a caller-owned
packed canvas-sized 8-bit coverage mask (`y*width+x`),
intersected with the level below by coverage product when
pushed; rect clip remains the fast path and applies
underneath any mask. `canvas_clip_path(c, subpaths, rule, mask)`
and `canvas_clip_path_builder` rasterize a path into the mask
and push it; `canvas_push_clip_mask` pushes a caller-filled
mask (the buffer is consumed as the active level,
intersection writes into it in place — keep pushed buffers
valid until popped); `canvas_push_clip_rect` intersects the
rect clip (unlike legacy `set_clip`, which replaces);
`canvas_pop_clip` restores; `canvas_set_clip_mask` installs a
base mask at setup; `canvas_clip_reset` clears mask, stack and
rect. Pushing/popping and painting allocate nothing: masks
come from the caller at setup/push time.

`Canvas{}` is not usable until `canvas_make` wraps a real buffer.

`Rect{x, y, w, h}` (defined in `canvas.odin`) is the one shared pixel
rectangle for the whole package: a half-open `[x,x+w) by [y,y+h)`
rect, with `w <= 0` or `h <= 0` describing an empty rect. The damage
API below reuses this same `Rect`.

## Tiles for parallel rendering (C6)

`tile.odin`: split one canvas into independent tile sub-canvases
so the same scene can be rasterized per tile on separate threads.
This package does not import `onaz:task` (canvas is lower in the
package graph); the split is pure data and the caller supplies
the threading.

- `canvas_split_tiles(c, tile_w, tile_h, storage) -> int` and
  `canvas_split_row_bands(c, band_height, storage) -> int` write
  `Tile{canvas, rect}` values into caller storage and return the
  tile count (0 = invalid input or too little storage; nothing
  is written). Tiles are disjoint and cover the canvas exactly,
  with right/bottom edge tiles shrunk to fit.
- Each tile canvas shares the parent's pixel buffer, width,
  height and stride, and snapshots the parent's clip
  intersected with its rect, current transform, blend mode and
  global alpha at split time. Configure the parent first, split,
  then run the identical draw proc on every tile.
- Scratch is never shared: `Tile_Storage.scratch` is partitioned
  into disjoint per-tile slices (at least one cell per tile), and
  clip masks (when the parent has one installed) are copied into
  disjoint per-tile storage — insufficient mask storage refuses
  the split rather than sharing a mask that clip pushes write
  in place. Tiles carry no damage sink (their rects are the
  damage) and splitting refuses while a layer is open.
- Drawing must not touch the parent while tiles are in use.

Runnable example: `tile_parallel_test/tile_parallel_test.odin`
renders a scene (clear, rects, gradient, path fill, circle,
rounded rect, stroke — all crossing band boundaries) through
`onaz:task.parallel_for` with 4 workers over row-band tiles and
asserts pixel-identical output to the serial unsplit render.
`tile_test.odin` checks exact disjoint coverage, disjoint
scratch/mask ranges, and the snapshot/refusal rules.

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
