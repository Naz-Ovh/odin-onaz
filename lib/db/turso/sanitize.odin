// SQL identifier quoting, literal sanitization and bound parameter values.
package turso

// Param is one prepared-statement bind value; nil binds SQL NULL.
Param :: union {
	i16,
	i32,
	i64,
	f32,
	f64,
	bool,
	string,
	[]u8,
}

// quote_ident_into writes a double-quoted SQL identifier with " doubled.
@(require_results)
quote_ident_into :: proc(dst: []u8, ident: string) -> (written: int, err: Error) {
	if len(ident) == 0 {
		return 0, .Invalid_Identifier
	}
	needed := 2
	for i in 0 ..< len(ident) {
		b := ident[i]
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		needed += 2 if b == '"' else 1
	}
	if len(dst) < needed {
		return 0, .Invalid_Argument
	}
	pos := 0
	dst[pos] = '"'
	pos += 1
	for i in 0 ..< len(ident) {
		b := ident[i]
		dst[pos] = b
		pos += 1
		if b == '"' {
			dst[pos] = '"'
			pos += 1
		}
	}
	dst[pos] = '"'
	pos += 1
	return pos, .None
}

// quote_literal_into writes a single-quoted SQL literal with '' doubling.
@(require_results)
quote_literal_into :: proc(dst: []u8, text: string) -> (written: int, err: Error) {
	needed := 2
	for i in 0 ..< len(text) {
		b := text[i]
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		needed += 2 if b == '\'' else 1
	}
	if len(dst) < needed {
		return 0, .Invalid_Argument
	}
	pos := 0
	dst[pos] = '\''
	pos += 1
	for i in 0 ..< len(text) {
		b := text[i]
		dst[pos] = b
		pos += 1
		if b == '\'' {
			dst[pos] = '\''
			pos += 1
		}
	}
	dst[pos] = '\''
	pos += 1
	return pos, .None
}

@(private, require_results)
_quote_ident_len :: proc(ident: string) -> (need: int, err: Error) {
	if len(ident) == 0 {
		return 0, .Invalid_Identifier
	}
	need = 2
	for i in 0 ..< len(ident) {
		b := ident[i]
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		need += 2 if b == '"' else 1
	}
	return need, .None
}

@(private, require_results)
_quote_literal_len :: proc(text: string) -> (need: int, err: Error) {
	need = 2
	for i in 0 ..< len(text) {
		b := text[i]
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		need += 2 if b == '\'' else 1
	}
	return need, .None
}

// quote_ident allocates a double-quoted SQL identifier with allocator.
@(require_results)
quote_ident :: proc(ident: string, allocator := context.allocator) -> (out: string, err: Error) {
	need, nerr := _quote_ident_len(ident)
	if nerr != .None {
		return "", nerr
	}
	buf, aerr := make([]u8, need, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	n, werr := quote_ident_into(buf, ident)
	if werr != .None {
		delete(buf, allocator)
		return "", werr
	}
	return string(buf[:n]), .None
}

// quote_literal allocates a single-quoted SQL literal with allocator.
@(require_results)
quote_literal :: proc(text: string, allocator := context.allocator) -> (out: string, err: Error) {
	need, nerr := _quote_literal_len(text)
	if nerr != .None {
		return "", nerr
	}
	buf, aerr := make([]u8, need, allocator)
	if aerr != nil {
		return "", .Out_Of_Memory
	}
	n, werr := quote_literal_into(buf, text)
	if werr != .None {
		delete(buf, allocator)
		return "", werr
	}
	return string(buf[:n]), .None
}

// _sql_has_nul reports whether sql contains an embedded NUL byte.
@(private = "package", require_results)
_sql_has_nul :: proc(sql: string) -> bool {
	for i in 0 ..< len(sql) {
		if sql[i] == 0 {
			return true
		}
	}
	return false
}
