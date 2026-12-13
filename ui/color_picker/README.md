# onaz:ui/color_picker

Portable ImGui-style HSV color picker for `onaz:ui` hosts: a
Saturation x Value gradient square with a draggable circular
reticle, a vertical Hue bar, an optional vertical Alpha bar
over a checkerboard, a split current/previous preview swatch
with hex and RGBA readouts, and an optional preset row. No OS
code, no `foreign`, no allocation.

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

## Contract

- `HSVA{h, s, v, a}`: `h` in [0, 360), `s/v/a` in [0, 1] (values
  wrap/clamp on conversion). `hsva_to_color` returns a
  premultiplied `canvas.Color` — `canvas.Color` is
  premultiplied ARGB, so opaque colors are exact straight
  ARGB and `canvas.rgba` does the premultiplication.
  `color_to_hsva` un-premultiplies first. `format_hex(c,
  show_alpha, buf) -> string` writes `#RRGGBB` /
  `#RRGGBBAA` of the straight color into the caller buffer
  (zero alloc; `""` when the buffer is too small).
- `Config{bounds, show_alpha, show_swatches, presets,
  disabled}`: bounds is the picker rect. Non-empty
  `presets` (at most `MAX_PRESETS` = 32) fill the preset
  row; empty with `show_swatches` uses the built-in
  `BUILTIN_PRESETS` 8-color palette. `disabled` ignores
  all input and paints dimmed.
- `State{}` zero value is valid (transparent black). `init(s,
  initial)` sets `hsva` + `original` and clears
  interaction. `color(s)` / `set_color(s, c)` (the latter
  preserving hue for grey/white/black picks) are nil-safe.
- `input(s, ev, cfg) -> Result{changed, handled}`: SV/Hue/
  Alpha drags capture on Pointer_Down and clamp to 0..1 /
  0..360 even when the pointer leaves the rect during the
  drag. Preset swatches and the previous (right) half of the
  preview swatch activate on Pointer_Down — the previous
  half restores `original` exactly. Arrow keys nudge S/V
  by 0.01 (0.1 with Shift) while focused (focus follows any
  picker press); other input is not consumed.
  `cursor_kind(s, cfg)` is Pointer over SV/Hue/Alpha/
  preview/presets (and anywhere mid-drag), else Default.
- `draw(s, canvas, cfg, text, th) -> bool` lays out inside
  `cfg.bounds` (readout drops, then preview shrinks, on
  short bounds; false when no SV square fits or text/canvas
  are unusable), stores the geometry in `s.geom`, and
  paints pixel-by-pixel SV + Hue/Alpha bars respecting
  `canvas.clip`, the double-ring reticle, split preview
  over a checkerboard, hex/RGBA readout and preset swatches
  with crisp Precision Compact 1px borders.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=../..` from this directory with
the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
