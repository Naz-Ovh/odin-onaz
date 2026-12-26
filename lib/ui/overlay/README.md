# onaz:ui/overlay

Portable in-window overlay controls for `onaz:ui` hosts: action
menus, context menus, single-choice selects, anchored info
popovers, and centred modal popups. No OS code, no `foreign`, no allocation,
no dependencies beyond `onaz:gfx/canvas`, `onaz:ui` types and `onaz:ui/theme`. The
package is imported only by hosts that use it.

    import "onaz:gfx/canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/overlay"

    ov_cfg := overlay.Config{
        kind = .Select, anchor = trigger_rect,
        items = choices[:], selected = my_selected,
    }

    // Rich rows (disabled/separators/shortcuts) and context
    // menus at a pointer point:
    rows := []overlay.Menu_Item{
        {label = "Copy", shortcut = "Ctrl+C"},
        {separator = true},
        {label = "Paste", disabled = true},
    }
    ctx_cfg := overlay.Config{
        kind = .Context_Menu, anchor = {ptr_x, ptr_y, 0, 0},
        menu_items = rows, selected = 0,
    }

## Contract

- `Kind :: enum {Dropdown, Select, Context_Menu, Popover, Popup}`.
- Set `scale = ui.scale_of(c)` in `Config`, or set `shortcut_ctx = c` and leave
  `scale` unset.
- `Config{kind, anchor, items, menu_items, selected, title,
  body, confirm}`: `anchor` is the trigger rect (Popup
  centres instead and ignores it; Context_Menu takes a
  pointer point in `anchor.x`/`anchor.y`, conventionally with
  zero size); `items`/`selected` drive Dropdown/Select;
  when `menu_items` is non-empty it instead drives the rows
  for Dropdown/Select/Context_Menu (see `Menu_Item` below)
  and `Result.index` counts into it; `items` alone keeps the
  original plain-string behaviour unchanged.
  `title`/`body`/`confirm` drive Popover (dismiss action) and
  Popup (Cancel + confirm). All strings are borrowed — keep
  them valid until the next `draw`, as with `onaz:ui` primitives.
- `Menu_Item{label, shortcut, action, children, checked, checkable, radio, group, disabled, separator, icon_ref, danger}`: optional
  right-aligned `shortcut` hint (e.g. `"Ctrl+C"`, muted, or
  disabled-toned when `disabled`); `disabled` rows paint in
  the disabled ink with no hover/highlight and are skipped;
  `separator` rows are compact (`SEPARATOR_HEIGHT` px, vs a
  full text row) border-rule dividers whose label/shortcut
  are ignored. Disabled/separator rows are non-focusable and
  non-activatable by keyboard or pointer. `Config.scale`
  (permille, 0 = unset) scales every panel metric like base
  primitives — text size, pads, row/separator heights, icon and
  check columns, minimum width and edge margins; unset falls
  back to `shortcut_ctx`'s frame scale (`ui.scale_of`), then
  1000. A menu with any checkable/radio/checked row
  reserves one fixed check column for all rows, with
  the icon column after it. The `menu_items`
  slice header is retained in `State` by reference (no copy,
  no allocation, no item-count cap beyond the caller's
  slice): keep it valid and unchanged from `open` until
  `close` (a fresh `draw` Config may replace it). Menu
  width accounts for label + `SHORTCUT_GAP` + shortcut.
- `State{}` zero value is a valid closed state.
  `open(s, cfg)` resets/starts; `close(s)` dismisses silently;
  `is_open(s)` reports state. All procs are nil-safe.
- `input(s, ev) -> Result{closed, accepted, index, button, clicks, path, path_len, checked}` consumes
  every event while open (nothing clicks through): matched
  primary-or-right down/up on the same row/button activates
  (desktop menus accept a right-click release as a choice);
  `button`/`clicks` on the closing result name that press
  (0/1 for keyboard closings); an outside
  Pointer_Down dismisses unaccepted; Escape and window focus
  loss dismiss unaccepted; pointer leave (move off-surface,
  then `ui.Cancel`) only clears the armed press and hover;
  Tab/arrows/Home/End navigate (wrapping, skipping
  disabled/separator rows; Home/End land on the first/last
  selectable row), Enter/Space activate, wheel scrolls long
  menus. The visible window sizes to the canvas height
  available on screen (not a fixed row cap: draw fits as
  many rows as the canvas minus the 8px edge margins hold);
  when rows overflow, a slim scrollbar (theme lane/track/
  thumb, like `ui.list`) shows at the panel's right inside
  edge — lane clicks page by one window and the thumb drags.
  Menu labels stay single-line: a label that does not fit
  beside its shortcut hint is ellipsized (`…`) instead of
  overflowing the shortcut column. `closed` is true exactly
  once, on the closing event. `index` is the activated item
  (Dropdown/Select/Context_Menu) or -1 (Popover/Popup,
  dismissals). When no row is selectable the highlight is
  -1 and Enter/Space/clicks do nothing (Escape/outside
  clicks still dismiss).
- `draw(s, canvas, cfg, text_iface, theme) -> bool` recomputes
  geometry, stores it for hit-testing, and paints when open.
  The caller repaints the base UI first every frame while open
  and invalidates on close. `bounds(s)` returns the last drawn
  panel rect (zero when closed/undrawn). `cursor_kind(s)`
  returns `ui.Cursor_Kind` Pointer over enabled rows/buttons
  (Default over disabled/separator rows), else Default.
- The caller owns the trigger (`ui.button(c, "Open")`) and, for Select,
  the final selected index: apply `Result.index` on accept.

## Behaviour notes

- Anchored panels flip above the anchor when they would leave
  the canvas and clamp to an 8px edge margin at any size;
  menus show as many rows as fit the canvas height (the
  `MAX_VISIBLE_ROWS` constant is only the pre-first-draw
  fallback window) and scroll with keyboard/wheel/scrollbar
  when the rest overflow; Popup/Popover body text wraps to
  `MAX_BODY_LINES` (8) lines. Minimum menu width is 120px.
  Context_Menu is point-anchored with no trigger gap: its
  top-left sits at `(anchor.x, anchor.y)`, flipping so its
  right edge is at `anchor.x` past the right canvas edge
  and its bottom edge is at `anchor.y` past the bottom
  edge, then clamping inside the edge margin (so a
  bottom-right pointer flips the menu left and up).
- Dropdown and Context_Menu are action menus (activating
  returns the item index, no persistent check). Select
  persists one choice:
  the `selected` row has the selected fill and `accent_ink`
  text, with no check column, so row text lines up with the
  button's text. The list is at least as wide as the button.
- Popover focus starts on its dismiss action (accepted on
  activation). Popup is modal over one subtle backdrop wash
  (composited once per draw) with Cancel (initial keyboard
  focus) and a primary confirm button; backdrop click cancels.
- Painting uses the theme tokens: menu panel, 1px border,
  theme radius and shadow, 8px+ insets, 8px body-to-action gap, actions contained
  inside the panel. Text is measured/drawn only through the
  caller's `ui.Text_Iface` (bold primary labels measure bold).
  Focus rings use the centred 2px stroke with contrast
  fallback on primary fills, matching `onaz:ui`.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=<root>` from this directory with
the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
## Submenus, checkable/radio items (U9)

- `Menu_Item` gains `children`, `checked`, `checkable`, `radio`,
  `group`. A row with non-empty `children` is a submenu parent:
  Right/Enter opens it, click opens it, hover opens it after
  `SUBMENU_DELAY_MS` (250 ms) — hosts call `input_tick(s, now_ms)`
  with a monotonic clock to advance hover timing (no tick = no
  hover-open; keyboard/click always work). Left/Escape close one
  level; diagonal pointer travel inside the safe triangle (from
  the previous pointer position across the submenu's near edge)
  never switches or closes. Depth caps at `SUBMENU_MAX` (3).
- `checkable` rows toggle `checked` on activation; `radio` rows
  check exclusively within their `group`. The overlay mutates
  `checked` in the caller's slice, so the slice must reference a
  mutable array. `Result` gains `path`/`path_len` (full index
  chain for a submenu leaf; `index` stays the leaf index) and
  `checked` (post-toggle state). Both are additive: plain menus
  report `path_len == 1`.
- Menu width accounts for the check column and submenu arrow.
  Playground pages: `just playground menu-bar` (Alt/F10, arrows,
  hover a submenu), `wrap-text` and `canvas-view` for the
  sibling U5/U8 specimens.
## Icons, danger rows and the select list (UIM M4/M9)

- `Menu_Item.icon_ref` (a `ui.Icon_Ref`: built-in `canvas.Icon`
  or an app `ui.App_Icon`) draws a leading glyph at
  `MENU_ICON_SIZE` px; when any row at a menu level names an
  icon, the whole level reserves the icon column so labels
  align. `Menu_Item.danger` paints the label, glyph and
  shortcut hint in the theme danger ink (`theme.danger_of`,
  falling back to `danger_text`) for destructive rows.
- `Select_Dropdown` (select.odin) is the list half of
  `ui.select_button`: `select_dropdown_open(s, anchor, items,
  selected, menu_items = nil)` opens a Kind.Select list under
  the button rect (`select_anchor(ctx, id)` resolves it),
  `select_dropdown_input` forwards events (arrows/Home/End/
  Enter/Space/click, wheel scroll) and returns the chosen
  index in `Select_Choice.chosen` with `changed` versus the
  open-time selection, and `select_dropdown_draw` paints it
  over the base UI like `draw`. `select_dropdown_tick` mirrors
  `input_tick` for hosts that advance hover timers.
