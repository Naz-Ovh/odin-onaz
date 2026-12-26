# ui rebuild: state on 2026-12-27

**Owner, 2026-12-27:** finish the work, and use up to 4 workers at once (before: 2). Workers: Sonnet 5.6. New worktrees `t5` and `t7`, next to `t4` and `t6`.

T1a to T10 are finished and committed on branch `ui-next` in worktree `tree` (`d61ecb8`). T11 (new API) is **approved and started** on 2026-12-26 (see the decision below). Then T12 (locked green design).

| Work | State |
| --- | --- |
| T1a, T1b, T2, T3, T4 | Committed on branch `ui-next` (`2fe838c`: last T3 `commit_frame` speed fix) |
| T5, remembered text lines | Committed on `ui-next` (`2579c70`) |
| T6a, `onaz:gfx/display_list` | Committed on `ui-next` (`4401e42`, includes canvas inner-join spike fix) |
| T8a, SIMD mask & corner caches | Committed on `ui-next` (`ac8aa75`) |
| T6b-1, core `ui` uses display list | Committed on `ui-next` (`0e4cff7`) |
| T8b, cached shadows, 1:1 scaled blit, `Scaled_Image_Cache` | Committed on `ui-next` (`e810350`) |
| T6b-2, subpackage `display_list` + remove `context_damage_rect` | Committed on `ui-next` (`cd90bc5`) |
| T7, scroll by moving pixels (`canvas.copy_rect_pixels` + `push_layer_screen`) | Committed on `ui-next` (`e223fcf`) |
| T9, ns presentation clock (`wp_presentation` / Win compositor clock), adaptive scroll curve, fine wheel fractions | Committed on `ui-next` (`fc2fd90`) |
| Reference binary for T11 | `base/bench_t11_ref`, built from `d61ecb8` in `t4` (compare only with binaries built in `t4` or `t6`) |
| T10a, `onaz:ui/motion` (30 curves + own Bezier), core controls at 90/140/220 ms | Committed on `ui-next` (`569d267`). Speed equal to the old code |
| T10b, `display_list.push_opacity` / `pop_opacity` | Committed on `ui-next` (`96af47b`) |
| T10c, opening of menus, dropdowns, dialogs, toasts and tooltips | Committed on `ui-next` (`d61ecb8`), with the design page edit for the owner's choice A |
| T10d, system "reduce motion" setting (`onaz:platform/preferences`) | Committed on `ui-next` (`0969982`). Tests, ASan and checks for Linux, Windows and macOS pass. Not run live in an app yet, and not on Windows or macOS |
| T11a, numeric identity from the call location (engine) | Committed on `ui-next` (`0c0f9dd`). Build: 10% faster with old calls, 30% faster with new ones (1000 buttons: 65 to 46 us). `frame_end` about 1% slower on its own (inlining changed): win it back in T11c |
| T11b, new calls everywhere | **Accepted**, one commit on `ui-next`: `44ba5b3`. All callers and tests moved (360 tests in `lib/ui`). Building 1000 buttons: 64.1 to 43.3 us; callers 25% shorter |
| T11c, small nodes | Running in `t7` (brief `prompts/t11c.md`). `Node` is 1088 bytes and holds every property twice; `commit_frame` copies about 70 fields per node. Goal: small node, properties in the swapped halves, the `motion` option per primitive, under 150 bytes per primitive (1258 today). Lesson: `Node` must stay a multiple of 64 bytes. At 1096 bytes `input/pointer_move/10000` was 19% slower; fixed in `44ba5b3` |
| Bases of `t5` and `t7` | `5d6a2f0` plus two TEMP commits without the not yet moved tests (`prompts/t11b2-a.txt`, `-b.txt`, `-aside.txt`). Never cherry-pick the TEMP commits. Reference binary for new work: `base/bench_t11b` |
| T12, locked green style | **Accepted**, committed on `ui-next` (`698214b` shadows, `d972298` style). Against `base/bench_t11_ref`: build, `frame_end` and pointer move equal or faster, form repaint 10% faster, list scroll 12% faster, scroll cases within the noise of 2.5%. New real cost: the large shadow makes a menu repaint 76 us (248 us at 200%) instead of 6 us (16 us); owner to be told. Left out on purpose: 98% size of a pressed button, and centring by capital height (T13). Found, not fixed: `lib/ui/dialog` ignores the scale, and the playground does not pass the scale to dropdown, select and context menu |
| T13, text position by capital height, emoji fading, right-to-left labels | Running in `t5` (brief `prompts/t13.md`). The owner judges the pictures in `t5/build/.tmp/text/` by eye |
| T14a, all docs to the new calls | **After the merge** (owner, 2026-12-27). `main` has a new docs structure that `ui-next` lacks: one YAML file per package with an `ai:` guide (rules in `docs/content/README.md`), checked by `just docs-validate`, which also compiles the examples. Until the docs are done, `docs-validate` fails on the merged code, first at `button_ex`. The brief `prompts/t14a.md` describes the old structure and needs an update. New packages without a YAML file: `ui/motion`, `gfx/display_list`, `platform/preferences` |
| Merge with `main` | Tried on 2026-12-27 in `t6` and undone: one conflict, in `.agents/memory/MEMORY.md` (keep both sides), and `just check` passes 225 of 225. Do it again at the end. Merging `ui-next` into `main` needs the owner's explicit yes |
| T14b, dialog, toast, tooltip, colour picker and menus at the screen scale | **Accepted**, on `ui-next`: `aad3b03`, plus `ea7670e` (window buttons and resize corner of the playground). Pictures at 100% are byte-identical. An app must pass `scale = ui.scale_of(&ctx)` to toast, tooltip and colour picker; dialog and menus take it from their bound context. `tools/bench_ui` does not measure these packages |
| Text selection bugs, reported by the owner on 2026-12-27 from the preview | **Fixed**, on `ui-next`: `2f2fd4a`. (1) `offset_for_point` in `lib/gfx/text/hit.odin` returned the line below the pointer, so the first line of wrapped text could not be selected. (2) Lines above a selection were highlighted. (3) The wrapped caret used the glyph height, not the 20 px line. Bugs 1 and 2 are also in `main` until the merge |
| T15a, API trial with two throwaway widgets and a list of public names | **Done**. Results in `t6/build/.tmp/trial/findings.md` and `public-names.tsv`: 1726 public names, of which apps use 386 and backends 49. Checked by the boss and true: right click inside a multi-selection clears it; `Key.mods` alone is ignored by Ctrl+A in lists and by Shift+Tab; `Table_Opts{}` marks column 0 as sorted; `spacer(size)` grows on both axes. Missing: popup that holds widgets, public focus and scroll calls, visible-row helper, last unused key, modifiers and position of a click. Owner asked on 2026-12-27 whether to add these |
| T15b, private API with a check of the public list, real windows, freeze | Not started; needs T11c first |

Worktrees are in `~/.local/state/orchestrator/odin-onaz-ui-20261225-2216`. On `ui-next` at `d61ecb8` these pass: `just check`, `just check-wasm`, `just test-changed`, deep repaint seeds 21 and 22 (300 steps). `just check-cross` fails for 4 of 438 checks, and it failed the same way before T10: `tools/bench_loop` and `tools/bench_ws_server` are Linux only.

T10 decisions:
- Reference binary for T10: `base/bench_t10_ref` (built from `fc2fd90`).
- The option shape comes from the design page: `motion = {ease = .Out_Back, ms = 200}` or `motion = {curve = {...}, ms = 200}`. T10 sets it for the whole app (`theme.motion`). The option per primitive comes with `Common_Opts` in T11, so options change only once.
- **Decided by the owner on 2026-12-26, after comparing both by eye:** popups open with a fade and a 4 px move in whole pixels, and never grow. The owner saw no gain from growing, it felt laggy, and it is extra rendering for "fake smooth". This replaces `scale(.985)` in the `pop` keyframes of the locked design page: T10c updates `docs/design/final-style.html` and `final-style.md` to match, and changes nothing else there.

T11 decision (owner, 2026-12-26): "if UI is lowlevel, then I don't care about the api, I need most performant and token efficient solution." So the boss chooses the call shape by measuring speed first, then tokens. `gui` stays a separate, later package on top of `ui` and holds the elegant style; do not start it before the owner asks.
- Measured for 1000 buttons in 50 rows (ID part only) and one settings screen: today 7.3 us and 401 Odin tokens; IDs from the call location with `ui.end(c)` 6.0 us and 281; the same with closing braces 6.2 us and 266. **Chosen: IDs from the call location with an explicit `ui.end(c)`.** The full contract for the workers is `prompts/t11-contract.md` in the run folder.

Earlier T11 notes (before the decision):
- Shown: form, list with `key`, one changed control, long list (`rows := ui.list(...)`, build only visible rows), `ui.select`, `ui.dialog`.
- Open choice: explicit `ui.end(c)` (A) or closing by braces, `if ui.row(c, {...}) { ... }` with `@(deferred_in)` (B, recommended by the boss, but `AGENTS.md` says no hidden control flow).
- Proposed: debug warning for repeats without `key` whose number changes, errors that name file and line, `ui.INSTANT`, `strings.Builder` for text (also with fixed size), an optional name for tests, and an error at start when the app is built with `-source-code-locations:none` (tested: IDs then shift).
- Speed lesson from T10c: a small new call in `lib/ui` changed what LLVM inlines, and `ui.resolve` (runs once per node) got 11 bounds checks as real function calls. The build became 5 to 7% slower, although nobody touched that code. Check every `lib/ui` task with `base/bounds_calls.py` (reference: 86 calls in `ui`), `base/calls.sh BINARY ui::resolve` (reference: size 1863) and `base/cmpfn_ops.py OLD NEW`. On a busy CPU, `base/matrix.py` gives usable times (fastest of many runs). T11 rewrites `resolve`: index each node once and keep the pointer, so this cannot happen again.
- Speed lesson from T10b: compare binaries built in folders with equally long paths (`tree` against `t6` differ by path length). `h6` in the run folder holds a copy of `fc2fd90` for that.

Notes flagged (not touched silently):
- Pre-existing bug in `lib/ui/color_picker/paint.odin:248`: `blend_cov` reads the red channel (`>> 16`) for blue instead of `& 0xff`.
- Pre-existing minor cleanup in `lib/gfx/text/shape_linux.odin:37`: `shape_fresh_into` resizes `e.shape_line` to exact `len(text)` instead of growing geometrically (shows up as a 1-byte resize when faster scroll hits a longer row).
- Pre-existing bug, proven on 2026-12-26: writing to a pipe or socket whose other side is closed kills the whole app (SIGPIPE), because nothing in the project ignores that signal. `lib/platform/clipboard_linux.odin:234` is the likely place in daily use: the program that pastes closes the pipe early. `lib/platform/linux/dbus/connection_linux.odin:279` has the same risk, and since T10d every app uses that code. The Wayland socket is safe (`NOSIGNAL`). Proposed fix: `NOSIGNAL` for the D-Bus socket, and blocking the signal around the clipboard write. Owner's answer needed.
- The owner has not answered yet whether the closed-pipe bug may be fixed (asked twice on 2026-12-26).
- Text editing gaps, found on 2026-12-27 and not started (owner asked): a single-line field never scrolls, so the caret leaves the field when the text is longer than it; no double click for a word, no triple click for a line, no Shift+click; dragging a selection past the edge of a text area does not scroll it. `caret_from_x` in `lib/ui` also uses `context.temp_allocator`, which library packages must not do.
- Look flaws seen in the preview, not started: the selected row of a table ends at the last column instead of the table's edge (`paint_table.odin`, wait for T11c); underlined tabs on the settings page are too tight and cut "Underlin..."; in the colour button of the playground the chip covers the "#".
- When the CPU is busy, compare machine code instead of times: `base/cmpfn_ops.py OLD NEW` lists the functions that really changed.
