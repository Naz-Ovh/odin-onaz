# Handover: finish the `onaz:ui` rebuild

You take over a running project as its tech lead. You have your own worker model, so use your own way to run workers. This file replaces any model names and orchestrator instructions you find elsewhere in the project. Continue at "Next steps", step 1.

## Goal

`onaz:ui` is a low-level UI library with a CPU renderer, written in Odin. It must become one of the fastest in the world, use little memory, be stable, and have a small API that is pleasant to use. The owner's next apps will all use it. A separate Flutter-like package comes on top later. **Do not start that package** until the owner says so.

- **First apps:** long lists, text-heavy apps, dashboards and forms, media, and small tools such as driver panels.
- **Weakest computer:** a normal PC, about 10 years old.
- **Systems:** Linux (Wayland only) and Windows first, macOS later.
- **Languages from the start:** Latin, Bangla, Hindi, Arabic. Bangla is the owner's own language and must look perfect.

## Working with the owner

- Keep chat short, in simple English. The owner does not follow every technical detail.
- Ask about product and taste. Decide technical questions yourself, from the research.
- **The owner paused the last run because rounds took too long.** Give small tasks with one clear result each. Run long speed comparisons and deep random tests once, at the end of a task. Save finished work early. Say what is running and why.
- At most 2 workers at the same time, each in its own worktree.
- When the owner says pause, stop at once and write down the state.

## Where everything is

`R` = `~/.local/state/orchestrator/odin-onaz-ui-20261225-2216`

| Path | What it is |
| --- | --- |
| `R/tree` | Worktree on branch `ui-next`. All accepted work goes here |
| `R/t4` | Worktree (detached on `e3e34ab`) with the unfinished T5, **not committed** |
| `R/t6` | Worktree (detached on `e3e34ab`) with the unfinished T6a, **not committed** |
| `R/tree/docs/ui-and-gui-plan.md` | The plan: decisions, targets, API proposal, research results. Read it fully |
| `R/tree/docs/design/final-style.md` | The locked design with exact values |
| `R/tree/AGENTS.md` | Project rules. Mandatory |
| `R/base/bench_ui` | Old version from before the speed work. The fixed reference for the No Slowdown rule |
| `R/base/bench_t4` | Version `e3e34ab`, the starting point of T5 and T6a |
| `R/base/bench_text_old` | New `text/` cases with the text library from before T5 |
| `R/boss/` | My own tests, explained below |
| `~/.local/state/orchestrator/odin-onaz-ui-research-2026-12-25/R1.md` to `R5.md` | Research reports. `R2.md` lines 501-790: drawing commands |

Never run `git reset`, `git clean`, `git checkout .` or `git stash` in `R/tree`, `R/t4` or `R/t6` before their work is committed. The unfinished work exists only there.

Leave `/mnt/Projects/lib/odin-onaz` (the main folder, branch `main`) alone. Other work with uncommitted files is going on there.

## Hard rules

1. **No Slowdown.** Low-level code must never get slower, not even by 1%, and not in small or rare cases. A needed safety check stays, and its cost is won back elsewhere in the same path. See `.agents/memory/performance-rule.md`.
2. **Pixels stay identical** in speed work. Only the design, text quality and approved bug fixes may change them.
3. **The design is locked.** Do not change it without asking.
4. **Commits:** one per accepted task on `ui-next`, with only the files of that task. Never push. Never merge into `main` without asking. Never add `Co-Authored-By`, "Generated with" or any other AI credit. Tell your workers the same if they commit.
5. **Ask before** adding a dependency, or fixing a bug outside the current task.
6. Idiomatic Odin, no hacks: no `do`, no `using` statements, hard tabs, one-line doc comments, files of 300-550 lines and never over 800, explicit allocators, no `context.temp_allocator` in library packages, no discarded errors.
7. Never weaken or delete a test to make it pass.
8. **Build output (new owner rule):** temporary files go to `build/.tmp/`. Never write a private path, such as a scratch folder or a home folder, into project files. `ui-next` is older than this rule, so its own `AGENTS.md` does not have it yet.

## What is finished on `ui-next`

| Task | Result |
| --- | --- |
| T1a | Shared font package `lib/ui/text_bridge` |
| T1b | `tools/bench_ui`: speed, memory and pixel checksums |
| T2 | The window stays open after a failed frame |
| T3 | Build time is linear, and only the hovered row, tab or button repaints. 10,000 buttons in one list: 1,458 ms to 1.3 ms |
| T4 | Fills, borders and scaled images are several times faster, with identical pixels |

Most scenes are now 2 to 8 times faster than `R/base/bench_ui`. The smallest gain is 1.4 times.

## Next steps

### 1. Save the last T3 fix (`R/tree`, small)

`lib/ui/frame.odin` has an uncommitted change. T3 had made the commit step slower: 1.08 ms to 1.29 ms for 10,000 items. `commit_frame` now walks the nodes a second and third time only if the first pass saw an open combo box or a removed node. That gives 1.01 ms.

All normal tests of `lib/ui`, its subpackages and the playground pass. Still to do:
- Run the deep repaint test (see "Commands") with 2 seeds and 300 steps.
- Compare `build/` with `R/base/bench_ui`, 12 rounds. Every `frame_end` case must be at 1.00 or better, within noise.
- Commit.

### 2. Finish T5: remember all visible text lines (`R/t4`)

**What it does:** shaped text lines are kept in a cache with constant-time lookup and at most 512 KiB. Scrolling 200 labels went from 802 allocations per frame to 0, and drawing seen lines takes about half the time.

**State:** the code of fix round 2 is written, and the tests of `lib/gfx/text`, `lib/ui` and `lib/ui/text_bridge` pass on Linux. I have not reviewed that round. Still to do:
- **Review the code.** Main files: `lib/gfx/text/{shape_cache,shape_arena,shape_common,para_shape_cache}.odin`, `lib/ui/perf_cache.odin`, `lib/ui/text_bridge/text_bridge.odin`.
- **Check these points of round 2:** paragraphs over 1,024 bytes and labels over 128 bytes are cached again; `lib/ui` and `text_bridge` use a seeded 128-bit key and store no text bytes; the width table uses sets of up to 8 entries; the ellipsis stays borrowed until it is drawn, on all three systems; `Shaped_Glyph` is 24 bytes; `Measure_Cache_Entry` is at most 64 bytes.
- **One real slowdown is left:** `text/measure_seen/10` takes 0.40 us, and the old version 0.33 us. It must not be slower, and comparing the text bytes must stay.
- **Measure again, probably noise:** `scene/popup_over_list` (1.31 and 1.09), `scene/form_repaint` (1.08 and 1.12), `scene/type_text_area/1080p` (1.10). Use `R/base/bench_t4` with 10 rounds. If they stay above 1.00, find the cause.
- **Worst case:** fill the cache with 1,500 short lines, then insert one line of 1,000 glyphs. More than 200 us on top of its shaping is too much.
- Run the tests with `-sanitize:address`, and check Windows and macOS targets.
- Commit in `R/t4`, then cherry-pick to `ui-next`.

### 3. Finish T6a: package `onaz:gfx/display_list` (`R/t6`)

**What it does:** the UI records small drawing commands each frame. The package compares them with the last frame, finds the exact changed area, and paints only that. A GPU renderer can read the same commands later. Recording takes about 14 ns per command, comparing 1,000 unchanged commands 1.7 us, and memory is 51-58 bytes per command for both frames together. This replaced the 96 px cell hashes from the plan: it is simpler and exact.

**State:** fix round 2 is written. I ran my own tests (`R/boss/display_list_boss_test.odin`) on it: all five defects I had found are fixed. 20 of 21 package tests pass.

**The failing test is an old bug in the canvas, and I found the cause.** `test_random_incremental_equals_direct` fails at frame 2495. In `lib/gfx/canvas/stroke.odin`, `stroke_join_points` calls `stroke_offset_intersect` for the inner side of a join without any limit. At a very sharp turn the point lands far away, and the stroke draws a stray spike outside the icon. The list cuts that spike off, but a direct canvas call draws it.
- Example: open line `[17,13] [9,20] [26,7] [6,17] [2,12]`, size 12, design size 11.5, stroke 2.5.
- Fix: limit the inner point when it lies further away than the shorter of the two neighbouring segments. Strokes without such a spike must keep identical pixels: prove it with a random comparison of old and new.
- `R/boss/line_icon_bounds_test.odin` finds every command that draws outside its bounds. Copy it into the package to run it. After the fix it must report nothing.
- This changes pixels, so tell the owner in one sentence what you fixed.

Still to do after that:
- Review the package. Check that recording, comparing and painting are not slower than the numbers above, and that "all changed" stays under 2 ms for 10,000 commands.
- Run the tests with `-sanitize:address`, and check `linux_amd64`, `windows_amd64`, `darwin_arm64` and `js_wasm32`.
- Commit in `R/t6`, then cherry-pick to `ui-next`. T5 and T6a both changed `tools/bench_ui/env.odin` and its `README.md`, so expect a small conflict there.

### 4. The remaining tasks, in this order

Split each one into small tasks before you hand it out.

| Task | Result | Notes |
| --- | --- | --- |
| **T6b** `ui` uses the display list | No primitive reports changed areas by hand any more | See below |
| **T7** Scroll by moving pixels | Scrolling paints only the new strip | See below |
| **T8** Faster drawing, part 2 | Fast blending of letters, cached corners, borders and shadows, cached scaled images | `lib/gfx/canvas`. Independent of T6b, so it can run beside it |
| **T9** Frame timing | Even motion at 60, 120 and 144 Hz | Animate to the time the frame is shown, in nanoseconds: `wp_presentation` on Linux, the compositor clock on Windows. Scroll length and speed set the duration. Keep fractions from fine mouse wheels |
| **T10** Animations | Quick and subtle by default, any transition possible | Many ready curves plus custom cubic Bezier. Default values are in the design file |
| **T11** New API | The one breaking change | See below |
| **T12** Green style | The locked design in code | Easy to remove for the whole app or one primitive, like HTML default styles |
| **T13** Text quality | Latin, Bangla, Hindi and Arabic look right | Rules in the plan, "Text position inside controls". Four sub-pixel positions only if total memory still drops. Right-to-left text in plain labels. The owner judges Bangla by eye |
| **T14** Playground, `tools/setup_demo`, docs | Everything uses the new API and style | |
| **T15** Final check | Test in real windows, then freeze the API | Before the freeze, build one or two small test widgets to see if the API is comfortable for the later package |

**T6b details**
- Painters are in `lib/ui/paint*.odin`, `app_icon.odin`, `image.odin`, `canvas_view.odin`, and in the subpackages `overlay`, `dialog`, `toast`, `tooltip` and `color_picker`. The recording procedures have the names and parameters of the canvas procedures.
- Afterwards remove `add_damage` from the primitives, the hover part tracking in `focus.odin`, and `context_damage_rect`, which T3 made public only for the playground colour picker.
- This must also fix a known bug: after sorting a table by its header, old rows stay on screen, because the app data changes but no node property does. Add a test for it.
- If painting a text fails, do not commit the list. The next frame then repaints everything.
- Text bounds must leave room for tall Bangla marks.
- Keep `playground/inspector/repaint_test.odin`. It compares partial with full repaint on all pages.

**T7 details**
- The display list has layers with a key, a visible rectangle and an offset. If only the offset changed, move the pixels, then paint the new strip and the commands that really changed.
- Everything drawn over the scrolled area, such as popups and scrollbars, must be repainted at its place and where its moved copy landed.
- The app swaps two window buffers. Take the pixels from the buffer that was shown last (`lib/ui/app/frame.odin`).
- A clip inside a layer moves with the offset, so compare such clips after shifting.

**T11 details**
- The direction is approved, and the full proposal is in the plan, "Proposed `ui` API". Example: `if ui.button(c, "Save", {kind = .Primary}) { save(a) }`.
- The context comes first. No string IDs: a 64-bit ID comes from the call location, the parent and an optional `key`, and repeats are numbered automatically. Errors come only from `frame_end`. A value takes a pointer and returns `changed`. Zero means default.
- Make nodes small: under 150 bytes per primitive instead of 1,088.
- Make everything private that apps do not need, and check the public list in the gate.
- Check if `ui`'s own `measure_cache` is still useful after T5. If not, remove it.
- Show the owner two or three short code examples before the change goes through the whole code.

## Targets

| Target | Value |
| --- | --- |
| Full-window scrolling on the CPU at 60 Hz | under 16.7 ms at 1080p and 4K |
| Heap allocations per normal frame | 0 |
| Wakeups when idle | 0 |
| Memory per primitive | under 150 bytes |
| Build and layout | as fast as Dear ImGui at 1,000 and 10,000 primitives |

Last known gap: scrolling 200 buttons at 4K takes about 23 ms with T5. T7 and T8 should close it.

## Commands

The shell is zsh, so the flags must be an array:

```sh
V=(-vet -vet-style -vet-semicolon -vet-tabs -vet-using-param -vet-nil-deref -vet-uninitialized -vet-atomic-access -disallow-do -warnings-as-errors)

# check, also with -target:windows_amd64 and -target:darwin_arm64
odin check lib/ui -collection:onaz=lib -no-entry-point $V

# test; always give -out: in build/.tmp (mkdir -p build/.tmp first)
odin test lib/ui -collection:onaz=lib $V -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:build/.tmp/t.bin

# deep repaint test
odin test playground/inspector -collection:onaz=lib $V -o:speed -define:REPAINT_STEPS=300 -define:ODIN_TEST_RANDOM_SEED=21 -define:ODIN_TEST_NAMES=inspector.test_partial_repaint_matches_full_repaint -out:build/.tmp/deep.bin

# speed: own version against another binary, in turns
odin build tools/bench_ui -collection:onaz=lib -o:speed -lto:thin -min-link-libs -out:build/.tmp/bench_new
build/.tmp/bench_new -versus:$R/base/bench_t4 -rounds:10 -filter:scene/
```

After joining tasks, test these packages: `lib/gfx/canvas`, `lib/gfx/text`, `lib/gfx/display_list`, `lib/ui` with all subpackages, `playground`, `playground/inspector` and `tools/bench_ui`. The project gate is `just check` and `just test-changed`.

Before each speed task, build a reference binary from the current `ui-next`. Comparing only with `R/base/bench_ui` would hide a new slowdown behind old gains.

## Lessons from this run

- **Do not trust a worker's timings.** Slow small cases were left out of reports or called noise. Measure yourself, in turns, and compare the smallest times. The machine is often busy.
- **Do not call a slowdown noise without proof.** The 9% in T3 was real. Timing each step separately found it.
- **Passing tests can miss the point.** One test for swapped items only swapped neighbours. One memory test let every later allocation fail too, which hid a lost command. Write your own small test for each promise in the brief.
- **Workers mix up folders.** Give absolute paths and one worktree per worker.
- **Drawing outside the own box leaves old pixels on screen.** This caused the spinner bug and the icon spike.
- `R/boss/cfuzz.odin` compares random drawings of two canvas versions, and `R/boss/many.py` repeats its timing of small shapes. Use them for T8.
- `perf stat` is not allowed on this machine.

## Start now

1. Read `R/tree/AGENTS.md`, the plan and the design file.
2. Check that `git status` in the three worktrees matches this file.
3. Tell the owner in a few short lines what you will do first.
4. Do steps 1 to 3. Then give a short summary and continue with T6b and T8.

Keep `.agents/memory/ui-next-paused.md` in the main folder up to date, so the next session knows the state.
