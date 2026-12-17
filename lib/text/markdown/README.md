# onaz:text/markdown

Pure-Odin CommonMark + GFM pull parser and HTML / ANSI renderers. The parser
emits a flat `[]Event` stream with zero-copy slices into the source document;
plain prose is scanned with portable `core:simd`. No C bindings, no OS imports,
and no `context.temp_allocator`, so the package is portable and WASM-safe.

## Features

- CommonMark blocks: ATX and Setext headings, paragraphs, blockquotes
  (including lazy continuation), thematic breaks, fenced (backtick/tilde) and
  indented code blocks, nested ordered/unordered lists (tight and loose).
- GFM extensions: pipe tables with alignment, task lists (`- [x]`),
  strikethrough (`~~text~~`) and bare autolinks (`www.`, `http(s)://`, email).
- Inline: emphasis/strong with a flat delimiter stack, code spans, inline and
  reference links (full, collapsed, shortcut), images, backslash escapes,
  HTML entities, angle autolinks and hard/soft breaks.
- Renderers: HTML with SIMD-assisted escaping and safe URL filtering; ANSI
  terminal output with colors, bold/italic, wrapping, bullets, tasks, dim code
  and box-drawn tables.
- Safety: raw HTML is stripped unless `allow_raw_html` is set. In safe mode
  `javascript:`, `vbscript:`, `data:` and `file:` URLs render as empty links.
- Limits: `Options.max_nesting` caps container nesting and returns
  `Error.Limit_Exceeded` instead of recursing deeply.

## API

```odin
import md "onaz:text/markdown"

events, err := md.parse_events(src)
defer md.events_destroy(events)

html, herr := md.to_html(src)
defer delete(html)

ansi, aerr := md.to_ansi(src, 80)
defer delete(ansi)
```

- `parse_events(src, opts := DEFAULT_OPTIONS, allocator := context.allocator)
  -> ([]Event, Error)`: returns a compact event slice. `Text`, `Code`, `Html`,
  `url` and `title` fields borrow `src` whenever no unescaping was needed;
  decoded strings are owned by the event block and released by
  `events_destroy`.
- `events_destroy(events, allocator := context.allocator)`: releases the event
  block and every owned string in one call.
- `to_html(src, opts, allocator) -> (string, Error)` and
  `to_html_into(dst: ^[dynamic]u8, ...) -> Error`: parse and render HTML.
- `to_ansi(src, width := 80, opts, allocator) -> (string, Error)` and
  `to_ansi_into(dst, src, width, opts, allocator) -> Error`: parse and render
  styled terminal text.

## Types

- `Options`: `gfm_tables`, `gfm_strikethrough`, `gfm_task_lists`,
  `gfm_autolinks`, `allow_raw_html`, `max_nesting`. `DEFAULT_OPTIONS` enables
  all GFM extensions, disables raw HTML and sets `max_nesting = 64`.
- `Event`: `kind`, `tag`, `text`, `url`, `title`, `level`, `ordered`,
  `start_num`, `checked`, `align`.
- `Tag_Kind`: `Document`, `Paragraph`, `Heading`, `Block_Quote`, `Code_Block`,
  `List`, `List_Item`, `Table`, `Table_Head`, `Table_Row`, `Table_Cell`,
  `Emphasis`, `Strong`, `Strikethrough`, `Link`, `Image`.
- `Event_Kind`: `Start`, `End`, `Text`, `Code`, `Html`, `Soft_Break`,
  `Hard_Break`, `Rule`, `Task_Marker`.
- `Align`: `None`, `Left`, `Center`, `Right`.
- `Error`: `None`, `Limit_Exceeded`, `Out_Of_Memory`.

## Files and implementation notes

- `types.odin`: public types, options, errors, `Parse_Ctx` and event-block
  ownership (`parse_events`, `events_destroy`).
- `block.odin`, `block_lists.odin`, `block_tables.odin`, `block_html.odin`,
  `block_defs.odin`: line-oriented block pass into draft events with inline
  placeholders; link reference definitions are collected before inline
  expansion.
- `inline.odin`, `inline_auto.odin`, `inline_links.odin`,
  `inline_entities.odin`: flat token array and delimiter stack over a reusable
  workspace on `Parse_Ctx`; plain blocks bypass tokenization.
- `simd.odin`: portable `core:simd` scanners for inline triggers, line breaks,
  autolink anchors and HTML escaping, with scalar fallbacks when hardware SIMD
  is unavailable.
- `render_html.odin`: safe HTML renderer; `to_html` streams inline output
  directly from the block pass without materializing inline events.
- `render_ansi.odin`, `render_ansi_table.odin`: ANSI terminal renderer and
  box-drawn table layout; table cells are buffered only for ANSI tables.
- `markdown_test.odin`: host-only tests (`#+build !freestanding`, `#+build !js`).

## Tests

`markdown_test.odin` covers CommonMark blocks and inline constructs, all GFM
extensions, XSS/unsafe URL rejection, HTML escaping, nesting limits, zero-copy
event slices, ANSI rendering and zero-leak ownership with an explicit
allocator. Run:

```sh
odin test lib/text/markdown -collection:onaz=lib \
  -vet -vet-style -vet-semicolon -vet-tabs -vet-using-param \
  -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do \
  -warnings-as-errors -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
```
