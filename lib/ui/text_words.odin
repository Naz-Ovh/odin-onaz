// The one word rule of every text input: Ctrl+arrows, word deletion and
// double click. A word is a run of grapheme clusters of one class.
package ui

import "core:unicode"

Char_Class :: enum {
	Space,
	Word,
	Punct,
}

// decode_rune_at decodes one UTF-8 rune at off; invalid bytes
// decode as their own byte value with size 1.
decode_rune_at :: proc(s: string, off: i32) -> (cp: rune, size: i32) {
	if off < 0 || off >= i32(len(s)) {
		return 0, 0
	}
	b := s[off]
	if b < 0x80 {
		return rune(b), 1
	}
	sz, ok := rune_len_at(s, off)
	if !ok {
		return rune(b), 1
	}
	cp = rune(b & u8(0xff >> uint(sz + 1)))
	for i: i32 = 1; i < sz; i += 1 {
		cp = (cp << 6) | rune(s[off + i] & 0x3f)
	}
	return cp, sz
}

// classify_rune buckets a code point: letters, digits, marks and '_'
// make words; punctuation and symbols of any script do not.
classify_rune :: proc(cp: rune) -> Char_Class {
	switch cp {
	case ' ', '\t', '\n', '\r', 0x0b, 0x0c, 0xa0, 0x1680, 0x202f, 0x205f, 0x3000, 0xfeff, 0x2000 ..= 0x200a:
		return .Space
	case '_', '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z':
		return .Word
	}
	if cp < 0x80 || unicode.is_punct(cp) || unicode.is_symbol(cp) {
		return .Punct
	}
	return .Word
}

// class_at returns the class of the cluster starting at off, taken
// from its first rune (Space past the end).
class_at :: proc(text: string, off: i32) -> Char_Class {
	if off < 0 || off >= i32(len(text)) {
		return .Space
	}
	cp, _ := decode_rune_at(text, off)
	return classify_rune(cp)
}

// word_start_left is the Ctrl+Backspace / Ctrl+Left target: the start
// of the last word or punctuation run that begins before off.
word_start_left :: proc(ctx: ^Context, text: string, off_in: i32) -> i32 {
	off := clamp(off_in, 0, i32(len(text)))
	start: i32 = 0
	prev := Char_Class.Space
	for pos: i32 = 0; pos < off; pos = next_boundary(ctx, text, pos) {
		cls := class_at(text, pos)
		if cls != .Space && cls != prev {
			start = pos
		}
		prev = cls
	}
	return start
}

// skip_class returns the first boundary at or after off whose cluster
// is not of class cls.
skip_class :: proc(ctx: ^Context, text: string, off: i32, cls: Char_Class) -> i32 {
	pos := off
	for pos < i32(len(text)) && class_at(text, pos) == cls {
		pos = next_boundary(ctx, text, pos)
	}
	return pos
}

// word_end_right is the Ctrl+Delete target: skip whitespace right
// of the caret, then the following word or punctuation run.
word_end_right :: proc(ctx: ^Context, text: string, off: i32) -> i32 {
	pos := skip_class(ctx, text, clamp(off, 0, i32(len(text))), .Space)
	if pos >= i32(len(text)) {
		return pos
	}
	return skip_class(ctx, text, pos, class_at(text, pos))
}

// next_word_offset is the Ctrl+Right landing spot: the start of the
// next word or punctuation run.
next_word_offset :: proc(ctx: ^Context, text: string, off: i32) -> i32 {
	pos := clamp(off, 0, i32(len(text)))
	if pos >= i32(len(text)) {
		return pos
	}
	if cls := class_at(text, pos); cls != .Space {
		pos = skip_class(ctx, text, pos, cls)
	}
	return skip_class(ctx, text, pos, .Space)
}

// word_left, word_right and word_right_end are the moves of a single-line
// field: a password is one word, so no word shape leaks.
word_left :: proc(ctx: ^Context, n: ^Node, text: string, off: i32) -> i32 {
	return 0 if n.c_password else word_start_left(ctx, text, off)
}

word_right :: proc(ctx: ^Context, n: ^Node, text: string, off: i32) -> i32 {
	return i32(len(text)) if n.c_password else next_word_offset(ctx, text, off)
}

word_right_end :: proc(ctx: ^Context, n: ^Node, text: string, off: i32) -> i32 {
	return i32(len(text)) if n.c_password else word_end_right(ctx, text, off)
}

// word_bounds is the run that a double click on the cluster at off
// selects. A space right after a word selects the word; a run of
// spaces never crosses a line break.
word_bounds :: proc(ctx: ^Context, text: string, off: i32) -> (lo, hi: i32) {
	at := clamp(off, 0, i32(len(text)))
	if at > 0 && class_at(text, at) == .Space {
		if before := prev_boundary(ctx, text, at); class_at(text, before) != .Space || at == i32(len(text)) {
			at = before
		}
	}
	if at >= i32(len(text)) || text[at] == '\n' {
		return at, at
	}
	cls := class_at(text, at)
	prev := Char_Class.Space
	broke := true
	for pos: i32 = 0; pos <= at; pos = next_boundary(ctx, text, pos) {
		c := class_at(text, pos)
		if c != prev || broke {
			lo = pos
		}
		prev = c
		broke = text[pos] == '\n'
	}
	hi = at
	for hi < i32(len(text)) && text[hi] != '\n' && class_at(text, hi) == cls {
		hi = next_boundary(ctx, text, hi)
	}
	return
}
