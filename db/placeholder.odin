// SQL-aware placeholder translation and dialect-aware sanitization helpers.
package db

import "base:runtime"
import postgres "onaz:db/postgres"
import mysql "onaz:db/mysql"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

@(private)
Placeholder_Direction :: enum u8 {
	Qmark_To_Dollar,
	Dollar_To_Qmark,
}

@(private)
_emit_byte :: proc(dst: []u8, pos: int, b: u8) -> int {
	if raw_data(dst) != nil {
		dst[pos] = b
	}
	return pos + 1
}

@(private)
_emit_range :: proc(dst: []u8, pos: int, text: string) -> int {
	if raw_data(dst) != nil && len(text) > 0 {
		copy(dst[pos:pos + len(text)], transmute([]u8)text)
	}
	return pos + len(text)
}

@(private)
_emit_dollar_param :: proc(dst: []u8, pos: int, index: int) -> int {
	digits: [20]u8
	n := 0
	v := index
	for v > 0 {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	if n == 0 {
		digits[0] = '0'
		n = 1
	}
	guest := pos
	guest = _emit_byte(dst, guest, '$')
	for i := n - 1; i >= 0; i -= 1 {
		guest = _emit_byte(dst, guest, digits[i])
	}
	return guest
}

// _quoted_end returns the index just past a quoted token with doubled delimiters.
@(private)
_quoted_end :: proc(sql: string, start: int) -> int {
	quote := sql[start]
	j := start + 1
	for j < len(sql) {
		if sql[j] == quote {
			if j + 1 < len(sql) && sql[j + 1] == quote {
				j += 2
				continue
			}
			return j + 1
		}
		j += 1
	}
	return len(sql)
}

// _line_comment_end returns the index just past a -- comment line.
@(private)
_line_comment_end :: proc(sql: string, start: int) -> int {
	j := start + 2
	for j < len(sql) && sql[j] != '\n' {
		j += 1
	}
	if j < len(sql) {
		j += 1
	}
	return j
}

// _block_comment_end returns the index just past a nested /* ... */ comment.
@(private)
_block_comment_end :: proc(sql: string, start: int) -> int {
	depth := 1
	j := start + 2
	for j + 1 < len(sql) {
		if sql[j] == '/' && sql[j + 1] == '*' {
			depth += 1
			j += 2
		} else if sql[j] == '*' && sql[j + 1] == '/' {
			depth -= 1
			j += 2
			if depth == 0 {
				return j
			}
		} else {
			j += 1
		}
	}
	return len(sql)
}

// _placeholder_emit scans SQL once, copying literals/comments/identifiers untouched.
@(private)
_placeholder_emit :: proc(
	dst: []u8,
	sql: string,
	dir: Placeholder_Direction,
) -> (written: int, changed: bool) {
	i := 0
	param_index := 0
	for i < len(sql) {
		b := sql[i]
		switch b {
		case '\'', '"', '`':
			end := _quoted_end(sql, i)
			written = _emit_range(dst, written, sql[i:end])
			i = end
		case '-':
			if i + 1 < len(sql) && sql[i + 1] == '-' {
				end := _line_comment_end(sql, i)
				written = _emit_range(dst, written, sql[i:end])
				i = end
			} else {
				written = _emit_byte(dst, written, b)
				i += 1
			}
		case '/':
			if i + 1 < len(sql) && sql[i + 1] == '*' {
				end := _block_comment_end(sql, i)
				written = _emit_range(dst, written, sql[i:end])
				i = end
			} else {
				written = _emit_byte(dst, written, b)
				i += 1
			}
		case '?':
			if dir == .Qmark_To_Dollar {
				changed = true
				param_index += 1
				written = _emit_dollar_param(dst, written, param_index)
				i += 1
			} else {
				written = _emit_byte(dst, written, b)
				i += 1
			}
		case '$':
			if dir == .Dollar_To_Qmark && i + 1 < len(sql) &&
			   sql[i + 1] >= '0' && sql[i + 1] <= '9' {
				changed = true
				written = _emit_byte(dst, written, '?')
				i += 1
				for i < len(sql) && sql[i] >= '0' && sql[i] <= '9' {
					i += 1
				}
			} else {
				written = _emit_byte(dst, written, b)
				i += 1
			}
		case:
			written = _emit_byte(dst, written, b)
			i += 1
		}
	}
	return written, changed
}

@(private)
_translate_placeholders :: proc(
	sql: string,
	dir: Placeholder_Direction,
	allocator: runtime.Allocator,
) -> (out: string, err: Error) {
	needed, _ := _placeholder_emit(nil, sql, dir)
	buf, aerr := make([]u8, needed, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	written, _ := _placeholder_emit(buf, sql, dir)
	return string(buf[:written]), .None
}

@(private)
_translate_placeholders_into :: proc(
	dst: []u8,
	sql: string,
	dir: Placeholder_Direction,
) -> (written: int, err: Error) {
	needed, _ := _placeholder_emit(nil, sql, dir)
	if len(dst) < needed {
		return 0, .Output_Too_Small
	}
	written, _ = _placeholder_emit(dst[:needed], sql, dir)
	return written, .None
}

// translate_placeholders_qmark_to_dollar rewrites bare ? placeholders to $1, $2, ...
@(require_results)
translate_placeholders_qmark_to_dollar :: proc(
	sql: string,
	allocator := context.allocator,
) -> (out: string, err: Error) {
	return _translate_placeholders(sql, .Qmark_To_Dollar, allocator)
}

// translate_placeholders_dollar_to_qmark rewrites bare $1, $2, ... placeholders to ?.
@(require_results)
translate_placeholders_dollar_to_qmark :: proc(
	sql: string,
	allocator := context.allocator,
) -> (out: string, err: Error) {
	return _translate_placeholders(sql, .Dollar_To_Qmark, allocator)
}

// translate_placeholders_qmark_to_dollar_into writes the rewritten SQL into dst.
@(require_results)
translate_placeholders_qmark_to_dollar_into :: proc(dst: []u8, sql: string) -> (int, Error) {
	return _translate_placeholders_into(dst, sql, .Qmark_To_Dollar)
}

// translate_placeholders_dollar_to_qmark_into writes the rewritten SQL into dst.
@(require_results)
translate_placeholders_dollar_to_qmark_into :: proc(dst: []u8, sql: string) -> (int, Error) {
	return _translate_placeholders_into(dst, sql, .Dollar_To_Qmark)
}

@(private)
_normalize_quote_error :: proc(err: Error) -> Error {
	if err == .Invalid_Argument {
		return .Output_Too_Small
	}
	return err
}

// quote_ident_into delegates identifier quoting to the selected driver dialect.
@(require_results)
quote_ident_into :: proc(driver: Driver, dst: []u8, ident: string) -> (written: int, err: Error) {
	switch driver {
	case .Postgres:
		n, e := postgres.quote_ident_into(dst, ident)
		return n, _normalize_quote_error(error_from_postgres(e))
	case .MySQL:
		n, e := mysql.quote_ident_into(dst, ident)
		return n, _normalize_quote_error(error_from_mysql(e))
	case .SQLite:
		n, e := sqlite.quote_ident_into(dst, ident)
		return n, _normalize_quote_error(error_from_sqlite(e))
	case .Turso:
		n, e := turso.quote_ident_into(dst, ident)
		return n, _normalize_quote_error(error_from_turso(e))
	}
	return 0, .Invalid_Argument
}

// quote_literal_into delegates string literal quoting to the selected driver dialect.
@(require_results)
quote_literal_into :: proc(driver: Driver, dst: []u8, text: string) -> (written: int, err: Error) {
	switch driver {
	case .Postgres:
		n, e := postgres.quote_literal_into(dst, text)
		return n, _normalize_quote_error(error_from_postgres(e))
	case .MySQL:
		n, e := mysql.quote_literal_into(dst, text)
		return n, _normalize_quote_error(error_from_mysql(e))
	case .SQLite:
		n, e := sqlite.quote_literal_into(dst, text)
		return n, _normalize_quote_error(error_from_sqlite(e))
	case .Turso:
		n, e := turso.quote_literal_into(dst, text)
		return n, _normalize_quote_error(error_from_turso(e))
	}
	return 0, .Invalid_Argument
}

// quote_ident allocates a dialect-quoted SQL identifier with allocator.
@(require_results)
quote_ident :: proc(
	driver: Driver,
	ident: string,
	allocator := context.allocator,
) -> (out: string, err: Error) {
	switch driver {
	case .Postgres:
		s, e := postgres.quote_ident(ident, allocator)
		return s, error_from_postgres(e)
	case .MySQL:
		s, e := mysql.quote_ident(ident, allocator)
		return s, error_from_mysql(e)
	case .SQLite:
		s, e := sqlite.quote_ident(ident, allocator)
		return s, error_from_sqlite(e)
	case .Turso:
		s, e := turso.quote_ident(ident, allocator)
		return s, error_from_turso(e)
	}
	return "", .Invalid_Argument
}

// quote_literal allocates a dialect-quoted SQL string literal with allocator.
@(require_results)
quote_literal :: proc(
	driver: Driver,
	text: string,
	allocator := context.allocator,
) -> (out: string, err: Error) {
	switch driver {
	case .Postgres:
		s, e := postgres.quote_literal(text, allocator)
		return s, error_from_postgres(e)
	case .MySQL:
		s, e := mysql.quote_literal(text, allocator)
		return s, error_from_mysql(e)
	case .SQLite:
		s, e := sqlite.quote_literal(text, allocator)
		return s, error_from_sqlite(e)
	case .Turso:
		s, e := turso.quote_literal(text, allocator)
		return s, error_from_turso(e)
	}
	return "", .Invalid_Argument
}
