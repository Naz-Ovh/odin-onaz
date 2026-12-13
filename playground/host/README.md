# onaz:playground/host — native Linux Wayland window host

Standalone single-window host for the Onaz Playground inspector.
No FDM imports and no runtime helpers: the caller (the runner)
owns the loop, rendering, and layout. Import as
`import "onaz:playground/host"` with `-collection:onaz=packages/onaz`.

## API

| proc | meaning |
| --- | --- |
| `open(h, title, width, height) -> bool` | Connect, negotiate globals, create the toplevel, wait for the first configure. Uses `context.allocator` (freed by `close`). |
| `close(h)` | Release everything; safe on a zero `Host`. |
| `request_frame(h)` | Ask for one `Frame` delivery. |
| `next(h) -> (Event, bool)` | Block until input, a deliverable frame, or `Quit`. `false` is fatal: close the host. |
| `begin(h) -> (canvas.Canvas, bool)` | Acquire a buffer at canvas (device) pixel size for a full render. |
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
  Home, End) plus `Text_Input` for printable text. Space emits
  both: the core activates buttons on the key and inserts text on
  text input, ignoring each where it does not apply. Managed
  repeat uses a timerfd armed only while a key is held. Repeated
space is text-only (no repeated button/checkbox activation)
and Tab/Shift-Tab do not repeat; Backspace and arrows repeat.
- **Pointer:** enter/move/down/up in canvas pixels, wheel as
  canvas-pixel deltas (one detent = 120px per axis, accumulated
  across `wl_pointer.frame` batches). Leave emits `ui.Cancel`
  (never a synthesized up that could activate), after moving the
  reported position off-surface so hover clears.

## Window controls

The host requests server-side decorations when available. Otherwise,
drag the top-left title region (180 × 40 canvas pixels) to move the
window and the outer 8 pixels to resize. The inspector provides a
Close button. The minimum logical size is 640 × 420. The host does
not set a custom cursor.

## Platforms

Linux/Wayland is the real implementation (`host_linux.odin`,
`wire_linux.odin`, `input_linux.odin`, `pools_linux.odin`,
`protocol_linux.odin`).
Other targets build `host_stub.odin` with the same API: `open`
and `present` fail, `next` reports fatal, `close` is a no-op.
Scale comes from fractional-scale (120ths) or the surface
preferred buffer scale, falling back to 120 (1x) when neither is
advertised.
