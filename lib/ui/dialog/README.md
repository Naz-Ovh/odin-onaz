# onaz:ui/dialog

Portable arbitrary-content dialog frames for `onaz:ui` hosts: a
centred panel with a title bar (optional `×` close button), an
optional modal backdrop wash, and an optional primary/secondary
footer, around a caller-filled content rect. No OS code, no
`foreign`, no allocation, no dependencies beyond `onaz:gfx/canvas`,
`onaz:ui` and `onaz:ui/theme`.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/dialog"

    dlg_cfg := dialog.Config{
        title = "Settings", modal = true, dismiss_on_backdrop = true,
        show_close = true,
        primary_label = "OK", secondary_label = "Cancel",
    }
    dialog.open(&dlg, dlg_cfg)
    // per frame, after repainting the base UI:
    res := dialog.input(&dlg, ev)          // before base UI
    if res.handled { /* consumed: skip base dispatch */ }
    content, ok := dialog.draw_frame(&dlg, surface, dlg_cfg, text, th)
    if ok { /* draw inner controls inside content */ }

## Contract

- `Config{title, width, height, modal, dismiss_on_backdrop,
  show_close, primary_label, secondary_label, danger_primary, scale}`:
  pass `scale = ui.scale_of(c)`. `0` takes the scale of a context bound with
  `bind_context`, else 1000.
  `width`/`height <= 0` use 360x260, clamped to the canvas minus
  an 8px edge margin. `show_close` adds a compact `×` button at
  the header's right edge. Non-empty `primary_label`/
  `secondary_label` paint footer buttons (secondary left of
  primary, both at the right inset); `danger_primary` paints the
  primary with `theme.danger_*` tokens instead of `accent`
  (unset danger tokens fall back to surface/text/border, as for
  `onaz:ui` Danger buttons). Strings are borrowed — keep them
  valid until the next open/layout/draw_frame.
- `State{}` zero value is a valid closed state. All procs are
  nil-safe. `open(s, cfg)` resets; `close(s)` dismisses silently;
  `is_open(s)` reports state.
- `layout(s, canvas_w, canvas_h, cfg, text, th) -> (content, ok)`
  computes the centred panel (header, content, footer) without
  painting and stores it for hit-testing. Caller content
  painted into that rect BEFORE `draw_frame` stays visible:
  the panel surface and the modal backdrop wash are filled
  around the content rect (in clipped strips), never over
  it, so the `layout -> paint content -> draw_frame` pattern
  works as well as painting after `draw_frame` returns the
  rect. `draw_frame(s, canvas,
  cfg, text, th) -> (content, ok)` does the same and paints:
  modal backdrop wash (one composite, excluding the panel),
  flat panel, centred
  title, optional `×`, header/footer rules, footer buttons.
  Both return the exact content rect for an inner `ui.Context`
  or custom controls. `bounds(s)`/`content_rect(s)` return the
  last laid-out rects (zero when closed/undrawn). Layout tolerates
  a nil text iface (theme-font fallback metrics); draw_frame
  requires one.
- `input(s, ev) -> Result{handled, closed, action, button, clicks}` with
  `Action{None, Primary, Secondary, Close, Escape, Backdrop}`:
  Escape closes (`.Escape`); a backdrop Pointer_Down closes
  (`.Backdrop`) only when `modal && dismiss_on_backdrop`;
  `×`/footer buttons activate on a matched primary-or-right
  down/up pair on the same target (`button`/`clicks` on the
  closing result name that press; 0/1 for keyboard). `closed`
  fires exactly once. When modal,
  every pointer/wheel event outside content is consumed (no
  click-through); events inside content return `handled=false`
  for forwarding to inner controls. Modeless dialogs consume only
  the panel; outside events pass through. Tab cycles keyboard
  focus (Close, Secondary, Primary; initial focus Primary) and
  Enter/Space activate the focused button; other keys, key
  releases, `Text_Input` and `Cancel` are never consumed, so
  inner controls keep their input. `cursor_kind(s)` is Pointer
  over `×`/footer buttons, else Default. Optional
  `bind_context(s, ctx, root)` ties the dialog to a `ui.Context`
  subtree (root from `ui.handle_of_id`): opening a modal dialog
  then traps Tab inside that subtree (`ui.push_modal`) and
  closing restores the pre-dialog focus; unbound dialogs behave
  exactly as before.
- Painting uses the theme tokens: dialog panel, 1px border,
  theme radius and shadow, header/footer rules, hover/press
  fills and a 2px focus ring.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=../..` from this directory with the
standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
