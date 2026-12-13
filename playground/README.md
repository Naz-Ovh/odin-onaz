# onaz playground launcher

Standalone executable that opens the component inspector
(`onaz:playground/inspector`) in the playground host window
(`onaz:playground/host`), with real fonts: `onaz:text` engines are
bridged into `onaz:ui.Text_Iface` (measure/draw/metrics, regular +
bold, glyph paint clipped by the canvas clip rect).

Linux Wayland first. On other hosts the text engine stub and the
host stub report unsupported and the launcher exits 1 with a clear
message; `just check-cross` still type-checks every target.

## Run (from packages/onaz)

~~~text
just playground                # button (default) window, 800x600
just playground checkbox       # any component below
just playground --titlebar native
just playground --titlebar custom --fixed-size
just playground --help         # usage
just playground --list         # component names
~~~

Components: `button` (default), `checkbox`, `text-field`,
`progress`, `label`, `scroll`, `row`, `column`, `dropdown`, `select`, `popover`, `popup`,
`toggle`, `radio`, `slider`, `separator`, `context-menu`, `tooltip` and
`button-group`. An unknown
component or option is refused (exit 2) with the valid list; no
shell is involved in parsing, so arguments cannot inject commands.

To check the pointer, run `just playground button`. Move from **Save changes**
to the **Label** field and then into empty space: hand → text cursor → arrow.
Tick **Disabled** and check that the disabled button no longer shows a hand.

## Menus and floating panels

- `just playground dropdown` opens the action menu example.
- `just playground select` lets you choose a value and see it retained.
- `just playground popover` shows information anchored to a control.
- `just playground popup` shows a modal confirmation inside the window.

Activate the example button, then use the pointer or keyboard. Escape
dismisses the panel. The [ui/overlay package](../ui/overlay/README.md) is
independent of the window host.

## Controls, context menu and tooltip

- `just playground button` has a **Rounded** selector in Properties: Default (theme radius), Full (pill) or Custom with per-corner TL/TR/BR/BL steppers in px. `just playground button-group` shows Left/Center/Right (Top/Middle/Bottom when Vertical) grouped buttons with one selected segment, plus Horizontal/Vertical, Rounded (Default/Full/Custom + corners) and Disabled controls.
- `just playground toggle` flips a switch and reports On/Off; `radio` picks one of three options; `slider` drags or takes arrow keys (enable Step 10 in Properties for snapped values); `separator` shows horizontal/vertical rules around a resizable spacer.
- `just playground context-menu` opens a right-aligned-shortcut menu via its **Open menu** button (keyboard accessible) or a right-button press inside the specimen area at the inspector level. Note the difference: the Linux host currently drops non-left buttons before queueing them (only `BUTTON_LEFT` is in the host protocol), so live right-clicks do not reach the inspector today and the trigger button is the way to open the menu in a real window. Tests send button 3 directly to the inspector, bypassing the host.
- `just playground tooltip` arms a hint on hover or focus of its button and shows the current side/delay behaviour in Properties. The default hover delay is 250ms. Each `draw` arms/ticks from the last committed hover/focus state (using a monotonic `core:time` clock, or a hand-advanced clock in tests); between frames the launcher queries `inspector.next_wake_ms` and blocks in `host.next_timeout` with that one-shot timeout (`-1`, indefinitely, when nothing is armed), so a stationary pointer promotes the tooltip at its deadline via a host `Timer` event and `inspector.tick_timers` — no extra mouse move and no polling.

## Window options

The default is `--titlebar custom --resizable`. The arrow stays visible
while hovering or clicking the title. Press and drag the title or the
space beside it to move the window. Drag any edge or corner to resize,
or use the middle window button to maximize and restore. The minimum
size is 640 × 420. Use `--fixed-size` to request 800 × 600 and hide
the custom maximize button and resize grip.

`--titlebar native` requests the desktop's own decorations. Wayland
compositors that don't supply them get the custom controls instead.
A native-mode snapshot shows only the client area.

## Headless snapshot (visual verification)

~~~text
just playground --snapshot /tmp/shot.ppm button
./onaz-playground --snapshot=/tmp/shot.bmp text-field
~~~

Renders exactly one inspector frame offscreen (800x600, real
fonts) and writes P6 PPM, or 24-bit BMP when the path ends in
`.bmp`. The caller owns the path; parent directories are not
created. Same input, same bytes: suitable for diffing renders.

## Build / check / test

~~~text
just build-playground          # odin build, -collection:onaz=. only
just check                     # playground, host, inspector, canvas, ui, ui/theme, ui/overlay, ui/tooltip, text
just check-cross               # playground check for linux/windows/darwin amd64
just test                      # playground, host, inspector, canvas, ui, theme, ui/overlay, ui/tooltip, text suites
~~~

`just playground` forwards argv literally (just `[positional-arguments]`,
PowerShell 7.4+ via `-CommandWithArgs` on Windows:
`$@` on Unix, `@args` on PowerShell), so quoted snapshot paths with
spaces or shell metacharacters arrive unchanged. `platform`,
`wayland` and `xkb` are host-internal: type-checked transitively via
host, but their own test suites are not part of `just test` here.

## Files

| file | role |
| --- | --- |
| `main.odin` | CLI dispatch, host run loop, snapshot driver |
| `cli.odin` (+test) | literal argument parser, help/list text |
| `text_bridge.odin` (+test) | onaz:text -> ui.Text_Iface bridge |
| `snapshot.odin` (+test) | PPM/BMP encoding of canvas pixels |
| `host/`, `inspector/` | [Wayland window and input](host/README.md) and [component view](inspector/README.md) |
