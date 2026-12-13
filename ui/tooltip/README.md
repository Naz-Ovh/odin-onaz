# onaz:ui/tooltip

Portable hover/focus tooltips for `onaz:ui` hosts. No OS code,
no `foreign`, no allocation, no dependencies beyond
`onaz:gfx/canvas`, `onaz:ui` types and `onaz:ui/theme`. The package
is imported only by hosts that use it.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/tooltip"

    // Each frame while a control is hovered/focused:
    tooltip.arm(&tip, trigger_rect, "Download again",
                now_ms)
    if tooltip.tick(&tip, now_ms) {
        // just became visible: invalidate the window
    }
    // Event-driven hosts may instead wait for the deadline:
    if deadline, armed := tooltip.next_deadline_ms(&tip); armed {
        arm_timer(deadline - now_ms)
    }
    // Pointer/focus left:
    tooltip.hide(&tip)

    // After painting the base UI, while visible:
    tooltip.draw(&tip, canvas, tooltip.Config{
        text = "Download again", anchor = trigger_rect,
        side = .Top,
    }, text_iface, th)

## Contract

- `Side :: enum {Auto, Top, Bottom, Left, Right}`; `Auto`
  (the zero value) prefers `Top`.
- `Config{text, anchor, side, delay_ms, max_width}` is
  supplied on every `draw`. `text` and `anchor` are borrowed
  — keep them valid until the next `arm`/`draw`, as with
  `onaz:ui` widgets. `max_width <= 0` caps the panel at
  260px; timing is governed by `arm`, not `Config`.
- `State{}` zero value is a valid hidden state. All procs are
  nil-safe and allocation-free.
- `arm(s, anchor, text, now_ms, delay_ms = 0)` begins (or
  maintains) hover timing. Re-arming the same anchor+text
  keeps the original start, so calling it every frame while
  hovered is fine; a changed anchor or text resets the timer
  and hides a visible tooltip immediately. Empty text
  disarms. `delay_ms == 0` uses 250ms.
- `tick(s, now_ms) -> visible_changed` promotes the tooltip
  exactly once when `now_ms - armed_ms >= delay`. A clock
  reading earlier than the arm time (regression) never
  promotes.
- `hide(s) -> visible_changed` dismisses immediately and
  disarms; it reports true only when a tip was visible.
- `next_deadline_ms(s) -> (deadline_ms, armed)` reports when
  an armed-but-hidden tip fires, so hosts can arm a one-shot
  timer with zero polling. `armed` is false once visible.
- `is_visible(s)` reports visibility. `bounds(s)` returns
  the last drawn panel rect (zero when hidden/undrawn).
- `draw(s, canvas, cfg, text_iface, theme) -> bool` paints
  only while visible and stores bounds. Placement centres on
  the requested side of `cfg.anchor`, flips to the opposite
  side at the canvas edge (`Top` <-> `Bottom`,
  `Left` <-> `Right`; `Auto` prefers `Top`), then clamps
  inside an 8px edge margin so the panel never draws
  off-canvas.

## Behaviour notes

- Text is measured and drawn only through the caller's
  `ui.Text_Iface` (`measure`/`metrics`/`draw`). Explicit
  newlines break lines; other text word-wraps greedily to
  `max_width`, capped at `MAX_LINES` (6) lines and by the
  canvas height. A single word wider than the panel occupies
  its own line and is clipped by the text draw.
- Painting is flat Precision Compact: `theme.surface` fill,
  crisp 1px `theme.border` with the darker `border_bottom`
  tone on the bottom edge, 2px radius, compact 8px/4px
  padding, `theme.text` ink. No shadows, bevels or arrows.
- Placement arithmetic saturates (no signed overflow on
  extreme anchors) before clamping.

## Tests

Headless with a fake text interface and scripted clocks:
`odin test . -collection:onaz=../..` from this directory with
the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
