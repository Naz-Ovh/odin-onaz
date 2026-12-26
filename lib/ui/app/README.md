# app — Flexible, opt-in application loop and frame helpers

`onaz:ui/app` sits cleanly on top of `onaz:platform` and `onaz:ui` with no
private coupling and no lock-in. Applications can choose how much of it
they use:

1. **Ready-made runner (`runner.odin`)** — call `run(&r)` for a complete
   multi-window loop (0% idle CPU, animation pacing, draw-in-place with
   automatic copy fallback, clipboard wiring, cursor updates, and
   external-fd callbacks for IPC/sockets/pickers).
2. **Custom outer loop (`step(&r)`)** — keep your own `for` loop (to
   interleave custom ticks, media/game work, or custom exit conditions)
   while still letting `Runner` handle safe waiting, event translation,
   and frame presentation.
3. **Standalone building blocks** — write a completely custom host and
   cherry-pick only what you want:
   - `clock.odin`: single monotonic millisecond clock (`now_ms`,
     `wake_delay_ms`, `next_wait_ms`, `anim_wake_needed`).
   - `convert.odin`: pure `onaz:platform` ↔ `onaz:ui` event and cursor
     translation (`translate_key`, `translate_button`, `translate_held`,
     `translate_mods`, `translate_cursor`, `translate_event`).
   - `frame.odin`: safe draw-in-place acquire / stale-damage union /
     present / idle-cancel / fallback-buffer lifecycle (`Frame_Target`).

## Layout

| file | job |
| --- | --- |
| clock.odin | Monotonic ms clock, `wake_delay_ms`, `next_wait_ms`, animation wake check |
| convert.odin | Pure `platform` ↔ `ui` key, button, modifier, cursor, and event mapping |
| frame.odin | Safe draw-in-place acquire/damage/present/cancel + copy fallback (`Frame_Target`) |
| window.odin | `Window_Spec`/`Window` storage, open/close, clipboard, configuration |
| runner.odin | `Runner`, `Callbacks`, `run()`, `step()`, idle-safe wake calculation |
| events.odin | Platform event translation and `ui.dispatch` wiring |
| draw.odin | Frame build/commit, error reporting, recovery, present lifecycle |
| app_test.odin | Offscreen unit tests for clock, conversions, frame target, and runner |
| recovery_test.odin | Frame recovery/repaint, animation retry pacing, storage, logging tests |

## Failure handling

A `ui` error from `frame_begin`, the build, damage preparation, `frame_end`,
or `ui.dispatch` is never fatal. The acquired buffer is released with
`frame_abort`, the last good picture stays on screen, the whole surface is
marked dirty for the next good frame, and the next input or requested frame
retries. A frame that committed but reported a build or paint error is still
presented (so the committed state is kept) and its error is reported.

`Callbacks.on_frame_error(r, win, err)` is told once for each failed frame
or failed `ui` event. When it is nil, the error goes to `context.logger`
through `core:log` once per change of error, not once per frame. The callback
may close the window or set `close_pending`; the runner does not touch the
window after returning from it.

Platform errors stay fatal: `wait_events` failing, no draw buffer available
(`frame_acquire` failing), and presenting failing.

## Optional window storage

`Window_Spec` exposes the opt-in `ui.Config` storage capacities. Zero (or
negative) turns the feature off and allocates nothing:

- `shortcut_cap` → `Config.shortcuts`
- `undo_cap` → `Config.undo_snaps`
- `measure_cache_cap`, `para_cache_cap` → `Config.measure_cache`, `Config.para_cache`
- `tree_cap` → `Config.tree_cbs`
- `a11y_cap` → `Config.a11y_nodes` and `Config.a11y_prev` (each this many),
  also enabling `Config.a11y_enabled`
- `a11y_change_cap`, `a11y_override_cap` → `Config.a11y_changes`,
  `Config.a11y_overrides`

Each non-zero capacity is allocated with the runner's allocator, passed into
`ui.Config`, and freed on close and on every failed `open_window` path. With
all of them zero, a window allocates no extra memory beyond the slice headers.

## Design invariants

- **Zero idle CPU:** `next_wait_ms` returns `-1` whenever no animation
  or caller deadline is armed, so `platform.wait_events` blocks in the
  OS wait (`epoll_wait` / Win32 / AppKit) with zero wakeups.
- **Single clock domain:** `translate_event` stamps pointer events with
  `now_ms()` (the same clock passed to `ui.context_tick`), preventing
  OS input clock drift from stalling animations or smooth scrolling.
- **Portable:** no OS APIs, no `foreign` imports; compiles unchanged on
  Linux, Windows, and macOS.
- **Paced retries:** a failed frame with an animation in flight retries at
  the normal animation cadence (never an immediate zero-wait spin).
