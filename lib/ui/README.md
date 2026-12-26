# onaz:ui — headless retained UI core (M0)

Portable immediate-style widget core over a retained tree: caller-owned
storage, staged/committed frames with rollback, one hit-test, focus and
layout, painting into a caller-supplied `onaz:gfx/canvas.Canvas`. No OS
code, no windows, no task pool, no FDM types. The [native playground](../playground/README.md) shows how a host
feeds the events defined here and presents the pixels.
Design contract: `docs/onaz/ui-core.md` in the FDM repo; this README is
the package-level summary.

Build with `-collection:onaz=<onaz root>` and `import "onaz:ui"`.
Theme tokens come from the sibling subpackage `onaz:ui/theme`
(caller-owned `theme.Theme`, `theme.init`/`init_dark`/`valid`).
Floating panels (dropdown/select menus, popovers, modal popups)
come from the sibling subpackage `onaz:ui/overlay`.

## API in one screen

```odin
package main

import "onaz:gfx/canvas"
import ui "onaz:ui"
import theme "onaz:ui/theme"

main :: proc() {
	th: theme.Theme
	theme.init(&th)
	nodes: [256]ui.Node
	strings_a: [8192]u8
	strings_b: [8192]u8
	damage: [16]canvas.Rect
	pixels: [800 * 600]u32

	ctx: ui.Context
	cfg := ui.Config{
		nodes = nodes[:], strings_a = strings_a[:], strings_b = strings_b[:],
		damage = damage[:], theme = &th, text = my_text_iface,
	}
	if err := ui.context_init(&ctx, cfg); err != nil { return }
	surface := canvas.canvas_make(pixels[:], 800, 600, 800)

	// Per host event batch: dispatch first, then build+paint, then
	// present (host), then acknowledge. See "Frame contract".
	_ = ui.frame_begin(&ctx, surface, 800, 600, 1000)
	_ = ui.column(&ctx, "root", {gap = 8, pad = 8})
	clicked, _ := ui.button(&ctx, "go", "Go")
	if clicked {
		// Provisional only: stage side effects, apply after a
		// committed frame_end (see below).
	}
	_ = ui.end(&ctx)
	committed, _ := ui.frame_end(&ctx)
	if ui.context_needs_ack(&ctx) {
		present(surface) // host/platform submit of the back buffer
		_ = ui.context_present_ack(&ctx, true)
	}
}
```

Widgets (M0): `column`, `row`, `button_group`, `scroll_area`/`end`, `label`, `button`,
`checkbox`, `progress`, `text_field`. V1 adds `toggle`, `radio`,
`slider`, `separator` and `spacer`, plus `container`, `card`,
`group_box`, `grid`, `tabs`, `split_pane`, `icon_button`,
`center` and `stack` (next paragraphs). Options use `hidden = false`
(zero value = shown), `grow`, `align` (Stretch/Start/Center/End);
container `gap`/`pad` of `-1` mean theme defaults. A row or column
can reserve `min_width` logical pixels including padding, e.g. for
a sidebar whose selected label changes weight. Zero sizes to content.

V1 semantics (exact): `toggle(label, on)` returns `changed = true`
only on the frame a pending activation (release-inside click, or
Space/Enter while focused) is consumed, like `button`'s click —
flip your own state when the frame commits (`if changed { on = !on }`);
the staged pill already paints the new side. `radio(label, selected)`
returns `selected_now`, the post-activation selected state: true on
idle frames when already selected, and true on the activation frame
that selects it (clicking a selected radio re-reports true,
idempotent). `slider(value, opts)` returns `(new_val, changed)`:
a pending drag/keyboard value (stored on the committed node like
scroll offsets) wins over the passed value until a commit consumes
it, and `changed` compares it against the normalised passed value.
Ranges are sanitised: non-finite bounds fall back (lo 0, hi lo+1),
`max_val <= min_val` widens to `lo+1` (all-zero opts therefore mean
0..1), values clamp into `[min_val, max_val]` and quantise to the
nearest `step` when `step > 0` (halves up; never NaN, never a zero
range). Keyboard: Left/Right/Up/Down step by `step` (5% of range
when `step <= 0`), Home/End jump to the ends. `separator` (1px
`theme.border` line, `vertical` for the upright form) and `spacer`
(`size` logical px, or expansion via `grow`) are non-focusable and
non-interactive, like labels for hit-testing purposes.

T15 containers/controls (exact): `container(opts)` is a general
styled box (`horizontal`, `bg` alpha-zero = transparent unless
`bordered`, `rounding`/`corners`, `gap`/`pad`/`min_width`);
`card(opts)` is the bordered surface card with an optional bold
`title` header; `group_box(title, opts)` is the labelled
bordered fieldset (`muted` title). `gap`/`pad` below zero mean
theme defaults for all of them. `grid(opts)` lays visible
children row-major into equal-width columns (`cols <= 0` means
2, row height = tallest child in the row, child `align` applies
inside its cell). `tabs(labels, active, opts)` returns
`(new_active, changed)`: a pending click/keyboard selection
wins over the passed value until a commit consumes it (like
`slider`), empty `labels` safely return `0, false, nil`, and
Left/Right (wrapping), Home/End switch tabs while focused.
ONZTABS: `Tabs_Opts.icons` takes a per-item `[]Icon_Ref`
parallel to `labels` (the same refs buttons/menus use; a
short slice leaves the rest label-only, nil is label-only
everywhere) and `Tabs_Opts.tab_style` picks the chrome:
`.Default` (the shipped look), `.Underline_Bottom` or
`.Underline_Top` (2px accent bar on that edge, active label
in strong/bold text, inactive labels muted, hover tint, the
generic focus ring around the strip). Icons are packed into
the kind-scoped placeholder slot like the labels, so
`size_of(Node)` stays 1088; segment geometry, hit-testing
and a11y bounds include the icon slots automatically.
`split_pane(ratio, opts)` returns `(new_ratio, changed)` the
same way: it lays out the first two visible children around a
6px draggable divider (1px hairline paint), clamped by
`min_first`/`min_second` and `[0.05, 0.95]`, and the split-axis
arrow keys nudge the ratio by 0.05 when focused. `icon_button(icon,
tooltip_text, opts)` is a square 24px button mirroring
`button` activation/keyboard/cursor/kind paint, with
`tooltip_text` stored as the accessible `name` and `pressed`
painting the pressed fill.

T16 image (exact): `image(ctx, id, view, opts)` paints a
caller-owned premultiplied ARGB32 buffer (`Image_View{pixels,
width, height, stride}`, `stride == 0` means `width`) borrowed
until `frame_end` paints it, like staged strings — it must stay
valid that long. `opts.width`/`height` are logical px (`<= 0`
per axis uses the natural image size, 0 for an invalid view);
`fit` is `.Contain` (zero value; letterbox/pillarbox centred),
`.Cover` (centre-crop filling the rect), `.Fill` (stretch) or
`.None` (natural size at the frame scale, centred and clipped
cleanly to the rect); `sample` is `.Bilinear` (zero value) or
`.Nearest`, via `canvas.blit_scaled_rounded`. `rounding`/
`corners` resolve like buttons, except `.Full` uses
`min(w, h) / 2` so a square image is a circular avatar;
`bordered` adds a crisp 1px `theme.border` stroke over the
image edge. `alt` is stored as the accessible name (never
painted). An invalid/empty view (bad dimensions, stride or
buffer length) paints a muted placeholder — `theme.surface`
fill plus the 1px border — whenever sized, and never panics.
Damage fires when the buffer identity, view
metadata/dimensions, fit, sample, size, rounding or border
changes; mutating pixels in place behind an unchanged view
needs `context_damage_all`. `image` is non-focusable with the
default cursor, like `separator`/`spacer`.

T21 polish (exact): `center(opts)` centers each visible child
at its preferred size inside the padded rect; `stack(opts)`
layers every visible child over the same padded rect (later
children paint on top and win hit-testing; hidden/disabled
top layers fall through). Both take `{pad, hidden, grow,
align}` with `pad < 0` clamped to 0 and close with `end`.
`checkbox` gains `indeterminate` (accented box with a crisp
horizontal dash instead of the check mark). `progress` gains
`indeterminate` + `phase` (wrapped to `[0, 1)`; an accent
segment one third of the track slides across) and
`thickness` (bar thickness in logical px; `<= 0` is the
shipped 4px). `segmented` accepts `active = -1` for no
segment active (custom values matching no preset); clicking
a segment activates it. ONZTABS: `Segmented_Opts.icons`
takes the same per-item `[]Icon_Ref` as tabs (nil/short =
label-only segments); the icon slot widths into measure,
paint, hit-testing and a11y bounds like tabs. `button`/`icon_button` primary ink
is the theme `accent_text` while it meets WCAG AA (4.5:1)
on the rest accent, else the best-contrast candidate
(white/black/`accent_ink`/`accent_stroke`), and
`theme.set_accent` derives `accent_text` the same way
(`theme.contrast_ratio`/`theme.on_accent_ink`). Single-line
controls (`button`, `text_field`, `search_field`,
`select_button`, `stepper`) share the `CONTROL_H` (24px
logical) nominal height at one density. `text_field`
gains `password` (paints `'*'` per rune: measure, paint,
caret and selection all use the masked run while the real
UTF-8 buffer is preserved), `read_only` (focusable, selectable
and copyable; typing, Ctrl+V paste, Ctrl+X cut and delete are
blocked, while app-driven sets still apply) and `invalid`
(crisp `theme.danger_border`). Hosts may supply
`Config.clipboard` (`Clipboard_Iface{ctx, get, set}` with a
caller-owned buffer; the zero value is a safe no-op): Ctrl+C
copies the selection (blocked when `password`), Ctrl+X cuts it
(blocked when `password` or `read_only`) and Ctrl+V pastes at
the caret replacing the selection (blocked when `read_only`;
contents clamp to a 1024-byte stack scratch trimmed to a valid
UTF-8 prefix). Plain C/X/V key events without Ctrl remain the
host's. Mask/paste scratch buffers cap at 1024 runes/bytes.
UIF: `Text_Field_Opts.icon_ref` adds a 16px leading icon
adornment (zero ref reserves and draws nothing); the field
corner radius is `style.radius` when set, else the
`radius_m` theme token (the token `search_field`/
`select_button` already paint with); and text_field,
`select_button` and `button` share the nominal 24 logical px
default control height at the same density.

T23 list/table (exact): `list(ctx, id, row_count, selected, user, get_row, opts)`
and `table(ctx, id, columns, row_count, selected, user, get_cell, opts)` are
one retained node each for virtualized scrolling (`row_height <= 0` means
24 logical px, table header 26px). Paint computes the visible range from
`scroll_y` and calls `get_row`/`get_cell` only for those rows with a
[256]u8 stack buffer, so 10,000-row lists query ~a screenful per frame
with zero steady-state heap allocation. The borrowed `columns` slice and
callbacks must remain valid until `frame_end` paints (same pattern as
`Image_View` / `overlay.menu_items`). Wheel and the slim 6px scrollbar in
the 12px hit lane (thumb drag, track page) scroll; clicks select,
Up/Down/Home/End move selection and auto-scroll into view, and list
Enter/Space reports `activated` once per committed press. An empty list
reports `selected = -1`; a negative `selected` input likewise
means no selection (`-1`, never row 0; Down/Home then take the
first row, Up/End the last); otherwise selection clamps into
range and
`changed` fires only on the committed frame a dispatch lands (adopt
`res.selected` after `frame_end`). Table headers are sticky with a sort
arrow on `sort_col`: clicking a sortable header toggles sort (new column
ascending, same column flips, `sort_changed`), and dragging the 6px
divider between headers resizes the left column clamped to `min_width`
(`<= 0` means 48 logical px; `Col_Resize` cursor on hover and drag),
reporting `col_resized`/`new_col_width` for one frame. Column `width <= 0`
uses its effective min width. Adopt sort/resize results after commit,
like `slider`/`tabs`.

UIF selection style (exact): `List_Opts`/`Table_Opts` gain
`style: Style` and `sel_marker_w` (logical px, `<= 0` = 3). For
list/table, `style.bg` is the cursor-row fill (alpha 0 = solid
`theme.accent`; a translucent colour washes over the surface),
`style.ink` is the cursor-row text ink (alpha 0 = `accent_text`,
or the normal row ink when `bg` is set — never forced), and
`style.border` is an optional left accent-marker colour
(alpha 0 = no marker; pinned to the visible left edge under
horizontal scroll). Rich-cell tints/meta/progress follow the
same ink rule. The zero style is the shipped look.

T29 loading/file-picker (exact): `spinner(ctx, id, phase, opts)` paints one of `Loading_Kind{.Spinner,.Dots,.Pulse}` (zero heap, caller-driven `phase` wrapped to `[0,1)`; `Spinner_Opts.size <= 0` means 16 logical px and `color == 0` means `theme.accent`, with an optional right-hand `label`). `button` opts gain `loading`, `loading_kind`, `loading_label` and `loading_phase`: while `loading` the button keeps its enabled kind identity (accent/danger/default fills and ink, never the disabled tones), paints the animation plus `loading_label` (or its `label` when empty), ignores clicks and Enter/Space, and reports the `Default` cursor — it activates again as soon as the caller clears `loading`. Portable drag events `Drop_Hover{x,y}`, `Drop_Leave{}` and `File_Drop{x,y,path}` join `Event`; `file_picker(ctx, id, selected_path, opts)` is a Precision Compact drop zone showing the selected path or `Drop file here or Browse...` (plus an optional ` (accept)` hint) with a `Browse` button and a `×` clear strip when a path is set. `Drop_Hover` over an enabled picker paints the emerald `theme.accent` border/tint highlight and `Drop_Leave` clears it; `File_Drop` inside latches the path (zero heap) and the next build returns `res.dropped`/`res.dropped_path` (valid until the next frame — copy to adopt), while a click outside the clear strip or Enter/Space while focused returns `browse_clicked` and a click on `×` returns `cleared`; disabled pickers ignore drops, hover and clicks. Adopt all three results only after a committed `frame_end`, like other provisional returns.

T30 text_area (exact): `text_area(ctx, id, value, opts)` returns `(out, changed, err)` with the same staged/committed semantics as `text_field` (a pending dispatch edit wins over the passed value until a commit acknowledges it, and `changed` reports it for that frame). `opts.rows <= 0` means 4 visible lines (the preferred height); lines are explicit `\n` splits, `Enter` inserts `\n`, long lines clip horizontally (no horizontal scroll), and excess lines scroll vertically via the wheel, the slim 6px scrollbar (thumb drag / track page in the 12px hit lane) and auto-scroll to the caret. Editing: Left/Right by cluster (Ctrl by word), Up/Down by line preserving the goal column (Up on the first line lands at its start, Down on the last at its end), Home/End at the current line's bounds, Shift extends the selection across lines, Ctrl+A selects all, Ctrl+Backspace/Delete delete words, Ctrl+C/X/V go through `Config.clipboard` preserving newlines, and click/drag places the caret and selection on any line. `read_only` is focusable, selectable and copyable but not editable; `invalid` paints the crisp `danger_border`; `disabled` is neither focusable nor hit (Default cursor; enabled areas report `Text`); an empty value paints the (possibly multi-line) `placeholder` muted. Node storage reuses kind-scoped fields, so `size_of(ui.Node)` is unchanged.

Pointer buttons and click counts (exact): every pointer
button reaches widgets — a press captures with its host button
code (1 primary, 3 right on the Linux host) and only a release
with the same button activates. `Pointer_Down`/`Pointer_Up`
carry a host `time_ms` (the core never reads an OS clock; all
zero means no timestamps); the core counts repeat presses on
the same node with the same button inside `Config.double_click_ms`
/ `double_click_dist` (defaults 400 ms / 4 device px,
`ui.DEFAULT_DOUBLE_CLICK_MS`/`DEFAULT_DOUBLE_CLICK_DIST`) as
clicks 1, 2, 3... `button_ex` returns `Button_Result{clicked,
button, clicks}` while `button` keeps its exact old `(bool,
Error)` shape; for any other widget call `activation_of(ctx,
id)` right after its proc in the same build. `List_Result` /
`Table_Result` / `File_Picker_Result` gain `button`/`clicks`
fields the same way (0 for Enter/Space and arrows, clicks 1).
Modal focus traps (exact): `push_modal(ctx, root)` (root from
`handle_of_id`) saves the current focus and traps Tab /
Shift+Tab plus pointer focus inside root's subtree until
`pop_modal` restores the saved widget (cleared if it is gone);
`modal_depth` reports nesting (max 8) and `focused_handle`
reads the current focus. `onaz:ui/dialog` `bind_context`
wires this to a modal dialog's content subtree.

`button` opts gain `rounding`: `.Default` (zero value; theme
radius, so existing callers are unchanged), `.Full` (pill,
radius = height/2) or `.Custom` (independent per-corner
`corners` in logical px, `{tl, tr, br, bl}`, scaled and clamped
>= 0), painted with the per-corner canvas fill/stroke including
the darker bottom segment and the focus outline. `button_group`
(opened/closed like `row`, `vertical = true` to stack) overlaps
adjacent visible buttons by 1px so their borders collapse into
one seam: outer corners come from the group's rounding/corners,
inner corners are sharp, a single child keeps all four, and a
hovered/pressed/focused child repaints on top at the seam.

## Precision Compact skin (built-in defaults)

One shared desktop style for light and dark — no bevel, raised,
inner-line, 3D or shadow painting anywhere. Flat near-square
controls (`theme.radius` 2), 13px text, nominal 24px control
height for buttons/fields/checkboxes (scaled with the frame and
never below the real font line plus 4px vertical insets; primary
buttons are measured bold because they paint bold), default
spacing `gap` 6, 8px horizontal inset. Borders are a crisp
continuous 1px stroke with a slightly darker bottom-edge tone
(`theme.border_bottom`). At 1× the default focus outline replaces
the border pixel and adds one pixel outside. Text, caret and padding
stay in place. Ancestor clips still apply. Button/field backgrounds
fill as rounded rects matching the border, so no square corners
poke out. State fills are subtle
(`hover`/`pressed`); primary hover is a derived 10% white tint
of `accent`, pressed a derived shade, and when `focus` is too
close to the primary fill to read (the default green on green)
the band switches to the contrasting `accent_text` ink directly
against the fill — a host focus colour far from the fill is kept.
A disabled primary is flat neutral like a disabled default
(`disabled_bg` fill, uniform `border`, `disabled` ink, no accent
anywhere). Danger buttons (`Button_Kind.Danger`) paint the optional
`danger_bg` fill with `danger_text` ink and a crisp 1px
`danger_border` (steady across states, darker shade along the
bottom edge), with hover/press fills derived from `danger_bg`
(10% white tint / 85% shade, like primary) and fallbacks to
`surface`/`text`/`border` when the tokens are unset; a disabled
danger is flat neutral exactly like a disabled primary/default. Toggles paint a pill track with a sliding knob (emerald
`accent` when on), radios a ring with an accent dot when selected,
sliders an `accent` filled track with a draggable thumb, and
separators a crisp 1px `border` line. Progress uses the emerald
`accent` (pressed/checked/bottom tones are derived shades, so
host accent overrides carry through), disabled controls use
`disabled_bg` fill with `disabled` ink, progress is a thin 4px
centred bar, and the checked box draws a real check mark in
`accent_text`. Labels, ghost buttons and the progress slot are
transparent (alpha-0 fill is a no-op in `onaz:gfx/canvas`; damage is
cleared to `theme.bg` first, so no black/stale pixels appear) —
they show the container surface beneath them. Focused fields
caret in `theme.focus` and empty fields show their committed
placeholder in `theme.muted`. Every token stays overridable via
the `theme.Theme` value; no new caller fields are required.

## Frame contract

1. `dispatch` host events (pointer/key/text/wheel) against the last
   committed rects, before `frame_begin`. Input never touches a
   half-built frame.
2. `frame_begin` → widget calls → `frame_end`, which returns
   `(committed, err)`. Build returns are **provisional**: stage side
   effects in app state and apply them only when `committed` is true.
   A rolled-back frame (latched error, measure failure) leaves the
   previous tree, rects, damage and committed strings untouched, and
   pending activations/edits fire on the next committed frame —
   exactly once from the app's point of view.
3. `frame_end` paints damage rects into the host surface and arms an
   acknowledgement gate: call `context_present_ack` after presenting
   (`true`) or cancelling/discarding the buffer (`false`), before
   the next dispatch or `frame_begin`. `false` retains **all**
   unpresented damage; `true` after a paint error retains only the
   failed rects. `frame_end` itself never presents.

**Backing-buffer rule:** incremental paint repaints only damage
rects, so the presented buffer must still be the previous frame's
pixels. When the host switches to a fresh/cleared buffer (new
surface, resize realloc, first frame), call `context_damage_all`
before `frame_begin` so the whole surface is repainted.
`context_theme_changed` does the same after theme mutations.

## Identity

A node is named by its parent, a `u64` key and its kind.

- `column_at`, `row_at`, `label_at` and `button_at` make the key from the
  call location. They take no id and return no error.
- `opts.key` (an `int`) tells apart the items of one loop when they can
  move or be removed. Without it, repeats are matched by call order.
- `opts.id` replaces the location: the key is a hash of the string. Only
  such nodes store an id (`handle_of_id`, tests, accessibility).
- The older procedures that take `id: string` follow the same rules. A
  repeated id is numbered by call order and never fails a frame.
- The first error of a frame stops the later primitives. `frame_end`
  returns it and `context_error_location` says where it happened.
- A build with `-source-code-locations:none` fails to compile.

## Animation (U12)

Optional, caller-owned, zero-idle-cost. Bind storage with
`Config.anims` (a fixed `[]Anim_Entry` side pool; nil/empty
disables animation and keeps the settled pre-U12 look) and set
`Config.reduced_motion` for instant transitions. `Node` is
unchanged (1088 bytes): entries are keyed by node-id hash plus
slab index plus generation. The core reads no clock: the host
injects monotonic milliseconds with `context_tick(&ctx, now_ms)`
before dispatching a batch and before `frame_begin` (`Pointer_Down`
and `Pointer_Up` `time_ms` is strictly for double-click intervals
and never advances the animation clock, so OS input-clock drift
cannot stall animations or smooth scrolling). Covered transitions:
hover/press colour fades on buttons, icon buttons, chips,
select buttons, nav rows and toggles (switch knob slides),
the focus-ring fade-in, and eased wheel/keyboard/page
scrolling in scroll containers and lists/tables (thumb drags
stay instant). Damage covers only animating nodes' rects.

Wake contract for hosts: after dispatch and after `frame_end`,
call `context_next_frame_at(&ctx) -> (at_ms, active)`.
`(0, false)` means idle: block with no timer armed. When
active, `at_ms` (host-clock time, capped 16 ms ahead) is when
to redraw next: request a platform frame
(`platform.window_request_frame`, compositor-paced) and/or
arm a one-shot timeout of `at_ms - now`; on the wake call
`context_tick` with the new time and frame again. Until the
first `context_tick`, transitions settle instantly, so
single-frame snapshot renders are byte-identical to the
settled look. `context_set_reduced_motion` flips the flag at
runtime (snaps in-flight transitions and damages all). `ui/app`
calls it for every window when the system's own reduced-motion
setting changes (`onaz:platform/preferences`).

## Accessibility (U10)

Opt-in snapshot for OS bridges (M3: UI Automation /
AT-SPI / NSAccessibility). Off by default with zero cost:
bind caller pools and set `Config.a11y_enabled = true`
(`a11y_nodes` + `a11y_prev` required, `a11y_changes` and
`a11y_overrides` sized like the PF2/U12 side pools) or
accessibility is inert. After every committed frame the
core rebuilds `a11y_snapshot(ctx) -> []A11y_Node` in
preorder: stable `A11y_Id` (slab index+generation, valid
exactly while the widget lives), parent id + `child_count`,
`role` (window, group, button, checkbox, switch, radio,
text field/area, label, list, table + column headers,
tab list/tab, menu/menu item, slider, spin button,
progress bar, combo box, scroll area, image, separator;
`a11y_role_name` gives the bridge spelling), accessible
`name`/`description`, `value_text` or numeric
`value_num` with `min_val`/`max_val`/`step_val`, state bits
(focused, focusable, disabled, checked/mixed, selected,
expanded, pressed, read-only, required, invalid, modal,
hidden, indeterminate), action bits and device-px
`bounds`. `a11y_change_list(ctx)` returns the frame diff
(added/changed in preorder, then removed, plus
`focus_changed`/`prev_focus`/`focus`) so bridges raise
events without re-diffing. Pool overflow truncates and
sets `A11y_Changes.overflow`. Strings borrow the
committed half (valid until the next `frame_begin`).
`size_of(Node)` stays 1088: names/values compute from
committed fields; overrides live in the side table.

Names: explicit `opts.name` wins, then the widget label,
then kind fallbacks (placeholder for fields, tooltip for
icon buttons, alt for images, title for cards), then the
widget id for focusable kinds. `opts.a11y_name` /
`opts.a11y_description` (every widget opts struct) override
both via the side table, staged and committed like every
other prop (rolled-back frames keep the old override);
`opts.required` exists on text field/area/search and
reports the Required state. Password fields never expose
a text value. Composite widgets emit synthetic child
entries (tabs/segmented segments, menu bar titles, table
column headers) with segment bounds and Selected/Expanded
states. UIF: visible list/table rows are materialized too —
one `row` entry per visible row (name joined from the cell
texts, `value_num` = row index, min 0, max row_count-1,
Selected state, bounded by the row rect) with one `cell`
entry per column under it (tables). Callbacks run at commit
over the visible range only; retained names are copied past
the committed strings. Pressing a row entry selects that row.
The list/table parent carries the selection index as its
numeric value only while a row is selected.

Actions: `a11y_invoke(ctx, id, action, text_value,
num_value) -> (bool, Error)` between frames. Press/Toggle
stage the same pending activation a click or Enter/Space
dispatches (button/checkbox/toggle/radio/chip/select/nav/
file picker/list activation/tab select/menu open/header
sort/canvas-view click), Set_Value stages slider/stepper/
split/list/table/tab pendings or replaces text through
the real edit path, Expand toggles the menu bar, Focus
and Scroll_Into_View act at once via `set_focus`/
`reveal_focus`. Unavailable actions return `(false, nil)`;
stale ids `(false, Bad_Handle)`. Sibling packages mirror
this: `onaz:ui/overlay` `a11y_snapshot`/`a11y_invoke`
(menu/dialog panel + rows, invoked as a synthesized
click returning `input`'s Result) and `onaz:ui/dialog`
likewise (panel + close/footer buttons, reserved id tags
1/2 via `ui.a11y_reserved_id` so bridges can merge trees).
Core `Link`/`Dialog`/`Tooltip` roles are reserved for
bridges; no core widget kind maps to them yet.

## Cursor

`cursor_kind(&ctx) -> Cursor_Kind` (`Default` / `Pointer` / `Text` /
`Col_Resize` / `Row_Resize`)
reports the cursor intent for the tracked pointer against the
committed tree, so the host can set its OS cursor shape (hand for
buttons/checkboxes/toggles/radios/sliders/tabs/icon buttons,
`Col_Resize` over a horizontal `split_pane` divider and
`Row_Resize` over a vertical one's divider — hover or capture
drag, never inside the panes — I-beam for text fields and text areas,
default arrow for everything else, separators/spacers included). It reuses the one committed hit-test — no second
region list: an eligible capture wins for the whole drag, otherwise
the hit node at the last tracked position decides, which covers
disabled/hidden nodes and nodes moved, scrolled, swept or disabled
under a stationary pointer. Pointer leave/`Cancel` and window
focus loss drop the tracked position (next `Pointer_*` event
re-tracks it), so the answer is `Default` until re-entry. The
query is pure (no allocation, damage or hover mutation) and safe
for nil/uninitialised contexts; call it after a dispatch/draw
batch, per event — never poll it.

## Storage (caller-owned, fixed at init)

- `nodes` slab: holds committed + staged-new nodes at once; size for
  peak committed plus one frame of replacements (whole-tree swap
  needs up to 2x the live tree) or frames fail `Out_Of_Nodes` and
  roll back cleanly.
- `strings_a`/`strings_b`: equal-length ping-pong halves. Every
  build packs the live string set (ids, labels, accessible names,
  field buffers) into the staging half; commit swaps halves and the
  old half is rewound. Each half must hold the largest live set plus
  typed-growth slack between builds. Frequently changing text (a
  progress label) therefore never exhausts storage over time.
- `damage`: rect storage for `canvas.Damage` (capacity overflow
  falls back to full-surface repaint inside canvas).
- `measure_cache`/`para_cache` (PF2): caller slices of
  `MEASURE_CACHE_MAX`/`PARA_CACHE_MAX` entries caching text
  widths and paragraph layouts by (text hash, style, theme
  generation, wrap opts), so unchanged lines/words/breaks are
  measured once per edit instead of per frame. Nil disables
  caching entirely (the pre-PF2 behaviour). `context_damage_rects`
  exposes the painted damage (valid until ack) for partial
  host presents.
- No heap allocation in steady state; layout scratch uses
  `context.temp_allocator`, reset by the caller per event batch.
  Nothing is freed by the core: `context_reset` rewinds storage for
  reuse by the caller.

## Text

The host supplies `Text_Iface{measure, draw, metrics}` in device
pixels (the core scales `theme.font_size` first). Optional
`step_cluster` supplies grapheme stepping; when nil the core falls
back to UTF-8 rune boundaries (never splits a rune, but combining
clusters may step inside a grapheme — documented M0 simplification).
A measure error fails the frame (rollback); a draw error fails only
that run's paint and is reported after commit.

Text fields support standard keyboard editing: caret motion with
Left/Right/Home/End (Up/Down alias Home/End), Shift extending the
selection, Ctrl+Left/Right jumping by word, Ctrl+Backspace/Delete
deleting the previous/next word (skipping adjacent whitespace;
word characters are alphanumerics and underscore plus non-ASCII
letters, other runs are punctuation), Ctrl+A selecting all, and
typing, Backspace or Delete replacing/deleting the selection. The
selection paints as a translucent `theme.selection` highlight
clipped to the field interior and clears on focus loss.
See the T21 polish paragraph for `password` masking,
`read_only` edit blocks, the `invalid` border and
`Config.clipboard` Ctrl+C/X/V handling.

## M0 simplifications (deliberate, recorded)

- Overlays/popups live in the sibling `onaz:ui/overlay` subpackage
  (post-M0), painted over the committed base frame by the host;
  window chrome gestures stay the host backend's job, as designed.
- No measure cache: text is measured every layout. Correct, just
  not yet tuned; the cache keying is a later optimization.
- Focus repair after a sweep picks the first focusable node rather
  than the nearest successor.
- Wheel: positive `dy`/`dx` scrolls content down/right.
- The vertical scrollbar sits above the content. Its default 6px rail
  and thumb are centered in a 12px hit area. Drag the thumb to scroll,
  even if the pointer slips sideways. Click the track above or below
  the thumb to move by a page. The scroll area reserves the lane
  inside its width whenever content overflows vertically (content
  lays out and clips in the narrower width), so the bar never paints
  over right-edge content; content wider than the viewport keeps
  its width for horizontal scrolling.
- Scroll viewports have a small minimum size (one line / 48 logical
  px), so they shrink below their content instead of overflowing.

## Tests

Headless and deterministic (fake text interface, scripted events):
`odin test . -collection:onaz=<root>` from this directory with the
standard vet flags and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

## Keys, shortcuts, undo, selection, horizontal scroll (U1/U3/U6/U7)

- `Key_Code` mirrors platform (letters, digits, F1-F12, punctuation,
  modifiers + Meta); `Key.mods`/`mods_of` union legacy flags.
- Shortcuts: `Config.shortcuts` caller storage; `shortcut_register`,
  `shortcut_register_scoped`, `shortcut_unregister`, `shortcut_pending`,
  `shortcut_text_of`. Lookup precedes widget keys; plain typing in a
  focused text widget never fires a plain chord.
- Undo: `Config.undo_snaps` caller ring (max 64 snaps, 4 KiB each);
  Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y in text_field/text_area; word-run
  coalescing; paste/cut/delete-selection are single steps.
- Multi-select: `List_Opts.selection`/`Table_Opts.selection`
  (`Selection_Iface`); `bitset_sel_init`/`bitset_sel_iface` ready-made
  caller bitset. Ctrl+click toggle, Shift+click range, Ctrl+A,
  Shift+arrows extend. `sel_changed` on results.
- Horizontal scroll: Shift+wheel and wheel dx; bottom lane when
  content is wider (scroll_area/list/table); nested hand-off via
  `wheel_bubble` remainders. UIF: the lane keys on overflow of
  the full width — a showing vertical lane alone never reserves
  or shows a horizontal lane (arrange reserve and paint agree).
- Node size: 808 -> 896 bytes (c_sel/s_sel Selection_Iface in Node;
  anchor reuses c_min_second, valid reuses c_indet, kind-scoped).
## Wrap, menu bar, canvas view (U5/U9/U8)

- Paragraph text: `Text_Iface` gains optional paragraph procs
  (`layout`, `caret`, `offset_for_point`, `selection_rects`) over
  `Para_Opts{max_w, max_lines, align, ellipsis}` / `Para_Line`.
  Nil procs (or a host error) fall back to the core measure-based
  wrapper in `text_wrap.odin` (word wrap, hard breaks, alignment,
  ellipsis trim); the one-line measure/draw path is unchanged.
  Layouts over `MAX_PARA_LINES` (256) lines stream for caret/hit
  mapping. The playground bridge wires the procs to
  `onaz:gfx/text` paragraph layout (bidi + hit testing).
- `label` wrap & single-line text: `Label_Opts{wrap, max_lines, ellipsis,
  text_align}`. With `wrap = true`, height follows the wrapped line count at
  the arranged width (layout iterates measure/arrange with the width as a hint);
  width preference stays unwrapped, minimum is the longest word. Single-line
  labels (`wrap = false`) also honor `ellipsis = true` and `text_align`
  (`.Start`, `.Center`, `.End`) within the arranged width.
- `text_area` soft wrap: `Text_Area_Opts.wrap`. Up/Down move over
  visual lines with a pixel goal column, Home/End stop at visual
  line bounds, clicks/drags hit-test through the wrapped layout,
  and scrolling/selection paint over visual lines. Off keeps the
  exact hard-line behaviour.
- `menu_bar(ctx, id, titles, opts) -> (open_idx, changed, err)`:
  Alt/F10 focuses the first bar, arrows/Home/End move, Down/
  Enter/Space open, Up/Escape close, click toggles; with a menu
  open, arrows move the open menu too. Hosts render the dropdown
  (see `onaz:ui/overlay`), anchor it with
  `menu_bar_item_rect`, and call `menu_bar_close` on close.
  Mnemonic letters are not interpreted.
- `canvas_view(ctx, id, opts)`: app-drawn node. `opts.user` points
  at an app-owned `Canvas_Cbs{draw, event, user}` (stored on the
  node, so `size_of(Node)` is 1088 bytes (UIS added two 48-byte Style slots; UIM added icon refs, rich-cell and search-hint slots)). Draw gets
  the host canvas clipped to damage intersect node clip, the
  device rect, and intersecting damage; pointer (hover/capture),
  wheel (hover) and key/text (focused, `opts.focusable`) events
  arrive node-relative. `canvas_view_damage(ctx, handle, rel)`
  requests sub-rect redraws (queued when called inside draw).
- Node size: 1088 bytes (UIS Style slots + UIM slots; other fields remain label wrap flags, text-area
  wrap flag, menu-bar open/active and canvas size ride
  kind-scoped fields). Context grew 4296 -> 4480 bytes (paint
  rect/phase + canvas damage queue).

## UIS refresh additions

- `Style` (style.odin) per-widget override on label/button/
  checkbox/progress/text_field/toggle/radio/icon_button/card/
  container opts: `pad_x`/`pad_y` independently control horizontal and vertical
  padding on both leaves and box containers (`Column`, `Row`, `Container`, `Card`,
  `Group_Box`, `Settings_Card`, `Grid`, `Center`, `Stack`), fixed `width`/`height`,
  `radius`, `bg`, `border`, `ink`, `font_size` (logical px), `font_weight` (100-900),
  `italic`. `Container_Opts.transparent = true` lets `column` and `row` inherit
  the parent background instead of painting `theme.surface`. Zero Style is the shipped look byte-for-byte; unset
  sizes use their has_* flags, unset colours are alpha 0.
  A fixed `width`/`height` sets both preferred and minimum
  on that axis; for `icon_button`/`select_button` it also
  wins over `.Stretch` cross-axis fill in row/column/titled/
  grid containers, so a Style-sized icon or select button
  keeps its width (and height) instead of stretching.
- `Text_Style.weight`: 0 derives from bold (400/700) as before;
  an explicit weight rides alongside bold (bold = weight>=600).
- Refresh primitives (primitives.odin, settings_card.odin):
  `chip` (dot + count), `segmented` (tab pending semantics),
  `select_button`, `nav_row` (icon/label/count/selected),
  `toggle_switch` (bare 37x21 switch), `settings_card` +
  `settings_row` (title/hint + trailing controls; an empty or
  whitespace-only hint means no hint line: the title alone
  centres against the trailing control — title/hint
  baselines are `top + ascent` (the first `Text_Iface.metrics`
  return), so the glyph box centres on the control at any
  scale). Icons are
  caller `canvas.Icon` handles; toolbar ghost buttons and the
  leading-icon primary button compose from `icon_button` /
  `button` with a Style. Theme tokens live in ui/theme
  (tokens.odin accessors, `set_accent` for the accent picker).

## UIM additions (M1-M4, M8-M10)

- App icons (app_icon.odin): `App_Icon{subpaths, design_size,
  stroke_width}` is a borrowed stroked path set in design
  coordinates (24-unit grid by default, 1.5 design-unit stroke
  by default) drawn with the canvas stroker under a pushed
  transform. `Icon_Ref{builtin, app, has_builtin}` unifies it
  with `canvas.Icon`: a non-empty ref wins over the positional
  built-in in `button` opts, `icon_button` opts, `nav_row` opts,
  overlay `Menu_Item.icon_ref` and rich table cells. onaz
  embeds no app glyphs; points stay in caller storage.
- `Icon_Button_Opts.style.pad_x` (when `has_pad_x` is set) sets the
  icon inset inside the button rect (default 4px), so a 32x32 toolbar
  button with `pad_x = 8` paints a crisp 16px icon; hovered ghost icon
  buttons darken from `style.ink` to `theme.text`.
- `Search_Field_Opts.icon_ref` stages a leading 16px icon slot (same
  as `Text_Field_Opts.icon_ref`), offsetting text, caret, and hit-testing.
- Focus outlines follow `:focus-visible`: keyboard (`Tab`, `F10`/`Alt`)
  and accessibility focus paint the 2px outline on every focusable
  control; pointer clicks paint the outline only on text inputs
  (`Text_Field`, `Search_Field`, `Number_Input`, `Combo_Box`,
  `Text_Area`) while still moving keyboard focus.
- Rich table cells (list_table_rich.odin, paint_table_rich.odin):
  `Table_Opts.rich_cell` / `table_rich` stage a
  `Table_Rich_Cell_Fn` returning `Table_Cell{kind, text, meta,
  icon_ref, tile_color, tile_label, img, frac, tint}` with kinds
  Text, Icon_Text, Tile (coloured type tile or valid `img`
  thumbnail), Two_Line (13px/550 name over 11.5px muted meta)
  and Progress (thin bar + percent or meta speed text). Setting
  `Table_Opts.flat` omits the outer table border and header
  vertical dividers, paints a surface header + row hairlines,
  soft tinted tiles, and stacked progress cells (`text` + `meta`
  over a full-width 4px bar). Only
  visible rows are queried. Text-only `Table_Cell_Fn` tables
  paint exactly as before (rich runs only when staged).
  `Separator_Opts.style` and `Container_Box_Opts.style.border`
  override the 1px border/line colour when non-zero.
- Check cells (list_table_check.odin): kind `Check` paints a
  tri-state box (`check: Check_State` Unchecked/Checked/
  Partial, checkbox-widget styling) with an optional leading
  tree chevron (`chevron: Chevron_State` None/Right/Down) and
  optional label text right of the box. Body clicks report
  `Table_Result.cell_clicked_row/col` (-1 when none),
  `cell_part` (Cell/Check/Chevron — which painted part was
  hit) and `check_state` at click time; the caller toggles
  its own model for that (row, col) on that frame. In the
  a11y snapshot a Check cell is a Checkbox entry (Checked /
  Mixed states, Expanded when the chevron is down, Toggle
  action). Playground: the refresh page's "Files (check
  tree)" table.
- Stretch columns: `Table_Column.stretch` + `grow` (share weight,
  <= 0 = 1) share the viewport leftover after fixed columns;
  the last stretch column takes the rounding remainder and no
  column drops below its min_width. Content width follows the
  effective widths, so a stretched table never h-scrolls just
  to fill the viewport.
- `stepper` (stepper.odin): minus/value/plus pill, `opts.min_val/
  max_val/step`; pointer zones and Left/Right/Up/Down/Home/End
  keys return the provisional clamped value like tabs.
- `search_field` (search_field.odin): text_field editing plus a
  trailing hint chip while empty (`opts.hint`, e.g. "Ctrl K")
  and a clear button while non-empty; `Search_Result{value,
  changed, cleared}` reports a clear release in the clear rect.
- `node_rect(ctx, handle)` returns a committed node's device
  rect (hosts anchor overlay popups with it); the select list
  half of `select_button` lives in onaz:ui/overlay (below).

## UIF additions

- Selection style on list/table (above): wash fill, unforced
  ink, left marker; `selected < 0` means no selection.
- Tile-label and search hint-chip baselines centre on the
  ascent slot (they read descent as ascent before).
- Horizontal scroll lane only on genuine full-width overflow.
- `text_field`: `radius_m` token radius (style radius wins),
  optional `icon_ref` leading icon, nominal-height parity
  with `select_button`/`button`.
- A11y: visible virtualized rows/cells materialized (above).
All zero-value defaults keep the shipped look; `size_of(Node)`
stays 1088 (selection style rides `c_style`, marker width
a kind-scoped field).

## UWID additions (U4 IME preedit, U11 controls)

- IME preedit (U4, ime.odin): `ui.Ime_Preedit{bytes,
  cursor_begin, cursor_end}`, `ui.Ime_Commit{bytes}` and
  `ui.Ime_Cancel{}` join `Event`, mirroring the platform
  contract (empty preedit or -1/-1 cursors cancel). The
  focused `text_field`/`text_area` (and number/combo
  fields) paint prefix + underlined preedit + suffix with
  the IME caret/selection inside it; the committed buffer
  is untouched until commit replaces the captured range,
  cancel (or Escape, or plain typing) drops it.
  `ime_caret_rect(ctx)` reports the physical-pixel caret
  rect so hosts can call platform `window_set_ime_area`
  (plus `window_set_text_input` on focus change); the
  playground host does this in `host.sync_ime_area`.
- `number_input(ctx, id, value, opts)` (number_input.odin):
  `Number_Result{value, text, changed, valid, invalid}`;
  typed entry gated to numeric chars, Enter commits
  clamped, Up/Down/Page/Wheel step by `opts.step` (<= 0
  means 1), range sanitised like slider. Out-of-range or
  unparseable text shows the danger border and
  `valid=false`; `changed` fires only on a commit gesture.
  Role `spin button`.
- `combo_box(ctx, id, value, item_count, user, get_item,
  opts)` (combo_box.odin): editable field (text_field
  buffer) + chevron + dropdown of case-insensitive
  substring-filtered suggestions painted below the field.
  Typing opens, Down/Up move (wrapping), Enter accepts the
  highlight or free text, Escape closes; chevron and row
  clicks toggle/accept. The list is a popup layer (painted
  after all nodes, hit-tested first, flipping above the
  field when the window has no room below); `opts.open`
  seeds a new node's list open. `Combo_Result{text, changed,
  selected, accepted, accepted_index, open}`; role
  `combo box` with Expanded state.
- `tree_view(ctx, id, row_count, selected, user, get_row,
  opts)` (tree_view.odin): virtualized visible rows over a
  caller-flattened model; `Tree_Row{label, level,
  has_children, expanded, checkable, check}` comes from a
  (`opts.checks` shows a tri-state box on every row)
  `Tree_Row_Fn` in the caller-owned `Config.tree_cbs`
  side pool (like a11y overrides). Indent + chevron
  expand/collapse, optional tri-state check boxes (the
  check-cell look), Left/Right/Up/Down/Home/End/Page keys,
  Enter/Space activation. `Tree_Result{selected, changed,
  activated, activated_row, toggle_row, toggle_to,
  check_row, check_state, button, clicks}` — the caller
  owns expansion/check state and adopts reports after
  commit. Role `tree` with `tree item` children.
- `collapsing_header(ctx, id, title, expanded, opts)`
  (collapsing_header.odin): a container closed with `end`;
  the header row (chevron + title) toggles the body by
  click or Enter/Space. Returns `(expanded_now, toggled,
  err)` provisional like button; while collapsed the body
  measures/arranges/paints as nothing. Role `button`
  with the Expanded state.
