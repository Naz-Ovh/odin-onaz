# onaz:ui

A headless retained UI core. You call primitives each frame, and `ui` keeps the
tree, runs layout, hit-testing and focus, and paints into your
`onaz:gfx/canvas.Canvas`. It has no OS code and opens no window.

## Hello, world

Start with [`onaz:ui/app`](app/README.md). It opens the window, allocates the
memory and runs the loop.

```odin
package main

import "onaz:ui"
import "onaz:ui/app"
import "onaz:ui/text_bridge"
import "onaz:ui/theme"

hello :: proc(r: ^app.Runner, win: ^app.Window) -> ui.Error {
	ui.label(&win.ctx, "Hello, world!")
	return nil
}

main :: proc() {
	look: theme.Theme
	theme.init(&look)
	font: text_bridge.Bridge
	if text_bridge.load(&font) != nil { return }
	defer text_bridge.unload(&font)

	r: app.Runner
	cfg := app.Runner_Config{theme = &look, cb = {build = hello}}
	cfg.text = text_bridge.iface(&font)
	if !app.runner_init(&r, cfg, context.allocator) { return }
	defer app.runner_destroy(&r)

	win := app.open_window(&r, {title = "Hello", width = 480, height = 320})
	if win != nil { app.run(&r) }
}
```

Build with `-collection:onaz=lib`.

## Advanced: bring your own memory

Use `onaz:ui` alone when you already own the window or the renderer. It
allocates none of its storage, so you pass every buffer yourself.

```odin
package main

import "onaz:gfx/canvas"
import dl "onaz:gfx/display_list"
import ui "onaz:ui"
import theme "onaz:ui/theme"
import "onaz:ui/text_bridge"

main :: proc() {
	fonts: text_bridge.Bridge
	if text_bridge.load(&fonts) != nil { return }
	defer text_bridge.unload(&fonts)

	th: theme.Theme
	theme.init(&th)
	list: dl.List
	dl.init(&list)
	defer dl.destroy(&list)

	nodes: [256]ui.Node            // one per widget on screen
	strings_a, strings_b: [8192]u8 // widget text: this frame and the last one
	damage: [32]canvas.Rect        // areas to paint again
	pixels := make([]u32, 800 * 600) // the picture
	defer delete(pixels)

	ctx: ui.Context
	c := &ctx
	if ui.context_init(c, {
		nodes = nodes[:], strings_a = strings_a[:], strings_b = strings_b[:],
		damage = damage[:], display_list = &list, theme = &th,
		text = text_bridge.iface(&fonts),
	}) != nil { return }

	surface := canvas.canvas_make(pixels, 800, 600, 800)
	if ui.frame_begin(c, surface, 800, 600, 1000) != nil { return }
	ui.column(c, {pad = 12})
	clicked := ui.button(c, "Go", {kind = .Primary})
	ui.end(c)
	committed, _ := ui.frame_end(c)
	if committed && clicked { /* run the effect */ }

	if ui.context_needs_ack(c) {
		// Present the surface here.
		_ = ui.context_present_ack(c, true)
	}
}
```

## Guides

The pages under `docs/content/pages/` are the source. `onaz docs` serves the embedded catalog generated from them: run `just docs-gen` to regenerate it, then rebuild the `onaz` binary. Editing a page alone does not change what `onaz docs` prints until that regeneration and rebuild happen.

| Page | What it covers |
| --- | --- |
| `ui` | The call shape, a whole program, the default style |
| `ui-frame` | Storage, events, frames, errors, damage, ack, timers, text interface, shortcuts |
| `ui-theme` | Theme, `Style`, plain mode, motion |
| `ui-layout` | Containers, scrolling, tabs, split panes, settings rows |
| `ui-buttons` | Buttons, groups, segmented, chips, menu bar |
| `ui-inputs` | Text, numbers, choices, select, combo box, file picker |
| `ui-data` | List, table, tree, images, canvas, progress |
| `ui-overlays` | Menus, dialogs, toasts, tooltips, color picker |
| `ui-a11y` | Accessibility, focus, IME |
| `build-ui` | A complete panel |

## The call in short

```odin
package main

import "core:strings"
import ui "onaz:ui"

App :: struct {
	name:   strings.Builder,
	notify: bool,
	save:   bool,
}

screen :: proc(c: ^ui.Context, a: ^App) {
	ui.column(c, {gap = 8, pad = 12})
	ui.text_field(c, &a.name, {placeholder = "Name"})
	ui.checkbox(c, "Notify", &a.notify)
	if ui.button(c, "Save", {kind = .Primary}) { a.save = true }
	ui.end(c)
}
```

- The call location is the identity. Pass `key` for rows that can move.
- Values go in by pointer and the call returns `changed`. Actions return
  `clicked`.
- `frame_end` returns the first error, and `context_error_location` gives its
  place.
- Run effects only after a committed `frame_end`.

## Subpackages

| Package | What it is |
| --- | --- |
| [`theme`](theme/README.md) | Colour, size and motion tokens |
| `motion` | Easing curves and transition times |
| [`app`](app/README.md) | Window loop and frame helpers |
| [`text_bridge`](text_bridge/README.md) | `Text_Iface` over `onaz:gfx/text` |
| [`overlay`](overlay/README.md) | Menus, selects, popovers, popups |
| [`dialog`](dialog/README.md) | Dialog frames |
| [`toast`](toast/README.md) | Notifications |
| [`tooltip`](tooltip/README.md) | Hover hints |
| [`color_picker`](color_picker/README.md) | HSV picker |

## Default style

`theme.init` and `theme.init_dark` give the default look. The values are locked
in [`docs/design/final-style.md`](../../docs/design/final-style.md). Remove the
whole look with `theme.init_plain` or `theme.to_plain`, or from one primitive
with `style = ui.PLAIN`.

## Tests

The tests are headless, with a fake text interface and scripted events. Run
them with `odin test lib/ui -collection:onaz=lib` from the repository root.
