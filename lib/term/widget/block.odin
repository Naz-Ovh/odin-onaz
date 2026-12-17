// Clipped cell drawing helpers, clear, padding and Block borders.
package widget

import "core:unicode/utf8"
import "onaz:term"

// Padding is the inner spacing on each side of a Block.
Padding :: struct {
	left:   int,
	right:  int,
	top:    int,
	bottom: int,
}

// padding_all returns uniform padding on all four sides.
@(require_results)
padding_all :: proc(n: int) -> Padding {
	v := max(0, n)
	return Padding{left = v, right = v, top = v, bottom = v}
}

// Border_Kind selects the border glyph set drawn by Block.
Border_Kind :: enum u8 {
	None,
	Plain,
	Rounded,
	Double,
	Thick,
}

// Block draws an optional border, title and padding around a widget area.
Block :: struct {
	borders:      Border_Kind,
	title:        string,
	padding:      Padding,
	style:        term.Style,
	border_style: term.Style,
}

// clear fills area with blank cells in style, clipped to the screen.
clear :: proc(s: ^term.Screen, area: Rect, style := term.Style{}) {
	fill_style(s, area, style)
}

@(private)
screen_clip :: proc(s: ^term.Screen, area: Rect) -> Rect {
	if s == nil || s.width <= 0 || s.height <= 0 {
		return {}
	}
	return rect_intersect(area, Rect{0, 0, s.width, s.height})
}

@(private)
set_glyph_cell :: proc(c: ^term.Cell, text: string, width: int, style: term.Style) {
	c.style = style
	c.len = 0
	if width <= 0 {
		c.width = 0
		return
	}
	c.width = u8(clamp(width, 1, 2))
	n := min(len(text), term.CELL_TEXT_CAP)
	for n > 0 && n < len(text) && text[n]&0xC0 == 0x80 {
		n -= 1
	}
	copy(c.text[:n], text[:n])
	c.len = u8(n)
}

@(private)
repair_wide_partner :: proc(s: ^term.Screen, x, y: int) {
	if s == nil || x < 0 || y < 0 || x >= s.width || y >= s.height {
		return
	}
	cells := s.back
	idx := y*s.width + x
	if idx < 0 || idx >= len(cells) {
		return
	}
	c := &cells[idx]
	if c.width == 2 && x+1 < s.width {
		partner := idx + 1
		if partner < len(cells) && cells[partner].width == 0 && cells[partner].len == 0 {
			cells[partner] = term.cell_blank()
		}
	} else if c.width == 0 && c.len == 0 && x > 0 {
		partner := idx - 1
		if partner >= 0 && cells[partner].width == 2 {
			cells[partner] = term.cell_blank()
		}
	}
}

@(private)
put_blank :: proc(s: ^term.Screen, x, y: int, clip: Rect, style: term.Style) {
	if s == nil || !rect_contains(clip, x, y) {
		return
	}
	if x < 0 || y < 0 || x >= s.width || y >= s.height {
		return
	}
	repair_wide_partner(s, x, y)
	idx := y*s.width + x
	if idx >= 0 && idx < len(s.back) {
		s.back[idx] = term.cell_blank(style)
	}
}

@(private)
put_glyph_raw :: proc(s: ^term.Screen, x, y: int, clip: Rect, glyph: string, width: int, style: term.Style) -> bool {
	if s == nil || width <= 0 || len(glyph) == 0 {
		return false
	}
	w := min(width, 2)
	if !rect_contains(clip, x, y) {
		return false
	}
	if x < 0 || y < 0 || x >= s.width || y >= s.height {
		return false
	}
	if w == 2 && (x+1 >= s.width || !rect_contains(clip, x+1, y)) {
		return false
	}
	repair_wide_partner(s, x, y)
	if w == 2 {
		repair_wide_partner(s, x+1, y)
	}
	idx := y*s.width + x
	if idx < 0 || idx >= len(s.back) {
		return false
	}
	set_glyph_cell(&s.back[idx], glyph, w, style)
	if w == 2 && idx+1 < len(s.back) {
		s.back[idx+1] = term.cell_continuation(style)
	}
	return true
}

@(private)
put_glyph_i64 :: proc(s: ^term.Screen, xi, yi: i64, clip: Rect, glyph: string, width: int, style: term.Style) -> bool {
	clip_x := i64(clip.x)
	clip_y := i64(clip.y)
	if xi < clip_x || yi < clip_y || xi >= clip_x+i64(clip.w) || yi >= clip_y+i64(clip.h) {
		return false
	}
	return put_glyph_raw(s, int(xi), int(yi), clip, glyph, width, style)
}

@(private)
fill_style :: proc(s: ^term.Screen, area: Rect, style: term.Style) {
	clip := screen_clip(s, area)
	if rect_empty(clip) {
		return
	}
	for y in clip.y ..< clip.y+clip.h {
		for x in clip.x ..< clip.x+clip.w {
			put_blank(s, x, y, clip, style)
		}
	}
}

@(private)
draw_text :: proc(s: ^term.Screen, x, y: int, clip: Rect, text: string, style: term.Style, limit := -1) -> int {
	if s == nil || len(text) == 0 || rect_empty(clip) {
		return 0
	}
	draw_clip := rect_intersect(clip, Rect{0, 0, max(0, s.width), max(0, s.height)})
	if rect_empty(draw_clip) {
		return 0
	}
	cx := x
	used := 0
	it := utf8.decode_grapheme_iterator_make(text)
	for {
		glyph, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			break
		}
		if glyph == "\n" || glyph == "\r" {
			break
		}
		if glyph == "\t" {
			spaces := 8 - (used % 8)
			for _ in 0 ..< spaces {
				if limit >= 0 && used >= limit {
					break
				}
				if !put_glyph_raw(s, cx, y, draw_clip, " ", 1, style) {
					break
				}
				cx += 1
				used += 1
			}
			continue
		}
		gw := g.width
		if gw <= 0 {
			continue
		}
		if gw > 2 {
			gw = 2
		}
		if limit >= 0 && used+gw > limit {
			break
		}
		if cx < draw_clip.x {
			cx += gw
			used += gw
			continue
		}
		if !put_glyph_raw(s, cx, y, draw_clip, glyph, gw, style) {
			break
		}
		cx += gw
		used += gw
	}
	return used
}

@(private)
first_glyph :: proc(text: string) -> (glyph: string, width: int) {
	if len(text) == 0 {
		return "", 0
	}
	it := utf8.decode_grapheme_iterator_make(text)
	g, info, ok := utf8.decode_grapheme_iterate(&it)
	if !ok {
		return "", 0
	}
	return g, info.width
}

@(private)
Border_Glyphs :: struct {
	tl, tr, bl, br: string,
	horizontal:     string,
	vertical:       string,
}

@(private)
border_glyphs :: proc(kind: Border_Kind) -> (g: Border_Glyphs) {
	switch kind {
	case .None:
	case .Plain:
		g = Border_Glyphs{"┌", "┐", "└", "┘", "─", "│"}
	case .Rounded:
		g = Border_Glyphs{"╭", "╮", "╰", "╯", "─", "│"}
	case .Double:
		g = Border_Glyphs{"╔", "╗", "╚", "╝", "═", "║"}
	case .Thick:
		g = Border_Glyphs{"┏", "┓", "┗", "┛", "━", "┃"}
	}
	return g
}

@(private)
draw_border :: proc(s: ^term.Screen, area: Rect, clip: Rect, style: term.Style, glyphs: Border_Glyphs, title: string) {
	if rect_empty(area) || rect_empty(clip) {
		return
	}
	w := i64(area.w)
	h := i64(area.h)
	x0 := i64(area.x)
	y0 := i64(area.y)
	x1 := x0 + w - 1
	y1 := y0 + h - 1
	clip_x0 := i64(clip.x)
	clip_y0 := i64(clip.y)
	clip_x1 := clip_x0 + i64(clip.w) - 1
	clip_y1 := clip_y0 + i64(clip.h) - 1
	if w >= 2 && h >= 2 {
		put_glyph_i64(s, x0, y0, clip, glyphs.tl, 1, style)
		put_glyph_i64(s, x1, y0, clip, glyphs.tr, 1, style)
		put_glyph_i64(s, x0, y1, clip, glyphs.bl, 1, style)
		put_glyph_i64(s, x1, y1, clip, glyphs.br, 1, style)
		hx0 := max(x0+1, clip_x0)
		hx1 := min(x1-1, clip_x1)
		for x in hx0 ..= hx1 {
			put_glyph_i64(s, x, y0, clip, glyphs.horizontal, 1, style)
			put_glyph_i64(s, x, y1, clip, glyphs.horizontal, 1, style)
		}
		vy0 := max(y0+1, clip_y0)
		vy1 := min(y1-1, clip_y1)
		for y in vy0 ..= vy1 {
			put_glyph_i64(s, x0, y, clip, glyphs.vertical, 1, style)
			put_glyph_i64(s, x1, y, clip, glyphs.vertical, 1, style)
		}
	} else if w >= 2 && h == 1 {
		hx0 := max(x0, clip_x0)
		hx1 := min(x1, clip_x1)
		for x in hx0 ..= hx1 {
			put_glyph_i64(s, x, y0, clip, glyphs.horizontal, 1, style)
		}
	} else if w == 1 && h >= 2 {
		vy0 := max(y0, clip_y0)
		vy1 := min(y1, clip_y1)
		for y in vy0 ..= vy1 {
			put_glyph_i64(s, x0, y, clip, glyphs.vertical, 1, style)
		}
	} else if w == 1 && h == 1 {
		put_glyph_i64(s, x0, y0, clip, glyphs.tl, 1, style)
	}
	if len(title) == 0 || y0 < clip_y0 || y0 > clip_y1 {
		return
	}
	start_x := x0 + 2
	if w < 4 {
		start_x = x0
	}
	if start_x > clip_x1 {
		return
	}
	ty := int(y0)
	max_title_w := int(min(w-i64(max(0, start_x-x0)), i64(clip.w)))
	if start_x < clip_x0 {
		max_title_w -= int(clip_x0 - start_x)
		start_x = clip_x0
	}
	if max_title_w <= 0 {
		return
	}
	draw_text(s, int(start_x), ty, clip, title, style, max_title_w)
}

// block_render draws blk into area and returns its content area.
block_render :: proc(s: ^term.Screen, area: Rect, blk: Block) -> (inner: Rect) {
	if s == nil {
		return {}
	}
	fill_style(s, area, blk.style)
	inset := 0
	if blk.borders != .None {
		inset = 1
		clip := screen_clip(s, area)
		draw_border(s, area, clip, blk.border_style, border_glyphs(blk.borders), blk.title)
	}
	left := inset + max(0, blk.padding.left)
	top := inset + max(0, blk.padding.top)
	right := inset + max(0, blk.padding.right)
	bottom := inset + max(0, blk.padding.bottom)
	inner = rect_shrink(area, left, top, right, bottom)
	return inner
}
