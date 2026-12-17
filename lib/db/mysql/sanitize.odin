package mysql

import "base:runtime"

// quote_ident_into writes a MySQL backtick-quoted identifier into dst.
// Embedded backticks are doubled; empty identifiers and NUL bytes are rejected.
@(require_results)
quote_ident_into :: proc(dst: []u8, ident: string) -> (written: int, err: Error) {
	if len(ident) == 0 {
		return 0, .Invalid_Identifier
	}
	needed := 2
	for i in 0 ..< len(ident) {
		if ident[i] == 0 {
			return 0, .Null_Byte_In_SQL
		}
		if ident[i] == '`' {
			needed += 2
		} else {
			needed += 1
		}
	}
	if len(dst) < needed {
		return 0, .Output_Too_Small
	}
	dst[0] = '`'
	pos := 1
	for i in 0 ..< len(ident) {
		dst[pos] = ident[i]
		pos += 1
		if ident[i] == '`' {
			dst[pos] = '`'
			pos += 1
		}
	}
	dst[pos] = '`'
	pos += 1
	return pos, .None
}

// quote_literal_into writes a single-quoted MySQL string literal into dst.
// Single quotes are doubled (safe with NO_BACKSLASH_ESCAPES too); backslash,
// CR, LF and Ctrl-Z use backslash escapes for default-mode exactness, so under
// NO_BACKSLASH_ESCAPES those backslash sequences keep their literal form and
// stay injection-safe. Use binary parameters for exact data in every SQL mode.
// Embedded NUL bytes are rejected.
@(require_results)
quote_literal_into :: proc(dst: []u8, text: string) -> (written: int, err: Error) {
	needed := 2
	for i in 0 ..< len(text) {
		switch text[i] {
		case 0:
			return 0, .Null_Byte_In_SQL
		case '\'', '\\', '\r', '\n', 0x1a:
			needed += 2
		case:
			needed += 1
		}
	}
	if len(dst) < needed {
		return 0, .Output_Too_Small
	}
	dst[0] = '\''
	pos := 1
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case '\'':
			dst[pos] = '\''
			dst[pos + 1] = '\''
			pos += 2
		case '\\':
			dst[pos] = '\\'
			dst[pos + 1] = '\\'
			pos += 2
		case '\r':
			dst[pos] = '\\'
			dst[pos + 1] = 'r'
			pos += 2
		case '\n':
			dst[pos] = '\\'
			dst[pos + 1] = 'n'
			pos += 2
		case 0x1a:
			dst[pos] = '\\'
			dst[pos + 1] = 'Z'
			pos += 2
		case:
			dst[pos] = c
			pos += 1
		}
	}
	dst[pos] = '\''
	pos += 1
	return pos, .None
}

@(private)
use_allocator :: proc(a: runtime.Allocator) -> runtime.Allocator {
	if a.procedure == nil {
		return context.allocator
	}
	return a
}

// quote_ident allocates a backtick-quoted identifier with allocator.
@(require_results)
quote_ident :: proc(ident: string, allocator := context.allocator) -> (out: string, err: Error) {
	needed := 2
	for i in 0 ..< len(ident) {
		if ident[i] == 0 {
			return "", .Null_Byte_In_SQL
		}
		if ident[i] == '`' {
			needed += 2
		} else {
			needed += 1
		}
	}
	buf, aerr := make([]u8, needed, use_allocator(allocator))
	if aerr != .None {
		return "", .Out_Of_Memory
	}
	n, qerr := quote_ident_into(buf, ident)
	if qerr != .None {
		delete(buf, use_allocator(allocator))
		return "", qerr
	}
	return string(buf[:n]), .None
}

// quote_literal allocates a single-quoted SQL string literal with allocator.
@(require_results)
quote_literal :: proc(text: string, allocator := context.allocator) -> (out: string, err: Error) {
	needed := 2
	for i in 0 ..< len(text) {
		switch text[i] {
		case 0:
			return "", .Null_Byte_In_SQL
		case '\'', '\\', '\r', '\n', 0x1a:
			needed += 2
		case:
			needed += 1
		}
	}
	a := use_allocator(allocator)
	buf, aerr := make([]u8, needed, a)
	if aerr != .None {
		return "", .Out_Of_Memory
	}
	n, qerr := quote_literal_into(buf, text)
	if qerr != .None {
		delete(buf, a)
		return "", qerr
	}
	return string(buf[:n]), .None
}
