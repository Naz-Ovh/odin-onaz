// SQL identifier/literal sanitization and extended-query parameter encoding.
package postgres

// Param is one extended-query Bind parameter; nil encodes SQL NULL.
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
	for b in transmute([]byte)ident {
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		needed += 2 if b == '"' else 1
	}
	if len(dst) < needed {
		return 0, .Output_Too_Small
	}
	pos := 0
	dst[pos] = '"'
	pos += 1
	for b in transmute([]byte)ident {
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

// quote_literal_into writes a standard-conforming single-quoted SQL literal.
@(require_results)
quote_literal_into :: proc(dst: []u8, text: string) -> (written: int, err: Error) {
	needed := 2
	for b in transmute([]byte)text {
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		needed += 2 if b == '\'' else 1
	}
	if len(dst) < needed {
		return 0, .Output_Too_Small
	}
	pos := 0
	dst[pos] = '\''
	pos += 1
	for b in transmute([]byte)text {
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

// quote_ident allocates a quoted SQL identifier with allocator.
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

// quote_literal allocates a quoted SQL literal with allocator.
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

@(private)
_quote_ident_len :: proc(ident: string) -> (need: int, err: Error) {
	if len(ident) == 0 {
		return 0, .Invalid_Identifier
	}
	need = 2
	for b in transmute([]byte)ident {
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		need += 2 if b == '"' else 1
	}
	return need, .None
}

@(private)
_quote_literal_len :: proc(text: string) -> (need: int, err: Error) {
	need = 2
	for b in transmute([]byte)text {
		if b == 0 {
			return 0, .Null_Byte_In_SQL
		}
		need += 2 if b == '\'' else 1
	}
	return need, .None
}

// --- extended query parameter wire encoding ---

@(private)
_param_oid :: proc(p: Param) -> u32 {
	switch v in p {
	case nil:
		return 0
	case i16:
		return OID_INT2
	case i32:
		return OID_INT4
	case i64:
		return OID_INT8
	case f32:
		return OID_FLOAT4
	case f64:
		return OID_FLOAT8
	case bool:
		return OID_BOOL
	case string:
		return OID_TEXT
	case []u8:
		return OID_BYTEA
	}
	return 0
}

@(private)
_write_parse_params :: proc(send_buf: []byte, stmt, sql: string, params: []Param) -> (int, Error) {
	if _has_nul(stmt) || _has_nul(sql) || len(params) > int(max(i16)) {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'P')
	_w_cstr(&w, stmt)
	_w_cstr(&w, sql)
	_w_i16(&w, i16(len(params)))
	for p in params {
		_w_u32(&w, _param_oid(p))
	}
	return _w_finish(&w)
}

@(private)
_write_bind_params :: proc(
	send_buf: []byte,
	portal, stmt: string,
	params: []Param,
	result_formats: []Format_Code,
) -> (int, Error) {
	if _has_nul(portal) || _has_nul(stmt) || len(params) > int(max(i16)) ||
	   len(result_formats) > int(max(i16)) {
		return 0, .Invalid_Argument
	}
	for f in result_formats {
		if !_valid_format(f) {
			return 0, .Invalid_Argument
		}
	}
	w := _w_init(send_buf, 'B')
	_w_cstr(&w, portal)
	_w_cstr(&w, stmt)
	if len(params) == 0 {
		_w_i16(&w, 0)
	} else {
		_w_i16(&w, 1)
		_w_i16(&w, i16(Format_Code.Binary))
	}
	_w_i16(&w, i16(len(params)))
	for p in params {
		if !_write_param_value(&w, p) {
			return 0, .Invalid_Argument
		}
		if !w.ok {
			return 0, .Output_Too_Small
		}
	}
	_w_i16(&w, i16(len(result_formats)))
	for f in result_formats {
		_w_i16(&w, i16(f))
	}
	return _w_finish(&w)
}

@(private)
_write_param_value :: proc(w: ^Writer, p: Param) -> bool {
	switch v in p {
	case nil:
		_w_i32(w, -1)
	case i16:
		_w_i32(w, 2)
		_w_i16(w, v)
	case i32:
		_w_i32(w, 4)
		_w_i32(w, v)
	case i64:
		_w_i32(w, 8)
		_w_u64(w, u64(v))
	case f32:
		_w_i32(w, 4)
		_w_u32(w, transmute(u32)v)
	case f64:
		_w_i32(w, 8)
		_w_u64(w, transmute(u64)v)
	case bool:
		_w_i32(w, 1)
		_w_u8(w, 1 if v else 0)
	case string:
		if i64(len(v)) > i64(max(i32)) {
			return false
		}
		_w_i32(w, i32(len(v)))
		_w_bytes(w, transmute([]byte)v)
	case []u8:
		if i64(len(v)) > i64(max(i32)) {
			return false
		}
		_w_i32(w, i32(len(v)))
		_w_bytes(w, v)
	}
	return true
}

@(private)
_w_u64 :: proc(w: ^Writer, v: u64) {
	_w_u32(w, u32(v >> 32))
	_w_u32(w, u32(v))
}
