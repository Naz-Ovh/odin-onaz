# Onaz

This directory is the root of the `onaz` Odin collection. Use it in place
or copy it into another project. Keep the directory structure so sibling
imports resolve. The application chooses the packages it uses.

## Try the native UI

From this directory on a Linux Wayland desktop, run:

```sh
just playground
just playground text-field
just playground select
just playground toggle
just playground radio
just playground slider
just playground separator
just playground context-menu
just playground tooltip
just playground button-group
just playground container
just playground card
just playground group-box
just playground grid
just playground tabs
just playground split-pane
just playground icon-button
just playground image
just playground center
just playground stack
just playground toast
just playground list
just playground table
just playground dialog
just playground --list
```

The [playground](playground/README.md) uses the same widgets as an app.
Change properties, try Tab and Space, switch between light and dark,
then reset the example. The window host is separate from the library:
applications using `onaz:ui` do not import the inspector.

## Use from another project

Save this as `main.odin` in an empty directory.

```odin
package main

import "onaz:canvas"

main :: proc() {
	pixels: [64]u32
	c := canvas.canvas_make(pixels[:], 8, 8, 8)
	dirty: [4]canvas.Rect
	d: canvas.Damage
	assert(canvas.damage_init(&d, dirty[:], 8, 8) == .None)
	assert(canvas.damage_add(&d, {2, 2, 4, 4}) == .None)
	for r in canvas.damage_rects(&d) {
		canvas.fill_rect(&c, r, canvas.rgba(20, 80, 200, 255))
	}
	assert(pixels[0] == 0 && pixels[18] != 0)
}
```

Run `odin run . -collection:onaz=/path/to/odin-onaz` from that directory.
Only applications using [js](js/README.md) need to prepare its native
archive on Linux. Platform support varies by package.

## Package index

| Area | Packages |
| --- | --- |
| Interface | [ui](ui/) lays out, handles input and paints widgets into caller-owned pixels. [ui/theme](ui/theme/) supplies light and dark defaults. [ui/overlay](ui/overlay/) provides action menus, selection lists, popovers and modal prompts. [ui/tooltip](ui/tooltip/) provides hover/focus tooltips. [ui/toast](ui/toast/) provides transient notification bubbles. [ui/dialog](ui/dialog/) provides centred dialog frames around caller-filled content; virtualized lists and tables live in `ui`. |
| Jobs | [task](task/) runs bounded batches on the calling thread and delivers results, progress and cancellation. |
| Drawing and windows | [canvas](canvas/) draws shapes, images and icons and tracks redraw regions. [text](text/) groups text runs and provides Linux shaping. [platform](platform/) tracks frame ownership. [mu_render](mu_render/) draws microui commands. |
| Desktop protocols | [wayland](wayland/), [dbus](dbus/) and [xkb](xkb/) handle display, bus and keyboard communication. |
| Networking | [http](http/), [netdial](netdial/), [tls12](tls12/) and [portmap](portmap/) provide HTTP, connection setup, TLS fallback and port mapping. |
| BitTorrent | [bencode](bencode/), [tracker](tracker/) and [dht](dht/) handle metadata and peer discovery. |
| Media | [detect](detect/), [youtube](youtube/) and [mux](mux/) identify, resolve and package media. |
| Utilities | [applog](applog/), [batch](batch/), [i18n](i18n/) and [js](js/) provide logging, URL expansion, translation and JavaScript execution. |

## Development

Each package has one responsibility. It can use Odin's built-ins, stable
`vendor:` packages and its siblings via `onaz:`. Application code belongs
in the consuming project. Callers control memory and handle errors.

From the Onaz repository root, run `odin test canvas -collection:onaz=.`
for the drawing example and tests. Run `odin test text -collection:onaz=.`
to test a package that imports canvas.
Live network tests require explicit opt-in.
