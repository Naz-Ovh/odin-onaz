// Sanitization, transactions, parameterized extended queries and struct scan tests.
package postgres
import "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
@(test)
test_quote_ident_and_literal :: proc(t: ^testing.T) {
	buf: [64]u8
	n, err := quote_ident_into(buf[:], "simple")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "\"simple\"")
	n, err = quote_ident_into(buf[:], "a\"b")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "\"a\"\"b\"")
	_, err = quote_ident_into(buf[:], "")
	testing.expect_value(t, err, Error.Invalid_Identifier)
	_, err = quote_ident_into(buf[:], "a\x00b")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	_, err = quote_ident_into(buf[:2], "abc")
	testing.expect_value(t, err, Error.Output_Too_Small)
	n, err = quote_literal_into(buf[:], "O'Reilly")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "'O''Reilly'")
	n, err = quote_literal_into(buf[:], "")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "''")
	_, err = quote_literal_into(buf[:], "bad\x00")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	_, err = quote_literal_into(buf[:1], "abc")
	testing.expect_value(t, err, Error.Output_Too_Small)
	qs, qerr := quote_ident("x\"y", context.allocator)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, qs, "\"x\"\"y\"")
	delete(qs, context.allocator)
	ls, lerr := quote_literal("it's", context.allocator)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, ls, "'it''s'")
	delete(ls, context.allocator)
	_, lerr = quote_literal("\x00", context.allocator)
	testing.expect_value(t, lerr, Error.Null_Byte_In_SQL)
}
Row_Scan :: struct {
	ID:      i64   `db:"id"`,
	Name:    string `db:"name"`,
	Data:    []u8  `db:"data"`,
	Score:   f64   `db:"score"`,
	Active:  bool  `db:"active"`,
	Small:   u8    `db:"small"`,
	Note:    Maybe(string) `db:"note"`,
	Ignored: string `db:"-"`,
}
Tiny_U8 :: struct {
	V: u8 `db:"v"`,
}
Tiny_I8 :: struct {
	V: i8 `db:"v"`,
}
Tiny_U32 :: struct {
	V: u32 `db:"v"`,
}
Tiny_U64 :: struct {
	V: u64 `db:"v"`,
}
Str_Row :: struct {
	S: string `db:"s"`,
}
Bool_Row :: struct {
	B: bool `db:"b"`,
}
@(private)
fv_bin :: proc(data: []u8) -> Field_View {
	return Field_View{data = data, format = .Binary}
}
@(private)
fv_text :: proc(s: string) -> Field_View {
	return Field_View{data = transmute([]u8)s, format = .Text}
}
@(private)
fv_null :: proc() -> Field_View {
	return Field_View{is_null = true, format = .Text}
}
@(private)
col_desc :: proc(name: string, oid: u32) -> Column_Desc {
	return Column_Desc{name = name, type_oid = oid}
}
@(test)
test_struct_plan_scan_and_validation :: proc(t: ^testing.T) {
	cols := [7]Column_Desc{
		col_desc("id", OID_INT8),
		col_desc("name", OID_TEXT),
		col_desc("data", OID_BYTEA),
		col_desc("score", OID_FLOAT8),
		col_desc("active", OID_BOOL),
		col_desc("small", OID_INT2),
		col_desc("note", OID_TEXT),
	}
	opts := Scan_Options{strict_columns = true, validate_utf8 = true}
	plan, perr := struct_plan_build(Row_Scan, cols[:], opts, context.allocator)
	testing.expect_value(t, perr, Error.None)
	defer struct_plan_destroy(&plan)
	testing.expect_value(t, plan.binding_count, 7)
	id_buf: [8]u8
	n, _ := encode_i64(id_buf[:], 123)
	score_buf: [8]u8
	n2, _ := encode_f64(score_buf[:], 3.5)
	active_buf: [1]u8
	n3, _ := encode_bool(active_buf[:], true)
	data_buf := [3]u8{1, 2, 3}
	name_buf := [5]u8{'h', 'e', 'l', 'l', 'o'}
	fields := [7]Field_View{
		fv_bin(id_buf[:n]),
		Field_View{data = name_buf[:], format = .Text},
		fv_bin(data_buf[:]),
		fv_bin(score_buf[:n2]),
		fv_bin(active_buf[:n3]),
		fv_text("200"),
		fv_null(),
	}
	row: Row_Scan
	sperr := scan_row_borrowed(&plan, fields[:], &row)
	testing.expect_value(t, sperr, Error.None)
	testing.expect_value(t, row.ID, i64(123))
	testing.expect_value(t, row.Name, "hello")
	testing.expect_value(t, len(row.Data), 3)
	testing.expect_value(t, row.Data[2], u8(3))
	testing.expect_value(t, row.Score, f64(3.5))
	testing.expect_value(t, row.Active, true)
	testing.expect_value(t, row.Small, u8(200))
	testing.expect(t, row.Note == nil, "null maybe")
	testing.expect_value(t, row.Ignored, "")
	// Owned copies, maybe present, and source mutation isolation.
	note_buf := [2]u8{'h', 'i'}
	fields[6] = Field_View{data = note_buf[:], format = .Text}
	owned: Row_Scan
	oerr := scan_row_owned(&plan, fields[:], &owned, context.allocator)
	testing.expect_value(t, oerr, Error.None)
	name_buf[0] = 'X'
	data_buf[0] = 99
	testing.expect_value(t, owned.Name, "hello")
	testing.expect_value(t, owned.Data[0], u8(1))
	note, has_note := owned.Note.?
	testing.expect(t, has_note && note == "hi", "owned maybe string")
	delete(transmute([]u8)owned.Name, context.allocator)
	delete(owned.Data, context.allocator)
	delete(transmute([]u8)note, context.allocator)
	// Strict unknown and missing columns.
	extra_cols := [8]Column_Desc{cols[0], cols[1], cols[2], cols[3], cols[4], cols[5], cols[6], col_desc("extra", OID_TEXT)}
	bad_plan, uerr := struct_plan_build(Row_Scan, extra_cols[:], opts, context.allocator)
	testing.expect_value(t, uerr, Error.Unknown_Column)
	_ = bad_plan
	loose_plan, lperr := struct_plan_build(Row_Scan, extra_cols[:], Scan_Options{}, context.allocator)
	testing.expect_value(t, lperr, Error.None)
	struct_plan_destroy(&loose_plan)
	missing_cols := [6]Column_Desc{cols[0], cols[1], cols[2], cols[4], cols[5], cols[6]}
	mp, merr := struct_plan_build(Row_Scan, missing_cols[:], opts, context.allocator)
	testing.expect_value(t, merr, Error.Missing_Column)
	struct_plan_destroy(&mp)
	optional_cols := [6]Column_Desc{cols[0], cols[1], cols[2], cols[3], cols[4], cols[5]}
	mp2, m2err := struct_plan_build(Row_Scan, optional_cols[:], opts, context.allocator)
	testing.expect_value(t, m2err, Error.None)
	struct_plan_destroy(&mp2)
}
@(test)
test_struct_validation_errors :: proc(t: ^testing.T) {
	// Null into non-Maybe, integer narrowing, type mismatch and UTF-8.
	u8_plan, _ := struct_plan_build(Tiny_U8, []Column_Desc{col_desc("v", OID_INT4)}, Scan_Options{}, context.allocator)
	defer struct_plan_destroy(&u8_plan)
	int_buf: [4]u8
	n4, _ := encode_i32(int_buf[:], 300)
	var_u8: Tiny_U8
	testing.expect_value(t, scan_row_borrowed(&u8_plan, []Field_View{fv_bin(int_buf[:n4])}, &var_u8), Error.Integer_Overflow)
	testing.expect_value(t, scan_row_borrowed(&u8_plan, []Field_View{fv_null()}, &var_u8), Error.Null_Into_Non_Null)
	testing.expect_value(t, scan_row_borrowed(&u8_plan, []Field_View{fv_text("abc")}, &var_u8), Error.Type_Mismatch)
	n5, _ := encode_i32(int_buf[:], 200)
	testing.expect_value(t, scan_row_borrowed(&u8_plan, []Field_View{fv_bin(int_buf[:n5])}, &var_u8), Error.None)
	testing.expect_value(t, var_u8.V, u8(200))
	u32_plan, _ := struct_plan_build(Tiny_U32, []Column_Desc{col_desc("v", OID_INT4)}, Scan_Options{}, context.allocator)
	defer struct_plan_destroy(&u32_plan)
	var_u32: Tiny_U32
	testing.expect_value(t, scan_row_borrowed(&u32_plan, []Field_View{fv_text("-1")}, &var_u32), Error.Integer_Overflow)
	i8_plan, _ := struct_plan_build(Tiny_I8, []Column_Desc{col_desc("v", OID_INT2)}, Scan_Options{}, context.allocator)
	defer struct_plan_destroy(&i8_plan)
	i16_buf: [2]u8
	n6, _ := encode_i16(i16_buf[:], 200)
	var_i8: Tiny_I8
	testing.expect_value(t, scan_row_borrowed(&i8_plan, []Field_View{fv_bin(i16_buf[:n6])}, &var_i8), Error.Integer_Overflow)
	u64_plan, _ := struct_plan_build(Tiny_U64, []Column_Desc{col_desc("v", OID_INT8)}, Scan_Options{}, context.allocator)
	defer struct_plan_destroy(&u64_plan)
	neg_buf: [8]u8
	n7, _ := encode_i64(neg_buf[:], -1)
	var_u64: Tiny_U64
	testing.expect_value(t, scan_row_borrowed(&u64_plan, []Field_View{fv_bin(neg_buf[:n7])}, &var_u64), Error.Integer_Overflow)
	bool_plan, _ := struct_plan_build(Bool_Row, []Column_Desc{col_desc("b", OID_BOOL)}, Scan_Options{}, context.allocator)
	defer struct_plan_destroy(&bool_plan)
	bad_bool := [2]u8{0, 1}
	var_bool: Bool_Row
	testing.expect_value(t, scan_row_borrowed(&bool_plan, []Field_View{fv_bin(bad_bool[:])}, &var_bool), Error.Type_Mismatch)
	str_plan, _ := struct_plan_build(Str_Row, []Column_Desc{col_desc("s", OID_TEXT)}, Scan_Options{validate_utf8 = true}, context.allocator)
	defer struct_plan_destroy(&str_plan)
	bad_utf8 := [2]u8{0xFF, 0xFE}
	var_str: Str_Row
	testing.expect_value(t, scan_row_borrowed(&str_plan, []Field_View{fv_bin(bad_utf8[:])}, &var_str), Error.Invalid_UTF8)
}
TxMock_Mode :: enum { Param_Echo, Struct_Rows }
TxMock_Server :: struct {
	listen:       net.TCP_Socket,
	port:         int,
	worker:       ^thread.Thread,
	err:          Error,
	mode:         TxMock_Mode,
	tx_status:    u8,
	res_binary:   bool,
	param_count:  int,
	param_is_null: bool,
	param_buf:    [512]u8,
	param_len:    int,
	last_sql:     [512]u8,
	last_sql_len: int,
	sql_log:      [2048]u8,
	sql_log_len:  int,
}
@(private)
txmock_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
	got := 0
	for got < len(buf) {
		n, err := net.recv_tcp(sock, buf[got:])
		if err != nil || n <= 0 { return false }
		got += n
	}
	return true
}
@(private)
txmock_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}
@(private)
txmock_cstr :: proc(data: []u8, pos: ^int) -> (string, bool) {
	start := pos^
	for pos^ < len(data) {
		if data[pos^] == 0 {
			s := string(data[start:pos^])
			pos^ += 1
			return s, true
		}
		pos^ += 1
	}
	return "", false
}
@(private)
txmock_log_sql :: proc(st: ^TxMock_Server, sql: string) {
	n := min(len(sql), len(st.last_sql))
	copy(st.last_sql[:n], transmute([]u8)sql[:n])
	st.last_sql_len = n
	pos := st.sql_log_len
	if pos < len(st.sql_log) {
		rem := len(st.sql_log) - pos
		cn := min(len(sql), rem - 1)
		if cn > 0 {
			copy(st.sql_log[pos:], transmute([]u8)sql[:cn])
			pos += cn
		}
		if pos < len(st.sql_log) {
			st.sql_log[pos] = '\n'
			pos += 1
		}
		st.sql_log_len = pos
	}
}
@(private)
txmock_send_ready :: proc(st: ^TxMock_Server, sock: net.TCP_Socket) -> bool {
	script := make([dynamic]u8, 0, 32)
	defer delete(script)
	sb_ready(&script, st.tx_status)
	return txmock_send_all(sock, script[:])
}
@(private)
txmock_field :: proc(b: ^[dynamic]u8, data: []u8) {
	sb_i32(b, i32(len(data)))
	sb_bytes(b, data)
}
@(private)
txmock_send_desc :: proc(st: ^TxMock_Server, sock: net.TCP_Socket, struct_cols: bool) -> bool {
	script := make([dynamic]u8, 0, 256)
	defer delete(script)
	hs := sb_msg_begin(&script, 'T')
	fmt := i16(1 if st.res_binary else 0)
	if struct_cols {
		sb_i16(&script, 6)
		sb_cstr(&script, "id")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_INT8); sb_i16(&script, 8); sb_i32(&script, -1); sb_i16(&script, fmt)
		sb_cstr(&script, "name")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_TEXT); sb_i16(&script, -1); sb_i32(&script, -1); sb_i16(&script, fmt)
		sb_cstr(&script, "score")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_FLOAT8); sb_i16(&script, 8); sb_i32(&script, -1); sb_i16(&script, fmt)
		sb_cstr(&script, "active")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_BOOL); sb_i16(&script, 1); sb_i32(&script, -1); sb_i16(&script, fmt)
		sb_cstr(&script, "note")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_TEXT); sb_i16(&script, -1); sb_i32(&script, -1); sb_i16(&script, fmt)
		sb_cstr(&script, "data")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_BYTEA); sb_i16(&script, -1); sb_i32(&script, -1); sb_i16(&script, fmt)
	} else {
		sb_i16(&script, 1)
		sb_cstr(&script, "v")
		sb_u32(&script, 0); sb_i16(&script, 0); sb_u32(&script, OID_TEXT); sb_i16(&script, -1); sb_i32(&script, -1); sb_i16(&script, fmt)
	}
	sb_msg_end(&script, hs)
	return txmock_send_all(sock, script[:])
}
@(private)
txmock_send_struct_rows :: proc(st: ^TxMock_Server, sock: net.TCP_Socket, sql: string) -> bool {
	count := 2
	if strings.contains(sql, "ONE") {
		count = 1
	} else if strings.contains(sql, "EMPTY") {
		count = 0
	}
	script := make([dynamic]u8, 0, 512)
	defer delete(script)
	for ri in 0 ..< count {
		hs := sb_msg_begin(&script, 'D')
		sb_i16(&script, 6)
		id_buf: [8]u8
		iv := i64(42) if ri == 0 else i64(-7)
		n, _ := encode_i64(id_buf[:], iv)
		txmock_field(&script, id_buf[:n])
		name := "alice" if ri == 0 else "bob"
		txmock_field(&script, transmute([]u8)name)
		sc_buf: [8]u8
		sv := f64(1.5) if ri == 0 else f64(-2.25)
		n2, _ := encode_f64(sc_buf[:], sv)
		txmock_field(&script, sc_buf[:n2])
		fl_buf: [1]u8
		n3, _ := encode_bool(fl_buf[:], ri == 0)
		txmock_field(&script, fl_buf[:n3])
		if ri == 0 {
			sb_i32(&script, -1)
		} else {
			txmock_field(&script, transmute([]u8)string("hi"))
		}
		data1 := [2]u8{0xDE, 0xAD}
		data2 := [3]u8{1, 2, 3}
		if ri == 0 {
			txmock_field(&script, data1[:])
		} else {
			txmock_field(&script, data2[:])
		}
		sb_msg_end(&script, hs)
	}
	hs2 := sb_msg_begin(&script, 'C')
	tag := "SELECT 0" if count == 0 else ("SELECT 1" if count == 1 else "SELECT 2")
	sb_cstr(&script, tag)
	sb_msg_end(&script, hs2)
	return txmock_send_all(sock, script[:])
}
@(private)
txmock_send_echo_row :: proc(st: ^TxMock_Server, sock: net.TCP_Socket) -> bool {
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	hs := sb_msg_begin(&script, 'D')
	sb_i16(&script, 1)
	if st.param_count > 0 && !st.param_is_null {
		txmock_field(&script, st.param_buf[:st.param_len])
	} else {
		sb_i32(&script, -1)
	}
	sb_msg_end(&script, hs)
	cs := sb_msg_begin(&script, 'C')
	sb_cstr(&script, "SELECT 1")
	sb_msg_end(&script, cs)
	return txmock_send_all(sock, script[:])
}
@(private)
txmock_simple :: proc(st: ^TxMock_Server, sock: net.TCP_Socket, sql: string) {
	txmock_log_sql(st, sql)
	tag := "OK"
	if strings.has_prefix(sql, "BEGIN") {
		st.tx_status = 'T'
		tag = "BEGIN"
	} else if strings.has_prefix(sql, "COMMIT") {
		st.tx_status = 'I'
		tag = "COMMIT"
	} else if strings.has_prefix(sql, "ROLLBACK TO") {
		tag = "ROLLBACK"
	} else if strings.has_prefix(sql, "ROLLBACK") {
		st.tx_status = 'I'
		tag = "ROLLBACK"
	} else if strings.has_prefix(sql, "SAVEPOINT") {
		tag = "SAVEPOINT"
	} else if strings.has_prefix(sql, "RELEASE") {
		tag = "RELEASE"
	}
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	hs := sb_msg_begin(&script, 'C')
	sb_cstr(&script, tag)
	sb_msg_end(&script, hs)
	sb_ready(&script, st.tx_status)
	if !txmock_send_all(sock, script[:]) {
		st.err = .IO_Error
	}
}
@(private)
txmock_handle_parse :: proc(st: ^TxMock_Server, sock: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := txmock_cstr(body, &pos)
	sql, ok2 := txmock_cstr(body, &pos)
	if !ok1 || !ok2 || pos + 2 > len(body) { return false }
	txmock_log_sql(st, sql)
	script: [5]u8 = {'1', 0, 0, 0, 4}
	return txmock_send_all(sock, script[:])
}
@(private)
txmock_handle_bind :: proc(st: ^TxMock_Server, sock: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := txmock_cstr(body, &pos)
	_, ok2 := txmock_cstr(body, &pos)
	if !ok1 || !ok2 || pos + 2 > len(body) { return false }
	nf, _ := _r_i16_at(body, pos)
	pos += 2
	if nf < 0 || pos + int(nf) * 2 + 2 > len(body) { return false }
	pos += int(nf) * 2
	np, _ := _r_i16_at(body, pos)
	pos += 2
	if np < 0 { return false }
	st.param_count = int(np)
	st.param_is_null = false
	st.param_len = 0
	for pi in 0 ..< int(np) {
		if pos + 4 > len(body) { return false }
		vlen, _ := _get_u32_be(body, pos)
		pos += 4
		if vlen == 0xFFFFFFFF {
			if pi == 0 {
				st.param_is_null = true
			}
			continue
		}
		n := int(vlen)
		if n < 0 || pos + n > len(body) { return false }
		if pi == 0 {
			cn := min(n, len(st.param_buf))
			copy(st.param_buf[:cn], body[pos:pos + cn])
			st.param_len = cn
		}
		pos += n
	}
	if pos + 2 > len(body) { return false }
	nr, _ := _r_i16_at(body, pos)
	pos += 2
	st.res_binary = false
	if nr > 0 && pos + 2 <= len(body) {
		fmt, _ := _r_i16_at(body, pos)
		st.res_binary = fmt == 1
	}
	script: [5]u8 = {'2', 0, 0, 0, 4}
	return txmock_send_all(sock, script[:])
}
@(private)
_r_i16_at :: proc(data: []u8, pos: int) -> (i16, bool) {
	if pos < 0 || pos + 2 > len(data) { return 0, false }
	return _get_i16_be(data, pos), true
}
@(private)
txmock_worker :: proc(raw_data: rawptr) {
	st := (^TxMock_Server)(raw_data)
	client, _, aerr := net.accept_tcp(st.listen)
	if aerr != nil {
		st.err = .IO_Error
		return
	}
	defer net.close(client)
	hdr: [4]u8
	if !txmock_recv_exact(client, hdr[:]) {
		st.err = .IO_Error
		return
	}
	slen, _ := _get_u32_be(hdr[:], 0)
	if slen < 8 || slen > 4096 {
		st.err = .Protocol_Error
		return
	}
	sbody: [4096]u8
	if !txmock_recv_exact(client, sbody[:int(slen) - 4]) {
		st.err = .IO_Error
		return
	}
	startup := make([dynamic]u8, 0, 128)
	defer delete(startup)
	sb_auth_ok(&startup)
	sb_param(&startup, "server_version", "18.0")
	sb_param(&startup, "server_version_num", "180000")
	sb_key(&startup, 1, []u8{1, 2, 3, 4})
	sb_ready(&startup, st.tx_status)
	if !txmock_send_all(client, startup[:]) {
		st.err = .IO_Error
		return
	}
	body: [4096]u8
	for {
		one: [1]u8
		if !txmock_recv_exact(client, one[:]) {
			st.err = .IO_Error
			return
		}
		if !txmock_recv_exact(client, hdr[:]) {
			st.err = .IO_Error
			return
		}
		mlen, _ := _get_u32_be(hdr[:], 0)
		if mlen < 4 || mlen > 4096 {
			st.err = .Protocol_Error
			return
		}
		n := int(mlen) - 4
		if n > 0 && !txmock_recv_exact(client, body[:n]) {
			st.err = .IO_Error
			return
		}
		res := txmock_dispatch(st, client, one[0], body[:n], n)
		switch res {
		case .Continue:
		case .Stop, .Error:
			return
		}
	}
}
@(private)
TxMock_Dispatch :: enum { Continue, Stop, Error }
@(private)
txmock_dispatch :: proc(st: ^TxMock_Server, client: net.TCP_Socket, mtype: u8, body: []u8, n: int) -> TxMock_Dispatch {
	switch mtype {
	case 'X':
		return .Stop
	case 'Q':
		pos := 0
		sql, sok := txmock_cstr(body[:n], &pos)
		if !sok {
			st.err = .Protocol_Error
			return .Error
		}
		txmock_simple(st, client, sql)
	case 'P':
		if !txmock_handle_parse(st, client, body[:n]) {
			st.err = .Protocol_Error
			return .Error
		}
	case 'B':
		if !txmock_handle_bind(st, client, body[:n]) {
			st.err = .Protocol_Error
			return .Error
		}
	case 'D':
		if n < 1 {
			st.err = .Protocol_Error
			return .Error
		}
		struct_cols := st.mode == .Struct_Rows && strings.contains(string(st.last_sql[:st.last_sql_len]), "_STRUCT")
		param_cols := st.mode == .Param_Echo && strings.has_prefix(string(st.last_sql[:st.last_sql_len]), "SELECT $1")
		if struct_cols || param_cols {
			if !txmock_send_desc(st, client, struct_cols) {
				st.err = .IO_Error
				return .Error
			}
		} else {
			nd: [5]u8 = {'n', 0, 0, 0, 4}
			if !txmock_send_all(client, nd[:]) {
				st.err = .IO_Error
				return .Error
			}
		}
	case 'E':
		sql := string(st.last_sql[:st.last_sql_len])
		if st.mode == .Param_Echo && strings.has_prefix(sql, "SELECT $1") {
			if !txmock_send_echo_row(st, client) {
				st.err = .IO_Error
				return .Error
			}
		} else if st.mode == .Struct_Rows && strings.contains(sql, "_STRUCT") {
			if !txmock_send_struct_rows(st, client, sql) {
				st.err = .IO_Error
				return .Error
			}
		} else {
			tag := "OK"
			if strings.has_prefix(sql, "INSERT") {
				tag = "INSERT 0 1"
			} else if strings.has_prefix(sql, "SELECT") {
				tag = "SELECT 1"
			}
			script := make([dynamic]u8, 0, 64)
			hs := sb_msg_begin(&script, 'C')
			sb_cstr(&script, tag)
			sb_msg_end(&script, hs)
			ok := txmock_send_all(client, script[:])
			delete(script)
			if !ok {
				st.err = .IO_Error
				return .Error
			}
		}
	case 'S':
		if !txmock_send_ready(st, client) {
			st.err = .IO_Error
			return .Error
		}
	case 'H':
	case 'C':
	case:
		st.err = .Protocol_Error
		return .Error
	}
	return .Continue
}
@(private)
txmock_start :: proc(t: ^testing.T, srv: ^TxMock_Server, mode: TxMock_Mode) {
	srv^ = {}
	srv.mode = mode
	srv.tx_status = 'I'
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "mock listen")
	if lerr != nil {
		return
	}
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "mock bound endpoint")
	if eperr != nil {
		net.close(listen)
		return
	}
	srv.listen = listen
	srv.port = ep.port
	srv.worker = thread.create_and_start_with_data(rawptr(srv), txmock_worker)
	testing.expect(t, srv.worker != nil, "mock worker")
}
@(private)
txmock_connect :: proc(t: ^testing.T, srv: ^TxMock_Server, conn: ^Conn) -> bool {
	cfg := Conn_Config{
		host = "127.0.0.1",
		port = srv.port,
		user = "u",
		ssl_mode = .Disable,
	}
	err := connect(conn, cfg, context.allocator)
	testing.expect_value(t, err, Error.None)
	return err == .None
}
@(private)
txmock_stop :: proc(srv: ^TxMock_Server) {
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
	}
	if srv.listen != 0 {
		net.close(srv.listen)
	}
}
@(test)
test_transactions_and_savepoints_mock :: proc(t: ^testing.T) {
	srv: TxMock_Server
	txmock_start(t, &srv, .Param_Echo)
	defer txmock_stop(&srv)
	conn: Conn
	if !txmock_connect(t, &srv, &conn) {
		return
	}
	defer { _ = close(&conn) }
	tx, berr := tx_begin(&conn, Tx_Options{
		isolation = .Serializable,
		read_only = true,
		deferrable = true,
	})
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, tx.active, true)
	_, again := tx_begin(&conn)
	testing.expect_value(t, again, Error.Tx_Already_Active)
	testing.expect_value(t, tx_savepoint(&tx, "sp\"1"), Error.None)
	testing.expect_value(t, tx_release(&tx, "sp\"1"), Error.None)
	testing.expect_value(t, tx_rollback_to(&tx, "sp\"1"), Error.None)
	testing.expect_value(t, tx_savepoint(&tx, "bad\x00"), Error.Null_Byte_In_SQL)
	testing.expect_value(t, tx_commit(&tx), Error.None)
	testing.expect_value(t, tx.active, false)
	testing.expect_value(t, tx_commit(&tx), Error.Tx_Not_Active)
	// with_transaction commits on success and rolls back on error.
	ok_ret := with_transaction(&conn, Tx_Options{}, t, proc(tx: ^Tx, ud: rawptr) -> Error {
		testing.expect_value((^testing.T)(ud), tx.active, true)
		return .None
	})
	testing.expect_value(t, ok_ret, Error.None)
	fail_ret := with_transaction(&conn, Tx_Options{}, t, proc(tx: ^Tx, ud: rawptr) -> Error {
		testing.expect_value((^testing.T)(ud), tx.active, true)
		return .Invalid_Argument
	})
	testing.expect_value(t, fail_ret, Error.Invalid_Argument)
	log := string(srv.sql_log[:srv.sql_log_len])
	testing.expect(t, strings.contains(log, "BEGIN ISOLATION LEVEL SERIALIZABLE READ ONLY DEFERRABLE"), "begin options")
	testing.expect(t, strings.contains(log, "SAVEPOINT \"sp\"\"1\""), "quoted savepoint")
	testing.expect(t, strings.contains(log, "RELEASE SAVEPOINT \"sp\"\"1\""), "release savepoint")
	testing.expect(t, strings.contains(log, "ROLLBACK TO SAVEPOINT \"sp\"\"1\""), "rollback to")
	testing.expect(t, strings.contains(log, "COMMIT"), "commit")
	testing.expect(t, strings.contains(log, "ROLLBACK"), "rollback")
}
User_Row :: struct {
	ID:     i64   `db:"id"`,
	Name:   string `db:"name"`,
	Score:  f64   `db:"score"`,
	Active: bool  `db:"active"`,
	Note:   Maybe(string) `db:"note"`,
	Data:   []u8  `db:"data"`,
}
@(private)
free_user_row :: proc(u: ^User_Row, allocator := context.allocator) {
	if len(u.Name) > 0 {
		delete(transmute([]u8)u.Name, allocator)
	}
	if len(u.Data) > 0 {
		delete(u.Data, allocator)
	}
	if note, ok := u.Note.?; ok && len(note) > 0 {
		delete(transmute([]u8)note, allocator)
	}
}
@(test)
test_params_and_struct_queries_mock :: proc(t: ^testing.T) {
	// Injection payload is bound as a parameter, never interpolated into SQL text.
	srv_p: TxMock_Server
	txmock_start(t, &srv_p, .Param_Echo)
	defer txmock_stop(&srv_p)
	conn_p: Conn
	if !txmock_connect(t, &srv_p, &conn_p) {
		return
	}
	defer { _ = close(&conn_p) }
	payload :: "'; DROP TABLE users; --"
	res, eerr := exec_params(&conn_p, "INSERT INTO users VALUES ($1)", Param(payload))
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, res.tag, "INSERT 0 1")
	testing.expect_value(t, res.rows_affected, i64(1))
	_, sel_err := exec_params(&conn_p, "SELECT $1", Param(payload))
	testing.expect_value(t, sel_err, Error.None)
	_, null_err := exec_params(&conn_p, "INSERT INTO t VALUES ($1)", Param(nil))
	testing.expect_value(t, null_err, Error.None)
	log_p := string(srv_p.sql_log[:srv_p.sql_log_len])
	testing.expect(t, strings.contains(log_p, "INSERT INTO users VALUES ($1)"), "sql text unchanged")
	testing.expect(t, !strings.contains(log_p, payload), "payload not in sql log")
	testing.expect(t, strings.contains(log_p, "SELECT $1"), "select placeholder text")
	testing.expect_value(t, string(srv_p.last_sql[:srv_p.last_sql_len]), "INSERT INTO t VALUES ($1)")
	// Struct collection with ownership, strict columns and row-count errors.
	srv: TxMock_Server
	txmock_start(t, &srv, .Struct_Rows)
	defer txmock_stop(&srv)
	conn: Conn
	if !txmock_connect(t, &srv, &conn) {
		return
	}
	defer { _ = close(&conn) }
	opts := Scan_Options{strict_columns = true, validate_utf8 = true}
	rows, qerr := query_all_struct(User_Row, &conn, "SELECT_STRUCT", nil, opts, context.allocator)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 2)
	if len(rows) == 2 {
		testing.expect_value(t, rows[0].ID, i64(42))
		testing.expect_value(t, rows[0].Name, "alice")
		testing.expect_value(t, rows[0].Score, f64(1.5))
		testing.expect_value(t, rows[0].Active, true)
		testing.expect(t, rows[0].Note == nil, "row0 null note")
		testing.expect_value(t, len(rows[0].Data), 2)
		testing.expect_value(t, rows[0].Data[1], u8(0xAD))
		testing.expect_value(t, rows[1].ID, i64(-7))
		testing.expect_value(t, rows[1].Name, "bob")
		testing.expect_value(t, rows[1].Score, f64(-2.25))
		testing.expect_value(t, rows[1].Active, false)
		note, has_note := rows[1].Note.?
		testing.expect(t, has_note && note == "hi", "row1 maybe note")
		testing.expect_value(t, rows[1].Data[2], u8(3))
		for &row in rows {
			free_user_row(&row, context.allocator)
		}
	}
	if raw_data(rows) != nil {
		delete(rows, context.allocator)
	}
	one, oerr := query_one_struct(User_Row, &conn, "ONE_STRUCT", nil, opts, context.allocator)
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, one.ID, i64(42))
	free_user_row(&one, context.allocator)
	_, nrows := query_one_struct(User_Row, &conn, "EMPTY_STRUCT", nil, opts, context.allocator)
	testing.expect_value(t, nrows, Error.No_Rows)
	_, mrows := query_one_struct(User_Row, &conn, "TWO_STRUCT", nil, opts, context.allocator)
	testing.expect_value(t, mrows, Error.Too_Many_Rows)
}
