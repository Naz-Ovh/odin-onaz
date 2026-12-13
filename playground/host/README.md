# onaz:playground/host — native Linux Wayland window host

Standalone single-window host for the Onaz Playground inspector.
No FDM imports and no runtime helpers: the caller (the runner)
owns the loop, rendering, and layout. Import as
`import "onaz:playground/host"` with `-collection:onaz=packages/onaz`.

## API

| proc | meaning |
| --- | --- |
| `open(h, title, width, height, options := {Custom, resizable=true}) -> bool` | Connect, negotiate globals, create the toplevel, wait for the first configure. Uses `context.allocator` (freed by `close`). |
| `close(h)` | Release everything; safe on a zero `Host`. |
| `request_frame(h)` | Ask for one `Frame` delivery. |
| `next(h) -> (Event, bool)` | Block until input, a deliverable frame, or `Quit`. `false` is fatal: close the host. |
| `begin(h) -> (canvas.Canvas, bool)` | Acquire a buffer at canvas (device) pixel size for a full render. |
| `set_cursor(h, kind) -> bool` | Record hover kind; applies now when inside (native shape or shm fallback). True on no-op. |
| `custom_titlebar(h) -> bool` | Actual negotiated mode: true when no server decoration is active. |
| `maximized(h) -> bool` | Last compositor configure maximized state. |
| `minimize(h) -> bool` | Ask compositor to minimize (xdg-shell 4+); false if unsupported. |
| `toggle_maximize(h) -> bool` | Flip maximized state; false when fixed-size or unsupported. |
| `set_drag_region(h, rect)` | Custom titlebar drag rect in canvas pixels (default 0,0,180x40). |
| `present(h) -> bool` | Commit the drawn buffer and request the frame callback. |

`Event{kind, input}` carries `ui.Event` for `Input` deliveries.
Input coordinates are canvas pixels. Text bytes are valid through
dispatch until the next `next` call. One thread: `request_frame`
after `open` and on input, then `begin` once per `Frame`, render
the full canvas, `present` on success.

## Behaviour

- **Frame pacing:** one `wl_surface.frame` callback per present.
  A requested `Frame` is delivered only when the callback has
  fired (or before the first present) and a buffer is free, so
  held buffers are respected and idle blocks in epoll with no
  polling. Pre- vsync requests wait for the callback.
- **Buffers:** double-buffered shm pools (up to three generations
  during resize) tracked by `onaz:platform`. `submit` is marked
  BEFORE attach/commit may hit the wire; ownership stays Held
  until the compositor release or teardown, never cancelled after
  submit. Retired pools are destroyed only once drained.
- **Resize:** the latest configure size/scale wins. The ack is
  deferred until a fresh pool exists at that size; drawing is
  refused while pending, and a frame at the new size is delivered
  after the rebuffer. Releases arriving during the pending resize
  are processed inline and retry the rebuffer.
- **Queue:** bounded (64 entries, socket reads pause at 32 queued)
  with per-entry text storage; pointer moves coalesce. Key presses
  and pointer-ups from one wire event are never dropped.
- **Keyboard:** xkb keysyms map to `ui.Key` (Tab, Shift+Tab via
  ISO left tab, Enter, Space, Escape, Backspace, Delete, arrows,
  Home, End) plus `Text_Input` for printable text. With Ctrl held, `a`/`A` map to `ui.Key_Code.A` (Ctrl+A select-all) and text emission is suppressed, so Ctrl+A, Ctrl+Backspace, Ctrl+Delete and Ctrl+arrow chords reach the core without inserting their letter; plain `a`/`A` typing is unchanged. Space emits
  both: the core activates buttons on the key and inserts text on
  text input, ignoring each where it does not apply. Managed
  repeat uses a timerfd armed only while a key is held. Repeated
space is text-only (no repeated button/checkbox activation)
and Tab/Shift-Tab do not repeat; Backspace and arrows repeat.
- **Pointer:** enter/move/down/up in canvas pixels (left,
  middle and right forwarded as UI buttons 1, 2 and 3; other
  buttons ignored; only the primary button triggers titlebar
  gestures), wheel as
  canvas-pixel deltas (one detent = 120px per axis, accumulated
  across `wl_pointer.frame` batches). Leave emits `ui.Cancel`
  (never a synthesized up that could activate), after moving the
  reported position off-surface so hover clears.

## Window controls

Titlebar mode is an open option: `Custom` (default) requests
client-side decorations, `Native` requests server-side.
`custom_titlebar` reports the actual negotiated result,
including configure-only transitions (mode changes request a
redraw); Native transparently falls back to custom behavior
when the manager or server mode is unavailable, and the two
are never requested at once. In custom mode, a primary press in the
inspector-provided drag region (`set_drag_region`, default
top-left 180 x 40 canvas pixels) keeps the normal UI cursor
while stationary; moving past ~3 canvas pixels starts the
compositor move with the original press serial and suppresses
grabbed motion from the UI queue. The host requests the grabbing
cursor only during a drag. On GNOME, Mutter owns the cursor during
the move and uses an arrow; the host leaves the arrow in place
to prevent a grabbing cursor flashing on release. Release, leave or seat loss
restores the UI cursor (flushed immediately, no frame
needed). Double-clicking the region maximizes/restores. The inspector provides
its own header buttons including Close. `resizable=false`
requests min = max = the initial size, disables resize
gestures, resize cursors and maximize, and remains movable
and minimizable. Resizable windows request a minimum logical
size of 640 x 420.

## Cursors

`set_cursor` maps `ui.Cursor_Kind` to native
`wp_cursor_shape_manager_v1` shapes (bound at version 1;
device created lazily on first pointer enter, shapes sent
with the enter serial, flushed immediately, deduplicated
per shape+serial, re-sent on reentry). Without the
protocol, procedural shm cursor surfaces (arrow, hand, text,
grab and resize arrows drawn in `cursor_draw_linux.odin`)
are used. Undecorated edge/title overrides win over the UI
kind; native shapes have priority where supported.

## Platforms

Linux/Wayland is the real implementation (`host_linux.odin`,
`wire_linux.odin`, `input_linux.odin`, `pools_linux.odin`,
`protocol_linux.odin`, `cursor_linux.odin`, `cursor_draw_linux.odin`, `toplevel_linux.odin`).
Other targets build `host_stub.odin` with the same API (including the window-control and cursor procs as no-op/false stubs): `open`
and `present` fail, `next` reports fatal, `close` is a no-op.
Scale comes from fractional-scale (120ths) or the surface
preferred buffer scale, falling back to 120 (1x) when neither is
advertised.
