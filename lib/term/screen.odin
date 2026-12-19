// Double-buffered cell screen with wide-grapheme safe editing.
package term

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"

// Screen owns two cell buffers: front is the displayed frame, back is the edit frame.
Screen :: struct {
	front:          []Cell,
	back:           []Cell,
	width:          int,
	height:         int,
	allocator:      runtime.Allocator,
	invalidate:     bool,
	term_style:     Style,
	cursor_visible: bool,
	cursor_x:       int,
	cursor_y:       int,
	term_cx:        int,
	term_cy:        int,
	cursor_known:   bool,
	cursor_applied: bool,
}

// screen_validate_rect checks positive dimensions and overflow-safe cell count.
@(private)
screen_dimensions_ok :: proc(width, height: int) -> (count: int, ok: bool) {
	if width <= 0 || height <= 0 {
		return 0, false
	}
	if width > (max(int) / height) {
		return 0, false
	}
	return width * height, true
}

// screen_init allocates both cell buffers; T{} stays safe to destroy.
@(require_results)
screen_init :: proc(s: ^Screen, width, height: int, allocator := context.allocator) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	s^ = {}
	count, ok := screen_dimensions_ok(width, height)
	if !ok {
		return .Invalid_Size
	}
	front := make([]Cell, count, allocator)
	if front == nil {
		return .Out_Of_Memory
	}
	back := make([]Cell, count, allocator)
	if back == nil {
		delete(front, allocator)
		return .Out_Of_Memory
	}
	s.front = front
	s.back = back
	s.width = width
	s.height = height
	s.allocator = allocator
	s.cursor_visible = true
	s.cursor_x = 0
	s.cursor_y = 0
	s.term_cx = -1
	s.term_cy = -1
	screen_fill(s.front, cell_blank())
	screen_fill(s.back, cell_blank())
	return .None
}

// screen_fill overwrites every cell in a buffer with blank.
@(private)
screen_fill :: proc(cells: []Cell, blank: Cell) {
	slice.fill(cells, blank)
}

// screen_destroy frees both buffers and resets the screen.
screen_destroy :: proc(s: ^Screen) {
	if s == nil {
		return
	}
	if s.front != nil {
		delete(s.front, s.allocator)
	}
	if s.back != nil {
		delete(s.back, s.allocator)
	}
	s^ = {}
}

// screen_resize reallocates only when dimensions change; content is cleared on success.
@(require_results)
screen_resize :: proc(s: ^Screen, width, height: int, allocator := context.allocator) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	count, ok := screen_dimensions_ok(width, height)
	if !ok {
		return .Invalid_Size
	}
	if s.width == width && s.height == height && len(s.front) == count && len(s.back) == count {
		return .None
	}
	alloc := allocator
	if s.front != nil || s.back != nil {
		if s.allocator.procedure != nil {
			alloc = s.allocator
		}
	}
	front := make([]Cell, count, alloc)
	if front == nil {
		return .Out_Of_Memory
	}
	back := make([]Cell, count, alloc)
	if back == nil {
		delete(front, alloc)
		return .Out_Of_Memory
	}
	if s.front != nil {
		delete(s.front, alloc)
	}
	if s.back != nil {
		delete(s.back, alloc)
	}
	s.front = front
	s.back = back
	s.allocator = alloc
	s.width = width
	s.height = height
	screen_fill(s.front, cell_blank())
	screen_fill(s.back, cell_blank())
	s.invalidate = true
	s.term_cx = -1
	s.term_cy = -1
	s.cursor_known = false
	return .None
}

// screen_clear blanks the back buffer for a fresh frame.
screen_clear :: proc(s: ^Screen) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	if len(s.back) == 0 {
		return .None
	}
	screen_fill(s.back, cell_blank())
	return .None
}

// screen_invalidate forces the next render to repaint every cell.
screen_invalidate :: proc(s: ^Screen) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	s.invalidate = true
	return .None
}

// screen_cell_index converts a checked coordinate to a flat index.
@(private)
screen_cell_index :: proc(s: ^Screen, x, y: int) -> (int, bool) {
	if x < 0 || y < 0 || x >= s.width || y >= s.height {
		return 0, false
	}
	return y * s.width + x, true
}

// screen_clear_wide_partner restores the partner of a wide glyph to blank.
@(private)
screen_clear_wide_partner :: proc(cells: []Cell, screen_w, idx, x: int) {
	c := &cells[idx]
	if c.width == 2 && x + 1 < screen_w {
		partner := idx + 1
		if cells[partner].width == 0 && cells[partner].len == 0 {
			cells[partner] = cell_blank()
		}
	} else if c.width == 0 && c.len == 0 && x > 0 {
		partner := idx - 1
		if cells[partner].width == 2 {
			cells[partner] = cell_blank()
		}
	}
}

// screen_put_ascii writes one printable ASCII cell at an in-bounds index.
@(private)
screen_put_ascii :: proc(s: ^Screen, idx, x: int, ch: u8, style: Style) {
	cells := s.back
	screen_clear_wide_partner(cells, s.width, idx, x)
	c := &cells[idx]
	c.text[0] = ch
	c.len = 1
	c.width = 1
	c.style = style
}

// screen_put_glyph places one glyph and repairs any wide glyph it overwrites.
@(private)
screen_put_glyph :: proc(s: ^Screen, x, y: int, text: string, width: int, style: Style) {
	if width <= 0 || x < 0 || y < 0 || x >= s.width || y >= s.height {
		return
	}
	w := min(width, 2)
	if w == 2 && x + 1 >= s.width {
		return
	}
	idx := y * s.width + x
	if w == 1 && len(text) == 1 {
		screen_put_ascii(s, idx, x, text[0], style)
		return
	}
	cells := s.back
	screen_clear_wide_partner(cells, s.width, idx, x)
	if w == 2 {
		screen_clear_wide_partner(cells, s.width, idx + 1, x + 1)
	}
	c := &cells[idx]
	cell_set_glyph(c, text, w, style)
	if w == 2 {
		cells[idx + 1] = cell_continuation(style)
	}
}

// screen_set_cell writes one grapheme or Cell at (x, y).
screen_set_cell :: proc {
	screen_set_cell_text,
	screen_set_cell_value,
}

// screen_set_cell_text writes one grapheme at (x, y) with clipping-safe bounds checks.
@(require_results)
screen_set_cell_text :: proc(s: ^Screen, x, y: int, text: string, style := Style{}) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	idx, in_bounds := screen_cell_index(s, x, y)
	if !in_bounds || idx >= len(s.back) {
		return .Invalid_Argument
	}
	if len(text) == 0 {
		return .Invalid_Argument
	}
	if len(text) == 1 && text[0] >= 0x20 && text[0] <= 0x7E {
		screen_put_glyph(s, x, y, text, 1, style)
		return .None
	}
	it := utf8.decode_grapheme_iterator_make(text)
	glyph, g, ok := utf8.decode_grapheme_iterate(&it)
	if !ok {
		return .Invalid_Argument
	}
	width := g.width
	if width <= 0 {
		return .Invalid_Argument
	}
	if width > 2 {
		width = 2
	}
	if width == 2 && x + 1 >= s.width {
		screen_put_glyph(s, x, y, " ", 1, style)
		return .None
	}
	screen_put_glyph(s, x, y, glyph, width, style)
	return .None
}

// screen_set_cell_value copies a prepared Cell at (x, y).
@(require_results)
screen_set_cell_value :: proc(s: ^Screen, x, y: int, c: Cell) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	_, in_bounds := screen_cell_index(s, x, y)
	if !in_bounds {
		return .Invalid_Argument
	}
	if int(c.len) > CELL_TEXT_CAP {
		return .Invalid_Argument
	}
	cc := c
	text := cell_text(&cc)
	width := int(cc.width)
	if width == 0 {
		width = grapheme_width(text)
	}
	if width <= 0 {
		return .Invalid_Argument
	}
	width = clamp(width, 1, 2)
	if width == 2 && x + 1 >= s.width {
		return .Invalid_Argument
	}
	screen_put_glyph(s, x, y, text, width, c.style)
	return .None
}

// screen_print_str writes grapheme clusters from (x, y), wrapping and clipping to the screen.
@(require_results)
screen_print_str :: proc(s: ^Screen, x, y: int, text: string, style := Style{}) -> Error {
	if s == nil {
		return .Invalid_Argument
	}
	if len(text) == 0 {
		return .None
	}
	consumed, cx, cy, finished := screen_print_ascii_prefix(s, text, style, x, x, y)
	if finished {
		return .None
	}
	return screen_print_graphemes(s, text[consumed:], style, x, cx, cy)
}

// screen_print_ascii_prefix prints standalone ASCII bytes with one-byte lookahead.
@(private)
screen_print_ascii_prefix :: proc(
	s: ^Screen,
	text: string,
	style: Style,
	start_x, cx_in, cy_in: int,
) -> (
	consumed, cx, cy: int,
	finished: bool,
) {
	cx = cx_in
	cy = cy_in
	for i in 0 ..< len(text) {
		ch := text[i]
		// CRLF is one zero-width grapheme cluster in the Unicode iterator;
		// leave it and the remainder to the grapheme path.
		if ch == '\r' && i + 1 < len(text) && text[i + 1] == '\n' {
			return i, cx, cy, false
		}
		switch ch {
		case '\n':
			cx = start_x
			cy += 1
			if cy >= s.height {
				return i + 1, cx, cy, true
			}
		case '\r':
			cx = start_x
		case '\t':
			spaces := 8 - ((cx % 8) + 8) % 8
			for _ in 0 ..< spaces {
				if cx >= 0 && cx < s.width && cy >= 0 && cy < s.height {
					screen_put_ascii(s, cy * s.width + cx, cx, ' ', style)
				}
				cx += 1
			}
		case:
			if ch < 0x20 || ch > 0x7E {
				return i, cx, cy, false
			}
			// A following non-ASCII byte may extend this ASCII base into a cluster.
			if i + 1 < len(text) && text[i + 1] >= 0x80 {
				return i, cx, cy, false
			}
			if cx < 0 {
				cx += 1
				continue
			}
			if cy < 0 {
				continue
			}
			if cx >= s.width {
				cx = start_x
				cy += 1
				if cy >= s.height {
					return i + 1, cx, cy, true
				}
			}
			if cy < s.height && cx >= 0 && cx < s.width {
				screen_put_ascii(s, cy * s.width + cx, cx, ch, style)
			}
			cx += 1
		}
	}
	return len(text), cx, cy, true
}

// screen_print_graphemes runs the full grapheme iterator from a saved cursor.
@(private)
screen_print_graphemes :: proc(s: ^Screen, text: string, style: Style, start_x, cx_in, cy_in: int) -> Error {
	cx := cx_in
	cy := cy_in
	it := utf8.decode_grapheme_iterator_make(text)
	for {
		glyph, g, ok := utf8.decode_grapheme_iterate(&it)
		if !ok {
			break
		}
		if len(glyph) == 1 {
			switch glyph[0] {
			case '\n':
				cx = start_x
				cy += 1
				if cy >= s.height {
					return .None
				}
				continue
			case '\r':
				cx = start_x
				continue
			case '\t':
				spaces := 8 - ((cx % 8) + 8) % 8
				for _ in 0 ..< spaces {
					if cx >= 0 && cx < s.width && cy >= 0 && cy < s.height {
						screen_put_glyph(s, cx, cy, " ", 1, style)
					}
					cx += 1
				}
				continue
			}
		}
		width := g.width
		if width <= 0 {
			continue
		}
		if width > 2 {
			width = 2
		}
		if cx < 0 {
			cx += width
			continue
		}
		if cy < 0 {
			continue
		}
		if cx >= s.width {
			cx = start_x
			cy += 1
			if cy >= s.height {
				break
			}
		}
		if width == 2 && cx + 1 >= s.width {
			cx = start_x
			cy += 1
			if cy >= s.height {
				break
			}
			if cx < 0 {
				continue
			}
			if width == 2 && cx + 1 >= s.width {
				continue
			}
		}
		if cy < s.height && cx >= 0 && cx < s.width {
			screen_put_glyph(s, cx, cy, glyph, width, style)
		}
		cx += width
	}
	return .None
}
