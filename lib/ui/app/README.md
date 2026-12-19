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
| runner.odin | Optional multi-window `Runner` with `run()` and `step()` plus hooks |
| app_test.odin | Offscreen unit tests for clock, conversions, frame target, and runner |

## Design invariants

- **Zero idle CPU:** `next_wait_ms` returns `-1` whenever no animation
  or caller deadline is armed, so `platform.wait_events` blocks in the
  OS wait (`epoll_wait` / Win32 / AppKit) with zero wakeups.
- **Single clock domain:** `translate_event` stamps pointer events with
  `now_ms()` (the same clock passed to `ui.context_tick`), preventing
  OS input clock drift from stalling animations or smooth scrolling.
- **Portable:** no OS APIs, no `foreign` imports; compiles unchanged on
  Linux, Windows, and macOS.
