# onaz:ui/color_picker

Portable ImGui-style HSV color picker for `onaz:ui` hosts: a
Hue wheel (outer ring) enclosing a rotating equilateral
Saturation x Value triangle, an optional slim vertical
rounded Alpha pill bar, and a minimalist footer (single
current-color chip, hex and RGBA readouts, optional preset
swatches in 2 rows). The picker lays out inside its bounds
with 16px padding on every side and the wheel+alpha assembly
centered, and it can float as an anchored popover over a
Color Preview Button. No OS code, no `foreign`, no
allocation.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/color_picker"

    picker_cfg := color_picker.Config{
        bounds = canvas.Rect{x = 8, y = 8, w = 260, h = 220},
        show_alpha = true, show_swatches = true,
        scale = ui.scale_of(c),
    }
    color_picker.init(&picker, initial)
    // per frame: forward events before the base UI, then paint
    res := color_picker.input(&picker, ev, picker_cfg)
    if res.handled { /* consumed */ }
    if res.changed { chosen = color_picker.color(&picker) }
    color_picker.draw(&picker, surface, picker_cfg, text, th)

Floating popover over a preview button instead:

    color_picker.open_popover(&picker) // on button click
    // per frame, while is_popover_open(&picker):
    res, closed := color_picker.input_popover(&picker, ev, picker_cfg)
    if closed { /* outside click or Escape */ }
    color_picker.draw_popover(&picker, canvas, button_rect, picker_cfg, text, th)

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
- **Padding**: every element sits inside the bounds inset
  by `PAD` = 16px on all sides (the padding shrinks only on
  bounds too small for 16px plus a minimum wheel), so the
  wheel, the Alpha knob at `a = 0/1`, the text and the
  swatches never touch the panel border. The
  `(wheel + gap + alpha)` assembly is centered horizontally
  inside the padded rect.
- **Footer**: a single rounded 18px current-color chip
  (radius 4, over a checkerboard, 1px theme border) beside
  the `#RRGGBB` / `#RRGGBBAA` hex readout, a muted RGBA
  readout under it, and optional rounded preset swatches in
  2 rows of 8 (6px row/column gaps, accent ring on the
  active/hovered one).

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
  disabled, scale}`: pass `scale = ui.scale_of(c)` (`0` means
  1000). bounds is the picker rect in surface pixels. Non-empty
  `presets` (at most `MAX_PRESETS` = 32, laid out
  `SWATCH_COLS` = 8 per row) fill the preset rows; empty
  with `show_swatches` uses the built-in `BUILTIN_PRESETS`
  16-color palette (charcoal, slate, grey, white, red,
  orange, amber, yellow / green, emerald, teal, cyan, blue,
  indigo, violet, pink). `disabled` ignores all input and
  paints dimmed.
- `State{}` zero value is valid (transparent black).
  `init(s, initial)` sets `hsva` + `original` and clears
  interaction. `color(s)` / `set_color(s, c)` (the latter
  preserving hue for grey/white/black picks) are nil-safe.
- `input(s, ev, cfg) -> Result{changed, handled}`: clicks
  on the wheel ring, inside the SV triangle, or on the
  Alpha pill capture that drag until Pointer_Up. Hue drags
  follow the pointer angle anywhere; SV drags clamp to the
  triangle edges/vertices; Alpha clamps to [0, 1]. Preset
  swatches activate on Pointer_Down; the preview chip only
  takes focus. Arrow keys nudge S/V by 0.01 (0.1 with Shift)
  while focused (focus follows any picker press); other
  input is not consumed. `cursor_kind(s, cfg)` is Pointer
  over the ring/triangle/Alpha pill/preview/presets (and
  anywhere mid-drag), else Default. `Geom.prev` is a legacy
  field kept for existing callers and is always zero now
  (there is no previous-color half); `State.original` is
  still recorded by `init`.
- `draw(s, canvas, cfg, text, th) -> bool` lays out inside
  `cfg.bounds` (readout drops, then preview shrinks, on
  short bounds; false when no wheel fits or text/canvas
  are unusable), stores the geometry in `s.geom` (with
  `wheel` the wheel square; legacy `sv`/`hue` alias it,
  `inner_rect` the padded inner rect, and
  `cx`/`cy`/`r_outer`/`r_inner`/`r_tri` the wheel
  center and radii), and paints the wheel, triangle,
  Alpha pill, preview chip, hex/RGBA readout and preset
  swatches respecting `canvas.clip`.
- Popover: `open_popover(s)` / `close_popover(s)` /
  `is_popover_open(s)` manage the floating state (all
  nil-safe; `init` closes it). `draw_popover(s, canvas,
  anchor, cfg, text, th) -> bool` computes a ~276x320 panel
  anchored below `anchor` (flipping above it at the canvas
  bottom), clamped inside the canvas with a 12px margin,
  paints the panel surface + 1px border + darker bottom
  edge, then draws the picker centered inside; it returns
  false when closed. `popover_bounds(s)` is that panel rect
  (zero when closed or not yet drawn). `input_popover(s, ev,
  cfg) -> (Result, closed)`: Escape or an outside
  Pointer_Down closes (consumed, `closed` exactly once);
  everything else forwards to `input` with
  `cfg.bounds = popover_bounds(s)`, so active drags keep
  tracking outside the panel until Pointer_Up. Paint the
  popover after the base UI and forward events to it before
  the base UI while it is open.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=../..` from this directory
with the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
