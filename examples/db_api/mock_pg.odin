// In-process loopback PostgreSQL 18 wire mock server for zero-Docker testing.
package main

import "base:runtime"
import "core:net"
import "core:sync"
import "core:thread"
import postgres "onaz:db/postgres"

Mock_PG_Server :: struct {
	allocator:     runtime.Allocator,
	listen:        net.TCP_Socket,
	port:          int,
	worker:        ^thread.Thread,
	stop_flag:     int,
	store:         Mock_Store,
	cur_sql:       [512]u8,
	cur_sql_len:   int,
	cur_oids:      [8]u32,
	cur_oid_count: int,
	params:        [8]Mock_Param,
	param_count:   int,
}

@(private)
pg_w_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

@(private)
pg_w_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

@(private)
pg_w_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	pg_w_u32(b, u32(v))
}

@(private)
pg_w_cstr :: proc(b: ^[dynamic]u8, s: string) {
	append(b, ..transmute([]u8)s)
	append(b, 0)
}

@(private)
pg_begin :: proc(b: ^[dynamic]u8, t: u8) -> int {
	s := len(b^)
	append(b, t, 0, 0, 0, 0)
	return s
}

@(private)
pg_end :: proc(b: ^[dynamic]u8, s: int) {
	n := u32(len(b^) - s - 1)
	b^[s + 1] = u8(n >> 24)
	b^[s + 2] = u8(n >> 16)
	b^[s + 3] = u8(n >> 8)
	b^[s + 4] = u8(n)
}

@(private)
pg_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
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
pg_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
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
pg_get_u32_be :: proc(src: []u8, off: int) -> u32 {
	return u32(src[off]) << 24 | u32(src[off + 1]) << 16 | u32(src[off + 2]) << 8 | u32(src[off + 3])
}

@(private)
pg_get_i32_be :: proc(src: []u8, off: int) -> i32 {
	return i32(pg_get_u32_be(src, off))
}

@(private)
pg_cstr_at :: proc(buf: []u8, pos: ^int) -> (string, bool) {
	start := pos^
	for i in start ..< len(buf) {
		if buf[i] == 0 {
			pos^ = i + 1
			return string(buf[start:i]), true
		}
	}
	return "", false
}

@(private)
pg_send_err :: proc(client: net.TCP_Socket, msg: string, a: runtime.Allocator) -> bool {
	buf := make([dynamic]u8, 0, 128, a)
	defer delete(buf)
	s := pg_begin(&buf, 'E')
	append(&buf, 'S')
	pg_w_cstr(&buf, "ERROR")
	append(&buf, 'C')
	pg_w_cstr(&buf, "23505")
	append(&buf, 'M')
	pg_w_cstr(&buf, msg)
	append(&buf, 0)
	pg_end(&buf, s)
	return pg_send_all(client, buf[:])
}

@(private)
pg_send_row_desc :: proc(client: net.TCP_Socket, a: runtime.Allocator) -> bool {
	Col_Def :: struct {
		name: string,
		oid:  u32,
		sz:   i16,
	}
	cols := [4]Col_Def{
		{"id", postgres.OID_INT8, 8},
		{"name", postgres.OID_TEXT, -1},
		{"value", postgres.OID_INT8, 8},
		{"note", postgres.OID_TEXT, -1},
	}
	buf := make([dynamic]u8, 0, 160, a)
	defer delete(buf)
	s := pg_begin(&buf, 'T')
	pg_w_u16(&buf, u16(len(cols)))
	for c in cols {
		pg_w_cstr(&buf, c.name)
		pg_w_u32(&buf, 0)
		pg_w_u16(&buf, 0)
		pg_w_u32(&buf, c.oid)
		pg_w_u16(&buf, u16(c.sz))
		pg_w_i32(&buf, -1)
		pg_w_u16(&buf, 1)
	}
	pg_end(&buf, s)
	return pg_send_all(client, buf[:])
}

@(private)
pg_send_data_row :: proc(client: net.TCP_Socket, row: ^Mock_Row, a: runtime.Allocator) -> bool {
	buf := make([dynamic]u8, 0, 160, a)
	defer delete(buf)
	s := pg_begin(&buf, 'D')
	pg_w_u16(&buf, 4)
	id_bits := u64(row.id)
	pg_w_i32(&buf, 8)
	for k in 0 ..< 8 {
		append(&buf, u8(id_bits >> uint(56 - k * 8)))
	}
	pg_w_i32(&buf, i32(row.name_len))
	append(&buf, ..row.name[:row.name_len])
	val_bits := u64(row.value)
	pg_w_i32(&buf, 8)
	for k in 0 ..< 8 {
		append(&buf, u8(val_bits >> uint(56 - k * 8)))
	}
	if row.has_note {
		pg_w_i32(&buf, i32(row.note_len))
		append(&buf, ..row.note[:row.note_len])
	} else {
		pg_w_i32(&buf, -1)
	}
	pg_end(&buf, s)
	return pg_send_all(client, buf[:])
}

@(private)
pg_send_cmd_complete :: proc(client: net.TCP_Socket, tag: string, a: runtime.Allocator) -> bool {
	buf := make([dynamic]u8, 0, 64, a)
	defer delete(buf)
	s := pg_begin(&buf, 'C')
	pg_w_cstr(&buf, tag)
	pg_end(&buf, s)
	return pg_send_all(client, buf[:])
}

@(private)
pg_handle_parse :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := pg_cstr_at(body, &pos)
	sql, ok2 := pg_cstr_at(body, &pos)
	if !ok1 || !ok2 || pos + 2 > len(body) {
		return false
	}
	n := min(len(sql), len(st.cur_sql))
	copy(st.cur_sql[:n], transmute([]u8)sql[:n])
	st.cur_sql_len = n
	np := int(u16(body[pos]) << 8 | u16(body[pos + 1]))
	pos += 2
	st.cur_oid_count = min(np, len(st.cur_oids))
	for i in 0 ..< np {
		if pos + 4 > len(body) {
			return false
		}
		if i < len(st.cur_oids) {
			st.cur_oids[i] = pg_get_u32_be(body, pos)
		}
		pos += 4
	}
	ok: [5]u8 = {'1', 0, 0, 0, 4}
	return pg_send_all(client, ok[:])
}

@(private)
pg_decode_param :: proc(oid: u32, data: []u8) -> Mock_Param {
	p: Mock_Param
	switch oid {
	case postgres.OID_INT2, postgres.OID_INT4, postgres.OID_INT8:
		p.kind = .Int
		if len(data) == 8 {
			p.i = i64(u64(pg_get_u32_be(data, 0)) << 32 | u64(pg_get_u32_be(data, 4)))
		} else if len(data) == 4 {
			p.i = i64(pg_get_i32_be(data, 0))
		}
	case:
		p.kind = .Text
		p.len = min(len(data), len(p.buf))
		copy(p.buf[:p.len], data[:p.len])
	}
	return p
}

@(private)
pg_handle_bind :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, body: []u8) -> bool {
	pos := 0
	_, ok1 := pg_cstr_at(body, &pos)
	_, ok2 := pg_cstr_at(body, &pos)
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
		vlen := pg_get_i32_be(body, pos)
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
		oid := st.cur_oids[i] if i < st.cur_oid_count else u32(0)
		if i < len(st.params) {
			st.params[i] = pg_decode_param(oid, body[pos:pos + int(vlen)])
		}
		pos += int(vlen)
	}
	ok: [5]u8 = {'2', 0, 0, 0, 4}
	return pg_send_all(client, ok[:])
}

@(private)
pg_handle_exec :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, sql: string, params: []Mock_Param) -> bool {
	a := st.allocator
	reply := mock_store_exec(&st.store, sql, params, a)
	defer mock_reply_destroy(&reply)
	if reply.is_err {
		return pg_send_err(client, reply.err_msg, a)
	}
	if reply.is_rows {
		if !pg_send_row_desc(client, a) {
			return false
		}
		for i in 0 ..< len(reply.rows) {
			if !pg_send_data_row(client, &reply.rows[i], a) {
				return false
			}
		}
		return pg_send_cmd_complete(client, "SELECT", a)
	}
	return pg_send_cmd_complete(client, reply.tag, a)
}

@(private)
pg_dispatch :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket, mtype: u8, body: []u8) -> (done: bool) {
	a := st.allocator
	switch mtype {
	case 'X':
		return true
	case 'Q':
		sql := string(body[:len(body) - 1]) if len(body) > 0 && body[len(body) - 1] == 0 else string(body)
		if !pg_handle_exec(st, client, sql, nil) {
			return true
		}
		ready := [6]u8{'Z', 0, 0, 0, 5, 'T' if st.store.txn_active else 'I'}
		return !pg_send_all(client, ready[:])
	case 'P':
		return !pg_handle_parse(st, client, body)
	case 'B':
		return !pg_handle_bind(st, client, body)
	case 'D':
		if len(body) > 0 && body[0] == 'S' {
			pdesc: [7]u8 = {'t', 0, 0, 0, 6, 0, 0}
			return !pg_send_all(client, pdesc[:])
		}
		sql := string(st.cur_sql[:st.cur_sql_len])
		if mock_starts_ci(strings_trim_space_pg(sql), "SELECT") {
			return !pg_send_row_desc(client, a)
		}
		nodata: [5]u8 = {'n', 0, 0, 0, 4}
		return !pg_send_all(client, nodata[:])
	case 'E':
		sql := string(st.cur_sql[:st.cur_sql_len])
		return !pg_handle_exec(st, client, sql, st.params[:st.param_count])
	case 'C':
		ok: [5]u8 = {'3', 0, 0, 0, 4}
		return !pg_send_all(client, ok[:])
	case 'S':
		ready := [6]u8{'Z', 0, 0, 0, 5, 'T' if st.store.txn_active else 'I'}
		return !pg_send_all(client, ready[:])
	}
	return true
}

@(private)
strings_trim_space_pg :: proc(s: string) -> string {
	i := 0
	for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n') {
		i += 1
	}
	return s[i:]
}

@(private)
pg_serve_client :: proc(st: ^Mock_PG_Server, client: net.TCP_Socket) {
	defer net.close(client)
	hdr: [4]u8
	if !pg_recv_exact(client, hdr[:]) {
		return
	}
	slen := pg_get_u32_be(hdr[:], 0)
	if slen < 8 || slen > 8192 {
		return
	}
	sbody: [8192]u8
	if !pg_recv_exact(client, sbody[:int(slen) - 4]) {
		return
	}
	startup := make([dynamic]u8, 0, 128, st.allocator)
	defer delete(startup)
	s0 := pg_begin(&startup, 'R')
	pg_w_i32(&startup, 0)
	pg_end(&startup, s0)
	s1 := pg_begin(&startup, 'S')
	pg_w_cstr(&startup, "server_version")
	pg_w_cstr(&startup, "18.0")
	pg_end(&startup, s1)
	s2 := pg_begin(&startup, 'Z')
	append(&startup, 'I')
	pg_end(&startup, s2)
	if !pg_send_all(client, startup[:]) {
		return
	}
	body: [8192]u8
	for {
		one: [1]u8
		if !pg_recv_exact(client, one[:]) || !pg_recv_exact(client, hdr[:]) {
			return
		}
		mlen := pg_get_u32_be(hdr[:], 0)
		if mlen < 4 || int(mlen) - 4 > len(body) {
			return
		}
		n := int(mlen) - 4
		if n > 0 && !pg_recv_exact(client, body[:n]) {
			return
		}
		if pg_dispatch(st, client, one[0], body[:n]) {
			return
		}
	}
}

@(private)
pg_worker :: proc(data: rawptr) {
	st := (^Mock_PG_Server)(data)
	for sync.atomic_load(&st.stop_flag) == 0 {
		client, _, aerr := net.accept_tcp(st.listen)
		if aerr != nil {
			return
		}
		if sync.atomic_load(&st.stop_flag) != 0 {
			net.close(client)
			return
		}
		pg_serve_client(st, client)
	}
}

mock_pg_start :: proc(srv: ^Mock_PG_Server, allocator := context.allocator) -> bool {
	srv^ = {}
	srv.allocator = allocator
	mock_store_init(&srv.store, allocator)
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	if lerr != nil {
		mock_store_destroy(&srv.store)
		return false
	}
	ep, eperr := net.bound_endpoint(listen)
	if eperr != nil {
		net.close(listen)
		mock_store_destroy(&srv.store)
		return false
	}
	srv.listen = listen
	srv.port = ep.port
	srv.worker = thread.create_and_start_with_data(rawptr(srv), pg_worker)
	return srv.worker != nil
}

mock_pg_stop :: proc(srv: ^Mock_PG_Server) {
	if srv == nil {
		return
	}
	sync.atomic_store(&srv.stop_flag, 1)
	if srv.port > 0 {
		if wake, werr := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Loopback, port = srv.port}); werr == nil {
			net.close(wake)
		}
	}
	if srv.listen != 0 {
		net.close(srv.listen)
		srv.listen = 0
	}
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
		srv.worker = nil
	}
	mock_store_destroy(&srv.store)
}
