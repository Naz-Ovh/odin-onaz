# onaz:term/widget — Constraint Layout, Widgets & Prompts

Pure-Odin, OS-agnostic, sans-I/O widgets on top of `onaz:term`.
Everything draws into a caller-owned `term.Screen` (back buffer),
clips strictly to its target `Rect` and the screen bounds, and makes
zero heap allocations. Prompts are state machines driven by
`term.Event` values; they perform no I/O.

## Files

| File | Responsibility |
| --- | --- |
| `layout.odin` | `Rect` helpers, `Direction`, `Constraint`, integer `layout_split` solver |
| `block.odin` | `clear`, `Block` borders/title/padding, clipped cell drawing helpers |
| `widgets.odin` | `Paragraph`, `List`, `Tabs`, `Scrollbar` |
| `widgets_data.odin` | `Table`, `Gauge`, `Line_Gauge`, `Sparkline`, `Bar_Chart` |
| `prompts.odin` | `Text_Prompt`, `Confirm_Prompt`, `Select_Prompt`, `Multi_Select_Prompt` |
| `widget_test.odin` | Layout, widget rendering/clipping and prompt event tests |

## API overview

### Geometry and layout

- `Rect{x, y, w, h}`: integer cell rectangle. `rect_empty`,
  `rect_contains`, `rect_inner`, `rect_intersect`.
- `Direction{Horizontal, Vertical}`.
- `Constraint` union: `Length`, `Min`, `Max`, `Percentage`,
  `Ratio{num, den}`, `Fill`. Each variant is a distinct `int` except
  `Ratio`.
- `layout_split(area, dir, constraints, out, spacing := 0) -> (count, ok)`:
  zero-allocation solver writing into the caller-owned `out` slice.
  `Min` and `Max` bounds take priority, then `Length`, `Percentage`,
  `Ratio` and `Max` preferred sizes, and leftover space is shared
  proportionally by `Min` (weight 1) and `Fill(weight)`. Pure fixed
  layouts leave trailing space unused (Ratatui `Flex::Start` style).
  Negative sizes clamp to zero; `Ratio` with `den <= 0` or `num < 0`
  and an undersized `out` return `ok == false` without writing.

### Widgets

Every widget renderer takes `(s: ^term.Screen, area: Rect, widget)`
(or a state pointer) and clips to `area` and the screen:

- `clear(s, area, style := term.Style{})`.
- `Block`: `borders{None, Plain, Rounded, Double, Thick}`, `title`,
  `padding` (`Padding` with `padding_all`), `style`, `border_style`.
  `block_render` draws the block and returns the inner content rect.
- `Paragraph`: `text`, `alignment{Left, Center, Right}`, `wrap`,
  `scroll`, `style`, optional `block`. Wrapping measures grapheme
  clusters and wide CJK/emoji cells with `term.grapheme_width`.
- `List` + `List_State{selected, offset}`: `items`,
  `highlight_symbol`, `highlight_style`, `style`, optional `block`.
  Rendering keeps the selected item visible and updates `offset`.
- `Table` + `Table_State{selected, offset}`: `headers`, `rows`,
  `widths` (`[]Constraint`), `column_spacing`, `highlight_symbol`,
  `header_style`, `style`, `highlight_style`, optional `block`.
  Up to `TABLE_MAX_COLUMNS` (64) columns use stack storage.
- `Tabs`: `titles`, `selected`, `divider` (empty defaults to `│`),
  `highlight_style`, `style`, optional `block`.
- `Gauge` / `Line_Gauge`: `ratio`, optional `label`,
  `filled_style`, `unfilled_style`, `style`, optional `block`.
- `Sparkline`: `values: []u64`, optional `max`, `style`, optional
  `block`; uses block glyphs `▁▂▃▄▅▆▇█`.
- `Bar_Chart`: `bars: []Bar{label, value}`, optional `max`,
  `bar_width`, `bar_gap`, styles, optional `block`; labels are
  centred under each vertical bar.
- `Scrollbar`: `orientation`, `content_len`, `viewport_len`,
  `position`, `track_symbol`, `thumb_symbol`, `track_style`,
  `thumb_style`.

Optional blocks use `Maybe(Block)`. Zero values are valid everywhere.

### Prompts

Prompts are pure state machines: feed `term.Event` to
`*_handle_event(p, ev) -> Prompt_Status` and render with
`*_render(s, area, p)`. `Prompt_Status` is
`Active / Submitted / Cancelled`.

- `Text_Prompt`: inline `TEXT_PROMPT_CAP` UTF-8 buffer, `prompt`,
  `password` masking, `validator` proc (`proc(value: string) -> bool`),
  cursor movement Left/Right/Home/End, Backspace/Delete, UTF-8 Char
  input, paste (`Paste_Event`), Enter submit, Esc cancel. Render sets
  the screen cursor position.
- `Confirm_Prompt`: `prompt`, `value: bool`, `yes_label`,
  `no_label`; `y`/`n` submit, Enter submits, Esc cancels,
  Left/Right/Up/Down/Tab/Space toggle.
- `Select_Prompt`: `options`, `selected` result index, inline filter
  (`SELECT_FILTER_CAP`, case-insensitive substring), Up/Down skip
  non-matching options, Enter submits a match, Esc cancels.
- `Multi_Select_Prompt`: `options`, caller-owned `selected: []bool`,
  `cursor`; Space toggles, Up/Down moves, Enter submits, Esc cancels.

## Example

```odin
package main

import "onaz:term"
import "onaz:term/widget"

main :: proc() {
	s: term.Screen
	_ = term.screen_init(&s, 40, 12)
	defer term.screen_destroy(&s)

	rows: [2]widget.Rect
	widget.layout_split(
		widget.Rect{0, 0, 40, 12},
		.Vertical,
		[]widget.Constraint{widget.Constraint(widget.Length(3)), widget.Constraint(widget.Min(0))},
		rows[:],
		1,
	)
	widget.paragraph_render(&s, rows[0], widget.Paragraph{
		text = "Ready",
		block = widget.Block{
			borders = .Rounded,
			title = "Status",
			padding = widget.padding_all(1),
		},
	})
	prompt: widget.Text_Prompt
	widget.text_prompt_init(&prompt, "Name: ")
	for ev in []term.Event{
		term.Event(term.Key_Event{code = .Char, r = 'A'}),
		term.Event(term.Key_Event{code = .Enter}),
	} {
		if widget.text_prompt_handle_event(&prompt, ev) != .Active {
			break
		}
	}
	widget.text_prompt_render(&s, rows[1], &prompt)
}
```

## Notes and references

- Layout constraints and widget set follow Ratatui; prompts follow
  Inquire's set. The implementation is an idiomatic Odin port with
  integer layout math, fixed inline buffers and no hidden allocation.
- Prompt state machines never touch a terminal. A caller drives the
  `term` TTY/parser/renderer loop.

## Verification

| Check | Linux | Windows | macOS | Notes |
| --- | --- | --- | --- | --- |
| Targeted package check | pass 2026-12-17 | pass 2026-12-17 (cross-check build) | pass 2026-12-17 (cross-check build) | `odin check term/widget` with full vet flags |
| Unit tests | pass 2026-12-17 | not run | not run | 14 tests: rects, every constraint, tiny/overflow rects, every widget, clipping, all four prompts with synthetic events |
| check-cross | pass 2026-12-17 | pass 2026-12-17 | pass 2026-12-17 | `odin check` for `windows_amd64` and `darwin_arm64` |
| Live terminal rendering | not run | not run | not run | not required for sans-I/O widget layer |
