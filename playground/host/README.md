# onaz:playground/host — thin window host over onaz:platform

Standalone single-window host for the Onaz Playground inspector.
Since A2 the window code lives in the library
(`onaz:platform`: Wayland on Linux, Win32 on Windows since W1/W3);
this package is only the
adapter the playground loop already used. No FDM imports and no
runtime helpers: the caller (the runner) owns the loop,
rendering, and layout. Import as
`import "onaz:playground/host"` with `-collection:onaz=.`.

## API (unchanged)

| proc | meaning |
| --- | --- |
| `open(h, title, width, height, options := {Custom, resizable=true}) -> bool` | Open the platform window, wait (bounded ~1s) for the first Configure. Uses `context.allocator` (freed by `close`). |
| `close(h)` | Release everything; safe on a zero `Host`. |
| `request_frame(h)` | Ask for one `Frame` delivery. |
| `request_frame_at(h, at_ms, now_ms) -> bool` | U12: request a frame now when the ui animation deadline is due (within 16 ms), else leave waking to `next_timeout`. |
| `wake_delay_ms(at_ms, now_ms) -> i32` | U12: absolute deadline to `next_timeout` delay (0 when due, clamped). |
| `next(h) -> (Event, bool)` | Block until input, a deliverable frame, or `Quit`. `false` is fatal: close the host. |
| `next_timeout(h, timeout_ms) -> (Event, bool)` | As `next`, but an expiry returns `Timer` (one-shot deadlines, e.g. tooltips). |
| `begin(h) -> (canvas.Canvas, bool)` | Canvas over the host pixel buffer at the latest configured physical size, for a full render. |
| `present(h) -> bool` | Copy the drawn buffer through `window_present` (full damage). |
| `present_damage(h, damage) -> bool` | As `present`, copying/damaging only the given physical-pixel rects (nil/empty or >64 rects fall back to full). |
| `clipboard_iface(h) -> ui.Clipboard_Iface` | Real platform clipboard (Wayland/CF_UNICODETEXT via `onaz:platform`); a zero host fails closed. |
| `set_cursor(h, kind) -> bool` | Record hover kind; the platform applies it when inside (native shape or drawn fallback). True on no-op. |
| `custom_titlebar(h) -> bool` | Actual negotiated mode: true when no server decoration is active. |
| `maximized(h) -> bool` | Last compositor configure maximized state. |
| `minimize(h) -> bool` | Ask compositor to minimize; false if unsupported. |
| `toggle_maximize(h) -> bool` | Flip maximized state; false when fixed-size or unsupported. |
| `set_drag_region(h, rect)` | Custom titlebar drag rect in canvas pixels (default 0,0,180x40 until the inspector provides its own). |

`Event{kind, input}` carries `ui.Event` for `Input` deliveries.
Input coordinates are canvas (physical) pixels. Text bytes are
copied into the host queue and valid through dispatch until the
next `next`/`next_timeout` call. One thread: `request_frame`
after `open` and on input, then `begin` once per `Frame`,
render the full canvas, `present` on success.

## How the adapter reproduces the old host behaviour

- Platform batches are translated one event at a time from a
  bounded host queue (moves coalesce): `Pointer_Enter`/
  `Pointer_Move` -> `ui.Pointer_Move` (held mask 1/2/4),
  `Pointer_Button` Left/Middle/Right -> buttons 1/2/3 (side
  buttons dropped, serial + `time_ms` forwarded),
  `Pointer_Wheel` -> `ui.Pointer_Wheel` (detents already at
  120px from the platform), `Focus_Changed` ->
  `ui.Window_Focus`, `Close_Request` -> `Quit`, `Frame` ->
  `Frame`. `Pointer_Leave` forwards the old pair
  `Pointer_Move{-100,-100}` then `ui.Cancel` (never a
  synthesized up).
- `Key`: only the ui subset is forwarded (Tab/Escape/Enter/
  Space/Backspace/Delete/arrows/Home/End, plus A/C/X/V solely
  as Ctrl chords; Shift rides in `mods`, ISO-left-tab arrives
  as Tab+Shift). Plain letters, digits and F-keys produce no
  `ui.Key` — their `Text_Input` (the platform's following
  event, with Ctrl text already suppressed and space-repeat
  text-only) inserts text, exactly as the old host stream did.
- `Configure`/`Scale_Changed` resize the host pixel buffer
  (`begin` refuses before the first Configure and during a
  draw); a configure completed while drawing is applied at
  `present`. The platform delivers a `Frame` right after each
  configure, so redraws at the new size need no input.
- Titlebar gestures (drag threshold from the press handler,
  edge resize, double-click maximize), cursor shapes/fallback,
  key repeat, fractional scale, decorations and shm pool
  retirement all live in `onaz:platform` now; see its README.
  `light/dark` is the inspector's theme portal/draw concern and
  is untouched.

## Platforms

The adapter is portable and builds everywhere `onaz:platform`
does: on Linux it drives the Wayland backend, on Windows the
W1 Win32 backend (`platform/*_windows.odin`: message pump,
DIB present with damage, `WM_CHAR` text, `WM_DPICHANGED` DPI,
`CF_UNICODETEXT` clipboard in `platform/ops_windows.odin`);
elsewhere the platform stub makes `open` fail (the old
`host_stub` behaviour, now inherited instead of duplicated).
Scale comes from the platform Configure (fractional scale in
120ths on Linux, DPI permille on Windows). The host needs no
Windows-specific file of its own: `client.odin` already speaks
only the portable `platform.*` contract, so Windows input,
resize, DPI, damage present and clipboard flow through it
unchanged. Runbook for the owner: see `playground/README.md`
("Verify on Windows").
