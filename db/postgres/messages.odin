// Frontend message builders writing directly into the caller's send buffer.
package postgres

// Writer is a checked message builder; _w_finish patches the length field.
Writer :: struct {
	buf: []byte,
	pos: int,
	ok:  bool,
}

_w_init :: proc(buf: []byte, mtype: u8) -> Writer {
	w := Writer{buf = buf, pos = 5, ok = len(buf) >= 5}
	if w.ok {
		buf[0] = mtype
		put_u32_be_ok(buf, 1, 0)
	}
	return w
}

_w_u8 :: proc(w: ^Writer, v: u8) {
	if !w.ok || w.pos >= len(w.buf) {
		w.ok = false
		return
	}
	w.buf[w.pos] = v
	w.pos += 1
}

_w_i16 :: proc(w: ^Writer, v: i16) {
	_w_u16(w, u16(v))
}

_w_u16 :: proc(w: ^Writer, v: u16) {
	if !w.ok || w.pos + 2 > len(w.buf) {
		w.ok = false
		return
	}
	put_u16_be_ok(w.buf, w.pos, v)
	w.pos += 2
}

_w_i32 :: proc(w: ^Writer, v: i32) {
	_w_u32(w, u32(v))
}

_w_u32 :: proc(w: ^Writer, v: u32) {
	if !w.ok || w.pos + 4 > len(w.buf) {
		w.ok = false
		return
	}
	put_u32_be_ok(w.buf, w.pos, v)
	w.pos += 4
}

_w_bytes :: proc(w: ^Writer, data: []byte) {
	if !w.ok || len(data) > len(w.buf) - w.pos {
		w.ok = false
		return
	}
	copy(w.buf[w.pos:], data)
	w.pos += len(data)
}

_w_cstr :: proc(w: ^Writer, s: string) {
	_w_bytes(w, transmute([]byte)s)
	_w_u8(w, 0)
}

_w_finish :: proc(w: ^Writer) -> (n: int, err: Error) {
	if !w.ok {
		return 0, .Output_Too_Small
	}
	msg_len := w.pos - 1
	if msg_len < 4 || i64(msg_len) > i64(max(i32)) {
		return 0, .Invalid_Argument
	}
	put_u32_be_ok(w.buf, 1, u32(msg_len))
	return w.pos, .None
}

// write_simple_query writes a Query message.
@(require_results)
write_simple_query :: proc(send_buf: []byte, sql: string) -> (written: int, err: Error) {
	if _has_nul(sql) {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'Q')
	_w_cstr(&w, sql)
	return _w_finish(&w)
}

// write_parse writes a Parse message with optional parameter OIDs.
@(require_results)
write_parse :: proc(send_buf: []byte, stmt_name, sql: string, param_oids: []u32) -> (written: int, err: Error) {
	if _has_nul(stmt_name) || _has_nul(sql) || len(param_oids) > int(max(i16)) {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'P')
	_w_cstr(&w, stmt_name)
	_w_cstr(&w, sql)
	_w_i16(&w, i16(len(param_oids)))
	for oid in param_oids {
		_w_u32(&w, oid)
	}
	return _w_finish(&w)
}

// write_bind writes a Bind message with parameter values and result formats.
@(require_results)
write_bind :: proc(
	send_buf: []byte,
	portal: string,
	stmt: string,
	param_formats: []Format_Code,
	params: []Bind_Param,
	result_formats: []Format_Code,
) -> (written: int, err: Error) {
	if _has_nul(portal) || _has_nul(stmt) || len(params) > int(max(i16)) ||
	   len(param_formats) > int(max(i16)) || len(result_formats) > int(max(i16)) {
		return 0, .Invalid_Argument
	}
	if len(param_formats) != 0 && len(param_formats) != 1 && len(param_formats) != len(params) {
		return 0, .Invalid_Argument
	}
	for f in param_formats {
		if !_valid_format(f) {
			return 0, .Invalid_Argument
		}
	}
	for f in result_formats {
		if !_valid_format(f) {
			return 0, .Invalid_Argument
		}
	}
	for p in params {
		if !p.is_null && i64(len(p.data)) > i64(max(i32)) {
			return 0, .Invalid_Argument
		}
	}
	w := _w_init(send_buf, 'B')
	_w_cstr(&w, portal)
	_w_cstr(&w, stmt)
	_w_i16(&w, i16(len(param_formats)))
	for f in param_formats {
		_w_i16(&w, i16(f))
	}
	_w_i16(&w, i16(len(params)))
	for p in params {
		if p.is_null {
			_w_i32(&w, -1)
		} else {
			_w_i32(&w, i32(len(p.data)))
			_w_bytes(&w, p.data)
		}
	}
	_w_i16(&w, i16(len(result_formats)))
	for f in result_formats {
		_w_i16(&w, i16(f))
	}
	return _w_finish(&w)
}

// write_describe writes a Describe message for a statement or portal.
@(require_results)
write_describe :: proc(send_buf: []byte, target: Object_Target, name: string) -> (written: int, err: Error) {
	if _has_nul(name) {
		return 0, .Invalid_Argument
	}
	if target != .Statement && target != .Portal {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'D')
	_w_u8(&w, u8(target))
	_w_cstr(&w, name)
	return _w_finish(&w)
}

// write_execute writes an Execute message.
@(require_results)
write_execute :: proc(send_buf: []byte, portal: string, max_rows := 0) -> (written: int, err: Error) {
	if _has_nul(portal) {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'E')
	_w_cstr(&w, portal)
	_w_i32(&w, i32(max_rows))
	return _w_finish(&w)
}

// write_sync writes a Sync message.
@(require_results)
write_sync :: proc(send_buf: []byte) -> (written: int, err: Error) {
	w := _w_init(send_buf, 'S')
	return _w_finish(&w)
}

// write_flush writes a Flush message.
@(require_results)
write_flush :: proc(send_buf: []byte) -> (written: int, err: Error) {
	w := _w_init(send_buf, 'H')
	return _w_finish(&w)
}

// write_close writes a Close message for a statement or portal.
@(require_results)
write_close :: proc(send_buf: []byte, target: Object_Target, name: string) -> (written: int, err: Error) {
	if _has_nul(name) {
		return 0, .Invalid_Argument
	}
	if target != .Statement && target != .Portal {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'C')
	_w_u8(&w, u8(target))
	_w_cstr(&w, name)
	return _w_finish(&w)
}

// write_copy_data writes a CopyData message.
@(require_results)
write_copy_data :: proc(send_buf: []byte, data: []byte) -> (written: int, err: Error) {
	if i64(len(data)) > i64(max(i32)) - 4 {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'd')
	_w_bytes(&w, data)
	return _w_finish(&w)
}

// write_copy_done writes a CopyDone message.
@(require_results)
write_copy_done :: proc(send_buf: []byte) -> (written: int, err: Error) {
	w := _w_init(send_buf, 'c')
	return _w_finish(&w)
}

// write_copy_fail writes a CopyFail message with an error text.
@(require_results)
write_copy_fail :: proc(send_buf: []byte, message: string) -> (written: int, err: Error) {
	if _has_nul(message) {
		return 0, .Invalid_Argument
	}
	w := _w_init(send_buf, 'f')
	_w_cstr(&w, message)
	return _w_finish(&w)
}

// write_cancel_request writes CancelRequest for the negotiated protocol version.
@(require_results)
write_cancel_request :: proc(
	send_buf: []byte,
	pid: u32,
	cancel_key: []byte,
	version: Protocol_Version,
) -> (written: int, err: Error) {
	switch version {
	case .V3_0:
		if len(cancel_key) != 4 {
			return 0, .Invalid_Argument
		}
	case .V3_2:
		if len(cancel_key) < 1 || len(cancel_key) > MAX_CANCEL_KEY {
			return 0, .Invalid_Argument
		}
	case:
		return 0, .Unsupported_Protocol
	}
	total := 12 + len(cancel_key)
	if len(send_buf) < total {
		return 0, .Output_Too_Small
	}
	_put_u32_be(send_buf, 0, u32(total))
	_put_u32_be(send_buf, 4, 80877102)
	_put_u32_be(send_buf, 8, pid)
	copy(send_buf[12:total], cancel_key)
	return total, .None
}

// write_terminate writes a Terminate message.
@(require_results)
write_terminate :: proc(send_buf: []byte) -> (written: int, err: Error) {
	w := _w_init(send_buf, 'X')
	return _w_finish(&w)
}
