# onaz:ui/color_picker

Portable ImGui-style HSV color picker for `onaz:ui` hosts: a
Hue wheel (outer ring) enclosing a rotating equilateral
Saturation x Value triangle, an optional slim vertical
rounded Alpha pill bar, and a minimalist footer (split
current/previous preview pill, hex and RGBA readouts,
optional preset swatches). No OS code, no `foreign`, no
allocation.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/color_picker"

    picker_cfg := color_picker.Config{
        bounds = canvas.Rect{x = 8, y = 8, w = 260, h = 220},
        show_alpha = true, show_swatches = true,
    }
    color_picker.init(&picker, initial)
    // per frame: forward events before the base UI, then paint
    res := color_picker.input(&picker, ev, picker_cfg)
    if res.handled { /* consumed */ }
    if res.changed { chosen = color_picker.color(&picker) }
    color_picker.draw(&picker, canvas, picker_cfg, text, th)

## Geometry

- **Hue wheel**: outer ring (thickness ~15% of the outer
  radius, at least 10px when there is room) with smooth 1px
  antialiased rims. `atan2(dy, dx)` around the wheel center
  maps to hue in [0, 360). The thumb sits on the ring
  mid-radius at the current hue, filled with the pure hue
  inside crisp white + subtle dark outline rings.
- **Rotating SV triangle**: inscribed inside the ring with
  a small breathing gap. Vertices rotate with the hue:
  pure hue at the hue angle, white at +120 degrees, black
  at +240 degrees. Exact barycentric math: forward
  `w_h = s*v`, `w_w = (1-s)*v`, `w_b = 1-v`; inverse
  projects the point onto the nearest edge/vertex when
  dragged outside, then `v = w_h + w_w`, `s = w_h / v`.
  Edges are antialiased by signed distance. The circular
  reticle shows the current opaque color with white + dark
  rings, readable over white, black and saturated hues.
- **Alpha pill** (when `show_alpha`): slim 14px vertical
  pill, fully rounded ends, same height as the wheel,
  checkerboard under a top-opaque to bottom-transparent
  gradient, 1px theme border, circular knob at
  `(1 - a) * height`.
- **Footer**: split rounded preview pill (current left,
  original right, over a checkerboard; clicking the right
  half restores the original), `#RRGGBB` / `#RRGGBBAA`
  hex readout, muted RGBA readout, and optional rounded
  preset swatches (accent ring on the active/hovered one).

All painting composites in premultiplied space
(`canvas.Color` is premultiplied ARGB), so antialiased
edges blend cleanly over light and dark surfaces.

## Contract

- `HSVA{h, s, v, a}`: `h` in [0, 360), `s/v/a` in [0, 1]
  (values wrap/clamp on conversion). `hsva_to_color`
  returns a premultiplied `canvas.Color`. `color_to_hsva`
  un-premultiplies first. `format_hex(c, show_alpha, buf)`
  writes `#RRGGBB` / `#RRGGBBAA` of the straight color
  into the caller buffer (zero alloc; `""` when too small).
- `Config{bounds, show_alpha, show_swatches, presets,
  disabled}`: bounds is the picker rect. Non-empty
  `presets` (at most `MAX_PRESETS` = 32) fill the preset
  row; empty with `show_swatches` uses the built-in
  `BUILTIN_PRESETS` 8-color palette. `disabled` ignores
  all input and paints dimmed.
- `State{}` zero value is valid (transparent black).
  `init(s, initial)` sets `hsva` + `original` and clears
  interaction. `color(s)` / `set_color(s, c)` (the latter
  preserving hue for grey/white/black picks) are nil-safe.
- `input(s, ev, cfg) -> Result{changed, handled}`: clicks
  on the wheel ring, inside the SV triangle, or on the
  Alpha pill capture that drag until Pointer_Up. Hue drags
  follow the pointer angle anywhere; SV drags clamp to the
  triangle edges/vertices; Alpha clamps to [0, 1]. Preset
  swatches and the previous (right) half of the preview
  pill activate on Pointer_Down — the previous half
  restores `original` exactly. Arrow keys nudge S/V by
  0.01 (0.1 with Shift) while focused (focus follows any
  picker press); other input is not consumed.
  `cursor_kind(s, cfg)` is Pointer over the ring/triangle/
  Alpha pill/preview/presets (and anywhere mid-drag), else
  Default.
- `draw(s, canvas, cfg, text, th) -> bool` lays out inside
  `cfg.bounds` (readout drops, then preview shrinks, on
  short bounds; false when no wheel fits or text/canvas
  are unusable), stores the geometry in `s.geom` (with
  `wheel` the wheel square; legacy `sv`/`hue` alias it,
  and `cx`/`cy`/`r_outer`/`r_inner`/`r_tri` give the
  wheel center and radii), and paints the wheel, triangle,
  Alpha pill, preview pill, hex/RGBA readout and preset
  swatches respecting `canvas.clip`.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=../..` from this directory
with the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
