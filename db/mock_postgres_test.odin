// In-process loopback PostgreSQL 18 mock server for cross-driver db tests.
package db

import "core:net"
import "core:testing"
import "core:thread"
import postgres "onaz:db/postgres"

Mock_PG_Server :: struct {
	listen:        net.TCP_Socket,
	port:          int,
	worker:        ^thread.Thread,
	err:           string,
	store:         Mock_Store,
	last_sql:      [512]u8,
	last_sql_len:  int,
	sql_log:       [4096]u8,
	sql_log_len:   int,
	cur_sql:       [512]u8,
	cur_sql_len:   int,
	cur_oids:      [16]u32,
	cur_oid_count: int,
	params:        [16]Mock_Param,
	param_count:   int,
}

@(private)
pgm_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

@(private)
pgm_i16 :: proc(b: ^[dynamic]u8, v: i16) {
	pgm_u16(b, u16(v))
}

@(private)
pgm_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

@(private)
pgm_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	pgm_u32(b, u32(v))
}

@(private)
pgm_bytes :: proc(b: ^[dynamic]u8, data: []u8) {
	append(b, ..data)
}

@(private)
pgm_cstr :: proc(b: ^[dynamic]u8, s: string) {
	append(b, ..transmute([]u8)s)
	append(b, 0)
}

@(private)
pgm_begin :: proc(b: ^[dynamic]u8, mtype: u8) -> int {
	start := len(b^)
	append(b, mtype, 0, 0, 0, 0)
	return start
}

@(private)
pgm_end :: proc(b: ^[dynamic]u8, start: int) {
	n := u32(len(b^) - start - 1)
	b^[start + 1] = u8(n >> 24)
	b^[start + 2] = u8(n >> 16)
	b^[start + 3] = u8(n >> 8)
	b^[start + 4] = u8(n)
}

@(private)
pgm_auth_ok :: proc(b: ^[dynamic]u8) {
	s := pgm_begin(b, 'R')
	pgm_i32(b, 0)
	pgm_end(b, s)
}

@(private)
pgm_param :: proc(b: ^[dynamic]u8, name, value: string) {
	s := pgm_begin(b, 'S')
	pgm_cstr(b, name)
	pgm_cstr(b, value)
	pgm_end(b, s)
}

@(private)
pgm_key :: proc(b: ^[dynamic]u8, pid: u32, key: []u8) {
	s := pgm_begin(b, 'K')
	pgm_u32(b, pid)
	pgm_bytes(b, key)
	pgm_end(b, s)
}

@(private)
pgm_ready :: proc(b: ^[dynamic]u8, status: u8) {
	s := pgm_begin(b, 'Z')
	append(b, status)
	pgm_end(b, s)
}

@(private)
pgm_send_ready :: proc(client: net.TCP_Socket, status: u8) -> bool {
	msg: [6]u8 = {'Z', 0, 0, 0, 5, status}
	return pgm_send_all(client, msg[:])
}

@(private)
pgm_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
	got := 0
	for got < len(buf) {
		n, e := net.recv_tcp(sock, buf[got:])
		if e != nil || n <= 0 {
			return false
		}
		got += n
	}
	return true
}

@(private)
pgm_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, e := net.send_tcp(sock, data[sent:])
		if e != nil || n <= 0 {
			return false
		}
		sent += n
	}
	return true
}

@(private)
pgm_get_u32_be :: proc(data: []u8, pos: int) -> u32 {
	return u32(data[pos]) << 24 | u32(data[pos + 1]) << 16 |
		u32(data[pos + 2]) << 8 | u32(data[pos + 3])
}

@(private)
pgm_get_i32_be :: proc(data: []u8, pos: int) -> i32 {
	return i32(pgm_get_u32_be(data, pos))
}

@(private)
pgm_get_u64_be :: proc(data: []u8, pos: int) -> u64 {
	hi := u64(pgm_get_u32_be(data, pos))
	lo := u64(pgm_get_u32_be(data, pos + 4))
	return hi << 32 | lo
}

@(private)
pgm_cstr_at :: proc(data: []u8, pos: ^int) -> (string, bool) {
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
pgm_log_sql :: proc(st: ^Mock_PG_Server, sql: string) {
	n := min(len(sql), len(st.last_sql))
	copy(st.last_sql[:n], transmute([]u8)sql[:n])
	st.last_sql_len = n
	pos := st.sql_log_len
	if pos < len(st.sql_log) {
		cn := min(len(sql), len(st.sql_log) - pos - 1)
		if cn > 0 {
			copy(st.sql_log[pos:pos + cn], transmute([]u8)sql[:cn])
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
pgm_store_sql :: proc(st: ^Mock_PG_Server, sql: string) {
	n := min(len(sql), len(st.cur_sql))
	copy(st.cur_sql[:n], transmute([]u8)sql[:n])
	st.cur_sql_len = n
}

@(private)
pgm_handle_parse :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := pgm_cstr_at(body, &pos)
	sql, ok2 := pgm_cstr_at(body, &pos)
	if !ok1 || !ok2 || pos + 2 > len(body) {
		return false
	}
	pgm_store_sql(st, sql)
	pgm_log_sql(st, sql)
	np := int(u16(body[pos]) << 8 | u16(body[pos + 1]))
	pos += 2
	st.cur_oid_count = min(np, len(st.cur_oids))
	for i in 0 ..< st.cur_oid_count {
		if pos + 4 > len(body) {
			return false
		}
		st.cur_oids[i] = pgm_get_u32_be(body, pos)
		pos += 4
	}
	ok: [5]u8 = {'1', 0, 0, 0, 4}
	return pgm_send_all(client, ok[:])
}

@(private)
pgm_decode_param :: proc(oid: u32, data: []u8) -> Mock_Param {
	p: Mock_Param
	switch oid {
	case postgres.OID_BOOL:
		p.kind = .Bool
		p.b = len(data) > 0 && data[0] != 0
	case postgres.OID_INT2:
		p.kind = .Int
		if len(data) >= 2 {
			p.i = i64(i16(u16(data[0]) << 8 | u16(data[1])))
		}
	case postgres.OID_INT4:
		p.kind = .Int
		if len(data) >= 4 {
			p.i = i64(pgm_get_i32_be(data, 0))
		}
	case postgres.OID_INT8:
		p.kind = .Int
		if len(data) >= 8 {
			p.i = i64(pgm_get_u64_be(data, 0))
		}
	case postgres.OID_FLOAT4:
		p.kind = .Float
		if len(data) >= 4 {
			p.f = f64(transmute(f32)pgm_get_u32_be(data, 0))
		}
	case postgres.OID_FLOAT8:
		p.kind = .Float
		if len(data) >= 8 {
			p.f = transmute(f64)pgm_get_u64_be(data, 0)
		}
	case postgres.OID_TEXT, postgres.OID_VARCHAR, postgres.OID_BPCHAR, postgres.OID_NAME, postgres.OID_UNKNOWN:
		p.kind = .Text
		p.len = min(len(data), len(p.buf))
		copy(p.buf[:p.len], data[:p.len])
	case postgres.OID_BYTEA:
		p.kind = .Blob
		p.len = min(len(data), len(p.buf))
		copy(p.buf[:p.len], data[:p.len])
	case:
		p.kind = .Text
		p.len = min(len(data), len(p.buf))
		copy(p.buf[:p.len], data[:p.len])
	}
	return p
}

@(private)
pgm_handle_bind :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := pgm_cstr_at(body, &pos)
	_, ok2 := pgm_cstr_at(body, &pos)
	if !ok1 || !ok2 || pos + 2 > len(body) {
		return false
	}
	nfmt := int(u16(body[pos]) << 8 | u16(body[pos + 1]))
	pos += 2 + nfmt * 2
	if pos + 2 > len(body) {
		return false
	}
	np := int(u16(body[pos]) << 8 | u16(body[pos + 1]))
	pos += 2
	st.param_count = min(np, len(st.params))
	for i in 0 ..< np {
		if pos + 4 > len(body) {
			return false
		}
		vlen := pgm_get_i32_be(body, pos)
		pos += 4
		if vlen == -1 {
			if i < len(st.params) {
				st.params[i] = Mock_Param{kind = .Null}
			}
			continue
		}
		if vlen < 0 || pos + int(vlen) > len(body) {
			return false
		}
		oid := u32(0)
		if i < st.cur_oid_count {
			oid = st.cur_oids[i]
		}
		if i < len(st.params) {
			st.params[i] = pgm_decode_param(oid, body[pos:pos + int(vlen)])
		}
		pos += int(vlen)
	}
	ok: [5]u8 = {'2', 0, 0, 0, 4}
	return pgm_send_all(client, ok[:])
}

@(private)
pgm_col_type :: proc(kind: Mock_Param_Kind) -> (u32, i16) {
	switch kind {
	case .Int: return postgres.OID_INT8, 8
	case .Float: return postgres.OID_FLOAT8, 8
	case .Bool: return postgres.OID_BOOL, 1
	case .Text: return postgres.OID_TEXT, -1
	case .Blob: return postgres.OID_BYTEA, -1
	case .Null: return postgres.OID_TEXT, -1
	}
	return postgres.OID_TEXT, -1
}

@(private)
pgm_send_row_desc :: proc(client: net.TCP_Socket, cols: []Mock_Col) -> bool {
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	s := pgm_begin(&script, 'T')
	pgm_i16(&script, i16(len(cols)))
	for col in cols {
		pgm_cstr(&script, col.name)
		pgm_u32(&script, 0)
		pgm_i16(&script, 0)
		oid, size := pgm_col_type(col.kind)
		pgm_u32(&script, oid)
		pgm_i16(&script, size)
		pgm_i32(&script, -1)
		pgm_i16(&script, 1)
	}
	pgm_end(&script, s)
	return pgm_send_all(client, script[:])
}

@(private)
pgm_send_data_row :: proc(client: net.TCP_Socket, row: ^Mock_Row) -> bool {
	script := make([dynamic]u8, 0, 128)
	defer delete(script)
	s := pgm_begin(&script, 'D')
	pgm_i16(&script, i16(row.count))
	for i in 0 ..< row.count {
		cell := row.cells[i]
		if cell.kind == .Null {
			pgm_i32(&script, -1)
			continue
		}
		buf: [256]u8
		n := 0
		switch cell.kind {
		case .Int:
			bits := u64(cell.i)
			for k in 0 ..< 8 {
				buf[k] = u8(bits >> uint(56 - k * 8))
			}
			n = 8
		case .Float:
			bits := transmute(u64)cell.f
			for k in 0 ..< 8 {
				buf[k] = u8(bits >> uint(56 - k * 8))
			}
			n = 8
		case .Bool:
			buf[0] = 1 if cell.b else 0
			n = 1
		case .Text, .Blob:
			n = min(cell.len, len(buf))
			copy(buf[:n], cell.buf[:n])
		case .Null:
		}
		pgm_i32(&script, i32(n))
		pgm_bytes(&script, buf[:n])
	}
	pgm_end(&script, s)
	return pgm_send_all(client, script[:])
}

@(private)
pgm_send_cmd_complete :: proc(client: net.TCP_Socket, tag: string) -> bool {
	script := make([dynamic]u8, 0, 64)
	defer delete(script)
	s := pgm_begin(&script, 'C')
	pgm_cstr(&script, tag)
	pgm_end(&script, s)
	return pgm_send_all(client, script[:])
}

@(private)
pgm_handle_describe :: proc(
	st: ^Mock_PG_Server,
	client: net.TCP_Socket,
	body: []u8,
) -> bool {
	if len(body) < 2 {
		return false
	}
	pos := 1
	_, ok := pgm_cstr_at(body, &pos)
	if !ok {
		return false
	}
	sql := string(st.cur_sql[:st.cur_sql_len])
	if !_mock_starts_ci(_mock_trim(sql), "SELECT") {
		nd: [5]u8 = {'n', 0, 0, 0, 4}
		return pgm_send_all(client, nd[:])
	}
	reply := mock_store_run(&st.store, sql, st.params[:st.param_count])
	defer mock_reply_destroy(&reply)
	if !reply.is_rows {
		nd: [5]u8 = {'n', 0, 0, 0, 4}
		return pgm_send_all(client, nd[:])
	}
	return pgm_send_row_desc(client, reply.cols[:reply.col_count])
}

@(private)
pgm_handle_execute :: proc(
	st: ^Mock_PG_Server,
	client: net.TCP_Socket,
	body: []u8,
) -> bool {
	pos := 0
	_, ok := pgm_cstr_at(body, &pos)
	if !ok || pos + 4 > len(body) {
		return false
	}
	sql := string(st.cur_sql[:st.cur_sql_len])
	reply := mock_store_run(&st.store, sql, st.params[:st.param_count])
	defer mock_reply_destroy(&reply)
	if reply.is_rows {
		for i in 0 ..< len(reply.rows) {
			if !pgm_send_data_row(client, &reply.rows[i]) {
				return false
			}
		}
		buf: [32]u8
		tag := strings_concat_select(buf[:], len(reply.rows))
		return pgm_send_cmd_complete(client, tag)
	}
	return pgm_send_cmd_complete(client, reply.tag)
}

@(private)
strings_concat_select :: proc(buf: []u8, count: int) -> string {
	prefix := "SELECT "
	copy(buf[:len(prefix)], transmute([]u8)prefix)
	pos := len(prefix)
	digits: [20]u8
	n := 0
	v := count
	if v == 0 {
		digits[0] = '0'
		n = 1
	}
	for v > 0 {
		digits[n] = u8('0' + v % 10)
		n += 1
		v /= 10
	}
	for i := n - 1; i >= 0; i -= 1 {
		buf[pos] = digits[i]
		pos += 1
	}
	return string(buf[:pos])
}

@(private)
pgm_dispatch :: proc(
	st: ^Mock_PG_Server,
	client: net.TCP_Socket,
	mtype: u8,
	body: []u8,
) -> bool {
	switch mtype {
	case 'X':
		return true
	case 'Q':
		pos := 0
		sql, ok := pgm_cstr_at(body, &pos)
		if !ok {
			st.err = "query parse"
			return true
		}
		pgm_log_sql(st, sql)
		reply := mock_store_run(&st.store, sql, nil)
		tag := reply.tag
		mock_reply_destroy(&reply)
		if !pgm_send_cmd_complete(client, tag) {
			st.err = "query send"
			return true
		}
		status: u8 = 'T' if st.store.txn_active else 'I'
		if !pgm_send_ready(client, status) {
			st.err = "query ready"
			return true
		}
	case 'P':
		if !pgm_handle_parse(st, client, body) {
			st.err = "parse"
			return true
		}
	case 'B':
		if !pgm_handle_bind(st, client, body) {
			st.err = "bind"
			return true
		}
	case 'D':
		if !pgm_handle_describe(st, client, body) {
			st.err = "describe"
			return true
		}
	case 'E':
		if !pgm_handle_execute(st, client, body) {
			st.err = "execute"
			return true
		}
	case 'S':
		status: u8 = 'T' if st.store.txn_active else 'I'
		if !pgm_send_ready(client, status) {
			st.err = "sync ready"
			return true
		}
	case 'H':
	case 'C':
		ok: [5]u8 = {'3', 0, 0, 0, 4}
		if !pgm_send_all(client, ok[:]) {
			st.err = "close"
			return true
		}
	case:
		st.err = "unknown message"
		return true
	}
	return false
}

@(private)
pgm_worker :: proc(raw_data: rawptr) {
	st := (^Mock_PG_Server)(raw_data)
	client, _, aerr := net.accept_tcp(st.listen)
	if aerr != nil {
		st.err = "accept"
		return
	}
	defer net.close(client)
	hdr: [4]u8
	if !pgm_recv_exact(client, hdr[:]) {
		st.err = "startup header"
		return
	}
	slen := pgm_get_u32_be(hdr[:], 0)
	if slen < 8 || slen > 8192 {
		st.err = "startup length"
		return
	}
	startup_body: [8192]u8
	if !pgm_recv_exact(client, startup_body[:int(slen) - 4]) {
		st.err = "startup body"
		return
	}
	startup := make([dynamic]u8, 0, 128)
	defer delete(startup)
	pgm_auth_ok(&startup)
	pgm_param(&startup, "server_version", "18.0")
	pgm_param(&startup, "server_version_num", "180000")
	pgm_key(&startup, 1, []u8{1, 2, 3, 4})
	pgm_ready(&startup, 'I')
	if !pgm_send_all(client, startup[:]) {
		st.err = "startup send"
		return
	}
	body: [8192]u8
	for {
		one: [1]u8
		if !pgm_recv_exact(client, one[:]) {
			return
		}
		if !pgm_recv_exact(client, hdr[:]) {
			return
		}
		mlen := pgm_get_u32_be(hdr[:], 0)
		if mlen < 4 || mlen > len(body) {
			st.err = "message length"
			return
		}
		n := int(mlen) - 4
		if n > 0 && !pgm_recv_exact(client, body[:n]) {
			return
		}
		if pgm_dispatch(st, client, one[0], body[:n]) {
			return
		}
	}
}

mock_pg_start :: proc(t: ^testing.T, srv: ^Mock_PG_Server) {
	srv^ = {}
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "mock pg listen")
	if lerr != nil {
		return
	}
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "mock pg endpoint")
	if eperr != nil {
		net.close(listen)
		return
	}
	srv.listen = listen
	srv.port = ep.port
	srv.worker = thread.create_and_start_with_data(rawptr(srv), pgm_worker)
	testing.expect(t, srv.worker != nil, "mock pg worker")
}

mock_pg_connect :: proc(t: ^testing.T, srv: ^Mock_PG_Server, conn: ^postgres.Conn) -> bool {
	cfg := postgres.Conn_Config{
		host = "127.0.0.1",
		port = srv.port,
		user = "u",
		ssl_mode = .Disable,
	}
	err := postgres.connect(conn, cfg, context.allocator)
	testing.expect_value(t, err, postgres.Error.None)
	return err == .None
}

mock_pg_stop :: proc(srv: ^Mock_PG_Server) {
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
	}
	if srv.listen != 0 {
		net.close(srv.listen)
	}
	mock_store_destroy(&srv.store)
}
