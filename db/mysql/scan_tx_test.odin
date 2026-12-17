package mysql

import "core:net"
import "core:testing"
import "core:thread"

@(test)
test_sanitize_ident_and_literal :: proc(t: ^testing.T) {
	buf: [128]u8 = {}
	n, err := quote_ident_into(buf[:], "user")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "`user`")

	n, err = quote_ident_into(buf[:], "a`b")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "`a``b`")

	n, err = quote_ident_into(buf[:], "")
	testing.expect_value(t, err, Error.Invalid_Identifier)
	testing.expect_value(t, n, 0)

	n, err = quote_ident_into(buf[:], "a\x00b")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	testing.expect_value(t, n, 0)

	small: [2]u8 = {}
	_, err = quote_ident_into(small[:], "abc")
	testing.expect_value(t, err, Error.Output_Too_Small)

	lit, lerr := quote_literal("a'b\\c\n\r\x1a")
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, lit, "'a''b\\\\c\\n\\r\\Z'")
	delete(transmute([]u8)lit, context.allocator)

	lit2, lerr2 := quote_literal_into(buf[:], "x'); DROP TABLE t; --")
	testing.expect_value(t, lerr2, Error.None)
	testing.expect_value(t, lit2, len("'x''); DROP TABLE t; --'"))
	testing.expect_value(t, string(buf[:lit2]), "'x''); DROP TABLE t; --'")

	n, err = quote_literal_into(buf[:], "a\x00b")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	testing.expect_value(t, n, 0)

	id, ierr := quote_ident("t`bl")
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, id, "`t``bl`")
	delete(transmute([]u8)id, context.allocator)
}

Scan_Sample :: struct {
	id:      i64               `db:"id"`,
	name:    string            `db:"name"`,
	tag:     Maybe(string)     `db:"tag"`,
	score:   f64               `db:"score"`,
	active:  bool              `db:"active"`,
	data:    []u8              `db:"data"`,
	small:   u8                `db:"small"`,
	ignored: i64               `db:"-"`,
}

Query_Row :: struct {
	id:    i64           `db:"id"`,
	name:  string        `db:"name"`,
	tag:   Maybe(string) `db:"tag"`,
	score: f64           `db:"score"`,
}

@(test)
test_struct_plan_scan_binary_text_and_validation :: proc(t: ^testing.T) {
	cols := []Column_Def{
		{name = "id"},
		{name = "name"},
		{name = "tag"},
		{name = "score"},
		{name = "active"},
		{name = "data"},
		{name = "small"},
	}
	plan, perr := struct_plan_build(Scan_Sample, cols)
	testing.expect_value(t, perr, Error.None)
	defer struct_plan_destroy(&plan)

	name_buf := [5]u8{'a', 'l', 'i', 'c', 'e'}
	data_buf := [2]u8{0xde, 0xad}
	vals := []Value{
		{kind = .Int, i = 42},
		{kind = .Bytes, bytes = name_buf[:]},
		{kind = .Null},
		{kind = .Double, f = 1.5},
		{kind = .Uint, u = 1},
		{kind = .Bytes, bytes = data_buf[:]},
		{kind = .Int, i = 200},
	}
	row: Scan_Sample
	testing.expect_value(t, scan_binary_row_borrowed(&plan, vals, &row), Error.None)
	testing.expect_value(t, row.id, i64(42))
	testing.expect_value(t, row.name, "alice")
	_, has_tag := row.tag.?
	testing.expect(t, !has_tag, "null maybe")
	testing.expect_value(t, row.score, f64(1.5))
	testing.expect_value(t, row.active, true)
	testing.expect_value(t, len(row.data), 2)
	testing.expect_value(t, row.data[0], u8(0xde))
	testing.expect_value(t, row.small, u8(200))

	text_vals := []Value{
		{kind = .Bytes, bytes = as_bytes("7")},
		{kind = .Bytes, bytes = as_bytes("bob")},
		{kind = .Bytes, bytes = as_bytes("tag1")},
		{kind = .Bytes, bytes = as_bytes("2.5")},
		{kind = .Bytes, bytes = as_bytes("1")},
		{kind = .Bytes, bytes = as_bytes("zz")},
		{kind = .Bytes, bytes = as_bytes("9")},
	}
	testing.expect_value(t, scan_text_row_borrowed(&plan, text_vals, &row), Error.None)
	testing.expect_value(t, row.id, i64(7))
	testing.expect_value(t, row.name, "bob")
	tag_val, tag_ok := row.tag.?
	testing.expect(t, tag_ok && tag_val == "tag1", "maybe some")
	testing.expect_value(t, row.score, f64(2.5))
	testing.expect_value(t, row.active, true)
	testing.expect_value(t, string(row.data), "zz")
	testing.expect_value(t, row.small, u8(9))

	src_name := [3]u8{'o', 'w', 'n'}
	owned_vals := []Value{
		{kind = .Int, i = 5},
		{kind = .Bytes, bytes = src_name[:]},
		{kind = .Bytes, bytes = as_bytes("t2")},
		{kind = .Double, f = 3.5},
		{kind = .Int, i = 0},
		{kind = .Bytes, bytes = data_buf[:]},
		{kind = .Uint, u = 12},
	}
	owned: Scan_Sample
	testing.expect_value(t, scan_binary_row_owned(&plan, owned_vals, &owned), Error.None)
	src_name[0] = 'X'
	data_buf[0] = 0
	testing.expect_value(t, owned.name, "own")
	testing.expect_value(t, owned.data[0], u8(0xde))
	tag2, tag2_ok := owned.tag.?
	testing.expect(t, tag2_ok && tag2 == "t2", "owned maybe string")
	struct_value_destroy(Scan_Sample, &owned, context.allocator)
}

@(test)
test_struct_plan_scan_validation_errors :: proc(t: ^testing.T) {
	cols := []Column_Def{
		{name = "id"},
		{name = "name"},
		{name = "tag"},
		{name = "score"},
		{name = "active"},
		{name = "data"},
		{name = "small"},
	}
	plan, perr := struct_plan_build(Scan_Sample, cols)
	testing.expect_value(t, perr, Error.None)
	defer struct_plan_destroy(&plan)
	vals := []Value{
		{kind = .Int, i = 42},
		{kind = .Bytes, bytes = as_bytes("alice")},
		{kind = .Null},
		{kind = .Double, f = 1.5},
		{kind = .Uint, u = 1},
		{kind = .Bytes, bytes = as_bytes("dd")},
		{kind = .Int, i = 200},
	}
	text_vals := []Value{
		{kind = .Bytes, bytes = as_bytes("7")},
		{kind = .Bytes, bytes = as_bytes("bob")},
		{kind = .Null},
		{kind = .Bytes, bytes = as_bytes("2.5")},
		{kind = .Bytes, bytes = as_bytes("1")},
		{kind = .Bytes, bytes = as_bytes("zz")},
		{kind = .Bytes, bytes = as_bytes("9")},
	}
	row: Scan_Sample
	bad_null := vals
	bad_null[0] = Value{kind = .Null}
	testing.expect_value(t, scan_binary_row_borrowed(&plan, bad_null, &row), Error.Null_Into_Non_Null)
	vals[0] = Value{kind = .Int, i = 42}
	bad_overflow := vals
	bad_overflow[6] = Value{kind = .Int, i = 300}
	testing.expect_value(t, scan_binary_row_borrowed(&plan, bad_overflow, &row), Error.Integer_Overflow)
	vals[6] = Value{kind = .Int, i = 200}
	bad_text_overflow := text_vals
	bad_text_overflow[6] = Value{kind = .Bytes, bytes = as_bytes("999")}
	testing.expect_value(t, scan_text_row_borrowed(&plan, bad_text_overflow, &row), Error.Integer_Overflow)
	text_vals[6] = Value{kind = .Bytes, bytes = as_bytes("9")}
	bad_type := vals
	bad_type[0] = Value{kind = .Bytes, bytes = as_bytes("abc")}
	testing.expect_value(t, scan_binary_row_borrowed(&plan, bad_type, &row), Error.Type_Mismatch)
	vals[0] = Value{kind = .Int, i = 42}
	bad_kind := vals
	bad_kind[0] = Value{kind = .Double, f = 1.0}
	testing.expect_value(t, scan_binary_row_borrowed(&plan, bad_kind, &row), Error.Type_Mismatch)

	Bad_UTF_Row :: struct {
		name: string `db:"name"`,
	}
	utf_cols := []Column_Def{{name = "name"}}
	utf_plan, uerr := struct_plan_build(Bad_UTF_Row, utf_cols, Scan_Options{validate_utf8 = true})
	testing.expect_value(t, uerr, Error.None)
	defer struct_plan_destroy(&utf_plan)
	bad_utf := []Value{{kind = .Bytes, bytes = []u8{0xff, 0xfe}}}
	utf_row: Bad_UTF_Row
	testing.expect_value(t, scan_binary_row_borrowed(&utf_plan, bad_utf, &utf_row), Error.Invalid_UTF8)
}

@(test)
test_struct_plan_strict_columns_and_spill :: proc(t: ^testing.T) {
	Strict_Row :: struct {
		id:   i64    `db:"id"`,
		name: string `db:"name"`,
		skip: i64    `db:"-"`,
	}
	cols := []Column_Def{{name = "id"}, {name = "name"}}
	plan, perr := struct_plan_build(Strict_Row, cols, Scan_Options{strict_columns = true})
	testing.expect_value(t, perr, Error.None)
	struct_plan_destroy(&plan)

	unknown_cols := []Column_Def{{name = "id"}, {name = "name"}, {name = "extra"}}
	_, uerr := struct_plan_build(Strict_Row, unknown_cols, Scan_Options{strict_columns = true})
	testing.expect_value(t, uerr, Error.Unknown_Column)

	missing_cols := []Column_Def{{name = "id"}}
	_, merr := struct_plan_build(Strict_Row, missing_cols, Scan_Options{strict_columns = true})
	testing.expect_value(t, merr, Error.Missing_Column)

	spill_cols: [33]Column_Def
	for i in 0 ..< 33 {
		spill_cols[i] = Column_Def{name = "unused"}
	}
	spill_plan, serr := struct_plan_build(Strict_Row, spill_cols[:])
	testing.expect_value(t, serr, Error.None)
	testing.expect(t, spill_plan.has_spill && spill_plan.column_count == 33, "spill plan")
	spill_vals: [33]Value
	for i in 0 ..< 33 {
		spill_vals[i] = Value{kind = .Null}
	}
	row: Strict_Row
	testing.expect_value(t, scan_binary_row_borrowed(&spill_plan, spill_vals[:], &row), Error.None)
	struct_plan_destroy(&spill_plan)
}

t24_accept_handshake :: proc(listen: net.TCP_Socket) -> (client: net.TCP_Socket, ok: bool) {
	c, _, aerr := net.accept_tcp(listen)
	if aerr != nil {
		return {}, false
	}
	sp := test_scramble()
	gpl: [256]u8 = {}
	g := build_greeting(gpl[:], CAPS_SERVER_ALL, "mysql_native_password", sp[:])
	if !dts_send_packet(c, g, 0) {
		net.close(c)
		return {}, false
	}
	client_pl: [1024]u8 = {}
	if _, hseq, hok := dts_read_packet(c, client_pl[:]); !hok || hseq != 1 {
		net.close(c)
		return {}, false
	}
	ok_pl: [32]u8 = {}
	okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
	if !dts_send_packet(c, okp, 2) {
		net.close(c)
		return {}, false
	}
	return c, true
}

T24_Tx_Server :: struct {
	listen:      net.TCP_Socket,
	err:         Error,
	expected:    []string,
	seen:        int,
	got_quit:    bool,
}

t24_tx_worker :: proc(raw_data: rawptr) {
	st := (^T24_Tx_Server)(raw_data)
	client, ok := t24_accept_handshake(st.listen)
	if !ok {
		st.err = .IO_Error
		return
	}
	defer net.close(client)
	pl: [1024]u8 = {}
	for {
		plen, pseq, pok := dts_read_packet(client, pl[:])
		if !pok {
			st.err = .IO_Error
			return
		}
		if pseq != 0 || plen < 1 {
			st.err = .Sequence_Mismatch
			return
		}
		if pl[0] == 0x01 {
			st.got_quit = true
			return
		}
		if pl[0] != 0x03 {
			st.err = .Protocol_Error
			return
		}
		if st.seen >= len(st.expected) || string(pl[1:plen]) != st.expected[st.seen] {
			st.err = .Protocol_Error
			return
		}
		st.seen += 1
		ok_pl: [32]u8 = {}
		okp := make_ok_payload(ok_pl[:], 0, 0, SERVER_STATUS_AUTOCOMMIT, 0)
		if !dts_send_packet(client, okp, 1) {
			st.err = .IO_Error
			return
		}
	}
}

t24_tx_cb :: proc(tx: ^Tx, user_data: rawptr) -> Error {
	_ = tx
	fail := (^bool)(user_data)
	if fail^ {
		return .Server_Error
	}
	return .None
}

@(test)
test_transactions_and_savepoints :: proc(t: ^testing.T) {
	queries := []string{
		"START TRANSACTION",
		"SAVEPOINT `sp``1`",
		"RELEASE SAVEPOINT `sp``1`",
		"ROLLBACK TO SAVEPOINT `sp``1`",
		"COMMIT",
		"SET TRANSACTION ISOLATION LEVEL SERIALIZABLE",
		"START TRANSACTION READ ONLY",
		"ROLLBACK",
		"START TRANSACTION",
		"COMMIT",
		"START TRANSACTION",
		"ROLLBACK",
	}
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "listen")
	if lerr != nil {
		return
	}
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound endpoint")
	if eperr != nil {
		return
	}
	st := T24_Tx_Server{listen = listen, expected = queries}
	worker := thread.create_and_start_with_data(cast(rawptr)&st, t24_tx_worker)
	testing.expect(t, worker != nil, "worker")
	if worker == nil {
		return
	}
	joined := false
	defer {
		if !joined {
			thread.join(worker)
		}
		thread.destroy(worker)
	}
	conn, cerr := connect("127.0.0.1", ep.port, Client_Config{user = "u", password = "p"})
	testing.expect_value(t, cerr, Error.None)
	if conn == nil {
		return
	}
	tx: Tx
	testing.expect_value(t, tx_commit(&tx), Error.Tx_Not_Active)
	testing.expect_value(t, tx_begin(&tx, conn), Error.None)
	testing.expect_value(t, tx_begin(&tx, conn), Error.Tx_Already_Active)
	testing.expect_value(t, tx_savepoint(&tx, "sp`1"), Error.None)
	testing.expect_value(t, tx_release(&tx, "sp`1"), Error.None)
	testing.expect_value(t, tx_rollback_to(&tx, "sp`1"), Error.None)
	testing.expect_value(t, tx_commit(&tx), Error.None)
	testing.expect_value(t, tx_begin(&tx, conn, Tx_Options{isolation = .Serializable, read_only = true}), Error.None)
	testing.expect_value(t, tx_rollback(&tx), Error.None)

	fail := false
	testing.expect_value(t, with_transaction(conn, &fail, t24_tx_cb), Error.None)
	fail = true
	testing.expect_value(t, with_transaction(conn, &fail, t24_tx_cb), Error.Server_Error)
	close(conn)
	thread.join(worker)
	joined = true
	testing.expect_value(t, st.err, Error.None)
	testing.expect_value(t, st.seen, len(queries))
	testing.expect(t, st.got_quit, "quit")
}

T24_Prepared_Server :: struct {
	listen:        net.TCP_Socket,
	err:           Error,
	got_quit:      bool,
	close_count:   int,
	first_sql:     [256]u8,
	first_sql_len: int,
	insert_exec:   [512]u8,
	insert_exec_len: int,
	select_kind:   int,
}

t24_send_prepare_response :: proc(client: net.TCP_Socket, stmt_id: u32, nparams, ncols: u16) -> bool {
	pl: [128]u8 = {}
	pl[0] = 0x00
	write_u32_le(pl[1:5], stmt_id)
	write_u16_le(pl[5:7], ncols)
	write_u16_le(pl[7:9], nparams)
	pl[9] = 0
	write_u16_le(pl[10:12], 0)
	seq := u8(1)
	if !dts_send_packet(client, pl[:12], seq) {
		return false
	}
	seq += 1
	for _ in 0 ..< int(nparams) {
		cp := build_col_def(pl[:], "p", .Longlong, 0, 0)
		if !dts_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	if nparams > 0 {
		if !dts_send_packet(client, make_eof_payload(pl[:], 0, 0), seq) { return false }
		seq += 1
	}
	names := [4]string{"id", "name", "tag", "score"}
	types := [4]Column_Type{.Longlong, .Varchar, .Varchar, .Double}
	for i in 0 ..< int(ncols) {
		cp := build_col_def(pl[:], names[i], types[i], 0, 0)
		if !dts_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	if ncols > 0 {
		if !dts_send_packet(client, make_eof_payload(pl[:], 0, 0), seq) { return false }
	}
	return true
}

t24_send_binary_row :: proc(client: net.TCP_Socket, seq: u8, id: u64, name: string, tag: string, has_tag: bool) -> bool {
	pl: [256]u8 = {}
	p := 0
	pl[p] = 0x00
	p += 1
	pl[p] = 0x10 if !has_tag else 0x00
	p += 1
	write_u64_le(pl[p:p + 8], id)
	p += 8
	n, _ := write_lenenc_str(pl[p:], as_bytes(name))
	p += n
	if has_tag {
		n, _ = write_lenenc_str(pl[p:], as_bytes(tag))
		p += n
	}
	write_u64_le(pl[p:p + 8], transmute(u64)f64(3.5))
	p += 8
	return dts_send_packet(client, pl[:p], seq)
}

t24_send_select_result :: proc(client: net.TCP_Socket, rows: int, st: ^T24_Prepared_Server) -> bool {
	pl: [128]u8 = {}
	pl[0] = 4
	if !dts_send_packet(client, pl[:1], 1) { return false }
	seq := u8(2)
	names := [4]string{"id", "name", "tag", "score"}
	types := [4]Column_Type{.Longlong, .Varchar, .Varchar, .Double}
	for i in 0 ..< 4 {
		cp := build_col_def(pl[:], names[i], types[i], 0, 0)
		if !dts_send_packet(client, cp, seq) { return false }
		seq += 1
	}
	if !dts_send_packet(client, make_eof_payload(pl[:], 0, 0), seq) { return false }
	seq += 1
	for r in 0 ..< rows {
		id := u64(r + 1)
		has_tag := r == 0
		if !t24_send_binary_row(client, seq, id, "alice" if r == 0 else "bob", "tag1", has_tag) {
			st.err = .IO_Error
			return false
		}
		seq += 1
	}
	return dts_send_packet(client, make_eof_payload(pl[:], 0, SERVER_STATUS_AUTOCOMMIT), seq)
}

t24_prepared_worker :: proc(raw_data: rawptr) {
	st := (^T24_Prepared_Server)(raw_data)
	client, ok := t24_accept_handshake(st.listen)
	if !ok {
		st.err = .IO_Error
		return
	}
	defer net.close(client)
	pl: [1024]u8 = {}
	for {
		plen, pseq, pok := dts_read_packet(client, pl[:])
		if !pok {
			st.err = .IO_Error
			return
		}
		if pseq != 0 || plen < 1 {
			st.err = .Sequence_Mismatch
			return
		}
		switch pl[0] {
		case 0x01:
			st.got_quit = true
			return
		case 0x16:
			sql := string(pl[1:plen])
			if st.first_sql_len == 0 {
				n := min(len(sql), len(st.first_sql))
				copy(st.first_sql[:n], transmute([]u8)sql[:n])
				st.first_sql_len = n
			}
			nparams: u16 = 0
			ncols: u16 = 0
			stmt_id := u32(18)
			if sql == "INSERT INTO t (a, b) VALUES (?, ?)" {
				nparams = 2
				stmt_id = 17
			} else {
				nparams = 1
				ncols = 4
				if sql == "SELECT NONE" { st.select_kind = 0 }
				else if sql == "SELECT TWO" { st.select_kind = 2 }
				else { st.select_kind = 1 }
			}
			if !t24_send_prepare_response(client, stmt_id, nparams, ncols) {
				st.err = .IO_Error
				return
			}
		case 0x17:
			if plen < 5 {
				st.err = .Protocol_Error
				return
			}
			stmt_id, _ := read_u32_le(pl[1:5])
			if stmt_id == 17 {
				n := min(plen, len(st.insert_exec))
				copy(st.insert_exec[:n], pl[:n])
				st.insert_exec_len = n
				ok_pl: [32]u8 = {}
				okp := make_ok_payload(ok_pl[:], 1, 9, SERVER_STATUS_AUTOCOMMIT, 0)
				if !dts_send_packet(client, okp, 1) {
					st.err = .IO_Error
					return
				}
			} else {
				if !t24_send_select_result(client, st.select_kind, st) {
					st.err = .IO_Error
					return
				}
			}
		case 0x19:
			st.close_count += 1
		case:
			st.err = .Protocol_Error
			return
		}
	}
}

@(test)
test_exec_params_and_struct_queries :: proc(t: ^testing.T) {
	listen, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil, "listen")
	if lerr != nil {
		return
	}
	defer net.close(listen)
	ep, eperr := net.bound_endpoint(listen)
	testing.expect(t, eperr == nil, "bound endpoint")
	if eperr != nil {
		return
	}
	st := T24_Prepared_Server{listen = listen}
	worker := thread.create_and_start_with_data(cast(rawptr)&st, t24_prepared_worker)
	testing.expect(t, worker != nil, "worker")
	if worker == nil {
		return
	}
	joined := false
	defer {
		if !joined {
			thread.join(worker)
		}
		thread.destroy(worker)
	}
	conn, cerr := connect("127.0.0.1", ep.port, Client_Config{user = "u", password = "p"})
	testing.expect_value(t, cerr, Error.None)
	if conn == nil {
		return
	}
	injected: Query_Param = "x'); DROP TABLE t; --"
	null_param: Query_Param = nil
	okp, eerr := exec_params(conn, "INSERT INTO t (a, b) VALUES (?, ?)", injected, null_param)
	testing.expect_value(t, eerr, Error.None)
	testing.expect_value(t, okp.affected_rows, u64(1))
	testing.expect_value(t, okp.last_insert_id, u64(9))

	id_param: Query_Param = i64(7)
	params := [1]Query_Param{id_param}
	rows, aerr := query_all_struct(Query_Row, conn, "SELECT ROWS1", params[:])
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].id, i64(1))
		testing.expect_value(t, rows[0].name, "alice")
		tag, tok := rows[0].tag.?
		testing.expect(t, tok && tag == "tag1", "query_all maybe")
		testing.expect_value(t, rows[0].score, f64(3.5))
	}
	struct_values_destroy(Query_Row, rows, context.allocator)

	one, oerr := query_one_struct(Query_Row, conn, "SELECT ROWS1", params[:])
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, one.name, "alice")
	struct_value_destroy(Query_Row, &one, context.allocator)

	_, nerr := query_one_struct(Query_Row, conn, "SELECT NONE", params[:])
	testing.expect_value(t, nerr, Error.No_Rows)

	_, two_err := query_one_struct(Query_Row, conn, "SELECT TWO", params[:])
	testing.expect_value(t, two_err, Error.Too_Many_Rows)

	close(conn)
	thread.join(worker)
	joined = true
	testing.expect_value(t, st.err, Error.None)
	testing.expect(t, st.got_quit, "quit")
	testing.expect_value(t, string(st.first_sql[:st.first_sql_len]), "INSERT INTO t (a, b) VALUES (?, ?)")
	testing.expect_value(t, st.close_count, 5)
	found := false
	needle := "x'); DROP TABLE t; --"
	for i in 0 ..< st.insert_exec_len - len(needle) + 1 {
		if string(st.insert_exec[i:i + len(needle)]) == needle {
			found = true
			break
		}
	}
	testing.expect(t, found, "param bytes kept out of SQL text")
}
