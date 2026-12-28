# onaz:playground/inspector — component inspector

Reusable playground view over the shipped `onaz:ui` widgets. The root
fills the surface: a ~42px header, a body
row, and a fixed bottom Event/status strip. The nav is a
single-column `ui.scroll_area` in a fixed 148px sidebar row
(row id `nav`, viewport `nav-scroll`, ids `nav-0`..`nav-36`
in order; selected Primary, others Ghost; a trailing spacer
reserves the 12px scrollbar lane), scrolling cleanly when
the thirty-seven entries exceed the window height. The
preview is compact — Properties sit directly under it, with surplus
space below Properties (the scroll specimen instead fills a bounded
viewport above Properties) — followed by editable properties and one
concise hint per component.
No web cards, no metrics, no counters — the Event line only reports
real activations and changes from the current frame. Colour comes
only from `onaz:ui/theme` (`theme.init` / `theme.init_dark`); the
inspector hardcodes no colours, so built-in palettes (including the
accent used by Primary selection) apply unchanged. 1px theme-border
hairlines (below the header, right of the nav, above the status
strip) are drawn from the committed layout rects after each ui paint
and redrawn on every committed frame, so partial repaints cannot
erase them. Layout is verified at 760x480 and 640x420.

Specimens: `button` (label/kind/rounding/disabled editable), `checkbox`,
`text-field` (preview plus placeholder/disabled properties),
`progress` (percent steps), `label` (text/muted/disabled), `scroll`
(wheel, thumb drag, track paging, Tab + arrows; row count editable), `row`
(gap/grow), `column` (gap/stretch), `toggle` (On/Off readout),
`radio` (Fast/Balanced/Quiet), `slider` (drag, Tab + arrows, optional
Step 10 snapping, integer readout), `separator` (horizontal and vertical
rules around a spacer whose size is 4-32px), `context-menu` (rich menu
items with shortcuts, a separator row and a disabled row; last action
readout) and `tooltip` (hover/focus hint with selectable side and an
Instant mode; Visible/Armed/Hidden readout) and `button-group` (Left/Center/Right selection, Horizontal/Vertical, Rounded and Disabled), plus the wave-2 specimens in `containers_specimens.odin`/`wave2_specimens.odin`: `container` (Horizontal/Bordered/Rounded around a label and button), `card` (optional title, Rounded, action button), `group-box` (`Download options` checkboxes), `grid` (six tiles, Cols 2/3), `tabs` (General/Network/Limits with Disabled), `split-pane` (two labelled panes, live ratio, Horizontal/Vertical), `icon-button` (icon picker Search/Settings/Trash/Pin/Play, Kind/Pressed/Disabled/Rounded) and `image` (procedural 96x64 `[WAVE2_IMAGE_W * WAVE2_IMAGE_H]u32` array on State; Fit/Rounded/Bordered/Empty placeholder), plus the polish specimens in `polish_specimens.odin`: `center` (a compact `ui.card` or label centered by `ui.center` inside a bordered `ui.container`; Centered card toggle), `stack` (the procedural image layered under a Badge button by `ui.stack`; Show badge toggle) and `toast` (Info/Success/Warning/Error push buttons over [onaz:ui/toast](../../lib/ui/toast/README.md), a Corner selector and Clear, with a live-count readout). The polish file also carries the v1 option toggles on existing specimens: `checkbox` Indeterminate, `progress` Indeterminate + Advance phase stepper, and `text-field` Password/Read-only/Invalid. Plus the data specimens in `data_specimens.odin`: `list` (10,000 procedural rows through `ui.list`, Disabled toggle, selected/activated row in the Event bar), `table` (2,000 procedural download rows in four sortable columns `File`/`Size`/`Status`/`Speed`, divider resizes persisted in state, Disabled toggle, selected/sort/resize readouts in the Event bar) and `dialog` (an **Open dialog** trigger over [onaz:ui/dialog](../../lib/ui/dialog/README.md) with Modal, Dismiss on backdrop, Danger primary and Show close toggles, readable content lines in the returned content rect, and routed input/cursor while open). Plus the wave-3 specimens in `wave3_specimens.odin`: `spinner` (`ui.spinner` with Anim Spinner/Dots/Pulse, Large and Show label toggles), `file-picker` (`ui.file_picker` with Browse/Clear, a Disabled toggle and a Simulate drop button that dispatches `ui.Drop_Hover` then `ui.File_Drop` between frames), `text-area` (five-line `ui.text_area` sample with Read-only/Invalid/Disabled toggles) and `color-picker` (the [onaz:ui/color_picker](../../lib/ui/color_picker/README.md) stamped over a reserved spacer anchor, with Show alpha, Show swatches and Disabled toggles). The button specimen also carries wave-3 async controls: an Anim selector, a Loading toggle and Simulate async (2s), which waits blocked for 2s then resolves with `Done!` in the Event bar. The four floating examples
use [onaz:ui/overlay](../../lib/ui/overlay/README.md): `dropdown` reports actions,
`select` keeps a value, `popover` has editable body text and `popup`
has an editable confirmation label. While a panel is open, it owns
input and the title drag region is empty. Escape and outside clicks
dismiss it without activating the widgets below. Keyboard focus
stays on the trigger unless the window loses focus.

Reset restores specimen defaults; it keeps
the selected component and theme. Close (header, id `window-close`)
requests window close via `should_close` below.

## Host contract

The caller holds one stable `State` (zero value = uninitialised) and
supplies the text interface. Draw at scale 1x: the canvas size is the
viewport, so a ~760x480 canvas gives the intended layout.

```odin
import ui "onaz:ui"
import insp "onaz:playground/inspector"

s: insp.State
if !insp.init(&s, my_text_iface, "button") { /* bad component/text */ }

// Per host event batch (free context.temp_allocator afterwards, as
// the ui core may scratch-allocate while dispatching):
_ = insp.input(&s, ev) // true = accepted, even if unconsumed
again, ok := insp.draw(&s, canvas)
if ok {
    present(canvas)
    insp.ack(&s, true) // or false if the buffer was discarded
}
for again {
    again, ok = insp.draw(&s, canvas)
    if ok { present(canvas); insp.ack(&s, true) }
}
```

- `valid_component(name)` accepts exactly the 37 names `button`,
  `checkbox`, `text-field`, `progress`, `label`, `scroll`, `row`,
  `column`, `dropdown`, `select`, `popover`, `popup`, `toggle`,
  `radio`, `slider`, `separator`, `context-menu`, `tooltip`, `button-group`,
  `container`, `card`, `group-box`, `grid`, `tabs`, `split-pane`,
  `icon-button`, `image`, `center`, `stack`, `toast`, `list`, `table`, `dialog`,
  `spinner`, `file-picker`, `text-area`, `color-picker`.
- `input` returns false only for an uninitialised State or while a
  painted frame still awaits `ack`. Ack before the next input/draw.
- `draw` handles `frame_begin`/`frame_end` internally and forces
  full damage (`context_damage_all`) when the host canvas buffer
  identity or size changes, so double-buffer switches never show
  stale pixels; the first frame is always full too.
- `again` is true only after a committed state change needed one
  more frame to paint (switch, theme, edit, event line). Idle
  redraws return `again=false` — no spin.
- `ack(s, presented)` forwards to the ui ack gate, then applies the
  deferred full damage of a theme toggle. Safe to call when nothing
  is outstanding (no-op).
- Before drawing, call `configure_window(s, custom, resizable, maximized)`.
  The custom header reserves space for dragging beside the title and
  shows minimize, maximize/restore (resizable only) and close. Native
  mode keeps the theme and reset tools without duplicating the title.
  After presentation, use `drag_region(s)` for the host's move target
  and consume `take_window_action(s)` once for minimize or maximize/restore.
- `should_close(s)` reports a committed Close click. It latches until
  re-init; poll it after `ack` and close the host window yourself.
  It is false for a zero/nil State and never set before commit.
- `cursor_kind(s) -> ui.Cursor_Kind` reports the host cursor intent
  (`Pointer` over buttons/checkboxes, `Text` over text fields,
  `Default` elsewhere) from the active panel or, when closed,
  the ui core's committed hit-test. Leave, `Cancel` and focus loss read
  `Default` until the next pointer move re-tracks. Safe for
  nil/zero State; pure query — call after an input/draw batch.
- Context menu: the trigger button opens anchored below the trigger
  (stored anchor cleared on button open). A right-button press
  (`ui.Pointer_Down` button 3) inside `spec-context-area` while the
  menu is closed opens it anchored at the press point; the menu item
  slice is a package-level static array retained by reference per
  the overlay contract. The Linux host forwards right-button presses (fixed in T14), so live
  right-clicks reach the inspector and open the menu at the press point;
  the trigger button remains the keyboard-accessible path, and tests
  also exercise button 3 at the inspector level.
- Tooltip: zero-polling one-shot wake. Before each `frame_begin`,
  `draw` arms/ticks the tooltip from the last committed hover/focus
  of the trigger using `tooltip_now_ms` (monotonic `core:time` ms;
  tests set `tt_clock_set` and advance `tt_now_ms`); the default
  delay is 250ms. Between frames the host blocks on
  `next_wake_ms(s) -> (remaining_ms, armed)` (`armed` false when
  idle or already visible, so the host waits indefinitely); at the
  deadline a host `Timer` event calls `tick_timers(s)`, which ticks
  against the current clock and reports a visibility change for an
  immediate redraw — a stationary pointer therefore shows the
  tooltip with no further input. While visible, each frame forces
  full damage and stamps the tooltip last, after the ui paint,
  window chrome and any overlay; `again` is set only on
  promote/hide transitions so the readout label updates without
  spinning when idle.
- Toast: the specimen buttons call `toast.push` as they are built
  (`push_toast`, on the shared specimen clock); `draw` ticks expiry before each frame and paints the
  stack after the base UI but below any open modal overlay, and
  `input` routes pointer events to `toast.input` before the base
  UI (returning early only when `res.handled`, so outside clicks
  still work; dismiss/action results land in the Event line).
  `next_wake_ms` reports the earliest remaining ms across both
  the tooltip and toast deadlines (zero polling), and
  `tick_timers` ticks both, reporting true if either changed
  visibility. Reset clears the stack and restores the
  Bottom_Right corner.
- Dialog: while open, `input` routes events to
  `dialog.input` before the toast/base UI (handled events and
  clicks inside the content rect never reach base widgets;
  modeless outside clicks pass through) and `cursor_kind`
  reports the dialog cursor (Pointer over its buttons, Default
  anywhere while modal). The stamp in `draw` repaints the base
  in full, paints `dialog.draw_frame` over it and fills the
  returned content rect with readable lines; closing damages
  the base so no panel pixels survive. Reset closes it.
- Wave-3 animation and color picker: `next_wake_ms` arms a 33ms wake only while the `spinner` specimen or a loading/async `button` is active (the earliest of tooltip/toast deadlines still wins when sooner); `tick_timers` advances the shared `anim_phase` by one 33ms step and resolves a finished simulated async wait (`Done!` in the Event bar, clicks blocked until then). `draw` never advances the phase, so idle draws never spin. The color picker is stamped over its anchor spacer after the dialog stamp; `input` routes events to it before the base UI while its specimen is active (handled drags/swatch clicks report `Color changed: #aarrggbb`), and `cursor_kind` claims Pointer over its hot zones. The file picker's Simulate drop dispatches hover then drop from `wave3_before_frame` before `frame_begin`, so the highlight paints one frame before the path lands.
- Clipboard: `init` wires a 1024-byte in-memory buffer on
  `State` (`s.polish.clip_buf`) into `ui.Config.clipboard`, so
  Ctrl+C/X/V copy/cut/paste work live in `text-field` and `text-area` with no
  OS clipboard involved, on every host platform. Password
  fields block copy/cut and read-only fields block cut/paste
  (enforced by the ui core). The playground window replaces it
  via `attach_clipboard(s, host.clipboard_iface(h))` with the
  real platform clipboard; snapshots/tests keep the in-memory
  buffer. `painted_damage(s)` returns the last frame's painted
  rects (full surface while a post-frame stamp is active) for
  `host.present_damage`, valid between `draw` and `ack`.
- Fixed-buffer text (`set_buf`, event feedback) truncates only on
  UTF-8 rune boundaries: a multi-byte rune is kept whole or dropped,
  never split.
- Widgets write specimen state as they are built. Only the work
  that would change the frame being built (theme toggle, dialog
  open, Event line) waits in `apply_pending` for the commit.
- No allocation, teardown, commands, or tasks here: storage is fixed
  inside `State` (256 nodes, 2x8 KiB string halves), and text/present
  stay host-owned.

## Tests

Headless with fake text and scripted events, for every component:
activation, keyboard Space, edits, disabled gating, wheel scroll,
theme toggle, reset, close latch, header/nav/status layout at
760x480 and 640x420, separator pixels (incl. after partial repaint),
UTF-8-safe truncation, ack gating, `ack(false)` damage retention,
buffer-switch repaint, non-spinning idle draws, and cursor
transitions (button/checkbox -> field -> blank, capture drags,
leave/focus-loss re-entry, disabled under a stationary pointer),
plus the toggle/radio/slider/separator/context-menu/tooltip
specimens (committed-open context menu via button and button-3
press, anchored panel bounds, delayed/instant/focus tooltips on
a hand-advanced clock, side placement, disabled gating and
header reset) and the single-column scroll nav (wheel brings nav-17 into view) at 640x420. The wave-2 specimens (`containers_specimens.odin`, `wave2_specimens.odin`,
  `wave2_specimens_test.odin`) are covered the same way: committed props,
  tab/split keyboard and divider interaction, icon/image state, the
  generated 96x64 pixels, placeholder painting and reset, within the
  33-entry nav switch test. The polish specimens
  (`polish_specimens.odin`/`polish_specimens_test.odin`) are covered
  the same way: centered-card geometry and toggle, stack layering
  and badge toggle, toast push/corner/clear, deadline wake and
  `tick_timers` expiry on the hand-advanced clock, expiry inside
  `draw`, dismiss/action clicks through `toast.input`, outside
  clicks still reaching the base UI, the Indeterminate/phase and
  Password/Read-only/Invalid toggles committing to their nodes,
  and Ctrl+C/X/V against the in-memory clipboard (blocked copy
  in password fields, blocked typing/paste in read-only fields). The data specimens (`data_specimens.odin`/`data_specimens_test.odin`) are covered the same way: generator strings at the first/last rows, permutation mappings for every sortable column, committed selection by click and keyboard, disabled gating, header sort toggles, divider resize into persisted widths, dialog open/content/cursor/primary/Escape/backdrop close, modal blocking of base clicks, modeless pass-through, and the `Data_State` size budget under the stack-object vet limit.

UI2 try: Text Field/Text Area specimens (type, Ctrl+Z/Y); List/Table specimens (Ctrl/Shift multi-select, Shift+wheel); Scroll Aria with wide content + nested scroll areas (wheel hand-off); Ctrl+K/Ctrl+S/F1 fire registered shortcuts shown in the event line.

- `number-input`, `combo-box`, `tree-view`, `collapsing-header`
  and `ime-preedit` specimens (UWID): typed/clamped number
  entry with stepping, a filtering combo box with its core
  dropdown, a flattened-model tree with checks, two
  collapsing sections, and text field/area IME composition
  (the host forwards platform preedit/commit events and
  anchors the candidate window at the caret). Name-only
  like `refresh`; the sidebar stays at the first forty.
- `refresh` specimen (UIS): chips with counts, segmented,
  select buttons, sidebar nav rows, toggle switches in a
  settings card, primary/toolbar buttons and the type scale,
  in light and dark (`--dark`). It opens by name only; the
  sidebar list stays at the first forty components so their
  snapshot pages remain byte-identical.
- `refresh` UIM rows (M1-M10): the folder `select_button` opens
  a real select list (icons + one danger row), a connections
  `stepper`, a `search_field` with Ctrl K hint chip and clear
  button, an app-icon nav row, and a rich stretch table (type
  tiles, two-line names, progress cells). Sidebar stays at the
  first forty components; snapshots of those pages are
  unchanged.
- `refresh` UIF rows: an icon-bearing `text_field`, and the
  rich table's cursor row with a translucent wash fill,
  normal ink and a left accent marker (selection style).
- `refresh` UIP rows (page end): a no-hint settings row
  (third card row), a max-connections `segmented` starting
  at `-1` (none), default vs 12px `progress` bars, and a
  button/select/text/stepper/search row at the shared
  control height. Primary-button AA ink shows on the
  `Add URL` button in dark.

## Accessibility dev panel (U10)

`init_with_a11y` binds the a11y snapshot pools alongside the
caches/animation pool (the window session always does), and
`a11y_dump(s, buf)` formats the current page's accessibility
tree (role, name, description, bounds, states per node,
indented by depth) into a caller buffer for bridge
development. The snapshot path enables it only with `--a11y`;
rendering is byte-identical either way.
