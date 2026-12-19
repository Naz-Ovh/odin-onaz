// Core terminal cell types and grapheme display-width helpers.
package term

import "core:unicode/utf8"

// Error is the common error set returned by term procedures.
Error :: enum {
	None,
	Not_A_TTY,
	Invalid_Size,
	Output_Too_Small,
	IO_Error,
	Invalid_Argument,
	Unsupported,
	Out_Of_Memory,
}

// Color_Kind selects how a Color value is interpreted.
Color_Kind :: enum u8 {
	Default,
	Index,
	RGB,
}

// Color is a terminal color: default, palette index (in r), or 24-bit RGB.
Color :: struct {
	kind: Color_Kind,
	r:    u8,
	g:    u8,
	b:    u8,
}

// Style_Flag is one SGR text attribute.
Style_Flag :: enum u8 {
	Bold,
	Dim,
	Italic,
	Underline,
	Blink,
	Reverse,
	Hidden,
	Strikethrough,
}

// Style_Flags is the set of active SGR attributes.
Style_Flags :: bit_set[Style_Flag; u16]

// Style is the foreground, background and attribute set of a cell.
Style :: struct {
	fg:    Color,
	bg:    Color,
	flags: Style_Flags,
}

// CELL_TEXT_CAP bounds the inline UTF-8 storage of one cell.
CELL_TEXT_CAP :: 32

// Cell stores one grapheme inline with no per-cell allocation.
// A continuation cell of a width-2 glyph has width == 0 and len == 0.
Cell :: struct {
	text:  [CELL_TEXT_CAP]u8,
	len:   u8,
	width: u8,
	style: Style,
}

// cell_text returns the inline UTF-8 bytes of a cell as a string view.
@(require_results)
cell_text :: proc(c: ^Cell) -> string {
	if c == nil || int(c.len) > CELL_TEXT_CAP {
		return ""
	}
	return string(c.text[:int(c.len)])
}

// cell_blank creates a space cell with the given style.
@(require_results)
cell_blank :: proc(style := Style{}) -> Cell {
	c := Cell{style = style, len = 1, width = 1}
	c.text[0] = ' '
	return c
}

// cell_continuation creates the trailing half of a width-2 glyph.
@(require_results)
cell_continuation :: proc(style := Style{}) -> Cell {
	return Cell{style = style, len = 0, width = 0}
}

// grapheme_width returns the terminal cell width of one grapheme cluster.
@(require_results)
grapheme_width :: proc(text: string) -> int {
	it := utf8.decode_grapheme_iterator_make(text)
	_, g, ok := utf8.decode_grapheme_iterate(&it)
	if !ok {
		return 0
	}
	return g.width
}

// text_width returns the display width of text measured by grapheme clusters.
@(require_results)
text_width :: proc(text: string) -> int {
	_, _, width := utf8.grapheme_count(text)
	return width
}

// cell_set_glyph copies one grapheme into a cell, truncating only on a UTF-8 boundary.
@(private)
cell_set_glyph :: proc(c: ^Cell, text: string, width: int, style: Style) {
	c.style = style
	if width <= 0 {
		c.len = 0
		c.width = 0
		return
	}
	c.width = u8(clamp(width, 1, 2))
	if len(text) <= CELL_TEXT_CAP {
		if len(text) == 1 {
			c.text[0] = text[0]
		} else {
			copy(c.text[:len(text)], text)
		}
		c.len = u8(len(text))
		return
	}
	c.len = 0
	n := CELL_TEXT_CAP
	for n > 0 && text[n] & 0xC0 == 0x80 {
		n -= 1
	}
	copy(c.text[:n], text[:n])
	c.len = u8(n)
}

// cell_equal compares glyph bytes, width and style.
@(private)
cell_equal :: proc(a, b: ^Cell) -> bool {
	if a.width != b.width || a.len != b.len || a.style != b.style {
		return false
	}
	n := int(a.len)
	if n == 0 {
		return true
	}
	if n > CELL_TEXT_CAP {
		return false
	}
	if n == 1 {
		return a.text[0] == b.text[0]
	}
	for i in 0 ..< n {
		if a.text[i] != b.text[i] {
			return false
		}
	}
	return true
}
