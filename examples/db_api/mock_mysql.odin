// In-process loopback MySQL 8 wire mock server for zero-Docker testing.
package main

import "base:runtime"
import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"

MY_CAPS :: u32(0x00000001 | 0x00000004 | 0x00000008 | 0x00000200 | 0x00002000 | 0x00008000 | 0x00080000)
MY_T_LONGLONG :: u8(0x08)
MY_T_VARCHAR :: u8(0x0f)
MY_AUTOCOMMIT :: u16(0x0002)

Mock_MySQL_Server :: struct {
	allocator:    runtime.Allocator,
	listen:       net.TCP_Socket,
	port:         int,
	worker:       ^thread.Thread,
	stop_flag:    int,
	store:        Mock_Store,
	prep_sql:     [512]u8,
	prep_sql_len: int,
	prep_nparams: int,
	prep_is_rows: bool,
	prep_types:   [8]u8,
}

@(private)
my_u16_le :: proc(d: []u8, v: u16) {
	d[0] = u8(v)
	d[1] = u8(v >> 8)
}

@(private)
my_u24_le :: proc(d: []u8, v: int) {
	d[0] = u8(v)
	d[1] = u8(v >> 8)
	d[2] = u8(v >> 16)
}

@(private)
my_u32_le :: proc(d: []u8, v: u32) {
	d[0] = u8(v)
	d[1] = u8(v >> 8)
	d[2] = u8(v >> 16)
	d[3] = u8(v >> 24)
}

@(private)
my_u64_le :: proc(d: []u8, v: u64) {
	for i in 0 ..< 8 {
		d[i] = u8(v >> uint(i * 8))
	}
}

@(private)
my_get_u32_le :: proc(s: []u8) -> u32 {
	return u32(s[0]) | u32(s[1]) << 8 | u32(s[2]) << 16 | u32(s[3]) << 24
}

@(private)
my_get_u64_le :: proc(s: []u8) -> u64 {
	v: u64 = 0
	for i in 0 ..< 8 {
		v |= u64(s[i]) << uint(i * 8)
	}
	return v
}

@(private)
my_lenenc_int :: proc(d: []u8, v: u64) -> int {
	if v < 251 {
		d[0] = u8(v)
		return 1
	}
	if v < 65536 {
		d[0] = 0xfc
		my_u16_le(d[1:3], u16(v))
		return 3
	}
	d[0] = 0xfd
	my_u24_le(d[1:4], int(v))
	return 4
}

@(private)
my_lenenc_str :: proc(d: []u8, s: []u8) -> int {
	n := my_lenenc_int(d, u64(len(s)))
	copy(d[n:], s)
	return n + len(s)
}

@(private)
my_read_lenenc :: proc(s: []u8, pos: ^int) -> (u64, bool) {
	if pos^ >= len(s) {
		return 0, false
	}
	b := s[pos^]
	pos^ += 1
	if b < 251 {
		return u64(b), true
	}
	if b == 0xfc && pos^ + 2 <= len(s) {
		v := u64(s[pos^]) | u64(s[pos^ + 1]) << 8
		pos^ += 2
		return v, true
	}
	return 0, false
}

@(private)
my_send_pkt :: proc(sock: net.TCP_Socket, payload: []u8, seq: u8) -> bool {
	hdr: [4]u8
	my_u24_le(hdr[:3], len(payload))
	hdr[3] = seq
	if !pg_send_all(sock, hdr[:]) {
		return false
	}
	return len(payload) == 0 || pg_send_all(sock, payload)
}

@(private)
my_read_pkt :: proc(sock: net.TCP_Socket, buf: []u8) -> (int, u8, bool) {
	hdr: [4]u8
	if !pg_recv_exact(sock, hdr[:]) {
		return 0, 0, false
	}
	n := int(u32(hdr[0]) | u32(hdr[1]) << 8 | u32(hdr[2]) << 16)
	if n > len(buf) {
		return 0, 0, false
	}
	if n > 0 && !pg_recv_exact(sock, buf[:n]) {
		return 0, 0, false
	}
	return n, hdr[3], true
}

@(private)
my_ok_pkt :: proc(d: []u8, affected: u64) -> []u8 {
	p := 0
	d[p] = 0x00
	p += 1
	p += my_lenenc_int(d[p:], affected)
	p += my_lenenc_int(d[p:], 0)
	my_u16_le(d[p:p + 2], MY_AUTOCOMMIT)
	p += 4
	return d[:p]
}

@(private)
my_err_pkt :: proc(d: []u8, msg: string) -> []u8 {
	d[0] = 0xff
	my_u16_le(d[1:3], 1062)
	d[3] = '#'
	copy(d[4:9], transmute([]u8)string("23000"))
	n := min(len(msg), len(d) - 9)
	copy(d[9:9 + n], transmute([]u8)msg[:n])
	return d[:9 + n]
}

@(private)
my_col_def :: proc(d: []u8, name: string, typ: u8) -> []u8 {
	p := 0
	fields := [6]string{"def", "", "t", "t", name, name}
	for f in fields {
		p += my_lenenc_str(d[p:], transmute([]u8)f)
	}
	d[p] = 0x0c
	p += 1
	my_u16_le(d[p:p + 2], 45)
	p += 2
	my_u32_le(d[p:p + 4], 1024)
	p += 4
	d[p] = typ
	p += 1
	my_u16_le(d[p:p + 2], 0)
	p += 2
	d[p] = 0
	p += 1
	d[p] = 0
	d[p + 1] = 0
	p += 2
	return d[:p]
}

@(private)
my_eof_pkt :: proc(d: []u8) -> []u8 {
	d[0] = 0xfe
	my_u16_le(d[1:3], 0)
	my_u16_le(d[3:5], MY_AUTOCOMMIT)
	return d[:5]
}

@(private)
my_count_qmarks :: proc(sql: string) -> int {
	n := 0
	for i := 0; i < len(sql); i += 1 {
		if sql[i] == '?' {
			n += 1
		}
	}
	return n
}

@(private)
my_send_text_rows :: proc(client: net.TCP_Socket, rows: []Mock_Row) -> bool {
	buf: [512]u8
	cnt := my_lenenc_int(buf[:], 4)
	if !my_send_pkt(client, buf[:cnt], 1) {
		return false
	}
	seq := u8(2)
	cols := [4]struct{n: string, t: u8}{
		{"id", MY_T_LONGLONG}, {"name", MY_T_VARCHAR}, {"value", MY_T_LONGLONG}, {"note", MY_T_VARCHAR},
	}
	for c in cols {
		if !my_send_pkt(client, my_col_def(buf[:], c.n, c.t), seq) {
			return false
		}
		seq += 1
	}
	if !my_send_pkt(client, my_eof_pkt(buf[:]), seq) {
		return false
	}
	seq += 1
	nbuf: [32]u8
	for &r in rows {
		p := 0
		id_s := fmt.bprintf(nbuf[:], "%d", r.id)
		p += my_lenenc_str(buf[p:], transmute([]u8)id_s)
		p += my_lenenc_str(buf[p:], r.name[:r.name_len])
		val_s := fmt.bprintf(nbuf[:], "%d", r.value)
		p += my_lenenc_str(buf[p:], transmute([]u8)val_s)
		if r.has_note {
			p += my_lenenc_str(buf[p:], r.note[:r.note_len])
		} else {
			buf[p] = 0xfb
			p += 1
		}
		if !my_send_pkt(client, buf[:p], seq) {
			return false
		}
		seq += 1
	}
	return my_send_pkt(client, my_eof_pkt(buf[:]), seq)
}

@(private)
my_send_binary_rows :: proc(client: net.TCP_Socket, rows: []Mock_Row) -> bool {
	buf: [512]u8
	cnt := my_lenenc_int(buf[:], 4)
	if !my_send_pkt(client, buf[:cnt], 1) {
		return false
	}
	seq := u8(2)
	cols := [4]struct{n: string, t: u8}{
		{"id", MY_T_LONGLONG}, {"name", MY_T_VARCHAR}, {"value", MY_T_LONGLONG}, {"note", MY_T_VARCHAR},
	}
	for c in cols {
		if !my_send_pkt(client, my_col_def(buf[:], c.n, c.t), seq) {
			return false
		}
		seq += 1
	}
	if !my_send_pkt(client, my_eof_pkt(buf[:]), seq) {
		return false
	}
	seq += 1
	for &r in rows {
		p := 0
		buf[p] = 0x00
		p += 1
		buf[p] = 0 if r.has_note else (1 << ((3 + 2) % 8))
		p += 1
		my_u64_le(buf[p:p + 8], u64(r.id))
		p += 8
		p += my_lenenc_str(buf[p:], r.name[:r.name_len])
		my_u64_le(buf[p:p + 8], u64(r.value))
		p += 8
		if r.has_note {
			p += my_lenenc_str(buf[p:], r.note[:r.note_len])
		}
		if !my_send_pkt(client, buf[:p], seq) {
			return false
		}
		seq += 1
	}
	return my_send_pkt(client, my_eof_pkt(buf[:]), seq)
}

@(private)
my_handle_query :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, pl: []u8) -> bool {
	sql := string(pl[1:])
	reply := mock_store_exec(&st.store, sql, nil, st.allocator)
	defer mock_reply_destroy(&reply)
	buf: [256]u8
	if reply.is_err {
		return my_send_pkt(client, my_err_pkt(buf[:], reply.err_msg), 1)
	}
	if reply.is_rows {
		return my_send_text_rows(client, reply.rows[:])
	}
	return my_send_pkt(client, my_ok_pkt(buf[:], u64(reply.affected)), 1)
}

@(private)
my_handle_prepare :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, pl: []u8) -> bool {
	sql := string(pl[1:])
	n := min(len(sql), len(st.prep_sql))
	copy(st.prep_sql[:n], transmute([]u8)sql[:n])
	st.prep_sql_len = n
	st.prep_nparams = my_count_qmarks(sql)
	st.prep_is_rows = mock_starts_ci(strings_trim_space_pg(sql), "SELECT")
	ncols := 4 if st.prep_is_rows else 0
	buf: [256]u8
	buf[0] = 0x00
	my_u32_le(buf[1:5], 1)
	my_u16_le(buf[5:7], u16(ncols))
	my_u16_le(buf[7:9], u16(st.prep_nparams))
	buf[9] = 0
	my_u16_le(buf[10:12], 0)
	if !my_send_pkt(client, buf[:12], 1) {
		return false
	}
	seq := u8(2)
	if st.prep_nparams > 0 {
		for _ in 0 ..< st.prep_nparams {
			if !my_send_pkt(client, my_col_def(buf[:], "?", MY_T_VARCHAR), seq) {
				return false
			}
			seq += 1
		}
		if !my_send_pkt(client, my_eof_pkt(buf[:]), seq) {
			return false
		}
		seq += 1
	}
	if ncols > 0 {
		cols := [4]struct{n: string, t: u8}{
			{"id", MY_T_LONGLONG}, {"name", MY_T_VARCHAR}, {"value", MY_T_LONGLONG}, {"note", MY_T_VARCHAR},
		}
		for c in cols {
			if !my_send_pkt(client, my_col_def(buf[:], c.n, c.t), seq) {
				return false
			}
			seq += 1
		}
		if !my_send_pkt(client, my_eof_pkt(buf[:]), seq) {
			return false
		}
	}
	return true
}

@(private)
my_handle_execute :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, pl: []u8) -> bool {
	np := st.prep_nparams
	nb_bytes := (np + 7) / 8
	pos := 10
	if len(pl) < pos {
		return false
	}
	if np > 0 {
		if len(pl) < pos + nb_bytes + 1 {
			return false
		}
		null_bm := pl[pos:pos + nb_bytes]
		pos += nb_bytes
		if pl[pos] == 1 {
			pos += 1
			for i in 0 ..< np {
				if pos + 2 > len(pl) {
					return false
				}
				if i < len(st.prep_types) {
					st.prep_types[i] = pl[pos]
				}
				pos += 2
			}
		} else {
			pos += 1
		}
		params: [8]Mock_Param
		for i in 0 ..< np {
			if (null_bm[i / 8] & (1 << uint(i % 8))) != 0 {
				params[i] = Mock_Param{kind = .Null}
				continue
			}
			t := st.prep_types[i] if i < len(st.prep_types) else MY_T_VARCHAR
			if t == MY_T_LONGLONG {
				if pos + 8 > len(pl) {
					return false
				}
				params[i] = Mock_Param{kind = .Int, i = i64(my_get_u64_le(pl[pos:pos + 8]))}
				pos += 8
			} else {
				l, ok := my_read_lenenc(pl, &pos)
				if !ok || pos + int(l) > len(pl) {
					return false
				}
				params[i].kind = .Text
				params[i].len = min(int(l), len(params[i].buf))
				copy(params[i].buf[:params[i].len], pl[pos:pos + params[i].len])
				pos += int(l)
			}
		}
		return my_send_exec_reply(st, client, params[:np])
	}
	return my_send_exec_reply(st, client, nil)
}

@(private)
my_send_exec_reply :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, params: []Mock_Param) -> bool {
	sql := string(st.prep_sql[:st.prep_sql_len])
	reply := mock_store_exec(&st.store, sql, params, st.allocator)
	defer mock_reply_destroy(&reply)
	buf: [256]u8
	if reply.is_err {
		return my_send_pkt(client, my_err_pkt(buf[:], reply.err_msg), 1)
	}
	if reply.is_rows {
		return my_send_binary_rows(client, reply.rows[:])
	}
	return my_send_pkt(client, my_ok_pkt(buf[:], u64(reply.affected)), 1)
}

@(private)
my_serve_client :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket) {
	defer net.close(client)
	gbuf: [256]u8
	p := 0
	gbuf[p] = 10
	p += 1
	copy(gbuf[p:], transmute([]u8)string("8.0.40"))
	p += 7
	my_u32_le(gbuf[p:p + 4], 1)
	p += 4
	for k in 0 ..< 8 {
		gbuf[p + k] = u8(0x31 + k)
	}
	p += 8
	gbuf[p] = 0
	p += 1
	my_u16_le(gbuf[p:p + 2], u16(MY_CAPS & 0xffff))
	p += 2
	gbuf[p] = 45
	p += 1
	my_u16_le(gbuf[p:p + 2], MY_AUTOCOMMIT)
	p += 2
	my_u16_le(gbuf[p:p + 2], u16(MY_CAPS >> 16))
	p += 2
	gbuf[p] = 21
	p += 1
	p += 10
	for k in 0 ..< 12 {
		gbuf[p + k] = u8(0x41 + k)
	}
	p += 13
	copy(gbuf[p:], transmute([]u8)string("mysql_native_password"))
	p += len("mysql_native_password") + 1
	if !my_send_pkt(client, gbuf[:p], 0) {
		return
	}
	rbuf: [2048]u8
	if _, _, ok := my_read_pkt(client, rbuf[:]); !ok {
		return
	}
	if !my_send_pkt(client, my_ok_pkt(rbuf[:], 0), 2) {
		return
	}
	pl: [8192]u8
	for {
		plen, _, pok := my_read_pkt(client, pl[:])
		if !pok || plen < 1 {
			return
		}
		switch pl[0] {
		case 0x01:
			return
		case 0x03:
			if !my_handle_query(st, client, pl[:plen]) {
				return
			}
		case 0x16:
			if !my_handle_prepare(st, client, pl[:plen]) {
				return
			}
		case 0x17:
			if !my_handle_execute(st, client, pl[:plen]) {
				return
			}
		case 0x19:
		case 0x0e:
			if !my_send_pkt(client, my_ok_pkt(rbuf[:], 0), 1) {
				return
			}
		case:
			return
		}
	}
}

@(private)
my_worker :: proc(data: rawptr) {
	st := (^Mock_MySQL_Server)(data)
	for sync.atomic_load(&st.stop_flag) == 0 {
		client, _, aerr := net.accept_tcp(st.listen)
		if aerr != nil {
			return
		}
		if sync.atomic_load(&st.stop_flag) != 0 {
			net.close(client)
			return
		}
		my_serve_client(st, client)
	}
}

mock_my_start :: proc(srv: ^Mock_MySQL_Server, allocator := context.allocator) -> bool {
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
	srv.worker = thread.create_and_start_with_data(rawptr(srv), my_worker)
	return srv.worker != nil
}

mock_my_stop :: proc(srv: ^Mock_MySQL_Server) {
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
