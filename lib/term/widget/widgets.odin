// Paragraph, List, Tabs and Scrollbar widgets plus shared widget helpers.
package widget

import "core:unicode/utf8"
import "onaz:term"

// Alignment aligns paragraph rows inside the content area.
Alignment :: enum u8 {
	Left,
	Center,
	Right,
}

// Paragraph renders wrapped or clipped text with optional scroll and Block.
Paragraph :: struct {
	text:      string,
	alignment: Alignment,
	wrap:      bool,
	scroll:    int,
	style:     term.Style,
	block:     Maybe(Block),
}

// List renders selectable items with a scroll state and optional Block.
List :: struct {
	items:            []string,
	highlight_symbol: string,
	highlight_style:  term.Style,
	style:            term.Style,
	block:            Maybe(Block),
}

// List_State is caller-owned selection and scroll state for List.
List_State :: struct {
	selected: int,
	offset:   int,
}

// Tabs renders a horizontal tab strip with a highlighted selection.
Tabs :: struct {
	titles:          []string,
	selected:        int,
	divider:         string,
	highlight_style: term.Style,
	style:           term.Style,
	block:           Maybe(Block),
}

// Scrollbar_Orientation selects a vertical or horizontal scrollbar.
Scrollbar_Orientation :: enum u8 {
	Vertical,
	Horizontal,
}

// Scrollbar renders a track and thumb from content, viewport and position.
Scrollbar :: struct {
	orientation:   Scrollbar_Orientation,
	content_len:   int,
	viewport_len:  int,
	position:      int,
	track_symbol:  string,
	thumb_symbol:  string,
	track_style:   term.Style,
	thumb_style:   term.Style,
}

@(private)
widget_inner :: proc(s: ^term.Screen, area: Rect, block: Maybe(Block), style: term.Style) -> Rect {
	if blk, ok := block.?; ok {
		inner := block_render(s, area, blk)
		fill_style(s, inner, style)
		return inner
	}
	fill_style(s, area, style)
	return area
}

@(private)
trim_line_end :: proc(text: string, start, end_in, width_in: int) -> (int, int) {
	end := end_in
	width := width_in
	for end > start && text[end-1] == ' ' {
		end -= 1
		width -= 1
	}
	if width < 0 {
		width = 0
	}
	return end, width
}

@(private)
next_wrapped_line :: proc(text: string, start: int, max_w: int, wrap: bool) -> (line_end: int, next_pos: int, width: int) {
	if start >= len(text) {
		return len(text), len(text), 0
	}
	if text[start] == '\n' {
		return start, start+1, 0
	}
	if !wrap {
		it := utf8.decode_grapheme_iterator_make(text[start:])
		off := start
		cur := 0
		for {
			glyph, g, ok := utf8.decode_grapheme_iterate(&it)
			if !ok {
				break
			}
			if glyph == "\n" {
				end, w := trim_line_end(text, start, off, cur)
				return end, off+1, w
			}
			if glyph != "\r" && g.width > 0 {
				cur += g.width
			}
			off += len(glyph)
		}
		end, w := trim_line_end(text, start, off, cur)
		return end, len(text), w
	}
	if max_w <= 0 {
		return start, start, 0
	}
	it := utf8.decode_grapheme_iterator_make(text[start:])
	off := start
	cur := 0
	last_space := -1
	last_space_width := 0
	prev_space := false
	for {
		glyph, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			break
		}
		if glyph == "\n" {
			end, w := trim_line_end(text, start, off, cur)
			return end, off+1, w
		}
		if glyph == "\r" {
			off += len(glyph)
			continue
		}
		gw := g.width
		if gw <= 0 {
			off += len(glyph)
			continue
		}
		if gw > 2 {
			gw = 2
		}
		if cur+gw > max_w {
			if cur == 0 {
				next := off + len(glyph)
				return next, next, gw
			}
			if last_space >= start {
				next := last_space
				for next < len(text) && text[next] == ' ' {
					next += 1
				}
				return last_space, next, last_space_width
			}
			next := off
			if glyph == " " {
				for next < len(text) && text[next] == ' ' {
					next += 1
				}
			}
			return off, next, cur
		}
		if glyph == " " {
			if !prev_space {
				last_space = off
				last_space_width = cur
			}
			prev_space = true
		} else {
			prev_space = false
		}
		cur += gw
		off += len(glyph)
	}
	end, w := trim_line_end(text, start, off, cur)
	return end, len(text), w
}

// paragraph_render draws p into area, clipped and without heap allocation.
paragraph_render :: proc(s: ^term.Screen, area: Rect, p: Paragraph) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, p.block, p.style)
	if rect_empty(inner) || len(p.text) == 0 {
		return
	}
	if p.wrap && inner.w <= 0 {
		return
	}
	scroll := max(0, p.scroll)
	row := 0
	pos := 0
	for pos < len(p.text) && row < scroll+inner.h {
		line_end, next_pos, line_w := next_wrapped_line(p.text, pos, inner.w, p.wrap)
		if row >= scroll {
			y := inner.y + (row - scroll)
			x := inner.x
			switch p.alignment {
			case .Left:
			case .Center:
				x += max(0, (inner.w-line_w)/2)
			case .Right:
				x += max(0, inner.w-line_w)
			}
			if line_end > pos {
				draw_text(s, x, y, inner, p.text[pos:line_end], p.style, inner.w)
			}
		}
		row += 1
		if next_pos <= pos {
			if pos < len(p.text) {
				pos += 1
			} else {
				break
			}
		} else {
			pos = next_pos
		}
	}
}

// list_render draws list into area and keeps state selection visible.
list_render :: proc(s: ^term.Screen, area: Rect, list: List, state: ^List_State) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, list.block, list.style)
	if rect_empty(inner) || len(list.items) == 0 {
		return
	}
	sym_w := term.text_width(list.highlight_symbol)
	content_x := inner.x + sym_w
	content_w := max(0, inner.w-sym_w)
	selected := -1
	offset := 0
	if state != nil {
		selected = state.selected
		if selected >= len(list.items) {
			selected = len(list.items) - 1
		}
		offset = max(0, state.offset)
		max_offset := max(0, len(list.items)-inner.h)
		if selected >= 0 {
			if selected < offset {
				offset = selected
			}
			if selected >= offset+inner.h {
				offset = selected - inner.h + 1
			}
		}
		offset = clamp(offset, 0, max_offset)
		state.offset = offset
	}
	rows := min(inner.h, len(list.items)-offset)
	for r in 0 ..< rows {
		idx := offset + r
		y := inner.y + r
		clip_row := Rect{x = inner.x, y = y, w = inner.w, h = 1}
		if idx == selected {
			fill_style(s, clip_row, list.highlight_style)
		}
		row_style := list.style
		if idx == selected {
			row_style = list.highlight_style
		}
		if idx == selected && sym_w > 0 {
			draw_text(s, inner.x, y, clip_row, list.highlight_symbol, row_style, sym_w)
		}
		item_clip := Rect{x = content_x, y = y, w = content_w, h = 1}
		draw_text(s, content_x, y, item_clip, list.items[idx], row_style, content_w)
	}
}

// tabs_render draws the tab strip with the selected tab highlighted.
tabs_render :: proc(s: ^term.Screen, area: Rect, tabs: Tabs) {
	if s == nil {
		return
	}
	inner := widget_inner(s, area, tabs.block, tabs.style)
	if rect_empty(inner) || len(tabs.titles) == 0 {
		return
	}
	row_clip := Rect{x = inner.x, y = inner.y, w = inner.w, h = 1}
	divider := tabs.divider
	if divider == "" {
		divider = "│"
	}
	div_w := term.text_width(divider)
	if div_w <= 0 {
		div_w = 1
	}
	x := inner.x
	for title, i in tabs.titles {
		if x >= inner.x+inner.w {
			break
		}
		style := tabs.style
		if i == tabs.selected {
			style = tabs.highlight_style
		}
		title_w := term.text_width(title)
		draw_text(s, x, inner.y, row_clip, title, style)
		x += title_w
		if i < len(tabs.titles)-1 {
			if x < inner.x+inner.w {
				draw_text(s, x, inner.y, row_clip, divider, tabs.style)
			}
			x += div_w
		}
	}
}

// scrollbar_render draws a vertical or horizontal scrollbar into area.
scrollbar_render :: proc(s: ^term.Screen, area: Rect, sb: Scrollbar) {
	if s == nil {
		return
	}
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	track_len := area.h
	if sb.orientation == .Horizontal {
		track_len = area.w
	}
	if track_len <= 0 {
		return
	}
	track_sym := sb.track_symbol
	thumb_sym := sb.thumb_symbol
	if track_sym == "" {
		if sb.orientation == .Horizontal {
			track_sym = "─"
		} else {
			track_sym = "│"
		}
	}
	if thumb_sym == "" {
		thumb_sym = "█"
	}
	track_glyph, track_w := first_glyph(track_sym)
	thumb_glyph, thumb_w := first_glyph(thumb_sym)
	if track_w <= 0 {
		track_glyph = " "
		track_w = 1
	}
	if thumb_w <= 0 {
		thumb_glyph = track_glyph
		thumb_w = track_w
	}
	thumb_len := track_len
	thumb_pos := 0
	content := max(0, sb.content_len)
	viewport := max(0, sb.viewport_len)
	if content > viewport && viewport > 0 && content > 0 {
		ratio_len := (i128(track_len) * i128(viewport)) / i128(content)
		thumb_len = max(1, int(ratio_len))
		if thumb_len > track_len {
			thumb_len = track_len
		}
		max_pos := content - viewport
		pos := clamp(sb.position, 0, max_pos)
		span := track_len - thumb_len
		thumb_pos = int((i128(span) * i128(pos)) / i128(max_pos))
		thumb_pos = clamp(thumb_pos, 0, span)
	} else if viewport <= 0 {
		thumb_len = 0
	}
	for i in 0 ..< track_len {
		in_thumb := i >= thumb_pos && i < thumb_pos+thumb_len
		glyph := track_glyph
		gw := track_w
		style := sb.track_style
		if in_thumb {
			glyph = thumb_glyph
			gw = thumb_w
			style = sb.thumb_style
		}
		x := area.x
		y := area.y + i
		if sb.orientation == .Horizontal {
			x = area.x + i
			y = area.y
		}
		put_glyph_raw(s, x, y, clip, glyph, gw, style)
	}
}
