# onaz:mu_render

Draws `vendor:microui` command lists onto a `onaz:canvas`, with text
through `onaz:text`. This is the one package allowed to import
`vendor:microui` (the T1 brief sanctions it for exactly this glue).

Import as `import "onaz:mu_render"` with `-collection:onaz=packages`.

## API

- `Font_Style{engine, px, scale120}` is the microui `Font` handle
  (a rawptr), created by `make_font(engine, px, scale120, allocator)`
  in the caller's window arena. A nil engine uses fallback metrics
  (useful in tests).
- `text_width` / `text_height` match microui's context callbacks
  exactly; assign them to `ctx.text_width` / `ctx.text_height`.
  Measurement has a one-entry per-style cache keyed by string identity,
  content hash, and pixel size.
- `draw(ctx, canvas)` replays commands: clip commands intersect the
  canvas bounds (no out-of-bounds writes), rects fill, text draws with
  ellipsis truncation, icons become placeholder strokes.
- `draw_frame` replaces microui's square frame with a rounded one
  (emitted as strip rects, since microui rect commands are square);
  assign it to `ctx.draw_frame`.
- `to_canvas(mu.Color)` converts straight-alpha to premultiplied;
  `scale_of(scale120, logical)` converts logical to device pixels.