# High-level GUI and widgets on a fast low-level UI

Status: 2026-12-25. The owner locked the default style and started the build.
It runs on the branch `ui-next`, in its own worktree, with up to two workers.

This plan covers the split between the two layers and the API refinement of
`onaz:ui`. The model of the high-level layer (widget structs, build
procedures, state, handlers) is in [gui-plan.md](gui-plan.md).

## Owner decisions (2026-12-25)

| Topic | Decision |
| --- | --- |
| First apps | All four kinds: long lists, text-heavy, dashboards and forms, media. Also small tools such as driver control panels |
| Weakest computer | A normal PC, about 10 years old |
| Systems | Linux and Windows first, macOS later |
| Default look | **Locked.** Soft style with compact desktop sizes, mainly green. Compact and modern like macOS, but not glassy: [page](design/final-style.html), [exact values](design/final-style.md). Do not change it without asking the owner. The first three ideas are in [design/default-style.html](design/default-style.html) |
| Removing the look | Easy, like HTML defaults: for the whole app or for one primitive |
| Animation | Quick and subtle by default. Apps can pick from many ready curves or give their own cubic Bezier |
| Languages | Latin, Bangla, Hindi and Arabic scripts from the start. Bangla matters most: it is the owner's language. Chinese and Japanese later |
| API change | One clean break |
| Technical choices | Taken from the research below, no need to ask |
| Building | Up to two DeepSeek workers on the branch `ui-next`, idiomatic Odin, no hacks. The boss reviews |

## Text position inside controls

Found while designing the default style with the owner's system font.

- **Centre by capital height, not by line box.** Fonts leave different empty
  space above and below the letters. `baseline_for` in
  `lib/ui/paint_widgets.odin` centres the line box today, so many fonts sit too
  high. Text metrics must also return the capital height, and the baseline is
  `centre + cap_height / 2`, rounded to a whole pixel.
- **Keep room for tails (p, g, y).** Leave at least 4 pixels below them in tabs
  and buttons. When one pixel is left over in a tab, it goes to the bottom.
  An underline takes space too, so count it.
- **One-line controls never wrap.** They grow with the text or end with "...".
- **Test with several fonts.** Use Noto Sans, Google Sans Flex and Hind Siliguri.
  The space above and below a capital letter may differ by 1 pixel at most.

## Goal

| Layer | Package | Promise |
| --- | --- | --- |
| Low level | `onaz:ui` | Extremely fast, explicit, caller-owned memory, small stable API |
| High level | `onaz:gui` (name open) | Flutter-like declarative widgets, less code, agreed trade-offs |

Terms: `ui` has **primitives** (`button`, `row`, `slider`). `gui` has
**widgets**: declarative components built from primitives.

Rules between them:

1. `gui` imports `ui`. `ui` never imports `gui`.
2. `ui` never gets slower or larger to serve `gui`.
3. Each primitive is laid out, hit-tested and painted once, in `ui`. `gui`
   does not reimplement it.
4. `gui` uses only the public `ui` API. If it needs a private detail, the
   public API has a gap to fix.

## What is wrong in `ui` today

### Speed

Median of 60 unchanged frames, `-o:speed`, i3-10100, stub text engine. This
is a throwaway benchmark, not yet in the repository.

| Buttons | Siblings per parent | Build | `frame_end` |
| ---: | ---: | ---: | ---: |
| 100 | 100 | 0.04 ms | 0.01 ms |
| 1,000 | 1,000 | 7.2 ms | 0.2 ms |
| 2,000 | 2,000 | 39 ms | 0.5 ms |
| 1,000 | 20 | 0.13 ms | 0.2 ms |

- **Build time is quadratic in siblings.** For each primitive, `resolve`
  (`lib/ui/frame.odin`) compares its ID string with every sibling.
- **A node is 1,088 bytes.** The default 512 nodes take 544 KiB per window,
  because every node has room for the fields of every primitive kind.

### Stability

- **One bad frame closes the app.** When `frame_end` does not commit, for
  example after a duplicate ID, `app.draw_window` sets `r.fatal = true`.
- **Internals are public.** `ui` defines 792 procedures. Code outside it
  uses about 86. Any of the others could be depended on by accident.

### Consistency

| Problem | Example |
| --- | --- |
| Same idea, different results | `checkbox` returns the new value, `toggle` returns "changed", `radio` returns "selected now" |
| Same data, different shapes | `text_field` returns a struct, `text_area` returns a tuple |
| Two procedures for one primitive | `button` / `button_ex`, `table` / `table_rich` |
| Overlapping primitives | `toggle` / `toggle_switch` |
| Three fields for one icon | `icon`, `has_icon`, `icon_ref` |
| Two accessible names | `name`, `a11y_name` |
| Zero is not the default | A missing `gap` means 0; the theme gap needs `-1` |
| Uneven options | `slider`, `tabs`, `text_area` and others have no `style` |
| Unclear names | `row` takes `Container_Opts`, `container` takes `Container_Box_Opts` |

### Gaps

- No importable text bridge: apps copy `playground/text_bridge.odin`.
- `app.open_window` cannot enable tree rows, undo, shortcuts, measurement
  caches or accessibility, because it does not pass their storage.

## Proposed `ui` API

```odin
// Today
ui.row(c, "root", {gap = 8}) or_return
clicked := ui.button(c, "save", "Save", {kind = .Primary}) or_return
on := ui.checkbox(c, "notify", "Notify", a.notify) or_return
ui.end(c) or_return

// Proposed
ui.row(c, {gap = 8})
if ui.button(c, "Save", {kind = .Primary}) { save(a) }
ui.checkbox(c, "Notify", &a.notify)
ui.end(c)
```

On one test screen this style took 199 Odin tokens; today's API took 342.

1. **No string IDs.** The ID comes from the call location. In a loop, the row
   takes a number: `ui.row(c, {key = f.id})`. Tested: a loop without a `key`,
   or a helper called twice, gives duplicates. Proposed: `ui` numbers repeats
   itself, so this never fails a frame. `key` is needed only when items can
   move or be removed.
2. **Errors come from `frame_end` only.** Primitives already record the first
   error in the context and `frame_end` returns it, so the per-primitive
   `Error` repeats it.
3. **One result rule.**
   - Action: returns `clicked`
   - Value: takes a pointer, returns `changed`. `ui` never stores the pointer
   - Several facts: a `*_Result` struct
4. **Shared options.** Every `*_Opts` embeds one `Common_Opts` (`key`, `grow`,
   `align`, `hidden`, `disabled`, `style`, accessibility fields). With
   `using`, callers still write `{grow = 1, gap = 8}`. Checked: compiles.
5. **Zero means default.** `gap` and `pad` become `Maybe(i32)`: missing is
   the theme value, `0` is really zero. `{gap = 8}` still compiles.
   Checked.
6. **One procedure per primitive.** Merge the pairs listed above.
7. **One icon field:** `icon: Icon_Ref`.
8. **A small public API.** Everything else becomes `@(private)`. The public
   list is written down and checked by the gate, so it cannot grow by
   accident.
9. **App-shaped primitives become `gui` widgets:** `settings_card`,
   `settings_row`, `nav_row`.

A value can change in the middle of a build, after earlier primitives showed
the old one. `ui` must then draw one more frame.

## Speed work

1. Add `tools/bench_ui` first, so every change is measured.
2. Make `resolve` linear: check the next expected sibling first, because
   order rarely changes between frames, then fall back to a hash index in
   caller-owned storage. Duplicate IDs are still detected.
3. Shrink `Node`: keep hot common fields together, and move data for single
   primitive kinds into a tagged union or side pools.

Proposed targets, to confirm once `bench_ui` exists:

| Case | Target |
| --- | --- |
| 1,000 siblings, unchanged frame, build + `frame_end` | under 0.3 ms |
| Build cost | linear in primitive count |
| Memory per primitive | below 150 bytes |
| Heap allocations per frame in `ui` | 0 |
| Idle CPU | 0 |

## Rendering (proposed)

Goal: at least 60 fps on the CPU for every normal interaction, at the
monitor's rate where it can, and a clean path to a GPU renderer later.

### Measured on 2026-12-25

i3-10100, 8 threads, `-o:speed`, medians, throwaway benchmarks. They exclude
the compositor. The machine was not idle, so expect some noise.

| Today's `ui`, scrolling full window | 1080p | 4K |
| --- | ---: | ---: |
| List, 10,000 rows | 4-5 ms | 17 ms |
| 200 buttons | 17 ms | 63 ms |

| Prototype scene (rows, text, square corners) | 1080p | 4K |
| --- | ---: | ---: |
| Make all commands + hash all cells | 0.01 ms | 0.03 ms |
| Full repaint, today's `fill_rect` | 10-11 ms | 37 ms |
| Full repaint, faster fill | 5-6 ms | 19 ms |
| Scroll: move pixels + paint the new strip | 1-2 ms | 7-8 ms |
| Animate one 300x26 button | 0.01 ms | 0.01 ms |

The two tables draw different scenes, so compare them only roughly.

What this shows:

- Touching pixels is the cost. Describing the screen is nearly free.
- In the 200-button case, text takes under 1 ms of the 17 ms. The rest is
  mostly fills and borders.
- More threads did not help reliably at 4K, probably because memory speed is
  the limit. Leave threads out for now.
- Hovering a container damages its whole rectangle, although it looks the
  same. In the demo this repaints the full window (6.5 ms at 1080p).

### Design

```
ui calls -> nodes -> layout -> draw commands -> cell hashes -> CPU renderer
                                                            -> GPU renderer (later)
```

1. **Draw commands.** Primitives write shapes and glyph runs, not pixels.
2. **Cell hashes.** The screen is split into 96 px cells. A cell is repainted
   only when the hash of its commands changed. Primitives no longer report
   damage by hand.
3. **Scroll by moving pixels.** Only the newly visible strip is painted.
   Fixed content over the scrolled area, such as a popup, is repainted.
4. **Fast fills.** Opaque fills copy whole rows, and hidden backgrounds are
   skipped.
5. **Time-based animation.** The compositor paces frames, so motion follows
   the monitor rate. The clock must be finer than today's whole milliseconds,
   which gives uneven steps at 144 Hz.

### Frame budget

| Monitor | Time per frame | CPU renderer |
| --- | ---: | --- |
| 60 Hz | 16.6 ms | Target at 1080p and 4K |
| 120 Hz | 8.3 ms | Target at 1080p; 4K only for small changes |
| 144 Hz and up | 6.9 ms | 1080p likely; 4K full-window motion needs a GPU |

Large blur, video and full-window 4K animation wait for the GPU renderer.

### Research results (2026-12-25)

`ui` competes with low-level UI libraries (Dear ImGui, Clay, RAD Debugger UI,
egui, microui, Nuklear) and 2D renderers (Blend2D, Vello CPU). Flutter, Qt,
Slint and GPUI as toolkits compete with `gui`.

Five research rounds read their source code and measured on the i3-10100. The
machine was busy, so times are approximate. "Checked" means repeated or
confirmed in our code by the reviewer.

**Where we stand**

| Test | Ours | Best rival |
| --- | ---: | ---: |
| Build + layout, 1,000 buttons in rows of 20 | 0.28 ms | 0.29 ms (ImGui) |
| Build + layout, 10,000 buttons | 11.1 ms | 3.0 ms (ImGui) |
| Memory per element | 1,088 B | 560 B (RAD, replica); Clay about 700-750 B |
| Opaque fill, 4K, one thread | 9.5 ms | 4.9 ms (Blend2D) |
| 200 rounded boxes with borders, 4K, one thread | 15.7 ms | 9.8 ms (Blend2D) |
| Translucent fill, 4K, one thread | 11.2 ms | 7.8 ms (Vello CPU) |
| Draw 200 text lines, repeated frame | 12.5 ms | 6.7 ms (cosmic-text) |

The work is not fully equal. ImGui also outputs vertices, and cosmic-text keeps
one whole layout while we draw 200 separate lines.

**What to do, in order of value**

1. **One draw-command list for CPU and GPU**, about 16-72 bytes per command.
   Cells of the screen are hashed and only changed cells are repainted.
   Neither Blend2D nor Vello CPU does this.
2. **Automatic 64-bit IDs with instant lookup.** Removes the quadratic sibling
   search. Clay's 32-bit IDs collided at about 20,000 elements.
3. **Small nodes.** Split hot fields, layout fields and per-kind data. Estimate:
   110-150 bytes instead of 1,088. Not proven yet.
4. **Faster CPU painting.**
   - Cache corner, border and shadow masks. Borders alone took 5.3 of 8 ms at
     1080p.
   - Write large opaque fills past the CPU cache: about 2.4x faster (checked).
   - SIMD for translucent fills: about 2x in a test kernel.
   - Cache scaled images: scaling costs 30 ms per megapixel, a copy 1.3 ms.
5. **Smoother motion.**
   - Animate to the time the frame is shown, in nanoseconds
     (`wp_presentation`; the compositor clock on Windows).
   - Drawing in the same loop turn as the input gains almost nothing: when no
     frame is pending, `wait_events` returns the next one without waiting.
     Dropped.
   - Scroll length and speed set the duration, not a fixed 200 ms.
   - Keep fractions from high-resolution wheels.
   - Scroll by moving pixels, as designed above.
6. **Better text.**
   - Cache all visible lines. Today only 128 fit, so 200 lines miss every
     frame (checked).
   - Four horizontal sub-pixel positions. Today letters snap to whole pixels
     (checked).
   - Contrast correction from a small table. The test kernel was also faster.
   - Right-to-left text in plain labels, not only in paragraphs (checked).
   - Limit the glyph cache by bytes, not by count.
7. **GPU renderer, later.** Glyphs drawn on the CPU and shared, one device for
   all windows, partial redraw, Direct3D 11 on Windows. A GPU context alone cost
   29 MB (OpenGL ES) or 46 MB (Vulkan) here, so the CPU renderer stays the
   default for small apps.

**What not to do**

| Idea | Why not |
| --- | --- |
| Third window buffer | About 32 MB more at 4K; no gain on GNOME |
| Separate scroll thread | Needs two copies of the tree; far too complex |
| Compositor scrolls a tall buffer | About 32 MB per 4K screen of content; clipping and scaling bugs |
| L2-sized paint tiles | Direct uncached writes gave the same gain at 4K (checked) |
| Run-time compiled drawing code, as in Blend2D | Hand-written SIMD is enough for UI shapes |
| Distance-field text | Rounds small letters |
| Building every frame twice, as in egui | Our layout is already right in one frame |

**Where nobody is good yet**

None of the libraries we read combines: partial redraw on CPU and GPU, very
small nodes, full text editing with input methods and right-to-left text,
accessibility, and right layout in one frame. That combination is our target.

**Rule for all of it:** the No Slowdown rule in `AGENTS.md` applies. Every step
is measured against a fixed reference in time, allocations and peak memory.

| Target | Value |
| --- | --- |
| Build + layout | at or below Dear ImGui at 1,000 and 10,000 primitives |
| RAM per primitive | below 150 bytes |
| CPU fills, boxes and borders | at or below Blend2D on the same machine |
| Idle wakeups | 0 |
| Missed frames, 10 s list scroll, CPU at 60 Hz | 0 at 1080p and 4K |
| Missed frames, same test, GPU at 144 Hz | 0 at 4K |

We call it "best" only for the rows we win.

### Still to prove

- Rounded corners, clipping and transparency in the command list.
- Scrolling with the two swapped window buffers: the pixels must come from
  the last shown buffer, not the one being drawn.
- RAM used by the command list, measured in `bench_ui`.
- Real frame times on screen, including slow frames (p99), not only medians.
- Node size and speed after the split, and the cost of the new ID lookup.
- Look of sub-pixel text and contrast correction, judged by eye.

## Order of work

1. `tools/bench_ui`: speed, RAM, missed frames and pixel checksums. This is the
   fixed reference for the No Slowdown rule.
2. Fixes that need no redesign: instant sibling lookup, large fills, container
   hover damage, visible-line text cache, and a failed frame no longer closes
   the app.
3. Draw commands, cell hashes and scrolling by moving pixels.
4. Cached masks, SIMD fills and cached scaled images.
5. Presentation clock, new scroll curve and Windows frame pacing.
6. API refinement in one breaking round with automatic IDs, small nodes and
   private internals. The playground, `setup_ui` and docs change with it.
7. Text quality. The text bridge package and the missing runner storage moved
   to the first round.
8. Freeze the `ui` API, then start the `gui` prototype from
   [gui-plan.md](gui-plan.md).
9. GPU renderer behind the same draw commands.

## Open decisions

| # | Question | Recommendation |
| --- | --- | --- |
| 1 | Break the `ui` API now? | Decided: yes, once, before `gui` depends on it |
| 2 | How are primitives identified? | 64-bit ID from the call location, plus `key` in loops. No string IDs |
| 3 | Do `settings_*` and `nav_row` leave `ui`? | Yes, when `gui` exists |
| 4 | What does the runner do after a failed frame? | Keep the last good frame, report the error through a callback |
| 5 | Name of the high-level package | `onaz:gui` in the current plan; `ottur` or `ogy` suggested |
| 6 | Where does the runner live? | Stay in `ui/app`; `gui-plan.md` still says `gui/app` |
| 7 | Number repeated IDs automatically? | Decided: yes, so a missing `key` never breaks an app |
| 8 | Sub-pixel text needs up to four images per letter. Accept? | Decided: yes, if smaller nodes save more memory than it adds |
| 9 | GPU API on Linux | Open. OpenGL ES used less RAM and started faster here; Vulkan needs no run-time shader compile. Measure Intel and AMD first |
