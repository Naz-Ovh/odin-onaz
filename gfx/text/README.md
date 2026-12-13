# onaz:gfx/text

Portable grouping of backend-resolved text clusters into runs, plus
(on Linux) text shaping and rasterization over fontconfig + FreeType
+ HarfBuzz, loaded lazily with `core:dynlib` (no distro packages, no
link-time libraries). The Linux engine is adapted from opaste
(`clipboard-manager/src/text/`).

Import as `import "onaz:gfx/text"` with `-collection:onaz=packages`.
The run construction in `runs.odin` is portable and compiles on
every target; the shaping engine is Linux only — on other targets
`text_stub.odin` returns `Text_Error.Unsupported` and the zero
`Engine` stays valid.

## Engine API (Linux; stub elsewhere)

- `Engine` (zero value valid, unloaded): `load(engine, allocator)` for
  regular text, `load_bold(engine, allocator)` for a bold-preferring
  fontconfig match (`sans-serif:weight=bold`), `unload`.
- Missing library/symbol/font errors are `Text_Error` values inside
  `Error`; nothing links at build time.
- `set_pixel_size(engine, px)`, `metrics(engine) -> ascent, descent,
  line_height`, `measure(engine, str) -> width` (device pixels),
  `draw(engine, canvas, x, baseline, str, color, max_width) -> width`
  with ellipsis truncation at cluster boundaries. `draw` paints into
  an `onaz:gfx/canvas` `Canvas`.
- Glyph cache is bounded by `GLYPH_CACHE_MAX` (4096): at the cap the
  whole cache flushes (safe between glyph draws). Shaping scratch uses
  `context.temp_allocator`, so callers free the temp allocator per frame.

## Run construction API (`runs.odin`, portable)

This is the portable middle layer only. It does not shape, measure,
rasterize, pick fonts, detect scripts, resolve bidi levels, or
reorder visually (see "Logical vs visual order" below). Those stay
with the per-OS backends, seeded by the Linux engine in this package.

- `Cluster{start, end, script, bidi_level, font}`: one indivisible unit.
  start/end are UTF-8 byte offsets into the original text (end
  exclusive). script (`Script_Id`) and font (`Font_Id`) are opaque
  backend-assigned u32 identifiers; this package compares them for
  equality only and never interprets their values.
- `Run{start, end, first_cluster, cluster_count, script, bidi_level,
  font}`: a maximal group of consecutive clusters sharing one
  (script, bidi_level, font) triple. Slice the text with
  `text[run.start:run.end]`.
- `build_runs(clusters, text, out) -> (count, Text_Error)`: validates
  and groups in logical order. Caller-owned out, no allocation, no
  globals, no OS code.

Errors: `None`, `Bad_Span` (clusters do not tile the text),
`Invalid_Utf8`, `Buffer_Too_Small` — variants of the shared
`Text_Error` enum, alongside the engine values above. On
`Buffer_Too_Small`, count is the required number of runs and out is
untouched, so a nil out is the counting idiom:

~~~odin
needed, err := text.build_runs(clusters, line, nil)
// check err == Text_Error.Buffer_Too_Small, then allocate/declare needed runs
~~~

Validation runs before the size check, so malformed input is
reported even with a short out. On `Bad_Span`/`Invalid_Utf8` count is 0.

## Backend requirements

The backend resolves clusters before calling `build_runs`. It must
supply, for every cluster:

- A span [start, end) in UTF-8 byte offsets of the original text,
  non-empty, starting and ending on rune boundaries.
- Clusters in logical order, tiling the entire text exactly once:
  first start 0, each start equals the previous end, last end
  equals len(text). No gaps, overlaps or reordering.
- The script identifier it resolved the cluster to (for example its
  own mapping of a HarfBuzz script tag, a DirectWrite script, or a
  CoreText script). Common/inherited and neutral characters (spaces,
  punctuation) need a deliberate assignment: give them the run they
  belong to, since equal tags merge.
- The resolved bidi embedding level for the cluster (already
  resolved by the backend; this package does not compute levels).
- Its local font identifier for the font it chose for the cluster.

Clusters must be indivisible shaping units (grapheme/shaping
clusters as the backend's engine reports them): a run never splits
a cluster, so conjuncts, combining marks, ZWJ emoji sequences and
variation-selector sequences survive intact when the backend
reports them as one cluster.

`build_runs` rejects malformed UTF-8 inside any cluster with
`Invalid_Utf8`. A correctly encoded U+FFFD is valid input here: it
is an ordinary rune, and this package performs no replacement of
its own. Backends that decode lossily upstream should be aware
their replacement characters will pass through as real runes.

## Logical vs visual order

Input clusters and output runs are in logical order — the order the
text is stored in, not the order it is seen on screen. A
right-to-left run keeps its logical position and carries its
bidi_level; `build_runs` never reorders runs. Visual ordering
(applying the Unicode bidirectional algorithm's display order),
per-run shaping, glyph positioning, caret and hit-test mapping
are later milestones for the backends; the bidi_level and byte
offsets carried here are exactly what those steps need.

## Example

`example_fake_backend_runs` in `example_test.odin` wires a fake
backend (hand-resolved clusters for a Bangla + Latin + Hebrew
line) through the count-then-build idiom.
