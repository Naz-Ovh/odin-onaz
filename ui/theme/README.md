# onaz:ui/theme

Portable colour and metric tokens for the headless `onaz:ui` core
(M0). No OS code, no `foreign`, no dependencies beyond `onaz:canvas`.
The caller owns the `Theme` value; the host owns light/dark and
accent preferences and applies overrides after `init`.

    import "onaz:ui/theme"

    th: theme.Theme
    theme.init(&th) // built-in light defaults; use init_dark for dark
    // th.accent = ... // host overrides on top

## Contract

- `Theme`: colour fields `bg, surface, text, muted, accent,
  accent_text, border, hover, pressed, focus, selection, track,
  thumb, disabled` as premultiplied `canvas.Color`; size fields
  `font_size, pad, gap, radius, focus_ring_w, scrollbar_w` as `i32`
  logical pixels. No widget hard-codes a colour or size.
- `init(^Theme)`: fills light defaults, overwriting any previous
  value; nil is a no-op.
- `init_dark(^Theme)`: same metrics, dark colours; nil is a no-op.
- `valid(^Theme) -> bool`: non-nil, every colour a visible
  premultiplied colour (alpha > 0, channels <= alpha), and metrics
  in bounds: `font_size` 8..128, `pad`/`gap` 0..128, `radius` 0..64,
  `focus_ring_w` 1..16, `scrollbar_w` 1..64. The zero `Theme` is
  invalid. Palette values are adapted from the app theme in
  `src/ui/theme.odin` (light/dark token values only, no microui types).
