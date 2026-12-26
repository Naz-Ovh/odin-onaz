# bench_ui

Release benchmark for `onaz:ui` and `onaz:gfx/canvas`: build cost,
real-font scenes, canvas fill primitives, input dispatch and memory. Each
case prints one tab-separated row with a header:

```text
name  median_us  min_us  p99_us  painted_px  checksum  allocs  bytes
```

Build and run from the repository root:

```sh
odin build tools/bench_ui -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:/tmp/bench_ui
/tmp/bench_ui -out:/tmp/ui_base.tsv
/tmp/bench_ui -out:/tmp/ui_next.tsv
/tmp/bench_ui -out:/tmp/ui_next.tsv -against:/tmp/ui_base.tsv
/tmp/bench_ui -versus:/tmp/ui_old_binary -rounds:5 -filter:build/rows20
```

Flags:

- `-filter:<text>` runs only cases whose name contains `<text>`. A filter
  that matches no case prints an error naming it and exits 1.
- `-frames:<n>` overrides the fixed per-case sample count (default 30, except
  5 for `build/flat/10000` and 10 for `fill/image_scaled`).
- `-out:<file>` also writes the TSV in normal or `-against` runs. It is never
  passed to children or overwritten in `-versus` mode.
- `-against:<file>` reads an earlier TSV, prints each current case with
  `min_ratio` and `median_ratio` (current / baseline, above 1 is slower),
  checksum status, memory status and old/new `allocs` and `bytes`. A changed
  checksum (`CHANGED`), a missing case or memory growth (`MORE`) exits 1;
  slower times alone never change the exit code.
- `-versus:<other binary>` and `-rounds:<n>` (default 5) run this binary and
  the other binary as child processes with the same `-filter` and `-frames`,
  alternating their order every round. Both sides always run the same number
  of rounds; per case it keeps the smallest `min_us` of each side and prints
  name, other min, own min, ratio, checksum/memory status and both sides'
  `allocs` and `bytes`. A failing child reports its exit/stderr and exits 1.
  Children never receive `-versus`, `-against`, `-rounds` or `-out`.

## Cases

- `build`: `frame_begin` through the widget build (`build/flat/N`,
  `build/rows20/N`), and `frame_end` (`.../frame_end`), for an unchanged frame
  after the first paint. Stub text, 800x600, so numbers are machine-local and
  fast. Flat siblings are 100, 1000, 2000 and 10000; row layouts are 1000 and
  10000 buttons in rows of 20.
- `build_at`: the same trees through `column_at`, `row_at` and `button_at`,
  with a `key` on every row.
- `scene/<name>/<1080p|2160p>`: real fonts and the default animation pool,
  with a fixed deterministic 16 ms frame clock (no wall clock enters state or
  checksums). `list_scroll` scrolls a 10,000-row list; `scroll_labels` and
  `scroll_buttons` scroll 200 children; `form_repaint` repaints a mixed form
  every frame; `hover_buttons` moves the pointer between two buttons in a
  container; `type_text_area` types and backspaces in a text area; and
  `popup_over_list` scrolls a list under an open combo popup. Wheel input
  reverses direction on a fixed cycle so it never reaches the end.
- `fill/<name>/<1080p|2160p>`: opaque and translucent full `fill_rect`, 2,000
  small rectangles of 61x23 at every pixel alignment (opaque and translucent), 200
  rounded boxes with 1px borders, 200 real-font text lines redrawn every
  frame, a 1:1 `blend_bitmap` image copy, and a bilinear `blit_scaled` image.
- `text/<name>`: real-font one-line cache cases through the text bridge,
  1920x1080. `measure_seen/<10|200|1000>` and `draw_seen/<10|200|1000>`
  measure or draw a screen whose lines are all seen in warm-up;
  `measure_stream/<latin|bangla|arabic>` and
  `draw_stream/<latin|bangla|arabic>` warm the engine past its cache
  capacity and then measure or draw batches of lines never seen before.
  Measure cases hash the measured widths; draw cases hash the pixels.
  `text/area/<500|10000|100000>` draws an unchanged wrapped text area
  of that many bytes with the measure and paragraph caches enabled;
  `text/measure/500` measures one unchanged 500-byte string per frame.
- `display_list/<record|compare|paint>/<1000|10000>/<nothing_changed|one_changed|one_inserted_start|all_changed>`:
  recording into `onaz:gfx/display_list`, comparing with the previous
  frame, and painting the resulting damage rects on a 1920x1080 surface
  of opaque `fill_rect` commands. `one_inserted_start` records one extra
  command at the front (1,001 or 10,001 commands).
- `input/pointer_move/<1000|10000>`: stub text on a committed `rows20` tree.
  Timing covers only `ui.dispatch` of `Pointer_Move` to a different button
  each iteration over a fixed set of precomputed button-centre points; the
  hover repaint around it is outside the timer.
- `memory/node_size`, `memory/context_size`, `memory/window_storage`,
  `memory/bytes_per_primitive`: `size_of(ui.Node)`, `size_of(ui.Context)`,
  the sum of the default window slabs from `lib/ui/app/window.odin` (nodes,
  both string halves, damage and animation pool), and that window storage
  divided by `DEFAULT_NODES`.

## Measurement rules

- A frame must commit and every scene/build-prime/fill/input frame must
  paint; a frame that paints nothing reports the case and exits 1. `build`
  unchanged frames expect zero damage (prime frame still paints full).
- Build timers cover `frame_begin` plus the build call, with `frame_end`
  timed separately. Scene timing covers `frame_begin` through `frame_end`;
  event dispatch, fixed ticks, acknowledgement and temp reset happen outside
  the timer. Fill timing covers only the draw calls.
- `painted_px` is the damage-rect area for UI scenes and input (median over
  measured frames), and the sum of the drawn primitive bounds for fill cases.
- `checksum` is FNV-1a/64 over the final surface pixels after all frames,
  computed outside the timed part. The per-case frame count is fixed so the
  same run arguments give the same checksum.
- Scene `allocs` and `bytes` come from a separate pass with a fresh
  `mem.Tracking_Allocator` loaded bridge and scene, after warmup, averaged
  over three steady frames. They include text/font/bridge heap allocations
  made through the tracked allocator; `context.temp_allocator` scratch is not
  counted and is reset after each frame.
- Scenes use `app.DEFAULT_NODES`, `DEFAULT_STRINGS`, `DEFAULT_DAMAGE` and
  `DEFAULT_ANIMS`; build/input cases size their slabs for 10,000 buttons. Ids,
  labels, row strings and text lines are prepared before timing; formatting
  never runs in a timed frame.
