# ui rebuild: merged into `main` on 2026-12-27

`ui-next` (31 commits, T1 to T13 and T14b) is in `main` since `2b5bda1`, with the owner's explicit yes. Nothing is pushed. New work starts from `main`. The table of single tasks is in the git history of this file.

Run folder: `odin-onaz-ui-20261225-2216` in the owner's orchestrator state folder (worktrees `tree`, `t4` to `t7`, briefs in `prompts/`, measuring scripts and reference binaries in `base/`). The code of `main` equals the binary `t6/build/.tmp/cmp/bench_merge`: use it as the reference for the next speed-sensitive task.

## What is left
| Work | State |
| --- | --- |
| T14a, docs for the new calls | Started after the merge (owner's order), in two parts: `prompts/t14a1.md` (package files, fixes the red test of `tools/onaz`) and `prompts/t14a2.md` (guide pages and READMEs) |
| T15b, freeze the API | Not started: hide internals, check the public list in the gate, test in real windows ("reduce motion" never ran live, Windows and macOS code is only type-checked). T15a counted 1726 public names; apps use 386 of them, backends 49 |
| Text editing | Asked, no answer yet: a single-line field never scrolls, so the caret leaves it; no double click, triple click or Shift+click; no scrolling while a selection is dragged past the edge |
| Missing calls and small bugs from T15a | Asked, no answer yet. Missing: a popup that holds primitives, public focus and scroll calls, a visible-row helper. Bugs: right click inside a multi-selection clears it; `Key.mods` alone is ignored by Ctrl+A in lists and by Shift+Tab; `Table_Opts{}` marks column 0 as sorted; `spacer(size)` grows on both axes; `context_reset` never sets `initialized` again, so `frame_begin` returns `Bad_Config` after it |
| Closed-pipe crash (SIGPIPE) | Asked, no answer yet. `lib/platform/clipboard_linux.odin:234` and `lib/platform/linux/dbus/connection_linux.odin:279` can end the whole app when the other side closes first. Proposed: `NOSIGNAL` for D-Bus, block the signal around the clipboard write |
| `gui` package | Do not start before the owner asks |

## Owner decisions
- API (2026-12-26): "I need most performant and token efficient solution." Chosen by measurement: IDs from the call location and an explicit `ui.end(c)`. Contract: `prompts/t11-contract.md`.
- Popups open with a fade and a 4 px move in whole pixels, and never grow. They close at once.
- The green style in `docs/design/final-style.md` is locked.
- Up to four Sonnet 5.6 workers at once.

## Results worth keeping
- `Node` is 960 bytes. It must be an odd number of 64-byte cache lines, and its first 64 bytes hold everything the hit test reads (asserted in the code). The goal of 150 bytes per primitive was not reached: 1130 today, 1258 before. It is internal, so it can shrink later without an API change.
- 1000 buttons build in 43 us, 64 us before.
- The large shadow makes a menu repaint 76 us, 6 us before.
- Glyph advances carry their rounding remainder (`round_advances`), so a wrapped line is as wide as its layout.
- An app must pass `scale = ui.scale_of(&ctx)` to toast, tooltip and color picker. Dialog and menus take it from their bound context.

## How to measure
- Compare only binaries from folders with equally long paths, with a control copy of the reference: `base/matrix.py`.
- On a busy CPU compare machine code: `base/cmpfn_ops.py OLD NEW`.
- A small new call in `lib/ui` can change what LLVM inlines elsewhere. Check each `lib/ui` task with `base/bounds_calls.py` (reference: 70 calls in 38 procedures).
- `just check-cross` and `just check-wasm` build the same `gate` program: never start them together.
- A fresh worktree lacks `libonaz_secp256k1.a` and `libonaz_qjs.a` (ignored by Git). Without them 15 packages fail in `just test`.

## Found, not fixed (ask first)
- `lib/ui/color_picker/paint.odin`: `blend_cov` reads the red channel for blue.
- `lib/gfx/text/shape_linux.odin`: `shape_fresh_into` resizes to the exact length instead of growing.
- `caret_from_x` in `lib/ui` uses `context.temp_allocator`.
- Right-to-left text: caret and selection in fields use prefix widths, and labels stay left aligned.
- Emoji in disabled tabs, labels and rows do not fade.
- `submenu.odin` (790 lines) and `overlay.odin` (787) are close to the 800-line cap.
- `just check-cross` fails for 4 of 450 checks, already before the rebuild: `tools/bench_loop` and `tools/bench_ws_server` are Linux only. The gate also prints empty names for them, because it reads the label after `free_all` (`tools/gate/main.odin:472`).
