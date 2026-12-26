# onaz:gfx/display_list

Retained drawing commands for `onaz:gfx/canvas`. Each frame records
small commands, compares them with the last painted frame, reports the
exact changed area into `canvas.Damage`, and paints only that area.
The same commands are the basis for a future GPU renderer.

Import as `import "onaz:gfx/display_list"` with `-collection:onaz=lib`.
The package imports only `onaz:gfx/canvas` and Odin's core library; it
has no OS calls and compiles for `linux_amd64`, `windows_amd64`,
`darwin_arm64` and `js_wasm32`.

## Frame life

1. `init(&list, allocator)` once; `destroy(&list)` releases all storage.
2. `begin(&list, width, height)` starts a frame. The previous committed
   frame is kept intact.
3. Record with canvas-like calls: `fill_rect(&list, rect, color)`,
   `fill_rounded_rect`, `stroke_line`, `draw_icon`, `blit_scaled_rounded`,
   `text`, `custom`, and so on. `push_clip` / `pop_clip` and
   `push_layer` / `pop_layer` bracket clipped or scrolled commands.
4. `changed(&list, &damage)` compares the recorded frame with the last
   committed frame and adds changed rectangles to `damage`. The caller
   may add more rectangles of its own.
5. `paint(&list, &canvas, rects, text_proc, text_user)` draws the
   recorded frame inside `rects`.
6. `commit(&list)` makes the recorded frame the new last painted frame.

A frame that is not committed (for example cancelled) leaves the last
committed frame in place, so the next frame compares against that one.
`commit` ignores a frame whose recording failed or whose `paint`
failed, keeping the last painted frame.

## Example

```odin
package main

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"

main :: proc() {
	pixels: [64 * 48]u32
	c := canvas.canvas_make(pixels[:], 64, 48, 64)
	store: [16]canvas.Rect
	damage: canvas.Damage
	assert(canvas.damage_init(&damage, store[:], 64, 48) == .None)

	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)

	dl.begin(&list, 64, 48)
	dl.fill_rect(&list, {0, 0, 64, 48}, canvas.rgba(20, 24, 32, 255))
	dl.fill_rect(&list, {8, 8, 20, 12}, canvas.rgba(220, 80, 60, 255))
	assert(dl.changed(&list, &damage) == .None)
	assert(dl.paint(&list, &c, canvas.damage_rects(&damage)) == .None)
	dl.commit(&list)
}
```

## Rules

- **Pixels.** Painting the changed rectangles over the old picture
  gives the same pixels as painting the whole frame new. `paint` calls
  the canvas procedures, so a full paint equals calling them directly.
  When no opaque command covers a paint rectangle, `paint` clears that
  rectangle to transparent before replaying commands; when an opaque
  command does cover it, `paint` starts at the last such command and
  skips everything hidden below it. Painting skips commands outside the
  rectangle and clips each command to its own bounds as well as its
  stored clip. If `paint` touches the canvas and no `commit` follows,
  the next `changed` reports the whole surface.
- **Commands.** Shape, icon, rounded-image, line-icon (stroked path with
  scale), shadow, text, `clear` and `custom` commands are recorded. Recording
  procedure names and parameter order match the canvas procedures, with
  an optional `version: u64` appended to the image calls.
- **Text.** `text` copies the string and stores position, colour, maximum
  width, opaque 64-bit font value and caller-supplied bounds. `paint`
  invokes the supplied `Text_Proc` plus `rawptr` for each visible text
  command; its bounds must include marks outside the nominal box (for
  example tall Bangla marks).
- **Custom.** `custom(list, bounds, version, draw, user)` stores an app
  callback and version. `paint` calls `draw(user, canvas, rect)` with
  the translated rectangle and the canvas clipped to the command's clip;
  the callback must honour the clip. A new version reports a change.
- **Clips.** Every stored command carries its final clip rectangle and
  can be painted alone. A command fully clipped away is not stored.
  `push_clip` / `pop_clip` and `push_layer` / `pop_layer` share one
  stack; an unbalanced close or a pop of the wrong kind returns
  `Error.Unbalanced` from `changed` and forces a full repaint.
- **Opacity.** `push_opacity(list, opacity)` / `pop_opacity` fade a group
  of commands (255 = unchanged). They share the stack with clips and
  layers, nest and multiply. `pop_opacity` scales the colour of each
  command recorded in the group, so there is no offscreen layer: two
  overlapping commands in a group show through each other. `Clear`,
  `Image` and `Custom` commands keep their own opacity. Colour glyphs
  (emoji) ignore the text colour, so they stay opaque until the group
  reaches opacity 0.
- **Layers.** `push_layer(list, key, rect, offset)` makes `rect` clipped
  to the current clip the visible area; commands inside store
  content-space coordinates, and `offset` translates them only when
  painting. Every rectangle passed to the list (`fill_rect`, text
  bounds, `push_clip`, and a nested `push_layer`) is in the coordinates
  of the current layer; `push_clip` and `push_layer` shift their
  rectangle by the current layer offset with checked i64 arithmetic to
  get the screen clip. Layer offset is excluded from the content hash,
  so equal content can be detected when scrolling is added later. In
  this version, changing a layer's offset marks its whole visible area
  changed.
- **Images.** Image pixels remain caller-owned until `commit` of the
  next frame. Pointer, dimensions, stride and version identify an image;
  changing the version reports a change even when the pointer is the
  same. Pixels are not copied.
- **Bounds.** Shape bounds include antialiasing, line ends and joins.
  Non-finite or huge coordinates use conservative bounds; NaN and huge
  inputs do not crash or leave stale pixels.
- **Matching and hashes.** Every command has a 64-bit hash over its
  pixel-affecting fields, clip and copied data, excluding layer offset
  and storage locators. A 64-bit hash can collide, so equal hashes are
  followed by a byte comparison of the command record and copied data;
  a collision therefore costs a compare, never a wrong picture. Frames
  are compared in order: matching commands (an order-preserving
  subsequence) cover the same pixels, and the bounds of all unmatched
  old and new commands form the changed area. Unchanged frames take a
  whole-frame fast path. Insertions, removals, moves and swaps match the
  surrounding commands instead of damaging the whole screen.
- **Storage and errors.** Storage is flat reusable arrays owned by the
  list from the `init` allocator. A repeated frame of equal or smaller
  size allocates nothing. Out of memory is returned from `changed`
  (`Error.Out_Of_Memory`, after adding the full surface to damage) or
  from `paint` (`Error.Out_Of_Memory`, before drawing anything), never a
  crash. Plain-shape command storage stays under 64 bytes per command
  for both frames together, excluding strings and points.
