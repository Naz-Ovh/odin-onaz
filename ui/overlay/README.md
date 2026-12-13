# onaz:ui/overlay

Portable in-window overlay controls for `onaz:ui` hosts: action
menus, single-choice selects, anchored info popovers, and
centred modal popups. No OS code, no `foreign`, no allocation,
no dependencies beyond `onaz:canvas`, `onaz:ui` types and `onaz:ui/theme`. The
package is imported only by hosts that use it.

    import "onaz:canvas"
    import ui "onaz:ui"
    import theme "onaz:ui/theme"
    import "onaz:ui/overlay"

    ov_cfg := overlay.Config{
        kind = .Select, anchor = trigger_rect,
        items = choices[:], selected = my_selected,
    }

## Contract

- `Kind :: enum {Dropdown, Select, Popover, Popup}`.
- `Config{kind, anchor, items, selected, title, body, confirm}`:
  `anchor` is the trigger rect (Popup centres instead and
  ignores it); `items`/`selected` drive Dropdown/Select;
  `title`/`body`/`confirm` drive Popover (dismiss action) and
  Popup (Cancel + confirm). All strings are borrowed — keep
  them valid until the next `draw`, as with `onaz:ui` widgets.
- `State{}` zero value is a valid closed state.
  `open(s, cfg)` resets/starts; `close(s)` dismisses silently;
  `is_open(s)` reports state. All procs are nil-safe.
- `input(s, ev) -> Result{closed, accepted, index}` consumes
  every event while open (nothing clicks through): matched
  primary down/up on the same row/button activates; an outside
  Pointer_Down dismisses unaccepted; Escape and window focus
  loss dismiss unaccepted; pointer leave (move off-surface,
  then `ui.Cancel`) only clears the armed press and hover;
  Tab/arrows/Home/End navigate (wrapping), Enter/Space
  activate, wheel scrolls long menus. `closed` is true exactly
  once, on the closing event. `index` is the activated item
  (Dropdown/Select) or -1 (Popover/Popup, dismissals).
- `draw(s, canvas, cfg, text_iface, theme) -> bool` recomputes
  geometry, stores it for hit-testing, and paints when open.
  The caller repaints the base UI first every frame while open
  and invalidates on close. `bounds(s)` returns the last drawn
  panel rect (zero when closed/undrawn). `cursor_kind(s)`
  returns `ui.Cursor_Kind` Pointer over rows/buttons, else
  Default.
- The caller owns the trigger (`ui.button`) and, for Select,
  the final selected index: apply `Result.index` on accept.

## Behaviour notes

- Anchored panels flip above the anchor when they would leave
  the canvas and clamp to an 8px edge margin at any size;
  menus cap at `MAX_VISIBLE_ROWS` (8) rows and scroll with
  keyboard/wheel; Popup/Popover body text wraps to
  `MAX_BODY_LINES` (8) lines. Minimum menu width is 120px.
- Dropdown is an action menu (activating returns the item
  index, no persistent check). Select persists one choice:
  the `selected` row carries an accent check mark, rows keep
  a reserved check column so labels align.
- Popover focus starts on its dismiss action (accepted on
  activation). Popup is modal over one subtle backdrop wash
  (composited once per draw) with Cancel (initial keyboard
  focus) and a primary confirm button; backdrop click cancels.
- Painting uses the shared flat theme tokens: surface panel,
  crisp 1px border with darker bottom tone, 2px radius,
  8px+ insets, 8px body-to-action gap, actions contained
  inside the panel. Text is measured/drawn only through the
  caller's `ui.Text_Iface` (bold primary labels measure bold).
  Focus rings use the centred 2px stroke with contrast
  fallback on primary fills, matching `onaz:ui`.

## Tests

Headless with a fake text interface and scripted events:
`odin test . -collection:onaz=<root>` from this directory with
the standard vet flags and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.