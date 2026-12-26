# onaz:gfx/text

Portable grouping of backend-resolved text clusters into runs, a
pure-Odin Unicode Bidirectional Algorithm (UAX #9) resolver with
script itemization, portable paragraph layout with visual (L2) run
order, cluster-aware hit testing, plus text shaping and
rasterization on Linux over fontconfig + FreeType + HarfBuzz
(loaded lazily with `core:dynlib`, no distro packages, no
link-time libraries) and on Windows over DirectWrite (see
"Windows backend" below),
plus caller-registered file/memory fonts and per-run styles
(size, weight 100-900, italic, color, family) over a paragraph.
The Linux engine is adapted from opaste
(`clipboard-manager/src/text/`).

Import as `import "onaz:gfx/text"` with `-collection:onaz=packages`.
Run construction (`runs.odin`), bidi resolution (`bidi*.odin`,
`script*.odin`), paragraph layout (`paragraph.odin`, `break*.odin`)
and hit testing (`hit.odin`) are portable and compile on every
target; the shaping engine is Linux or Windows — on other
targets `text_stub.odin` returns `Text_Error.Unsupported` and
the zero `Engine` stays valid.

## Engine API (Linux and Windows; stub elsewhere)

- `Engine` (zero value valid, unloaded): `load(engine, allocator)` for
  regular text, `load_bold(engine, allocator)` for a bold-preferring
  fontconfig match (`sans-serif:weight=bold` on Linux, weight 700 on Windows),
  `unload`.
- Missing library/symbol/font errors are `Text_Error` values inside
  `Error`; nothing links at build time.
- `set_pixel_size(engine, px)`, `metrics(engine) -> ascent, descent,
  line_height`, `measure(engine, str) -> width` (device pixels),
  `draw(engine, canvas, x, baseline, str, color, max_width) -> width`
  with ellipsis truncation at cluster boundaries. `draw` paints into
  an `onaz:gfx/canvas` `Canvas`. The one-line `draw`/`measure` path
  still guesses HarfBuzz segment properties per font run; the
  paragraph path below sets script/direction explicitly.
- Shaped runs are cached per engine (PF2): `measure`/`draw`
  borrow engine-owned glyphs for an exact (text bytes, pixel size,
  bold engine, font-set size) request from a constant-time hash
  table and LRU over flat chunked storage capped at 512 KiB,
  including stored text, with no allocation on a hit and no
  per-line heap allocation after warm-up (`shape()` still returns
  an owning copy). Borrowed runs are pinned until released, so
  shaping the ellipsis during `draw` cannot evict the line.
  Plain paragraph shaping caches shaped clusters/advances in a
  4-entry LRU. Entries are freed on unload; registering fonts
  changes the font-set size and therefore misses.
- Glyph cache is bounded by `GLYPH_CACHE_MAX` (4096): at the cap the
  whole cache flushes (safe between glyph draws). One-line shaping
  reuses engine-owned scratch buffers; paragraph shaping scratch uses
  `context.temp_allocator`, so callers free the temp allocator per frame.
  The cache key includes pixel size and weight, so a variable font
  rasterizes per weight; the one-line path always pins faces to the
  engine size and the slot's home weight.
- `register_font_file(engine, family, path, weight, italic, face_index)`
  and `register_font_memory(engine, family, data, weight, italic,
  face_index) -> (Font_Id, Error)` (stub returns
  `Unsupported`): register a named family that takes priority over
  fontconfig fallback in styled shaping. Weight 0 auto-detects from
  the face style (name/flags); an empty family takes the face's own
  family name. File paths are copied by the engine. Memory bytes
  are caller-owned and NOT copied: `data` must outlive the
  registration (until `unload`) and must not be mutated meanwhile;
  the engine never frees it. Registration needs a loaded engine,
  opens the face eagerly, and the returned `Font_Id` is a valid
  engine slot until `unload`.
- Variable fonts: when a face exposes a `wght` axis (FreeType
  multi-master table) the requested weight sets the design
  coordinate (clamped to the axis) instead of picking a nearest
  face; static faces use nearest-weight selection among registered
  faces of the family. Italic picks the nearest italic/upright
  face; there is no synthetic oblique.

## Run construction API (`runs.odin`, portable)

`build_runs` only groups clusters; it does not shape, measure,
rasterize, pick fonts, detect scripts, resolve bidi levels, or
reorder visually (see "Logical vs visual order" below). Script
detection and bidi resolution live in `bidi.odin`/`script.odin`;
`layout_into` applies them.

- `Cluster{start, end, script, bidi_level, font}`: one indivisible unit.
  start/end are UTF-8 byte offsets into the original text (end
  exclusive). script (`Script_Id`) and font (`Font_Id`) are opaque
  backend-assigned u32 identifiers; this package compares them for
  equality only and never interprets their values. On Linux the
  backend stores `Text_Script` values in `script` (see below).
- `Run{start, end, first_cluster, cluster_count, script, bidi_level,
  font}`: a maximal group of consecutive clusters sharing one
  (script, bidi_level, font) triple. Slice the text with
  `text[run.start:run.end]`.
- `build_runs(clusters, text, out) -> (count, Text_Error)`: validates
  and groups in logical order using the clusters' own `bidi_level`.
  Caller-owned out, no allocation, no globals, no OS code.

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

## Bidi resolution and script itemization (portable, bidi*.odin, script.odin)

Pure-Odin UAX #9 over the text itself. `core:unicode` has no bidi
class or script property, so `bidi_table.odin`, `script_table.odin`
and `bracket_table.odin` are checked-in compact range tables
generated from Unicode 16.0.0 data by the portable Odin program in
`tools/gen_bidi/` (see `tools/README.md`; regenerate only to move
Unicode versions). Algorithm: paragraphs split at B-class runes
(P1), paragraph level auto (P2/P3) / LTR / RTL, explicit levels
X1-X8 (LRI/RLI/FSI/PDI, LRE/RLE/PDF/LRO/RLO), isolating run
sequences (BD13) with weak rules W1-W7, bracket pairs (N0/BD16,
canonical U+2329/U+232A equivalence included), neutrals N1-N2 and
implicit levels I1-I2. X9-removed characters (explicit format
codes, BN) take the preceding character's level (paragraph level
at the start), as in the reference implementation. Rule L1 is not
applied by the resolver; `layout_into` excludes trailing
whitespace from lines, and `bidi_visual_order` applies L2 to a
level array it is given.

- `Bidi_Class` (L zero/default, R, AL, EN, ... PDI), `bidi_class(r)`,
  `mirrored_rune(r) -> rune` (0 when none; substitute it for
  mirrored brackets in odd-level runs).
- `Paragraph_Direction{Auto, LTR, RTL}` (zero = Auto/P2/P3).
- `resolve_bidi_into(text, dir, out_levels, out_para_levels) -> (rune_count, Text_Error)`:
  per-rune levels into caller slices (`out_para_levels` may be nil).
  Short outs return the count with `Buffer_Too_Small`, untouched.
  Scratch is stack arrays up to `BIDI_STACK_RUNES` (256) runes and
  temp-allocator slices above that. `bidi_levels(text, dir, allocator)`
  is the allocating convenience (levels only).
- `bidi_visual_order(levels, out) -> (count, Text_Error)`: L2 visual
  order of logical indexes into a caller slice, same counting idiom.
- `Text_Script` (zero = Unknown; whitelisted scripts Latin, Arabic,
  Hebrew, Bengali, ... Common, Inherited), `script_of(r)`,
  `script_tag(s) -> u32` (packed ISO 15924 tag, 0 for Unknown).
  Scripts outside the whitelist are Unknown; the Linux backend then
  falls back to HarfBuzz guessing for that run. A cluster's level in
  layout is its first non-BN rune's level (first rune if all BN);
  its script for shaping is its first non-common rune's script,
  with Common/Inherited clusters inheriting a neighbour's script.

Conformance: `bidi_test.odin` embeds a subset of
BidiCharacterTest.txt (levels + visual order, X9 cases excluded;
file cited in the test) plus the UAX #9 mixed/isolate examples.

## Paragraph layout API (portable, paragraph.odin)

Hard newlines, soft wrapping to a max width, alignment and ellipsis
on the last allowed line, over the same backend clusters as runs.
The OS backend only shapes and reports advances (one
`shape_paragraph` implementation per compile-time backend file:
HarfBuzz on Linux, DirectWrite on Windows, `Unsupported` stub
elsewhere); breaking, bidi resolution, line assembly and L2 run
reordering are portable.

- `Paragraph_Opts{max_width, max_lines, align, line_height, ellipsis, direction}`
  (zero = unwrapped, font line height, unlimited lines, Auto
  paragraph direction). `max_width` 0 means unlimited;
  `max_lines` 0 means unlimited. `align` is logical: Start is the
  paragraph start edge (right in an RTL paragraph), End the other.
- `layout_paragraph(engine, text, opts, allocator) -> (Paragraph_Layout, Error)`:
  allocating entry point on an Engine. The result owns copies of
  the backend clusters/advances (`Paragraph_Layout.clusters/`
  `advances`, plus `line_height`/`ascent`) for hit testing.
  Release the result with `delete_paragraph_layout`.
- `layout_into(text, clusters, advances, metrics, opts, out_lines, out_runs) -> (line_count, run_count, Text_Error)`:
  the portable core. `advances[i]` is cluster i's device-pixel
  width; `metrics` carries ellipsis width and font
  ascent/descent/line height. Same counting idiom as `build_runs`:
  a short or nil out returns the required counts with
  `Buffer_Too_Small` and writes nothing; validation
  (`Bad_Span`, `Invalid_Utf8`, `Bad_Advance`, `Bad_Options`)
  runs before the size check. The outs are caller-owned (no output
  allocation); bidi scratch comes from the temp allocator. Cluster
  `bidi_level` fields are ignored here — levels are resolved from
  `text` and `opts.direction` — while `build_runs` uses them as given.
- `Line{start, end, width, baseline_y, x, first_run, run_count, ellipsized,
  height, ascent}`: byte range of visible content (soft-break spaces
  and the hard-break cluster excluded), device-pixel width, first
  baseline at `metrics.ascent` (styled: per-line max ascent, see
  styled spans below), alignment offset `x`. A trailing hard newline
  produces a final empty line. No ellipsis run is emitted: draw
  U+2026 at `x + width - ellipsis_w` when `ellipsized` is set.
- `Positioned_Run{run, x, width, line, level}`: a line-clipped
  segment of a logical `Run` (runs crossing a break appear once per
  line), in **visual order per line**, `x` assigned left to right
  after L2 reordering; `level` and `run.bidi_level` are the resolved
  level (runs split at level changes).

Line breaking is a checked-in UAX 14 subset (`break.odin`,
`break_table.odin`, under 1 KB of tables): Latin spaces, Bengali/
Indic conjuncts (never before a linker/spacing mark, never after a
linker before a consonant), CJK ideographs (break between them),
Hangul syllables (never inside a jamo sequence), regional-indicator
pairs, emoji clusters (never before Extend/ZWJ/modifiers). Clusters
always win: a break never falls inside a cluster, so a word wider
than `max_width` splits between clusters (emergency break) and a
single wider cluster is emitted alone, overflowing. Backends must
emit hard-break runes as their own cluster (CRLF pairs stay one
cluster). The Linux backend itemizes clusters by (effective
script, direction, font) and shapes each run with explicit
HarfBuzz script/direction (guess only for scriptless runs such as
emoji), reporting the resolved script/level on each cluster.

Errors: `Bad_Advance` (advance count mismatch or a negative
advance), `Bad_Options` (negative max width/lines/metrics), plus
the run-construction values above.

## Windows backend (`*_windows.odin`)

DirectWrite mirrors the Linux API exactly (same procs,
`Text_Error` values and 26.6-style fixed-point advances).
`load` only records state: the `IDWriteFactory` (shared),
system font collection and text analyzer are created lazily
on first text use, so a hidden window loads nothing.
Fallback resolves per rune through
`IDWriteFontFallback.MapCharacters` against the system
collection (with a `HasCharacter` family scan behind it),
caching each covering face as a slot; a color face wins
for emoji runs. Paragraph shaping itemizes by the portable
(script, level, font, style) exactly as on Linux and calls
`IDWriteTextAnalyzer.GetGlyphs`/`GetGlyphPlacements` per
run with the itemizer script (mapped to DirectWrite script
indexes in `convert_windows.odin`) and direction. Glyphs
rasterize through `IDWriteGlyphRunAnalysis` with the
OUTLINE rendering mode (grayscale coverage, ClearType off)
into the same bounded cache. COLR/CPAL layers go through
`IDWriteFactory2.TranslateColorGlyphRun` and composite as
premultiplied pixels; bitmap-strike fonts (sbix/CBDT) and
any translation failure fall back to monochrome.
`register_font_file` uses `CreateFontFileReference`;
`register_font_memory` uses the
`IDWriteInMemoryFontFileLoader` from `IDWriteFactory5`
(Windows 10+; `Face_Failed` where unavailable), with the
same caller-owned-bytes contract as Linux. Diffs from the
Linux backend: a styled weight picks the nearest matching
system/registered face instead of setting a variable-font
`wght` design coordinate, and weight/family auto-detection
for registered faces goes through `IDWriteFontFace3` (then
the system collection), falling back to 400/empty. COM
bindings live in `ffi_windows.odin` (core:sys/windows and
vendor:directx have no DirectWrite bindings); pure-logic
tests are in `text_windows_test.odin`. On a Windows
machine: `just playground text-field` and
`just playground text-area` with Bangla and Arabic text.

## Styled spans (portable types, Linux and Windows shaping)

`Text_Style{family, size_px, weight, italic, color}` (zero =
default: engine size, weight 400, fontconfig fallback, black when
drawn) and `Styled_Span{start, end, style}` byte ranges over the
paragraph text. Spans must be sorted, non-overlapping, in bounds
(`Bad_Span` otherwise); gaps take the default style. Weight must
be 0 (default) or 100-900, size non-negative, and family free of
fontconfig pattern separators (`:`, `,`, `"`, controls) —
violations are `Bad_Style`. Colors are `onaz:gfx/canvas` colors.

- `layout_paragraph_styled(engine, text, spans, opts, allocator)`:
  shapes each span at its size/weight (registered family first,
  then a fontconfig query for a named family or non-default
  weight/italic, then the usual fallback) and lays out with
  `layout_into_styled`. Every `Positioned_Run` carries its
  resolved `style`; runs also split at style changes.
- `layout_into_styled(text, clusters, advances, metrics,
  cluster_styles, cluster_metrics, opts, out_lines, out_runs)`:
  the portable styled core, same counting idiom as `layout_into`
  (styles length mismatch `Bad_Advance`, metrics `Bad_Options`,
  bad style values `Bad_Style`).
- Line heights: `Line.height`/`Line.ascent` are per line — the
  maximum over the line's runs (uniform metrics for plain
  `layout_into` and for empty lines). Baselines accumulate line
  by line, `Paragraph_Layout.height` is the sum of line heights,
  and hit testing uses each line's own height/ascent.
- `draw_paragraph_styled(engine, canvas, text, layout, x, y)`
  (Linux/Windows): paints a layout's positioned runs at their own size,
  weight, family and color (zero color = black). Ellipsized lines
  draw truncated, without the ellipsis glyph.

Script shaping goldens (Linux): `script_golden_linux_test.odin`
pins real HarfBuzz behavior — Bangla conjunct glyph counts and
wrap-safe boundaries, Arabic initial-vs-isolated forms and RTL
visual cluster order, the mixed English/Arabic/number visual run
order, and the emoji ZWJ sequence as one glyph/cluster. Each
test skips cleanly when the libraries or a covering font are
absent; golden data is glyph counts/ids/clusters and run order.

## Hit testing API (portable, hit.odin)

Cluster-aware caret/selection mapping over a `Paragraph_Layout`.
Core procs take the layout plus the clusters/advances that produced
it; with empty slices they use the copies stored by
`layout_paragraph` (the `_in_layout` conveniences). Offsets snap
to cluster boundaries and are never inside a cluster; a selection
range snaps outward to whole clusters. All write into caller
slices with the counting idiom and do not allocate.

- `caret_position(layout, clusters, advances, offset, affinity) -> (Caret_Position, Text_Error)`
  and `caret_position_in_layout`: `Caret_Position{x, y, height, line, offset}`
  (`offset` is the snapped boundary used). Interior offsets snap
  to the nearest boundary (ties downstream). `Caret_Affinity`
  `Downstream` (zero) sticks to the following cluster's leading
  edge, `Upstream` to the preceding cluster's trailing edge;
  they differ only at bidi run/line boundaries. Offsets in a
  hard/soft-break gap sit at the neighbouring line's end/start per
  affinity; an offset on an empty line stays on that line.
- `offset_for_point(layout, clusters, advances, x, y) -> (int, Text_Error)`
  and `offset_for_point_in_layout`: nearest cluster boundary on
  the point's line (ties keep the visual-left boundary). Past
  either visual end returns that end's logical boundary (left end
  of an RTL line is its logical end).
- `selection_rects(layout, clusters, advances, start, end, out) -> (count, Text_Error)`
  and `selection_rects_in_layout`: one `Selection_Rect{x, y, width,
  height, line}` per (line, run) segment covered (touching segments
  are not merged). Reversed ranges swap, offsets clamp, empty
  ranges yield no rects; negative offsets are `Bad_Range`.
- `logical_next_cluster_offset(clusters, offset)` /
  `logical_prev_cluster_offset(clusters, offset)`: logical caret
  movement by one cluster (clamped). `visual_next_offset` /
  `visual_prev_offset(layout, clusters, advances, offset, affinity)`:
  one visual cluster right/left, crossing lines at the ends.
- Errors: `Bad_Range` (no lines, negative selection offset),
  `Bad_Advance` (advances/clusters length mismatch), `Bad_Span`
  (layout runs outside the clusters), `Buffer_Too_Small`.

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
  belong to, since equal tags merge. (`layout_into` re-resolves
  levels from text but groups by this script and the font.)
- The resolved bidi embedding level for the cluster (used by
  `build_runs`; `layout_into` resolves its own from text).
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

Input clusters are in logical order — the order the text is stored
in. `build_runs` output runs stay logical, carrying the backend's
`bidi_level`. `layout_into`/`layout_paragraph` (`Positioned_Run`s)
are in **visual order per line** after UAX #9 resolution and L2
reordering: an RTL run's clusters appear right-to-left on screen
(the run's byte range stays logical; shaping an odd-level run in
RTL direction is what reverses its glyphs). Caret and hit-test
mapping (`hit.odin`) works in visual coordinates and converts to
logical byte offsets at cluster boundaries.

## Example

`example_fake_backend_runs` in `example_test.odin` wires a fake
backend (hand-resolved clusters for a Bangla + Latin + Hebrew
line) through the count-then-build idiom.

## macOS backend (`*_darwin.odin`)

CoreText mirrors the Linux/Windows API exactly (same procs,
`Text_Error` values and 26.6-style fixed-point advances).
`load` only records state; system faces are created lazily
on first text use, so a hidden window loads nothing.
Fallback resolves per rune through the CoreText cascade
(`CTFontCreateForString` over the default face, styled to
weight/italic), caching each covering face as a slot; a
colour-table face (COLR/CPAL/sbix/CBDT probe) wins for emoji
runs. Paragraph shaping itemizes by the portable (script,
level, font, style) exactly as on Linux/Windows and calls
`CTLineCreateWithAttributedString` per run, reading glyphs,
positions, advances and string indexes back through
`CTRunGetGlyphs/GetPositions/GetAdvances/GetStringIndices`;
UTF-16 indexes map to UTF-8 bytes in `darwin_convert.odin`
(headless tests there). Glyphs rasterize with
`CTFontDrawGlyphs` into a `CGBitmapContext` (white on
transparent for mono coverage read from alpha; native
colour for colour faces) into the same bounded cache.
`register_font_file` uses `CTFontManagerRegisterFontsForURL`
(process scope); `register_font_memory` uses
`CGFontCreateWithDataProvider` +
`CTFontManagerRegisterGraphicsFont` +
`CTFontCreateWithGraphicsFont`, with the same
caller-owned-bytes contract as the other backends.
Diffs from the other backends: weighted faces are matched
by CoreText symbolic-trait / traits-dict copies (no
variable-font `wght` pinning), and multi-face collections
match by family (CoreText exposes no face-index API).
FFI glue the shipped bindings lack lives in
`ffi_darwin.odin` (Apple headers cited inline). On a Mac:
`just playground text-field` and `just playground text-area`
with Bangla and Arabic text, plus colour-emoji checks.
