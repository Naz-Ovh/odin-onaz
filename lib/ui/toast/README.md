# onaz:ui/toast

Portable transient notification bubbles for `onaz:ui` hosts.
No OS code, no `foreign`, no allocation, no dependencies beyond
`onaz:gfx/canvas`, `onaz:ui` types and `onaz:ui/theme`. The package
is imported only by hosts that use it.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/toast"

    // The caller owns the event loop and the clock:
    id := toast.push(&toasts, .Success, "Download complete",
                     now_ms, 0, "Open")
    // Expiry (or arm a one-shot timer from the deadline):
    if toast.tick(&toasts, now_ms) {
        // expired: invalidate the window
    }
    if deadline, armed := toast.next_deadline_ms(&toasts); armed {
        arm_timer(deadline - now_ms)
    }
    // Forward pointer events to the stack before the base UI:
    res := toast.input(&toasts, ev)
    if res.handled {
        // the click hit a toast button; res carries the id
    }
    // After painting the base UI, while any toast is live:
    toast.draw(&toasts, canvas, text_iface, th)

## Contract

- `Kind :: enum {Info, Success, Warning, Error}` and
  `Corner :: enum {Bottom_Right, Bottom_Left, Top_Right,
  Top_Left}` (`Bottom_Right` is the zero value).
- `MAX_TOASTS` (6) caps the stack; pushing past it evicts the
  oldest toast. `DEFAULT_DURATION_MS` (3500) is the lifetime
  when `duration_ms == 0`.
- `State{}` zero value is a valid empty stack in
  `Bottom_Right`. Set `state.corner` any time before a draw
  to re-anchor the stack. All procs are nil-safe.
- `push(s, kind, message, now_ms, duration_ms = 0,
  action = "") -> id` returns a unique non-zero id. Text is
  copied into fixed inline slot buffers (`MAX_MESSAGE` 128 /
  `MAX_ACTION` 32 bytes, truncated on a UTF-8 rune boundary),
  so stack-formatted strings are safe — no allocation, and
  the caller need not keep the source strings alive.
- `Item{id, kind, message, action, created_ms,
  duration_ms}` snapshots come from
  `item_at(s, idx) -> (Item, bool)` (oldest first); its
  strings view into the slot buffers and stay valid only
  until the next stack mutation.
- `dismiss(s, id) -> bool`, `clear(s)`, `count(s)`.
- `tick(s, now_ms) -> changed` expires toasts with
  `now_ms - created_ms >= duration`. A regressed clock never
  expires anything.
- `next_deadline_ms(s) -> (deadline_ms, armed)` reports the
  earliest expiry (saturating at `max(u64)`) for zero-polling
  host timers; `armed` is false on an empty stack.
- `input(s, ev) -> Result{handled, dismissed_id, action_id}`
  consumes only pointer events hitting a visible toast's
  action or dismiss `×` button in the last drawn geometry: a
  matched primary down/up pair on dismiss removes the toast
  (`dismissed_id`), on the action removes it too
  (`action_id`). Everything else — clicks outside the
  buttons, keys, the wheel — is not handled and never blocks
  the base UI. Any stack mutation invalidates the stored hit
  rects until the next draw.
- `cursor_kind(s)` reports `ui.Cursor_Kind.Pointer` over a
  button at the last tracked pointer position, else
  `.Default`.
- `draw(s, canvas, text_iface, theme) -> bool` paints the
  stack oldest-first away from `s.corner` with an 8px gap
  and a 12px edge margin, stores the hit rects, and returns
  false when the stack is empty or the inputs are unusable.

## Behaviour notes

- Painting is flat Precision Compact: `theme.surface` fill,
  crisp 1px border tinted by kind (`theme.accent` Success,
  `theme.danger_border`/`danger_text` Error, a fixed subtle
  amber `WARNING_BORDER` Warning, neutral `theme.border`
  Info), darker bottom tone, theme radius, compact padding.
  The action button is a primary accent button (bold label);
  the dismiss `×` is muted, brightening on hover/press.
- Card width sizes to the message and action (capped at
  320px and by the canvas minus margins; overlong messages
  clip in the text draw). Placement saturates before
  clamping, so a stack taller than the canvas stays
  on-canvas (later cards clamp over earlier ones).

## Tests

Headless with a fake text interface and scripted clocks:
`odin test . -collection:onaz=../..` from this directory with
the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.