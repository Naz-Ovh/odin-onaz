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
just playground                # button (default) window, 760x480
just playground checkbox       # any component below
just playground --titlebar native
just playground --titlebar custom --fixed-size
just playground --help         # usage
just playground --list         # component names
~~~

Components: `button` (default), `checkbox`, `text-field`,
`progress`, `label`, `scroll`, `row`, `column`, `dropdown`, `select`, `popover` and `popup`. An unknown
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

## Window options

The default is `--titlebar custom --resizable`. The arrow stays visible
while hovering or clicking the title. Press and drag the title or the
space beside it to move the window. Drag any edge or corner to resize,
or use the middle window button to maximize and restore. The minimum
size is 640 × 420. Use `--fixed-size` to request 760 × 480 and hide
the custom maximize button and resize grip.

`--titlebar native` requests the desktop's own decorations. Wayland
compositors that don't supply them get the custom controls instead.
A native-mode snapshot shows only the client area.

## Headless snapshot (visual verification)

~~~text
just playground --snapshot /tmp/shot.ppm button
./onaz-playground --snapshot=/tmp/shot.bmp text-field
~~~

Renders exactly one inspector frame offscreen (760x480, real
fonts) and writes P6 PPM, or 24-bit BMP when the path ends in
`.bmp`. The caller owns the path; parent directories are not
created. Same input, same bytes: suitable for diffing renders.

## Build / check / test

~~~text
just build-playground          # odin build, -collection:onaz=. only
just check                     # playground, host, inspector, canvas, ui, ui/theme, ui/overlay, text
just check-cross               # playground check for linux/windows/darwin amd64
just test                      # playground, host, inspector, canvas, ui, theme, ui/overlay, text suites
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
