# onaz:ui/theme

Portable colour and metric tokens for the headless `onaz:ui` core
(M0). No OS code, no `foreign`, no dependencies beyond `onaz:gfx/canvas`.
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
  logical pixels. No widget hard-codes a colour or size. Two
  optional colour fields are appended at the end:
  `border_bottom` (crisp 1px border's darker bottom tone),
  `disabled_bg` (disabled fill, distinct from the disabled ink), and
  `danger_bg`/`danger_text`/`danger_border` (the Danger button's
  light-red fill, deep-red ink and red-tinted 1px border in light;
  dark-red surface, bright-red ink and muted red border in dark),
  plus the UIS refresh tokens: `surface_2`, `chrome`, `raised`,
  `faint`, `accent_hover`/`accent_ink`/`accent_stroke`/
  `accent_weak`/`accent_sel`, `line_strong`, `grid_line`,
  `success`/`warning`/`danger`, per-type tile colours
  (`tile_folder`...`tile_general`), `radius_s`/`radius_m`/
  `radius_l`/`window_radius` and the type scale
  `type_title`/`type_row`/`type_muted`/`type_upper`, plus
  `control_outline` (the identifying stroke for unchecked
  checkbox/radio boxes, the off toggle track/knob, the slider
  thumb and floating panel edges; `control_outline_of` falls
  back to `border_bottom`, then `border`). Light
  `control_outline` is the shipped `border_bottom` tone; dark
  is `#7D8894`, meeting 3:1 against the dark surfaces it sits
  on (WCAG 1.4.11, asserted in ui/dark_contrast_test.odin).
  Dark `thumb` is the same tone and dark `surface_2` is
  `#222933` (a subtle step from `surface`, not a near-black
  slab). See tokens.odin accessors and `set_accent`.
  `set_accent` also derives `accent_text` via `on_accent_ink`
  (white or black, whichever contrasts more against the accent;
  `contrast_ratio` is the WCAG ratio), so text on an accent
  fill meets 4.5:1 for opaque accents. Zero means unset and paint falls back to
  `border`/`surface`/`text`. `valid`
  accepts unset optionals and rejects set-but-invalid ones, so
  themes built before them stay valid.
- `init(^Theme)`: fills light defaults, overwriting any previous
  value; nil is a no-op.
- `init_dark(^Theme)`: same metrics, dark colours; nil is a no-op.
- `valid(^Theme) -> bool`: non-nil, every colour a visible
  premultiplied colour (alpha > 0, channels <= alpha), and metrics
  in bounds: `font_size` 8..128, `pad`/`gap` 0..128, `radius` 0..64,
  `focus_ring_w` 1..16, `scrollbar_w` 1..64. The scrollbar width sets
  the hit area (default 12px); the visible rail and thumb use half
  that width, rounded up. The zero `Theme` is
  invalid. Built-in defaults are the one shared Precision Compact
  skin for light and dark: `font_size` 13, `pad` 8 (leaves use
  half, 4px, vertically), default spacing `gap` 6, near-square
  `radius` 2. Accent is deep emerald `#087B47` with white ink in
  light and bright green `#49D68B` with dark ink in dark; focus,
  selection, progress and the checked box derive from `accent`/`focus`
  so a host override recolours every accent use. All tokens stay
  caller-overridable after `init`/`init_dark`.

## Browser (js_wasm32) builds

Production `js_wasm32` consumers link against this package and
`onaz:gfx/canvas` directly. The `*_test.odin` files in both
packages import `core:testing`, which pulls `core:os`
(unsupported on js/wasm in the current Odin stdlib), so a js build
type-check fails on test-only code. Each test file therefore starts
with `#+build !js`: excluded on the js target only, included
and run normally on linux/windows/darwin/wasi (`odin test`).
There is no test-only build tag in this Odin (`#+build test` is
an invalid platform tag). Future onaz packages whose tests import
`core:testing` should use the same first line. Verified:
`odin build <consumer> -target:js_wasm32 -collection:onaz=packages/onaz -o:speed`
passes against the repo tree; `odin test` on linux runs the full
canvas and theme suites unchanged.
