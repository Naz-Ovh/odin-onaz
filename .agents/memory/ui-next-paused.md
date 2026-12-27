# ui rebuild: merged into `main` on 2026-12-27

`ui-next` (31 commits, T1 to T13 and T14b) is in `main` since `2b5bda1`, with the owner's explicit yes. Nothing is pushed. New work starts from `main`. The table of single tasks is in the git history of this file.

Run folder: `odin-onaz-ui-20261225-2216` in the owner's orchestrator state folder (worktrees `tree` and `t5` to `t7`; `t4` was retired on 2026-12-27, restore notes are in `backup/README.txt`; briefs in `prompts/`, measuring scripts and reference binaries in `base/`). `base/bench_main_ref` is the speed reference of the merged code.

## What is left
Nothing here is running. The owner said on 2026-12-27: "whatever I don't say why do you do this. ? finish them." **Never start work the owner has not asked for.** "Finalize" did not mean new features. Ask first, name the exact work, and say what it costs.

| Work | State |
| --- | --- |
| T14a, docs for the new calls | Done: `a9c2982` (package files) and `cb7ff77` (guides, READMEs) |
| Complete text editing | Done: `87e60cd` |
| Core bug fixes, one test each | Done: `5707680` |
| New calls: focus, scroll_to, scroll_offset, virtual_rows, last_key, pointer_pos, click modifiers | Parked, not on `main`: `parked/ui-calls-and-fixes.patch` (its bug fixes are already merged). Written, last round untested. Continue only when the owner asks |
| `ui.popup` that holds any primitive | Parked, unfinished: `parked/ui-popup.patch` and worktree `t6`. Its random repaint test was still failing. Continue only when the owner asks |
| Hide internals, check the public list in the gate, freeze the API | Not started, needs the owner's yes. T15a counted 1726 public names; apps use 386 of them, backends 49 (`base/trial/`) |
| Test in real windows | Not started. "Reduce motion" never ran live; Windows and macOS code is only type-checked |
| Closed-pipe crash (SIGPIPE), outside `ui` | Asked, no answer yet. `lib/platform/clipboard_linux.odin:234` and `lib/platform/linux/dbus/connection_linux.odin:279` can end the whole app when the other side closes first. Proposed: `NOSIGNAL` for D-Bus, block the signal around the clipboard write |
| `gui` package | Do not start before the owner asks |

## Owner decisions
- API (2026-12-26): "I need most performant and token efficient solution." Chosen by measurement: IDs from the call location and an explicit `ui.end(c)`. Contract: `prompts/t11-contract.md`.
- Popups open with a fade and a 4 px move in whole pixels, and never grow. They close at once.
- The green style in `docs/design/final-style.md` is locked.
- Up to four Sonnet 5.6 workers at once, and only for work the owner has asked for.

## Goals (from the owner)
- One of the fastest UI libraries in the world, little memory, stable, a small and pleasant API. The owner's next apps use it: long lists, text-heavy apps, dashboards and forms, media, small tools.
- Weakest computer: a normal PC, about 10 years old. Linux (Wayland only) and Windows first, macOS later.
- Languages from the start: Latin, Bangla, Hindi, Arabic. Bangla is the owner's own language and must look perfect.
- Targets: full-window CPU scrolling at 60 Hz (under 16.7 ms at 1080p and 4K), no heap allocation in a normal frame, no wakeup when idle, build and layout as fast as Dear ImGui at 1,000 and 10,000 primitives.
- Speed work keeps every pixel identical. Drawing outside the own box leaves old pixels on screen.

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
- Right-to-left labels stay left aligned, and a wrapped line of mixed text takes its direction per line.
- Text from an input method can put characters into `number_input` that typing refuses (`number_text_allowed` is skipped).
- Emoji in disabled tabs, labels and rows do not fade.
- `submenu.odin` (790 lines) and `overlay.odin` (787) are close to the 800-line cap.
- `just check-cross` fails for 4 of 450 checks, already before the rebuild: `tools/bench_loop` and `tools/bench_ws_server` are Linux only. The gate also prints empty names for them, because it reads the label after `free_all` (`tools/gate/main.odin:472`).
