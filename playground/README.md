# onaz playground launcher

Standalone executable that opens the component inspector
(`onaz:playground/inspector`) in the playground host window
(`onaz:playground/host`), with real fonts: `onaz:gfx/text` engines are
bridged into `onaz:ui.Text_Iface` (measure/draw/metrics, regular +
bold, glyph paint clipped by the canvas clip rect).

Linux (Wayland/fontconfig) and Windows (Win32/DirectWrite) open a
real window (W3). On any other host the text engine stub and the
host stub report unsupported and the launcher exits 1 with a clear
message; `just check-cross` still type-checks every target.

### Verify on Windows (owner, no Windows machine in CI yet)

From `packages/onaz` in PowerShell 7 (`pwsh`, `just` and Odin on PATH):

1. `just playground button` — a window opens (custom titlebar by
   default). Look for: readable Segoe UI text (DirectWrite, not
   boxes), hover cursor hand in the text field vs arrow in empty
   space, and the window moving by dragging its title area.
2. Type in the **Label** text field, select all with Ctrl+A, copy
   with Ctrl+C, clear, paste with Ctrl+V — the `CF_UNICODETEXT`
   platform clipboard (`platform/ops_windows.odin`) must round-trip.
3. Drag any window edge/corner to resize (minimum 640x420) and
   confirm the content repaints at the new size with no smearing;
   on a scaled display (125%/150%) confirm text stays sharp (DPI
   `WM_DPICHANGED` -> `Configure`/`Scale_Changed`).
4. `just playground --titlebar native` — the OS frame shows instead
   of the custom titlebar; `--fixed-size` hides resize/maximize.
5. `just playground --dark starts in the dark theme (window and snapshots). --snapshot shot.bmp button` — writes an
   800x600 BMP headlessly (no window) and exits 0.
   `--scale <pct>` (50-400, snapshots only) renders the snapshot at
   that frame scale (120 -> a 960x720 buffer for the 800x600 logical
   window); the refresh page carries the ONZTABS specimen rows
   (icon tabs, underline top/bottom bars, icon segmented).
6. `just playground text-area`, then Ctrl+C/Ctrl+X/Ctrl+V inside it.

If text is missing/boxes, the DirectWrite factory failed — capture
the `text engine unavailable` line. If the window never appears,
check `could not open window` and Task Manager for a hung process
(a `wait_events` block would show ~0% CPU but no window).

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
`button-group`, `container`, `card`, `group-box`, `grid`, `tabs`,
`split-pane`, `icon-button`, `image`, `center`, `stack`, `toast`, `list`, `table`, `dialog`, `spinner`, `file-picker`, `text-area`, `color-picker`, `wrap-text`, `menu-bar` and `canvas-view`, plus the name-only
`refresh`, `number-input`, `combo-box`, `tree-view`,
`collapsing-header` and `ime-preedit`. An unknown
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
- `just playground context-menu` opens a right-aligned-shortcut menu via its **Open menu** button (keyboard accessible) or a right-button press inside the specimen area. The Linux host forwards right-button presses (fixed in T14), so a live right-click opens the menu at the press point; the trigger button remains the keyboard-accessible path. Tests also send button 3 directly to the inspector.
- `just playground tooltip` arms a hint on hover or focus of its button and shows the current side/delay behaviour in Properties. The default hover delay is 250ms. Each `draw` arms/ticks from the last committed hover/focus state (using a monotonic `core:time` clock, or a hand-advanced clock in tests); between frames the launcher queries `inspector.next_wake_ms` and blocks in `host.next_timeout` with that one-shot timeout (`-1`, indefinitely, when nothing is armed), so a stationary pointer promotes the tooltip at its deadline via a host `Timer` event and `inspector.tick_timers` — no extra mouse move and no polling.

## Containers, tabs, split, icon-button and image

- `just playground container` holds a label and button in a `ui.container` with Horizontal, Bordered and Rounded (Default/Full/Custom) controls.
- `just playground card` shows a `ui.card` with an optional title, Rounded selector and a Save action button.
- `just playground group-box` shows `Download options` checkboxes (Auto-resume, Verify checksums) inside a labelled `ui.group_box`.
- `just playground grid` shows six tiles in a `ui.grid` with a Cols 2/3 selector.
- `just playground tabs` switches General/Network/Limits content in `ui.tabs` (click a segment or use arrow keys) with a Disabled toggle.
- `just playground split-pane` shows two labelled panes in `ui.split_pane`: drag the divider (or focus it and use arrow keys) and watch the ratio readout, or toggle Vertical.
- `just playground icon-button` presses a `ui.icon_button` picker icon (Search/Settings/Trash/Pin/Play) with Kind, Pressed, Disabled and Rounded controls.
- `just playground image` renders a procedural 96x64 test image (gradient, checker, disc and frame generated in a fixed array on inspector state, no asset file) through `ui.image`, with Fit (Contain/Cover/Fill/None), Rounded, Bordered and Empty placeholder controls.

## Center, stack, toast and v1 polish options

- `just playground center` centers a compact `ui.card` (or plain label, toggleable in Properties) inside a bordered `ui.container` via `ui.center`.
- `just playground stack` layers a `Badge` button over the procedural test image via `ui.stack`; the badge can be hidden in Properties.
- `just playground toast` pushes Info/Success/Warning/Error bubbles from [onaz:ui/toast](../ui/toast/README.md) with a Corner selector (Bottom right/Bottom left/Top right/Top left) and Clear. Toasts paint over the base UI (below any modal overlay), their action/dismiss buttons take pointer input before the base UI, and expiry wakes the host through `inspector.next_wake_ms`/`tick_timers` with no polling: the launcher blocks on the earliest of the tooltip and toast deadlines.
- `checkbox` has an **Indeterminate** toggle, `progress` has **Indeterminate** plus an **Advance phase** stepper (quarter-turn steps), and `text-field` has **Password**, **Read-only** and **Invalid** toggles.
- The playground host maps Ctrl+C/X/V (in addition to Ctrl+A) and the window wires the real platform clipboard (`host.clipboard_iface`) into the inspector, so copy/cut/paste work live in `text-field` against the OS clipboard; headless snapshots and tests keep the inspector's 1024-byte in-memory clipboard. Frames present with `present_damage` (painted ui damage only; PF2).

## Lists, tables and dialog

- `just playground list` virtualizes 10,000 procedural `Download item #N` rows through `ui.list` with no row storage or allocation (only visible rows are generated). Wheel, click or use arrow/Home/End keys; Properties has a Disabled toggle and the Event bar reports the selected/activated row.
- `just playground table` shows 2,000 procedural download rows (File, Size, Status, Speed) through `ui.table`: click a header to sort (click again to reverse), drag a column divider and the new width persists in specimen state, and the Event bar reports selection, sort and resize. Properties has a Disabled toggle.
- `just playground dialog` opens a frame from [onaz:ui/dialog](../ui/dialog/README.md) over the base UI with an **Open dialog** button and Modal, Dismiss on backdrop, Danger primary and Show close toggles in Properties. The dialog paints readable content lines inside its content rect, routes input/cursor ahead of the base UI while open, and reports Primary/Secondary/Close/Escape/Backdrop closures in the Event bar.

## Spinner, file picker, text area and color picker

- `just playground spinner` shows `ui.spinner` animating live (Spinner/Dots/Pulse Anim selector, Large (32px) and Show label toggles in Properties).
- The `button` specimen gained the same Anim selector plus a **Loading** toggle and a **Simulate async (2s)** button: the button enters its waiting state (clicks blocked) and resolves with `Done!` in the Event bar after 2 seconds. While the spinner specimen or a loading/async button is active, `inspector.next_wake_ms` arms a 33ms wake so `tick_timers` advances the animation phase smoothly; every other specimen blocks indefinitely at zero idle CPU.
- `just playground file-picker` shows `ui.file_picker` with Browse/Clear, a Disabled toggle, and **Simulate drop**, which dispatches a hover (highlight paints for a frame) followed by a file drop between frames so the dropped path lands in the specimen and the Event bar.
- `just playground text-area` shows a five-line `ui.text_area` sample (scrolling, Enter, Up/Down, Ctrl+A, Ctrl+Backspace and Ctrl+C/X/V all work live through the platform clipboard) with Read-only, Invalid and Disabled toggles.
- `just playground color-picker` stamps the ImGui-style [onaz:ui/color_picker](../ui/color_picker/README.md) (SV square, hue rainbow bar, alpha bar, split preview, hex/RGBA readout, preset swatches) over a reserved area, with Show alpha, Show swatches and Disabled toggles; drags and swatch clicks report the new hex value in the Event bar.
- `just playground wrap-text` shows wrapped labels (grow/ellipsis/centre) and a soft-wrapped `ui.text_area`: Up/Down/Home/End cross visual lines.
- `just playground menu-bar` shows `ui.menu_bar` with overlay submenus, checkable and radio items: Alt/F10 focuses, arrows move and open, hover (after the delay) or Right opens a submenu, Left/Escape step back.
- `just playground canvas-view` shows an app-drawn `ui.canvas_view`: move/click/keys/wheel inside redraw sub-rects and report event counts below.

## Number input, combo box, tree, collapsing headers and IME

- `just playground number-input` shows `ui.number_input`: type digits (letters are rejected), Enter commits clamped to 0..100, Up/Down and the wheel step by 5, bad text paints the danger border.
- `just playground combo-box` shows `ui.combo_box` over five fruit names: typing filters (case-insensitive substring) and opens the dropdown, Down/Up move, Enter picks (or accepts free text), Escape closes, the chevron toggles.
- `just playground tree-view` shows `ui.tree_view` over a flattened folder model with expandable `src`/`Docs` branches and checkable rows; arrows move, Left/Right collapse/expand or jump to parent/child.
- `just playground collapsing-header` shows two `ui.collapsing_header` sections toggled by click or Enter/Space.
- `just playground ime-preedit` shows a text field and area with live IME composition: on Linux (Wayland text-input-v3 via IBus/Fcitx) and Windows (IMM32) the preedit underlines at the caret and the candidate window anchors there (`host.sync_ime_area` -> platform `window_set_ime_area`); commit lands the text, Escape cancels.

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

`--a11y` additionally dumps the accessibility tree (U10) of
that frame to stdout (role/name/bounds/states per node, live in
the window session via `inspector.a11y_dump`); enabling it never
changes the rendered bytes.

The frame itself comes from `snapshot_render` (snapshot_frame.odin),
which owns the four a11y pools the ui context borrows for its whole
lifetime: `a11y_pools_make` builds them and `a11y_pools_destroy`
releases them once that context is done (the window loop does the
same with `A11y_Pools`). Odin's `defer` is scope-based, so the
release is an explicit call in the owner's scope, never a `defer`
inside a conditional block: doing the latter frees the pools while the
context still points at them and corrupts the heap (A11YFIX).

## Build / check / test

~~~text
just build-playground          # odin build, -collection:onaz=. only
just check                     # playground, host, inspector, canvas, ui, ui/theme, ui/overlay, ui/tooltip, ui/toast, ui/dialog, ui/color_picker, text
just check-cross               # playground check for linux/windows/darwin amd64
just test                      # playground, host, inspector, gfx/canvas, ui, theme, ui/overlay, ui/tooltip, ui/toast, ui/dialog, ui/color_picker, gfx/text suites
~~~

`just playground` forwards argv literally (just `[positional-arguments]`,
PowerShell 7.4+ via `-CommandWithArgs` on Windows:
`$@` on Unix, `@args` on PowerShell), so quoted snapshot paths with
spaces or shell metacharacters arrive unchanged. `platform`,
`platform/linux/wayland` and `platform/linux/xkb` are host-internal: type-checked transitively via
host, but their own test suites are not part of `just test` here.

## Files

| file | role |
| --- | --- |
| `main.odin` | CLI dispatch, host run loop, snapshot driver |
| `snapshot_frame.odin` (+test) | a11y pool owner and the one-frame headless render |
| `cli.odin` (+test) | literal argument parser, help/list text |
| `text_bridge.odin` (+test) | onaz:gfx/text -> ui.Text_Iface bridge |
| `snapshot.odin` (+test) | PPM/BMP encoding of canvas pixels |
| `host/`, `inspector/` | [Wayland window and input](host/README.md) and [component view](inspector/README.md) |

UI2 try: Text Field/Text Area specimens (type, Ctrl+Z/Y); List/Table specimens (Ctrl/Shift multi-select, Shift+wheel); Scroll Aria with wide content + nested scroll areas (wheel hand-off); Ctrl+K/Ctrl+S/F1 fire registered shortcuts shown in the event line.
