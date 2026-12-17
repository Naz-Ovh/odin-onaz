// In-process loopback MySQL/MariaDB mock server for cross-driver db tests.
package db

import "core:net"
import "core:testing"
import "core:thread"
import mysql "onaz:db/mysql"

MB_CAPS_SERVER :: u32(0x00000001 | 0x00000004 | 0x00000008 | 0x00000200 |
	0x00002000 | 0x00008000 | 0x00080000)

MY_TYPE_TINY :: u8(0x01)
MY_TYPE_DOUBLE :: u8(0x05)
MY_TYPE_LONGLONG :: u8(0x08)
MY_TYPE_VARCHAR :: u8(0x0f)
MY_TYPE_BLOB :: u8(0xfc)

MB_STATUS_AUTOCOMMIT :: u16(0x0002)
MB_STATUS_IN_TRANS :: u16(0x0001)

Mock_MySQL_Col_Spec :: struct {
	name: string,
	typ:  u8,
}

Mock_MySQL_Server :: struct {
	listen:        net.TCP_Socket,
	port:          int,
	worker:        ^thread.Thread,
	err:           string,
	store:         Mock_Store,
	last_sql:      [512]u8,
	last_sql_len:  int,
	sql_log:       [4096]u8,
	sql_log_len:   int,
	prep_sql:      [512]u8,
	prep_sql_len:  int,
	prep_nparams:  int,
	prep_ncols:    int,
	prep_cols:     [8]Mock_MySQL_Col_Spec,
	prep_types:    [16]u8,
}

@(private)
mb_u16_le :: proc(dst: []u8, v: u16) {
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
}

@(private)
mb_u24_le :: proc(dst: []u8, v: int) {
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
	dst[2] = u8(v >> 16)
}

@(private)
mb_u32_le :: proc(dst: []u8, v: u32) {
	dst[0] = u8(v)
	dst[1] = u8(v >> 8)
	dst[2] = u8(v >> 16)
	dst[3] = u8(v >> 24)
}

@(private)
mb_u64_le :: proc(dst: []u8, v: u64) {
	for i in 0 ..< 8 {
		dst[i] = u8(v >> uint(i * 8))
	}
}

@(private)
mb_get_u16_le :: proc(src: []u8) -> u16 {
	return u16(src[0]) | u16(src[1]) << 8
}

@(private)
mb_get_u32_le :: proc(src: []u8) -> u32 {
	return u32(src[0]) | u32(src[1]) << 8 | u32(src[2]) << 16 | u32(src[3]) << 24
}

@(private)
mb_get_u64_le :: proc(src: []u8) -> u64 {
	v: u64 = 0
	for i in 0 ..< 8 {
		v |= u64(src[i]) << uint(i * 8)
	}
	return v
}

@(private)
mb_recv_exact :: proc(sock: net.TCP_Socket, buf: []u8) -> bool {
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
mb_send_all :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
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
mb_send_packet :: proc(sock: net.TCP_Socket, payload: []u8, seq: u8) -> bool {
	hdr: [4]u8
	mb_u24_le(hdr[:3], len(payload))
	hdr[3] = seq
	if !mb_send_all(sock, hdr[:]) {
		return false
	}
	return mb_send_all(sock, payload)
}

@(private)
mb_read_packet :: proc(sock: net.TCP_Socket, buf: []u8) -> (int, u8, bool) {
	hdr: [4]u8
	if !mb_recv_exact(sock, hdr[:]) {
		return 0, 0, false
	}
	length := int(hdr[0]) | int(hdr[1]) << 8 | int(hdr[2]) << 16
	if length < 0 || length > len(buf) {
		return 0, 0, false
	}
	if length > 0 && !mb_recv_exact(sock, buf[:length]) {
		return 0, 0, false
	}
	return length, hdr[3], true
}

@(private)
mb_lenenc_int :: proc(dst: []u8, v: u64) -> (int, bool) {
	if v < 251 {
		if len(dst) < 1 { return 0, false }
		dst[0] = u8(v)
		return 1, true
	}
	if v <= 0xffff {
		if len(dst) < 3 { return 0, false }
		dst[0] = 0xfc
		mb_u16_le(dst[1:3], u16(v))
		return 3, true
	}
	if v <= 0xffffff {
		if len(dst) < 4 { return 0, false }
		dst[0] = 0xfd
		mb_u24_le(dst[1:4], int(v))
		return 4, true
	}
	if len(dst) < 9 { return 0, false }
	dst[0] = 0xfe
	mb_u64_le(dst[1:9], v)
	return 9, true
}

@(private)
mb_lenenc_str :: proc(dst: []u8, s: []u8) -> (int, bool) {
	n, ok := mb_lenenc_int(dst, u64(len(s)))
	if !ok || len(dst) < n + len(s) {
		return 0, false
	}
	if len(s) > 0 {
		copy(dst[n:n + len(s)], s)
	}
	return n + len(s), true
}

@(private)
mb_read_lenenc :: proc(data: []u8) -> (u64, int, bool) {
	if len(data) < 1 {
		return 0, 0, false
	}
	switch data[0] {
	case 0xfc:
		if len(data) < 3 { return 0, 0, false }
		return u64(mb_get_u16_le(data[1:3])), 3, true
	case 0xfd:
		if len(data) < 4 { return 0, 0, false }
		v := u64(data[1]) | u64(data[2]) << 8 | u64(data[3]) << 16
		return v, 4, true
	case 0xfe:
		if len(data) < 9 { return 0, 0, false }
		return mb_get_u64_le(data[1:9]), 9, true
	case 0xfb:
		return 0, 1, false
	case:
		return u64(data[0]), 1, true
	}
}

@(private)
mb_build_greeting :: proc(dst: []u8, caps: u32, plugin: string, scramble: []u8) -> []u8 {
	p := 0
	dst[p] = 10
	p += 1
	ver := "8.0.36-test"
	copy(dst[p:], ver)
	p += len(ver)
	dst[p] = 0
	p += 1
	mb_u32_le(dst[p:p + 4], 1234)
	p += 4
	copy(dst[p:p + 8], scramble[:8])
	p += 8
	dst[p] = 0
	p += 1
	mb_u16_le(dst[p:p + 2], u16(caps & 0xffff))
	p += 2
	dst[p] = 45
	p += 1
	mb_u16_le(dst[p:p + 2], MB_STATUS_AUTOCOMMIT)
	p += 2
	mb_u16_le(dst[p:p + 2], u16(caps >> 16))
	p += 2
	auth_len := len(scramble) + 1
	if caps & 0x00080000 != 0 {
		dst[p] = u8(auth_len)
		p += 1
	}
	for _ in 0 ..< 10 {
		dst[p] = 0
		p += 1
	}
	if caps & 0x00008000 != 0 {
		plen := max(13, auth_len - 8)
		for _ in 0 ..< plen {
			dst[p] = 0
			p += 1
		}
		rem := scramble[8:]
		copy(dst[p - plen:], rem)
	}
	if caps & 0x00080000 != 0 {
		copy(dst[p:], plugin)
		p += len(plugin)
		dst[p] = 0
		p += 1
	}
	return dst[:p]
}

@(private)
mb_ok_payload :: proc(dst: []u8, affected, last: u64, status, warnings: u16) -> []u8 {
	p := 0
	dst[p] = 0x00
	p += 1
	n, _ := mb_lenenc_int(dst[p:], affected)
	p += n
	n, _ = mb_lenenc_int(dst[p:], last)
	p += n
	mb_u16_le(dst[p:p + 2], status)
	p += 2
	mb_u16_le(dst[p:p + 2], warnings)
	p += 2
	return dst[:p]
}

@(private)
mb_eof_payload :: proc(dst: []u8, warnings, status: u16) -> []u8 {
	dst[0] = 0xfe
	mb_u16_le(dst[1:3], warnings)
	mb_u16_le(dst[3:5], status)
	return dst[:5]
}

@(private)
mb_build_col_def :: proc(dst: []u8, name: string, typ: u8, flags: u16, decimals: u8) -> []u8 {
	p := 0
	fields := [6]string{"def", "", "t", "t", name, name}
	for f in fields {
		n, _ := mb_lenenc_str(dst[p:], transmute([]u8)f)
		p += n
	}
	dst[p] = 0x0c
	p += 1
	mb_u16_le(dst[p:p + 2], 45)
	p += 2
	mb_u32_le(dst[p:p + 4], 1024)
	p += 4
	dst[p] = typ
	p += 1
	mb_u16_le(dst[p:p + 2], flags)
	p += 2
	dst[p] = decimals
	p += 1
	dst[p] = 0
	dst[p + 1] = 0
	p += 2
	return dst[:p]
}

@(private)
mb_log_sql :: proc(st: ^Mock_MySQL_Server, sql: string) {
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
mb_count_qmarks :: proc(sql: string) -> int {
	count := 0
	i := 0
	for i < len(sql) {
		b := sql[i]
		switch b {
		case '\'', '"', '`':
			q := b
			j := i + 1
			for j < len(sql) {
				if sql[j] == q {
					if j + 1 < len(sql) && sql[j + 1] == q {
						j += 2
						continue
					}
					j += 1
					break
				}
				j += 1
			}
			i = j
		case '-':
			if i + 1 < len(sql) && sql[i + 1] == '-' {
				j := i + 2
				for j < len(sql) && sql[j] != '\n' { j += 1 }
				i = j
			} else {
				i += 1
			}
		case '/':
			if i + 1 < len(sql) && sql[i + 1] == '*' {
				j := i + 2
				for j + 1 < len(sql) {
					if sql[j] == '*' && sql[j + 1] == '/' { j += 2; break }
					j += 1
				}
				i = j
			} else {
				i += 1
			}
		case '?':
			count += 1
			i += 1
		case:
			i += 1
		}
	}
	return count
}

@(private)
mb_contains_ci :: proc(s, needle: string) -> bool {
	return _mock_contains_ci(s, needle)
}

@(private)
mb_prepare_shape :: proc(st: ^Mock_MySQL_Server, sql: string) {
	st.prep_nparams = mb_count_qmarks(sql)
	st.prep_ncols = 0
	if mb_contains_ci(sql, "'?' AS LIT") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "lit", typ = MY_TYPE_VARCHAR}
		st.prep_cols[1] = Mock_MySQL_Col_Spec{name = "v", typ = MY_TYPE_VARCHAR}
		st.prep_ncols = 2
	} else if _mock_starts_ci(sql, "SELECT NULL AS NAME") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "name", typ = MY_TYPE_VARCHAR}
		st.prep_ncols = 1
	} else if _mock_starts_ci(sql, "SELECT 300 AS V") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "v", typ = MY_TYPE_LONGLONG}
		st.prep_ncols = 1
	} else if mb_contains_ci(sql, "'ABC' AS V") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "v", typ = MY_TYPE_VARCHAR}
		st.prep_ncols = 1
	} else if _mock_starts_ci(sql, "SELECT 1") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "v", typ = MY_TYPE_LONGLONG}
		st.prep_ncols = 1
	} else if _mock_starts_ci(sql, "SELECT ID, NAME, SCORE, ACTIVE, NOTE, DATA FROM ITEMS") {
		st.prep_cols[0] = Mock_MySQL_Col_Spec{name = "id", typ = MY_TYPE_LONGLONG}
		st.prep_cols[1] = Mock_MySQL_Col_Spec{name = "name", typ = MY_TYPE_VARCHAR}
		st.prep_cols[2] = Mock_MySQL_Col_Spec{name = "score", typ = MY_TYPE_DOUBLE}
		st.prep_cols[3] = Mock_MySQL_Col_Spec{name = "active", typ = MY_TYPE_TINY}
		st.prep_cols[4] = Mock_MySQL_Col_Spec{name = "note", typ = MY_TYPE_VARCHAR}
		st.prep_cols[5] = Mock_MySQL_Col_Spec{name = "data", typ = MY_TYPE_BLOB}
		st.prep_ncols = 6
	}
}

@(private)
mb_send_prepare_response :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket) -> bool {
	pl: [64]u8
	pl[0] = 0x00
	mb_u32_le(pl[1:5], 1)
	mb_u16_le(pl[5:7], u16(st.prep_ncols))
	mb_u16_le(pl[7:9], u16(st.prep_nparams))
	pl[9] = 0
	mb_u16_le(pl[10:12], 0)
	seq := u8(1)
	if !mb_send_packet(client, pl[:12], seq) {
		return false
	}
	seq += 1
	cbuf: [256]u8
	for _ in 0 ..< st.prep_nparams {
		cp := mb_build_col_def(cbuf[:], "p", MY_TYPE_LONGLONG, 0, 0)
		if !mb_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	if st.prep_nparams > 0 {
		eof := mb_eof_payload(cbuf[:], 0, MB_STATUS_AUTOCOMMIT)
		if !mb_send_packet(client, eof, seq) { return false }
		seq += 1
	}
	for i in 0 ..< st.prep_ncols {
		cp := mb_build_col_def(cbuf[:], st.prep_cols[i].name, st.prep_cols[i].typ, 0, 0)
		if !mb_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	if st.prep_ncols > 0 {
		eof := mb_eof_payload(cbuf[:], 0, MB_STATUS_AUTOCOMMIT)
		if !mb_send_packet(client, eof, seq) { return false }
	}
	return true
}

@(private)
mb_build_binary_row :: proc(
	dst: []u8,
	cols: []Mock_Col,
	row: ^Mock_Row,
) -> (int, bool) {
	ncols := len(cols)
	bitmap_len := (ncols + 9) / 8
	if len(dst) < 1 + bitmap_len {
		return 0, false
	}
	dst[0] = 0x00
	for i in 0 ..< bitmap_len {
		dst[1 + i] = 0
	}
	for i in 0 ..< ncols {
		if row.cells[i].kind == .Null {
			bit := i + 2
			dst[1 + bit / 8] |= u8(1) << uint(bit % 8)
		}
	}
	pos := 1 + bitmap_len
	for i in 0 ..< ncols {
		cell := row.cells[i]
		if cell.kind == .Null {
			continue
		}
		switch cols[i].kind {
		case .Int:
			if len(dst) - pos < 8 { return 0, false }
			mb_u64_le(dst[pos:pos + 8], u64(cell.i))
			pos += 8
		case .Float:
			if len(dst) - pos < 8 { return 0, false }
			mb_u64_le(dst[pos:pos + 8], transmute(u64)cell.f)
			pos += 8
		case .Bool:
			if len(dst) - pos < 1 { return 0, false }
			dst[pos] = 1 if cell.b else 0
			pos += 1
		case .Text, .Blob:
			n, ok := mb_lenenc_str(dst[pos:], cell.buf[:cell.len])
			if !ok { return 0, false }
			pos += n
		case .Null:
		}
	}
	return pos, true
}

@(private)
mb_send_result_set :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, reply: ^Mock_Reply) -> bool {
	status: u16 = MB_STATUS_AUTOCOMMIT | (MB_STATUS_IN_TRANS if st.store.txn_active else 0)
	pl: [64]u8
	n, _ := mb_lenenc_int(pl[:], u64(reply.col_count))
	seq := u8(1)
	if !mb_send_packet(client, pl[:n], seq) { return false }
	seq += 1
	cbuf: [256]u8
	for i in 0 ..< reply.col_count {
		cp := mb_build_col_def(cbuf[:], st.prep_cols[i].name, st.prep_cols[i].typ, 0, 0)
		if !mb_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	eof := mb_eof_payload(cbuf[:], 0, status)
	if !mb_send_packet(client, eof, seq) { return false }
	seq += 1
	rbuf: [1024]u8
	for i in 0 ..< len(reply.rows) {
		rn, ok := mb_build_binary_row(rbuf[:], reply.cols[:reply.col_count], &reply.rows[i])
		if !ok { return false }
		if !mb_send_packet(client, rbuf[:rn], seq) { return false }
		seq += 1
	}
	eof2 := mb_eof_payload(cbuf[:], 0, status)
	return mb_send_packet(client, eof2, seq)
}

@(private)
mb_decode_execute_params :: proc(
	st: ^Mock_MySQL_Server,
	payload: []u8,
	params: []Mock_Param,
) -> (int, bool) {
	if len(payload) < 10 {
		return 0, false
	}
	pos := 10
	np := st.prep_nparams
	if np > len(params) {
		return 0, false
	}
	if np == 0 {
		return 0, true
	}
	bitmap_len := (np + 7) / 8
	if pos + bitmap_len + 1 > len(payload) {
		return 0, false
	}
	bitmap := payload[pos:pos + bitmap_len]
	pos += bitmap_len
	new_bound := payload[pos]
	pos += 1
	types: [16]u8
	if new_bound != 0 {
		for i in 0 ..< np {
			if pos + 2 > len(payload) {
				return 0, false
			}
			types[i] = payload[pos]
			st.prep_types[i] = types[i]
			pos += 2
		}
	} else {
		for i in 0 ..< np {
			types[i] = st.prep_types[i]
		}
	}
	for i in 0 ..< np {
		p: Mock_Param
		if (bitmap[i / 8] & (u8(1) << uint(i % 8))) != 0 {
			p.kind = .Null
			params[i] = p
			continue
		}
		if !_mb_decode_value(types[i], payload, &pos, &p) {
			return 0, false
		}
		params[i] = p
	}
	return np, true
}

@(private)
_mb_decode_value :: proc(typ: u8, payload: []u8, pos: ^int, p: ^Mock_Param) -> bool {
	switch typ {
	case MY_TYPE_TINY:
		if pos^ + 1 > len(payload) { return false }
		p.kind = .Int
		p.i = i64(i8(payload[pos^]))
		pos^ += 1
	case 0x02, 0x0d:
		if pos^ + 2 > len(payload) { return false }
		p.kind = .Int
		p.i = i64(i16(mb_get_u16_le(payload[pos^:pos^ + 2])))
		pos^ += 2
	case 0x03, 0x09:
		if pos^ + 4 > len(payload) { return false }
		p.kind = .Int
		p.i = i64(i32(mb_get_u32_le(payload[pos^:pos^ + 4])))
		pos^ += 4
	case MY_TYPE_LONGLONG:
		if pos^ + 8 > len(payload) { return false }
		p.kind = .Int
		p.i = i64(mb_get_u64_le(payload[pos^:pos^ + 8]))
		pos^ += 8
	case 0x04:
		if pos^ + 4 > len(payload) { return false }
		p.kind = .Float
		p.f = f64(transmute(f32)mb_get_u32_le(payload[pos^:pos^ + 4]))
		pos^ += 4
	case MY_TYPE_DOUBLE:
		if pos^ + 8 > len(payload) { return false }
		p.kind = .Float
		p.f = transmute(f64)mb_get_u64_le(payload[pos^:pos^ + 8])
		pos^ += 8
	case 0x06:
		p.kind = .Null
	case 0x0f, 0xfd, 0xfe, 0xfc, 0xf9, 0xfa, 0xfb, 0xf5, 0xf6, 0xf7, 0xf8, 0xff:
		v, used, ok := mb_read_lenenc(payload[pos^:])
		if !ok { return false }
		pos^ += used
		n := int(v)
		if pos^ + n > len(payload) { return false }
		p.len = min(n, len(p.buf))
		copy(p.buf[:p.len], payload[pos^:pos^ + p.len])
		if typ == MY_TYPE_BLOB || typ == 0xf9 || typ == 0xfa || typ == 0xfb || typ == 0xfc {
			p.kind = .Blob
		} else {
			p.kind = .Text
		}
		pos^ += n
	case:
		return false
	}
	return true
}

@(private)
mb_handle_query :: proc(st: ^Mock_MySQL_Server, client: net.TCP_Socket, payload: []u8) -> bool {
	sql := string(payload[1:])
	mb_log_sql(st, sql)
	reply := mock_store_run(&st.store, sql, nil)
	defer mock_reply_destroy(&reply)
	status: u16 = MB_STATUS_AUTOCOMMIT | (MB_STATUS_IN_TRANS if st.store.txn_active else 0)
	ok_pl: [64]u8
	okp := mb_ok_payload(ok_pl[:], u64(reply.affected), u64(reply.last_id), status, 0)
	return mb_send_packet(client, okp, 1)
}

@(private)
mb_handle_prepare :: proc(
	st: ^Mock_MySQL_Server,
	client: net.TCP_Socket,
	payload: []u8,
) -> bool {
	sql := string(payload[1:])
	mb_log_sql(st, sql)
	n := min(len(sql), len(st.prep_sql))
	copy(st.prep_sql[:n], transmute([]u8)sql[:n])
	st.prep_sql_len = n
	mb_prepare_shape(st, sql)
	return mb_send_prepare_response(st, client)
}

@(private)
mb_handle_execute :: proc(
	st: ^Mock_MySQL_Server,
	client: net.TCP_Socket,
	payload: []u8,
) -> bool {
	params: [16]Mock_Param
	np, ok := mb_decode_execute_params(st, payload, params[:])
	if !ok {
		return false
	}
	sql := string(st.prep_sql[:st.prep_sql_len])
	reply := mock_store_run(&st.store, sql, params[:np])
	defer mock_reply_destroy(&reply)
	if reply.is_rows {
		return mb_send_result_set(st, client, &reply)
	}
	status: u16 = MB_STATUS_AUTOCOMMIT | (MB_STATUS_IN_TRANS if st.store.txn_active else 0)
	ok_pl: [64]u8
	okp := mb_ok_payload(ok_pl[:], u64(reply.affected), u64(reply.last_id), status, 0)
	return mb_send_packet(client, okp, 1)
}

@(private)
mbm_worker :: proc(raw_data: rawptr) {
	st := (^Mock_MySQL_Server)(raw_data)
	client, _, aerr := net.accept_tcp(st.listen)
	if aerr != nil {
		st.err = "accept"
		return
	}
	defer net.close(client)
	scramble: [20]u8 = ---
	for i in 0 ..< 20 {
		scramble[i] = u8(i + 1)
	}
	gpl: [256]u8
	g := mb_build_greeting(gpl[:], MB_CAPS_SERVER, "mysql_native_password", scramble[:])
	if !mb_send_packet(client, g, 0) {
		st.err = "greeting"
		return
	}
	client_pl: [2048]u8
	if _, _, ok := mb_read_packet(client, client_pl[:]); !ok {
		st.err = "handshake"
		return
	}
	ok_pl: [32]u8
	okp := mb_ok_payload(ok_pl[:], 0, 0, MB_STATUS_AUTOCOMMIT, 0)
	if !mb_send_packet(client, okp, 2) {
		st.err = "handshake ok"
		return
	}
	pl: [8192]u8
	for {
		plen, pseq, pok := mb_read_packet(client, pl[:])
		if !pok {
			return
		}
		if pseq != 0 || plen < 1 {
			st.err = "sequence"
			return
		}
		switch pl[0] {
		case 0x01:
			return
		case 0x03:
			if !mb_handle_query(st, client, pl[:plen]) {
				st.err = "query"
				return
			}
		case 0x16:
			if !mb_handle_prepare(st, client, pl[:plen]) {
				st.err = "prepare"
				return
			}
		case 0x17:
			if !mb_handle_execute(st, client, pl[:plen]) {
				st.err = "execute"
				return
			}
		case 0x19:
		case 0x0e:
			ok2: [32]u8
			okp2 := mb_ok_payload(ok2[:], 0, 0, MB_STATUS_AUTOCOMMIT, 0)
			if !mb_send_packet(client, okp2, 1) {
				st.err = "ping"
				return
			}
		case:
			st.err = "unknown command"
			return
		}
	}
}

mock_mysql_start :: proc(t: ^testing.T, srv: ^Mock_MySQL_Server) {
	srv^ = {}
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "mock mysql listen")
	if lerr != nil {
		return
	}
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "mock mysql endpoint")
	if eperr != nil {
		net.close(listen)
		return
	}
	srv.listen = listen
	srv.port = ep.port
	srv.worker = thread.create_and_start_with_data(rawptr(srv), mbm_worker)
	testing.expect(t, srv.worker != nil, "mock mysql worker")
}

mock_mysql_connect :: proc(t: ^testing.T, srv: ^Mock_MySQL_Server) -> (^mysql.Conn, bool) {
	cfg := mysql.Client_Config{user = "u", password = "p"}
	conn, err := mysql.connect("127.0.0.1", srv.port, cfg, context.allocator)
	testing.expect_value(t, err, mysql.Error.None)
	return conn, err == .None
}

mock_mysql_stop :: proc(srv: ^Mock_MySQL_Server) {
	if srv.worker != nil {
		thread.join(srv.worker)
		thread.destroy(srv.worker)
	}
	if srv.listen != 0 {
		net.close(srv.listen)
	}
	mock_store_destroy(&srv.store)
}
