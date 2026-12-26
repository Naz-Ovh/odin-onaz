# onaz:ui/text_bridge

Portable bridge from `onaz:ui.Text_Iface` to the real-font `onaz:gfx/text`
engines. The zero `Bridge` is valid and unloaded; `load` opens the regular
and bold faces, `iface` hands out the `ui.Text_Iface`, and `unload`
releases both engines and the cached paragraph layout.

    import text_bridge "onaz:ui/text_bridge"

    bridge: text_bridge.Bridge
    if err := text_bridge.load(&bridge); err != nil {
        // fontless or unsupported host: fail cleanly, never half-loaded
    }
    defer text_bridge.unload(&bridge)
    ctx_cfg.text = text_bridge.iface(&bridge)

## Contract

- `Bridge{}` is valid and unloaded; `load(b, allocator := context.allocator)`
  opens regular and bold-preferring engines (or returns the first
  `text.Error` after unloading both) and records `allocator` for the
  paragraph layout cache. Calling `load` on a loaded bridge is a no-op;
  `unload` releases everything and resets the bridge, including on the
  zero value.
- `iface(b)` returns `ui.Text_Iface` with `measure`, `draw`, `metrics`
  and the optional paragraph procs `layout`, `caret`, `offset_for_point`
  and `selection_rects`. `step_cluster` stays nil so ui falls back to
  its own grapheme
  cluster stepping.
- Measure/draw/metrics forward directly to `onaz:gfx/text` at the
  requested device-pixel `Text_Style`; a non-positive size falls back to
  13px. An explicit `weight` picks the bold face at 600 and above,
  otherwise `bold` does. Italic requests use the regular face (the text
  package has no italic engine). Glyph blending honours `canvas.clip`, so
  this bridge never resets the canvas clip.
- Paragraph calls share a one-entry cache keyed by text hash, length,
  style and paragraph options. Layouts are allocated with the bridge
  allocator, replaced on a miss, and freed on replace/unload; callers
  borrow them through the `Text_Iface` call and must not delete them.
- Mirrors `playground/` behaviour unchanged: ui measure/draw/metrics and
  paragraph layout/hit-testing are identical.

## Tests

Headless: `odin test lib/ui/text_bridge -collection:onaz=lib` with the
standard vet flags and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
Fontless hosts take the clean load-failure path.
