// Backend message parsers and authentication exchange handlers.
package postgres

import "core:crypto"

// Reader is a checked big-endian cursor over a borrowed message body.
Reader :: struct {
	data: []byte,
	pos:  int,
}

_r_init :: proc(data: []byte) -> Reader {
	return Reader{data = data}
}

_r_u8 :: proc(r: ^Reader) -> (v: u8, ok: bool) {
	if r.pos < 0 || r.pos >= len(r.data) {
		return 0, false
	}
	v = r.data[r.pos]
	r.pos += 1
	return v, true
}

_r_bytes :: proc(r: ^Reader, n: int) -> (out: []byte, ok: bool) {
	if n < 0 || r.pos < 0 || n > len(r.data) - r.pos {
		return nil, false
	}
	out = r.data[r.pos:r.pos + n]
	r.pos += n
	return out, true
}

_r_i16 :: proc(r: ^Reader) -> (v: i16, ok: bool) {
	if r.pos < 0 || r.pos + 2 > len(r.data) {
		return 0, false
	}
	v = _get_i16_be(r.data, r.pos)
	r.pos += 2
	return v, true
}

_r_i32 :: proc(r: ^Reader) -> (v: i32, ok: bool) {
	if r.pos < 0 || r.pos + 4 > len(r.data) {
		return 0, false
	}
	v = _get_i32_be(r.data, r.pos)
	r.pos += 4
	return v, true
}

_r_u32 :: proc(r: ^Reader) -> (v: u32, ok: bool) {
	if r.pos < 0 || r.pos + 4 > len(r.data) {
		return 0, false
	}
	v = _get_u32_be_unchecked(r.data, r.pos)
	r.pos += 4
	return v, true
}

_r_cstr :: proc(r: ^Reader) -> (s: string, ok: bool) {
	if r.pos < 0 || r.pos >= len(r.data) {
		return "", false
	}
	start := r.pos
	for i in start ..< len(r.data) {
		if r.data[i] == 0 {
			s = string(r.data[start:i])
			r.pos = i + 1
			return s, true
		}
	}
	return "", false
}

// --- authentication ---

@(private)
_handle_auth :: proc(c: ^Core, body: []byte, send_buf: []byte) -> (send_written: int, ev: Event, err: Error) {
	if len(body) < 4 {
		return 0, {}, .Protocol_Error
	}
	r := _r_init(body)
	code, cok := _r_i32(&r)
	if !cok {
		return 0, {}, .Protocol_Error
	}
	switch code {
	case 0:
		return 0, Event{}, .None
	case 3:
		return _auth_cleartext(c, send_buf)
	case 5:
		if len(body) != 8 {
			return 0, {}, .Protocol_Error
		}
		salt: [4]u8
		copy(salt[:], body[4:8])
		return _auth_md5(c, send_buf, salt)
	case 10:
		return _auth_sasl_start(c, &r, send_buf)
	case 11:
		return _auth_sasl_continue(c, body[4:], send_buf)
	case 12:
		ok, verr := scram_verify_server_final(&c.scram, string(body[4:]))
		if !ok {
			return 0, {}, verr
		}
		scram_reset(&c.scram)
		return 0, Event{}, .None
	case:
		return 0, {}, .Auth_Failed
	}
}

@(private)
_auth_cleartext :: proc(c: ^Core, send_buf: []byte) -> (send_written: int, ev: Event, err: Error) {
	if _has_nul(c.config.password) {
		return 0, {}, .Invalid_Argument
	}
	needed := 1 + 4 + len(c.config.password) + 1
	if len(send_buf) < needed {
		return 0, {}, .Output_Too_Small
	}
	w := _w_init(send_buf, 'p')
	_w_cstr(&w, c.config.password)
	n, werr := _w_finish(&w)
	if werr != .None {
		return 0, {}, werr
	}
	return n, Event{kind = .Need_Flush}, .None
}

@(private)
_auth_md5 :: proc(c: ^Core, send_buf: []byte, salt: [4]u8) -> (send_written: int, ev: Event, err: Error) {
	if len(send_buf) < 40 {
		return 0, {}, .Output_Too_Small
	}
	hash: [35]u8
	defer crypto.zero_explicit(&hash, size_of(hash))
	_, herr := md5_password_response(hash[:], c.config.user, c.config.password, salt)
	if herr != .None {
		return 0, {}, herr
	}
	w := _w_init(send_buf, 'p')
	_w_cstr(&w, string(hash[:]))
	n, werr := _w_finish(&w)
	if werr != .None {
		return 0, {}, werr
	}
	return n, Event{kind = .Need_Flush}, .None
}

@(private)
_auth_sasl_start :: proc(c: ^Core, r: ^Reader, send_buf: []byte) -> (send_written: int, ev: Event, err: Error) {
	plus_offered, plain_offered, count := false, false, 0
	for {
		name, ok := _r_cstr(r)
		if !ok {
			return 0, {}, .Protocol_Error
		}
		if len(name) == 0 {
			break
		}
		count += 1
		switch name {
		case "SCRAM-SHA-256-PLUS":
			plus_offered = true
		case "SCRAM-SHA-256":
			plain_offered = true
		}
	}
	if r.pos != len(r.data) || count == 0 {
		return 0, {}, .Protocol_Error
	}
	cb_supported := len(c.config.channel_binding_type) > 0 && len(c.config.channel_binding_data) > 0
	use_plus := plus_offered && cb_supported
	if !use_plus && !plain_offered {
		return 0, {}, .Auth_Failed
	}
	nonce_buf: [32]u8
	nonce := c.config.nonce
	if len(nonce) == 0 {
		raw: [16]u8
		crypto.rand_bytes(raw[:])
		defer crypto.zero_explicit(&raw, size_of(raw))
		for b, i in raw {
			_hex_put_lower_p(nonce_buf[i * 2:], b)
		}
		nonce = string(nonce_buf[:])
	}
	first: [1024]u8
	first_in := Scram_First_Input{
		user = c.config.user,
		nonce = nonce,
		plus = use_plus,
		cb_supported = cb_supported,
		cb_type = c.config.channel_binding_type,
		cb_data = c.config.channel_binding_data,
	}
	fn, serr := scram_client_first(&c.scram, first[:], first_in)
	if serr != .None {
		if serr == .Output_Too_Small || serr == .Invalid_Argument {
			return 0, {}, .Invalid_Argument
		}
		return 0, {}, serr
	}
	mech := "SCRAM-SHA-256-PLUS" if use_plus else "SCRAM-SHA-256"
	needed := 5 + len(mech) + 1 + 4 + fn
	if len(send_buf) < needed {
		return 0, {}, .Output_Too_Small
	}
	w := _w_init(send_buf, 'p')
	_w_cstr(&w, mech)
	_w_i32(&w, i32(fn))
	_w_bytes(&w, first[:fn])
	n, werr := _w_finish(&w)
	if werr != .None {
		return 0, {}, werr
	}
	return n, Event{kind = .Need_Flush}, .None
}

@(private)
_auth_sasl_continue :: proc(c: ^Core, server_first: []byte, send_buf: []byte) -> (send_written: int, ev: Event, err: Error) {
	final_buf: [1024]u8
	fn, ferr := scram_client_final(&c.scram, final_buf[:], c.config.password, string(server_first))
	if ferr != .None {
		if ferr == .Output_Too_Small {
			return 0, {}, .Protocol_Error
		}
		return 0, {}, ferr
	}
	needed := 5 + 4 + fn
	if len(send_buf) < needed {
		return 0, {}, .Output_Too_Small
	}
	w := _w_init(send_buf, 'p')
	_w_bytes(&w, final_buf[:fn])
	n, werr := _w_finish(&w)
	if werr != .None {
		return 0, {}, werr
	}
	return n, Event{kind = .Need_Flush}, .None
}

// --- startup messages ---

@(private)
_parse_negotiate :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	minor, mok := _r_i32(&r)
	count, cok := _r_i32(&r)
	if !mok || !cok || count < 0 || count > 1024 {
		return {}, .Protocol_Error
	}
	for _ in 0 ..< count {
		_, ok := _r_cstr(&r)
		if !ok {
			return {}, .Protocol_Error
		}
	}
	if r.pos != len(body) {
		return {}, .Protocol_Error
	}
	switch minor {
	case 0:
		c.protocol_version = .V3_0
	case 2:
		c.protocol_version = .V3_2
	case:
		return {}, .Unsupported_Protocol
	}
	return Event{kind = .None}, .None
}

@(private)
_parse_backend_key :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	pid, pok := _r_i32(&r)
	if !pok || pid < 0 {
		return {}, .Protocol_Error
	}
	key := body[r.pos:]
	switch c.protocol_version {
	case .V3_0:
		if len(key) != 4 {
			return {}, .Protocol_Error
		}
	case .V3_2:
		if len(key) < 4 || len(key) > MAX_CANCEL_KEY {
			return {}, .Protocol_Error
		}
	case:
		return {}, .Unsupported_Protocol
	}
	c.backend_pid = u32(pid)
	c.cancel_key_len = len(key)
	copy(c.cancel_key[:len(key)], key)
	return Event{kind = .None, pid = u32(pid)}, .None
}

@(private)
_parse_parameter_status :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	name, nok := _r_cstr(&r)
	value, vok := _r_cstr(&r)
	if !nok || !vok || r.pos != len(body) {
		return {}, .Protocol_Error
	}
	if name == "server_version" {
		num, ok := _parse_pg_server_version(value)
		if !ok {
			return {}, .Protocol_Error
		}
		if len(value) > len(c.server_version_buf) {
			return {}, .Protocol_Error
		}
		copy(c.server_version_buf[:], transmute([]byte)value)
		c.server_version_len = len(value)
		c.server_version = string(c.server_version_buf[:len(value)])
		c.server_version_seen = true
		if num < MIN_SERVER_VERSION_NUM {
			return Event{kind = .None, name = name, value = value}, .Unsupported_Server_Version
		}
		c.server_version_num = num
	} else if name == "server_version_num" {
		num, ok := _parse_decimal_int(value)
		if !ok {
			return {}, .Protocol_Error
		}
		c.server_version_seen = true
		if num < MIN_SERVER_VERSION_NUM {
			return Event{kind = .None, name = name, value = value}, .Unsupported_Server_Version
		}
		c.server_version_num = num
	}
	return Event{kind = .None, name = name, value = value}, .None
}

@(private)
_parse_pg_server_version :: proc(s: string) -> (num: int, ok: bool) {
	i := 0
	major := 0
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		major = major * 10 + int(s[i] - '0')
		if major > 9999 {
			return 0, false
		}
		i += 1
	}
	if i == 0 {
		return 0, false
	}
	minor, patch := 0, 0
	if i < len(s) && s[i] == '.' {
		i += 1
		start := i
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			minor = minor * 10 + int(s[i] - '0')
			i += 1
		}
		if i == start {
			return 0, false
		}
		if major < 10 && i < len(s) && s[i] == '.' {
			i += 1
			start = i
			for i < len(s) && s[i] >= '0' && s[i] <= '9' {
				patch = patch * 10 + int(s[i] - '0')
				i += 1
			}
			if i == start {
				return 0, false
			}
		}
	}
	if major >= 10 {
		return major * 10000 + minor, true
	}
	return major * 10000 + minor * 100 + patch, true
}

@(private)
_parse_decimal_int :: proc(s: string) -> (v: int, ok: bool) {
	if len(s) == 0 || len(s) > 10 {
		return 0, false
	}
	n := i64(0)
	for b in transmute([]byte)s {
		if b < '0' || b > '9' {
			return 0, false
		}
		n = n * 10 + i64(b - '0')
		if n > i64(max(int)) {
			return 0, false
		}
	}
	return int(n), true
}

// --- command replies ---

@(private)
_parse_ready :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	if len(body) != 1 {
		return {}, .Protocol_Error
	}
	status := body[0]
	if status != 'I' && status != 'T' && status != 'E' {
		return {}, .Protocol_Error
	}
	c.transaction_status = status
	return Event{kind = .Ready, ready_status = status}, .None
}

@(private)
_parse_empty_body :: proc(body: []byte, kind: Event_Kind) -> (ev: Event, err: Error) {
	if len(body) != 0 {
		return {}, .Protocol_Error
	}
	return Event{kind = kind}, .None
}

@(private)
_parse_command_complete :: proc(body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	tag, ok := _r_cstr(&r)
	if !ok || r.pos != len(body) {
		return {}, .Protocol_Error
	}
	return Event{kind = .Command_Complete, tag = tag}, .None
}

@(private)
_parse_error_or_notice :: proc(body: []byte, is_notice: bool) -> (ev: Event, err: Error) {
	r := _r_init(body)
	ev.kind = .Notice if is_notice else .Server_Error
	for {
		if r.pos >= len(body) {
			return {}, .Protocol_Error
		}
		code, cok := _r_u8(&r)
		if !cok {
			return {}, .Protocol_Error
		}
		if code == 0 {
			if r.pos != len(body) {
				return {}, .Protocol_Error
			}
			return ev, .None
		}
		val, vok := _r_cstr(&r)
		if !vok {
			return {}, .Protocol_Error
		}
		switch code {
		case 'S':
			ev.severity = val
		case 'V':
			if len(ev.severity) == 0 {
				ev.severity = val
			}
		case 'C':
			ev.sqlstate = val
		case 'M':
			ev.message = val
		case 'D':
			ev.detail = val
		case 'H':
			ev.hint = val
		}
	}
}

@(private)
_parse_notification :: proc(body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	pid, pok := _r_i32(&r)
	channel, cok := _r_cstr(&r)
	payload, payok := _r_cstr(&r)
	if !pok || !cok || !payok || r.pos != len(body) || pid < 0 {
		return {}, .Protocol_Error
	}
	return Event{kind = .Notification, pid = u32(pid), channel = channel, payload = payload}, .None
}

@(private)
_parse_row_description :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	count, cok := _r_i16(&r)
	if !cok || count < 0 {
		return {}, .Protocol_Error
	}
	cols, cerr := _ensure_columns(c, int(count))
	if cerr != .None {
		return {}, cerr
	}
	for i in 0 ..< int(count) {
		name, nok := _r_cstr(&r)
		table_oid, tok := _r_u32(&r)
		col_attr, aok := _r_i16(&r)
		type_oid, typok := _r_u32(&r)
		type_size, tsok := _r_i16(&r)
		type_mod, tmok := _r_i32(&r)
		fmt, fok := _r_i16(&r)
		if !nok || !tok || !aok || !typok || !tsok || !tmok || !fok {
			return {}, .Protocol_Error
		}
		if fmt != 0 && fmt != 1 {
			return {}, .Protocol_Error
		}
		cols[i] = Column_Desc{
			name = name,
			table_oid = table_oid,
			column_attr = col_attr,
			type_oid = type_oid,
			type_size = type_size,
			type_modifier = type_mod,
			format = Format_Code(fmt),
		}
	}
	if r.pos != len(body) {
		return {}, .Protocol_Error
	}
	c.column_count = int(count)
	return Event{kind = .Row_Description, columns = cols}, .None
}

@(private)
_parse_data_row :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	count, cok := _r_i16(&r)
	if !cok || count < 0 {
		return {}, .Protocol_Error
	}
	fields, ferr := _ensure_fields(c, int(count))
	if ferr != .None {
		return {}, ferr
	}
	for i in 0 ..< int(count) {
		vlen, lok := _r_i32(&r)
		if !lok || vlen < -1 {
			return {}, .Protocol_Error
		}
		format := Format_Code.Text
		if i < c.column_count {
			format = c.columns[i].format
		}
		if vlen == -1 {
			fields[i] = Field_View{data = nil, is_null = true, format = format}
		} else {
			data, dok := _r_bytes(&r, int(vlen))
			if !dok {
				return {}, .Protocol_Error
			}
			fields[i] = Field_View{data = data, is_null = false, format = format}
		}
	}
	if r.pos != len(body) {
		return {}, .Protocol_Error
	}
	c.field_count = int(count)
	return Event{kind = .Data_Row, fields = fields}, .None
}

@(private)
_parse_parameter_description :: proc(c: ^Core, body: []byte) -> (ev: Event, err: Error) {
	r := _r_init(body)
	count, cok := _r_i16(&r)
	if !cok || count < 0 {
		return {}, .Protocol_Error
	}
	oids, oerr := _ensure_params(c, int(count))
	if oerr != .None {
		return {}, oerr
	}
	for i in 0 ..< int(count) {
		oid, ok := _r_u32(&r)
		if !ok {
			return {}, .Protocol_Error
		}
		oids[i] = oid
	}
	if r.pos != len(body) {
		return {}, .Protocol_Error
	}
	c.param_count = int(count)
	return Event{kind = .Parameter_Description, param_oids = oids}, .None
}

@(private)
_parse_copy_response :: proc(c: ^Core, body: []byte, is_in: bool) -> (ev: Event, err: Error) {
	r := _r_init(body)
	overall, ook := _r_u8(&r)
	count, cok := _r_i16(&r)
	if !ook || !cok || overall > 1 || count < 0 {
		return {}, .Protocol_Error
	}
	formats, ferr := _ensure_formats(c, int(count))
	if ferr != .None {
		return {}, ferr
	}
	for i in 0 ..< int(count) {
		fmt, ok := _r_i16(&r)
		if !ok || (fmt != 0 && fmt != 1) {
			return {}, .Protocol_Error
		}
		formats[i] = Format_Code(fmt)
	}
	if r.pos != len(body) {
		return {}, .Protocol_Error
	}
	c.format_count = int(count)
	kind := Event_Kind.Copy_Out_Response
	if is_in {
		kind = .Copy_In_Response
	}
	return Event{kind = kind, copy_format = Format_Code(overall), copy_formats = formats}, .None
}

@(private)
_dispatch_message :: proc(
	c: ^Core,
	mtype: u8,
	body: []byte,
	send_buf: []byte,
) -> (send_written: int, ev: Event, err: Error) {
	switch mtype {
	case 'R':
		send_written, ev, err = _handle_auth(c, body, send_buf)
	case 'K':
		ev, err = _parse_backend_key(c, body)
	case 'v':
		ev, err = _parse_negotiate(c, body)
	case 'S':
		ev, err = _parse_parameter_status(c, body)
	case 'Z':
		ev, err = _parse_ready(c, body)
	case 'E':
		ev, err = _parse_error_or_notice(body, false)
		if err == .None {
			err = .Server_Error
		}
	case 'N':
		ev, err = _parse_error_or_notice(body, true)
	case 'A':
		ev, err = _parse_notification(body)
	case 'T':
		ev, err = _parse_row_description(c, body)
	case 'D':
		ev, err = _parse_data_row(c, body)
	case 'C':
		ev, err = _parse_command_complete(body)
	case 'I':
		ev, err = _parse_empty_body(body, .Empty_Query)
	case '1':
		ev, err = _parse_empty_body(body, .Parse_Complete)
	case '2':
		ev, err = _parse_empty_body(body, .Bind_Complete)
	case '3':
		ev, err = _parse_empty_body(body, .Close_Complete)
	case 't':
		ev, err = _parse_parameter_description(c, body)
	case 'n':
		ev, err = _parse_empty_body(body, .No_Data)
	case 's':
		ev, err = _parse_empty_body(body, .Portal_Suspended)
	case 'G':
		ev, err = _parse_copy_response(c, body, true)
	case 'H':
		ev, err = _parse_copy_response(c, body, false)
	case 'd':
		ev = Event{kind = .Copy_Data, data = body}
	case 'c':
		ev, err = _parse_empty_body(body, .Copy_Done)
	case:
		err = .Protocol_Error
	}
	return send_written, ev, err
}

// --- spills and byte helpers ---

@(private)
_ensure_columns :: proc(c: ^Core, n: int) -> ([]Column_Desc, Error) {
	if n <= INLINE_LIMIT {
		return c.columns[:n], .None
	}
	if len(c.columns_spill) >= n {
		return c.columns_spill[:n], .None
	}
	alloc := _core_alloc(c)
	buf, aerr := make([]Column_Desc, n, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if c.columns_spill != nil {
		delete(c.columns_spill, alloc)
	}
	c.columns_spill = buf
	return buf[:n], .None
}

@(private)
_ensure_fields :: proc(c: ^Core, n: int) -> ([]Field_View, Error) {
	if n <= INLINE_LIMIT {
		return c.fields[:n], .None
	}
	if len(c.fields_spill) >= n {
		return c.fields_spill[:n], .None
	}
	alloc := _core_alloc(c)
	buf, aerr := make([]Field_View, n, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if c.fields_spill != nil {
		delete(c.fields_spill, alloc)
	}
	c.fields_spill = buf
	return buf[:n], .None
}

@(private)
_ensure_params :: proc(c: ^Core, n: int) -> ([]u32, Error) {
	if n <= INLINE_LIMIT {
		return c.param_oids[:n], .None
	}
	if len(c.param_oids_spill) >= n {
		return c.param_oids_spill[:n], .None
	}
	alloc := _core_alloc(c)
	buf, aerr := make([]u32, n, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if c.param_oids_spill != nil {
		delete(c.param_oids_spill, alloc)
	}
	c.param_oids_spill = buf
	return buf[:n], .None
}

@(private)
_ensure_formats :: proc(c: ^Core, n: int) -> ([]Format_Code, Error) {
	if n <= INLINE_LIMIT {
		return c.formats[:n], .None
	}
	if len(c.formats_spill) >= n {
		return c.formats_spill[:n], .None
	}
	alloc := _core_alloc(c)
	buf, aerr := make([]Format_Code, n, alloc)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if c.formats_spill != nil {
		delete(c.formats_spill, alloc)
	}
	c.formats_spill = buf
	return buf[:n], .None
}

_hex_put_lower_p :: proc(dst: []byte, b: u8) {
	hi := b >> 4
	lo := b & 0x0F
	dst[0] = u8('0' + hi) if hi < 10 else u8('a' + hi - 10)
	dst[1] = u8('0' + lo) if lo < 10 else u8('a' + lo - 10)
}
