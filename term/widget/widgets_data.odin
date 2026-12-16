// Table, Gauge, Line_Gauge, Sparkline and Bar_Chart widgets.
package widget

import "core:unicode/utf8"
import "onaz:term"

// TABLE_MAX_COLUMNS bounds the stack storage used for table columns.
TABLE_MAX_COLUMNS :: 64

// Table renders headers and rows using Ratatui constraints per column.
Table :: struct {
	headers:          []string,
	rows:             [][]string,
	widths:           []Constraint,
	column_spacing:   int,
	highlight_symbol: string,
	header_style:     term.Style,
	style:            term.Style,
	highlight_style:  term.Style,
	block:            Maybe(Block),
}

// Table_State is caller-owned selection and scroll state for Table.
Table_State :: struct {
	selected: int,
	offset:   int,
}

@(private)
style_or :: proc(primary, fallback: term.Style) -> term.Style {
	if primary == (term.Style{}) {
		return fallback
	}
	return primary
}

@(private)
clamp_ratio :: proc(r: f64) -> f64 {
	if !(r > 0) {
		return 0
	}
	if r >= 1 {
		return 1
	}
	return r
}

@(private)
table_column_count :: proc(t: Table) -> int {
	n := max(len(t.headers), len(t.widths))
	for row in t.rows {
		if len(row) > n {
			n = len(row)
		}
	}
	return min(n, TABLE_MAX_COLUMNS)
}

// table_render draws t into area and keeps state selection visible.
table_render :: proc(s: ^term.Screen, area: Rect, t: Table, state: ^Table_State) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, t.block, t.style)
	if rect_empty(inner) {
		return
	}
	cols_n := table_column_count(t)
	if cols_n <= 0 {
		return
	}
	sym_w := term.text_width(t.highlight_symbol)
	table_x := inner.x + sym_w
	table_w := max(0, inner.w-sym_w)
	table_area := Rect{x = table_x, y = inner.y, w = table_w, h = inner.h}
	constraints: [TABLE_MAX_COLUMNS]Constraint
	cols: [TABLE_MAX_COLUMNS]Rect
	for i in 0 ..< cols_n {
		if i < len(t.widths) {
			constraints[i] = t.widths[i]
		} else {
			constraints[i] = Constraint(Fill(1))
		}
	}
	_, ok := layout_split(table_area, .Horizontal, constraints[:cols_n], cols[:cols_n], max(0, t.column_spacing))
	if !ok {
		return
	}
	header_rows := 0
	if len(t.headers) > 0 {
		header_rows = 1
		header_style := style_or(t.header_style, t.style)
		for i in 0 ..< cols_n {
			if i >= len(t.headers) {
				break
			}
			col := cols[i]
			cell_clip := Rect{x = col.x, y = inner.y, w = col.w, h = 1}
			draw_text(s, col.x, inner.y, cell_clip, t.headers[i], header_style, col.w)
		}
	}
	body_h := inner.h - header_rows
	if body_h <= 0 || len(t.rows) == 0 {
		return
	}
	selected := -1
	offset := 0
	if state != nil {
		selected = state.selected
		if selected >= len(t.rows) {
			selected = len(t.rows) - 1
		}
		offset = max(0, state.offset)
		max_offset := max(0, len(t.rows)-body_h)
		if selected >= 0 {
			if selected < offset {
				offset = selected
			}
			if selected >= offset+body_h {
				offset = selected - body_h + 1
			}
		}
		offset = clamp(offset, 0, max_offset)
		state.offset = offset
	}
	visible := min(body_h, len(t.rows)-offset)
	for r in 0 ..< visible {
		row_idx := offset + r
		y := inner.y + header_rows + r
		row := t.rows[row_idx]
		row_style := t.style
		is_selected := row_idx == selected
		if is_selected {
			row_style = t.highlight_style
			fill_style(s, Rect{x = inner.x, y = y, w = inner.w, h = 1}, t.highlight_style)
			if sym_w > 0 {
				sym_clip := Rect{x = inner.x, y = y, w = sym_w, h = 1}
				draw_text(s, inner.x, y, sym_clip, t.highlight_symbol, t.highlight_style, sym_w)
			}
		}
		for i in 0 ..< cols_n {
			if i >= len(row) {
				break
			}
			col := cols[i]
			cell_clip := Rect{x = col.x, y = y, w = col.w, h = 1}
			draw_text(s, col.x, y, cell_clip, row[i], row_style, col.w)
		}
	}
}

// Gauge renders a horizontal progress bar with optional centered label.
Gauge :: struct {
	ratio:          f64,
	label:          Maybe(string),
	filled_style:   term.Style,
	unfilled_style: term.Style,
	style:          term.Style,
	block:          Maybe(Block),
}

@(private)
draw_centered_label :: proc(
	s: ^term.Screen,
	area: Rect,
	row: int,
	label: string,
	filled_style, unfilled_style: term.Style,
	filled_w: int,
) {
	if len(label) == 0 || area.w <= 0 {
		return
	}
	label_w := term.text_width(label)
	x := area.x + max(0, (area.w-label_w)/2)
	y := area.y + row
	clip := Rect{x = area.x, y = y, w = area.w, h = 1}
	cx := x
	it := utf8.decode_grapheme_iterator_make(label)
	for {
		glyph, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			break
		}
		if glyph == "\n" || glyph == "\r" {
			break
		}
		gw := g.width
		if gw <= 0 {
			continue
		}
		if gw > 2 {
			gw = 2
		}
		style := unfilled_style
		if cx-area.x < filled_w {
			style = filled_style
		}
		if !put_glyph_raw(s, cx, y, clip, glyph, gw, style) {
			break
		}
		cx += gw
	}
}

// gauge_render draws a filled/unfilled progress bar with optional label.
gauge_render :: proc(s: ^term.Screen, area: Rect, g: Gauge) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, g.block, g.style)
	if rect_empty(inner) {
		return
	}
	unfilled := style_or(g.unfilled_style, g.style)
	filled := style_or(g.filled_style, unfilled)
	fill_style(s, inner, unfilled)
	ratio := clamp_ratio(g.ratio)
	filled_w := clamp(int(ratio*f64(inner.w)+0.5), 0, inner.w)
	if filled_w > 0 {
		fill_style(s, Rect{x = inner.x, y = inner.y, w = filled_w, h = inner.h}, filled)
	}
	if label, ok := g.label.?; ok {
		draw_centered_label(s, inner, inner.h/2, label, filled, unfilled, filled_w)
	}
}

// Line_Gauge renders a horizontal line progress bar with optional label.
Line_Gauge :: struct {
	ratio:          f64,
	label:          Maybe(string),
	filled_style:   term.Style,
	unfilled_style: term.Style,
	style:          term.Style,
	block:          Maybe(Block),
}

// line_gauge_render draws a line progress bar using thick line glyphs.
line_gauge_render :: proc(s: ^term.Screen, area: Rect, g: Line_Gauge) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, g.block, g.style)
	if rect_empty(inner) {
		return
	}
	unfilled := style_or(g.unfilled_style, g.style)
	filled := style_or(g.filled_style, unfilled)
	fill_style(s, inner, unfilled)
	ratio := clamp_ratio(g.ratio)
	filled_w := clamp(int(ratio*f64(inner.w)+0.5), 0, inner.w)
	row := inner.h/2
	y := inner.y + row
	line_clip := Rect{x = inner.x, y = y, w = inner.w, h = 1}
	for x in 0 ..< inner.w {
		style := unfilled
		glyph := "─"
		if x < filled_w {
			style = filled
			glyph = "━"
		}
		put_glyph_raw(s, inner.x+x, y, line_clip, glyph, 1, style)
	}
	if label, ok := g.label.?; ok {
		draw_centered_label(s, inner, row, label, filled, unfilled, filled_w)
	}
}

// Sparkline renders the latest u64 values as Unicode block bars.
Sparkline :: struct {
	values: []u64,
	max:    Maybe(u64),
	style:  term.Style,
	block:  Maybe(Block),
}

@(private)
SPARK_BLOCKS := [8]string{"▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"}

// sparkline_render draws sp into the top row of its content area.
sparkline_render :: proc(s: ^term.Screen, area: Rect, sp: Sparkline) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, sp.block, sp.style)
	if rect_empty(inner) || len(sp.values) == 0 {
		return
	}
	max_val: u64 = 0
	has_max := false
	if m, ok := sp.max.?; ok {
		max_val = m
		has_max = true
	}
	if !has_max {
		for v in sp.values {
			if v > max_val {
				max_val = v
			}
		}
	}
	count := min(len(sp.values), inner.w)
	start := len(sp.values) - count
	for i in 0 ..< count {
		v := sp.values[start+i]
		level := 0
		if max_val > 0 {
			scaled := (u128(v) * 7) / u128(max_val)
			if scaled > 7 {
				scaled = 7
			}
			level = int(scaled)
		}
		glyph := SPARK_BLOCKS[clamp(level, 0, 7)]
		put_glyph_raw(s, inner.x+i, inner.y, inner, glyph, 1, sp.style)
	}
}

// Bar is one labeled value in a Bar_Chart.
Bar :: struct {
	label: string,
	value: u64,
}

// Bar_Chart renders vertical bars with labels underneath.
Bar_Chart :: struct {
	bars:        []Bar,
	max:         Maybe(u64),
	bar_width:   int,
	bar_gap:     int,
	style:       term.Style,
	bar_style:   term.Style,
	label_style: term.Style,
	block:       Maybe(Block),
}

// bar_chart_render draws bc into area, clipping bars and labels to its bounds.
bar_chart_render :: proc(s: ^term.Screen, area: Rect, bc: Bar_Chart) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, bc.block, bc.style)
	if rect_empty(inner) || len(bc.bars) == 0 {
		return
	}
	max_val: u64 = 0
	has_max := false
	if m, ok := bc.max.?; ok {
		max_val = m
		has_max = true
	}
	label_w := 0
	for b in bc.bars {
		w := term.text_width(b.label)
		if w > label_w {
			label_w = w
		}
		if !has_max && b.value > max_val {
			max_val = b.value
		}
	}
	bar_style := style_or(bc.bar_style, bc.style)
	label_style := style_or(bc.label_style, bc.style)
	bar_w := max(1, bc.bar_width)
	slot_content := max(bar_w, label_w)
	if slot_content <= 0 {
		slot_content = 1
	}
	gap := max(0, bc.bar_gap)
	stride := slot_content + gap
	label_rows := 0
	if inner.h >= 2 {
		label_rows = 1
	}
	plot_h := inner.h - label_rows
	slot_x := inner.x
	for b in bc.bars {
		if slot_x >= inner.x+inner.w {
			break
		}
		bar_h := 0
		if max_val > 0 && plot_h > 0 {
			scaled := (u128(b.value) * u128(plot_h)) / u128(max_val)
			if scaled > u128(plot_h) {
				scaled = u128(plot_h)
			}
			bar_h = int(scaled)
		}
		bar_x := slot_x + (slot_content-bar_w)/2
		clip_w := min(slot_content, inner.x+inner.w-slot_x)
		bar_clip := Rect{x = slot_x, y = inner.y, w = clip_w, h = plot_h}
		for c in 0 ..< bar_w {
			x := bar_x + c
			for r in 0 ..< bar_h {
				y := inner.y + plot_h - 1 - r
				put_glyph_raw(s, x, y, bar_clip, "█", 1, bar_style)
			}
		}
		if label_rows > 0 && len(b.label) > 0 {
			y := inner.y + plot_h
			lx := slot_x + max(0, (slot_content-term.text_width(b.label))/2)
			label_clip := Rect{x = slot_x, y = y, w = clip_w, h = 1}
			draw_text(s, lx, y, label_clip, b.label, label_style, clip_w)
		}
		slot_x += stride
	}
}
