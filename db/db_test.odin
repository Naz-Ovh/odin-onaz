// Cross-driver db package tests: portable SQL, transactions, scanning and safety.
package db

import "core:strings"
import "core:testing"
import postgres "onaz:db/postgres"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

Item_Row :: struct {
	id:      i64           `db:"id"`,
	name:    string        `db:"name"`,
	score:   f64           `db:"score"`,
	active:  bool          `db:"active"`,
	note:    Maybe(string) `db:"note"`,
	data:    []u8          `db:"data"`,
	ignored: string        `db:"-"`,
}

Placeholder_Row :: struct {
	lit: string `db:"lit"`,
	v:   string `db:"v"`,
}

Null_Name_Row :: struct {
	name: string `db:"name"`,
}

I8_Row :: struct {
	v: i8 `db:"v"`,
}

I64_Row :: struct {
	v: i64 `db:"v"`,
}

INSERT_ITEM_SQL :: "INSERT INTO items (id, name, score, active, note, data) VALUES (?, ?, ?, ?, ?, ?)"
CREATE_ITEMS_SQL :: "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, score REAL, active INTEGER, note TEXT, data BLOB)"

@(private)
test_insert_item :: proc(
	t: ^testing.T,
	c: Conn,
	id: i64,
	name: string,
	score: f64,
	active: bool,
	has_note: bool,
	note: string,
	data: []u8,
) {
	note_p := Param(nil)
	if has_note {
		note_p = note
	}
	res, err := exec_params(
		c,
		INSERT_ITEM_SQL,
		Param(id),
		Param(name),
		Param(score),
		Param(active),
		note_p,
		Param(data),
	)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.rows_affected, i64(1))
}

@(private)
test_find_item :: proc(t: ^testing.T, c: Conn, id: i64, expect_found: bool) {
	param := Param(id)
	item, err := query_one_struct(
		Item_Row,
		c,
		"SELECT id, name, score, active, note, data FROM items WHERE id = ?",
		[]Param{param},
		Scan_Options{strict_columns = true, validate_utf8 = true},
		context.allocator,
	)
	if expect_found {
		testing.expect_value(t, err, Error.None)
		if err == .None {
			testing.expect_value(t, item.id, id)
			free_owned_struct(Item_Row, &item, context.allocator)
		}
	} else {
		testing.expect_value(t, err, Error.No_Rows)
	}
}

@(private)
test_wt_ok_cb :: proc(tx: ^Tx, user_data: rawptr) -> Error {
	_ = user_data
	data := [2]u8{7, 8}
	_, err := exec_params(
		tx.conn,
		INSERT_ITEM_SQL,
		Param(i64(8)),
		Param(string("tx-ok")),
		Param(f64(0.5)),
		Param(false),
		Param(nil),
		Param(data[:]),
	)
	return err
}

@(private)
test_wt_fail_cb :: proc(tx: ^Tx, user_data: rawptr) -> Error {
	_ = user_data
	data := [2]u8{9, 9}
	_, err := exec_params(
		tx.conn,
		INSERT_ITEM_SQL,
		Param(i64(9)),
		Param(string("tx-fail")),
		Param(f64(0.25)),
		Param(true),
		Param(nil),
		Param(data[:]),
	)
	if err != .None {
		return err
	}
	return .Invalid_Argument
}

@(private)
suite_seed_and_query_all :: proc(t: ^testing.T, c: Conn) {
	testing.expect_value(t, exec(c, CREATE_ITEMS_SQL), Error.None)
	d1 := [3]u8{1, 2, 3}
	test_insert_item(t, c, 1, "alice", 1.5, true, true, "note-1", d1[:])
	injection :: "'; DROP TABLE items; --"
	d2 := [2]u8{0xDE, 0xAD}
	test_insert_item(t, c, 2, injection, -2.25, false, false, "", d2[:])

	opts := Scan_Options{strict_columns = true, validate_utf8 = true}
	rows, qerr := query_all_struct(
		Item_Row, c, "SELECT id, name, score, active, note, data FROM items",
		nil, opts, context.allocator)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 2)
	if len(rows) == 2 {
		testing.expect_value(t, rows[0].id, i64(1))
		testing.expect_value(t, rows[0].name, "alice")
		testing.expect_value(t, rows[0].score, f64(1.5))
		testing.expect_value(t, rows[0].active, true)
		if note, ok := rows[0].note.?; ok {
			testing.expect_value(t, note, "note-1")
		} else {
			testing.expect(t, false, "row 0 note present")
		}
		testing.expect_value(t, len(rows[0].data), 3)
		testing.expect_value(t, rows[0].data[2], u8(3))
		testing.expect_value(t, rows[1].id, i64(2))
		testing.expect_value(t, rows[1].name, injection)
		testing.expect_value(t, rows[1].score, f64(-2.25))
		testing.expect_value(t, rows[1].active, false)
		testing.expect(t, rows[1].note == nil, "row 1 note null")
		testing.expect_value(t, len(rows[1].data), 2)
		testing.expect_value(t, rows[1].data[0], u8(0xDE))
	}
	free_owned_structs(Item_Row, rows, context.allocator)

	payload := "a'b?c"
	p_param := Param(payload)
	p_rows, p_err := query_all_struct(
		Placeholder_Row, c, "SELECT '?' AS lit, ? AS v /* ? */ -- ?",
		[]Param{p_param}, opts, context.allocator)
	testing.expect_value(t, p_err, Error.None)
	if len(p_rows) == 1 {
		testing.expect_value(t, p_rows[0].lit, "?")
		testing.expect_value(t, p_rows[0].v, payload)
	}
	free_owned_structs(Placeholder_Row, p_rows, context.allocator)
}

@(private)
suite_one_and_validation :: proc(t: ^testing.T, c: Conn) {
	opts := Scan_Options{strict_columns = true, validate_utf8 = true}
	id1 := Param(i64(1))
	one, oerr := query_one_struct(
		Item_Row, c,
		"SELECT id, name, score, active, note, data FROM items WHERE id = ?",
		[]Param{id1}, opts, context.allocator)
	testing.expect_value(t, oerr, Error.None)
	if oerr == .None {
		testing.expect_value(t, one.id, i64(1))
		testing.expect_value(t, one.name, "alice")
		free_owned_struct(Item_Row, &one, context.allocator)
	}
	id99 := Param(i64(99))
	_, nerr := query_one_struct(
		Item_Row, c,
		"SELECT id, name, score, active, note, data FROM items WHERE id = ?",
		[]Param{id99}, opts, context.allocator)
	testing.expect_value(t, nerr, Error.No_Rows)
	_, merr := query_one_struct(
		Item_Row, c, "SELECT id, name, score, active, note, data FROM items",
		nil, opts, context.allocator)
	testing.expect_value(t, merr, Error.Too_Many_Rows)

	_, null_err := query_all_struct(Null_Name_Row, c, "SELECT NULL AS name", nil, opts, context.allocator)
	testing.expect_value(t, null_err, Error.Null_Into_Non_Null)
	_, ovf_err := query_all_struct(I8_Row, c, "SELECT 300 AS v", nil, opts, context.allocator)
	testing.expect_value(t, ovf_err, Error.Integer_Overflow)
	_, type_err := query_all_struct(I64_Row, c, "SELECT 'abc' AS v", nil, opts, context.allocator)
	testing.expect_value(t, type_err, Error.Type_Mismatch)
}

@(private)
suite_transactions :: proc(t: ^testing.T, c: Conn) {
	d1 := [3]u8{1, 2, 3}
	tx, berr := tx_begin(c)
	testing.expect_value(t, berr, Error.None)
	testing.expect_value(t, tx.active, true)
	test_insert_item(t, c, 3, "rolled", 3.0, true, false, "", d1[:])
	testing.expect_value(t, tx_rollback(&tx), Error.None)
	testing.expect_value(t, tx.active, false)
	testing.expect_value(t, tx_commit(&tx), Error.Tx_Not_Active)
	test_find_item(t, c, 3, false)

	tx2, berr2 := tx_begin(c)
	testing.expect_value(t, berr2, Error.None)
	test_insert_item(t, c, 5, "sp-base", 5.0, true, false, "", d1[:])
	testing.expect_value(t, tx_savepoint(&tx2, "sp1"), Error.None)
	test_insert_item(t, c, 6, "sp-rolled", 6.0, true, false, "", d1[:])
	testing.expect_value(t, tx_rollback_to(&tx2, "sp1"), Error.None)
	test_insert_item(t, c, 7, "sp-kept", 7.0, true, false, "", d1[:])
	testing.expect_value(t, tx_release(&tx2, "sp1"), Error.None)
	testing.expect_value(t, tx_commit(&tx2), Error.None)
	test_find_item(t, c, 5, true)
	test_find_item(t, c, 6, false)
	test_find_item(t, c, 7, true)

	testing.expect_value(t, with_transaction(c, t, test_wt_ok_cb), Error.None)
	test_find_item(t, c, 8, true)
	testing.expect_value(t, with_transaction(c, t, test_wt_fail_cb), Error.Invalid_Argument)
	test_find_item(t, c, 9, false)
}

@(private)
suite_prepared_and_typed :: proc(t: ^testing.T, c: Conn) {
	st, perr := prepare(c, INSERT_ITEM_SQL)
	testing.expect_value(t, perr, Error.None)
	d10 := [2]u8{10, 11}
	prep_params := []Param{
		Param(i64(10)),
		Param(string("prepared")),
		Param(f64(2.5)),
		Param(true),
		Param(nil),
		Param(d10[:]),
	}
	testing.expect_value(t, bind_params(&st, prep_params), Error.None)
	step_res, serr := step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, step_res, Step_Result.Done)
	reset(&st)
	finalize(&st)
	test_find_item(t, c, 10, true)

	st2, perr2 := prepare(c, INSERT_ITEM_SQL)
	testing.expect_value(t, perr2, Error.None)
	d11 := [2]u8{12, 13}
	testing.expect_value(t, bind_i64(&st2, 1, 11), Error.None)
	testing.expect_value(t, bind_text(&st2, 2, "typed"), Error.None)
	testing.expect_value(t, bind_f64(&st2, 3, 3.5), Error.None)
	testing.expect_value(t, bind_bool(&st2, 4, true), Error.None)
	testing.expect_value(t, bind_null(&st2, 5), Error.None)
	testing.expect_value(t, bind_blob(&st2, 6, d11[:]), Error.None)
	step_res2, serr2 := step(&st2)
	testing.expect_value(t, serr2, Error.None)
	testing.expect_value(t, step_res2, Step_Result.Done)
	finalize(&st2)
	test_find_item(t, c, 11, true)
	testing.expect_value(t, ping(c), Error.None)
}

// run_cross_driver_suite exercises the same db procs against every driver.
@(private)
run_cross_driver_suite :: proc(t: ^testing.T, c: Conn) {
	suite_seed_and_query_all(t, c)
	suite_one_and_validation(t, c)
	suite_transactions(t, c)
	suite_prepared_and_typed(t, c)
}

@(test)
test_placeholder_translate_and_sanitize :: proc(t: ^testing.T) {
	src := "SELECT '?', \"a?b\", `c?d`, ?, 'it''s ?' /* ? /* ? */ */ -- ?\n, ?"
	expected := "SELECT '?', \"a?b\", `c?d`, $1, 'it''s ?' /* ? /* ? */ */ -- ?\n, $2"
	out, err := translate_placeholders_qmark_to_dollar(src, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, out, expected)
	delete(transmute([]u8)out, context.allocator)

	dsrc := "SELECT $1, '$2', \"$3\", `$4`, $10 -- $5\n"
	dexpected := "SELECT ?, '$2', \"$3\", `$4`, ? -- $5\n"
	dout, derr := translate_placeholders_dollar_to_qmark(dsrc, context.allocator)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, dout, dexpected)
	delete(transmute([]u8)dout, context.allocator)

	buf: [128]u8
	n, ierr := translate_placeholders_qmark_to_dollar_into(buf[:], src)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, string(buf[:n]), expected)
	_, small_err := translate_placeholders_qmark_to_dollar_into(buf[:4], src)
	testing.expect_value(t, small_err, Error.Output_Too_Small)

	drivers := []Driver{.Postgres, .MySQL, .SQLite, .Turso}
	for d in drivers {
		qbuf: [64]u8
		qn, qerr := quote_literal_into(d, qbuf[:], "O'Reilly")
		testing.expect_value(t, qerr, Error.None)
		testing.expect_value(t, string(qbuf[:qn]), "'O''Reilly'")
		_, e1 := quote_literal_into(d, qbuf[:], "bad\x00")
		testing.expect_value(t, e1, Error.Null_Byte_In_SQL)
		_, e2 := quote_literal_into(d, qbuf[:1], "abc")
		testing.expect_value(t, e2, Error.Output_Too_Small)
		_, e3 := quote_ident_into(d, qbuf[:], "")
		testing.expect_value(t, e3, Error.Invalid_Identifier)
		_, e4 := quote_ident_into(d, qbuf[:], "a\x00b")
		testing.expect_value(t, e4, Error.Null_Byte_In_SQL)
		_, e5 := quote_ident_into(d, qbuf[:1], "abc")
		testing.expect_value(t, e5, Error.Output_Too_Small)
	}

	iq: [64]u8
	in1, ie1 := quote_ident_into(.Postgres, iq[:], "a\"b")
	testing.expect_value(t, ie1, Error.None)
	testing.expect_value(t, string(iq[:in1]), "\"a\"\"b\"")
	in2, ie2 := quote_ident_into(.SQLite, iq[:], "a\"b")
	testing.expect_value(t, ie2, Error.None)
	testing.expect_value(t, string(iq[:in2]), "\"a\"\"b\"")
	in3, ie3 := quote_ident_into(.Turso, iq[:], "a\"b")
	testing.expect_value(t, ie3, Error.None)
	testing.expect_value(t, string(iq[:in3]), "\"a\"\"b\"")
	in4, ie4 := quote_ident_into(.MySQL, iq[:], "a`b")
	testing.expect_value(t, ie4, Error.None)
	testing.expect_value(t, string(iq[:in4]), "`a``b`")

	lq: [64]u8
	ln1, le1 := quote_literal_into(.MySQL, lq[:], "a\\b")
	testing.expect_value(t, le1, Error.None)
	testing.expect_value(t, string(lq[:ln1]), "'a\\\\b'")
	ln2, le2 := quote_literal_into(.Postgres, lq[:], "a\\b")
	testing.expect_value(t, le2, Error.None)
	testing.expect_value(t, string(lq[:ln2]), "'a\\b'")

	qs, qserr := quote_ident(.SQLite, "x\"y", context.allocator)
	testing.expect_value(t, qserr, Error.None)
	testing.expect_value(t, qs, "\"x\"\"y\"")
	delete(qs, context.allocator)
	ls, lserr := quote_literal(.Postgres, "it's", context.allocator)
	testing.expect_value(t, lserr, Error.None)
	testing.expect_value(t, ls, "'it''s'")
	delete(ls, context.allocator)
}

@(private)
test_embedded_low_tier :: proc(t: ^testing.T, c: Conn) {
	testing.expect_value(t, exec(c, CREATE_ITEMS_SQL), Error.None)
	d1 := [2]u8{4, 5}
	test_insert_item(t, c, 1, "one", 1.25, true, true, "n1", d1[:])
	test_insert_item(t, c, 2, "two", 2.5, false, false, "", d1[:])

	st, perr := prepare(c, "SELECT id, name, score, active, note, data FROM items")
	testing.expect_value(t, perr, Error.None)
	plan, berr := struct_plan_build(
		Item_Row,
		&st,
		Scan_Options{strict_columns = true, validate_utf8 = true},
		context.allocator,
	)
	testing.expect_value(t, berr, Error.None)
	count := 0
	for {
		res, serr := step(&st)
		testing.expect_value(t, serr, Error.None)
		if res == .Done {
			break
		}
		row := row_of(&st)
		testing.expect_value(t, row_column_count(row), 6)
		testing.expect_value(t, row_column_name(row, 0), "id")
		testing.expect_value(t, row_column_type(row, 0), Column_Type.Integer)
		item: Item_Row
		testing.expect_value(t, scan_row_borrowed(&plan, row, &item), Error.None)
		testing.expect_value(t, scan_row_owned(&plan, row, &item, context.allocator), Error.None)
		if count == 0 {
			testing.expect_value(t, row_i64(row, 0), i64(1))
			testing.expect_value(t, row_text(row, 1), "one")
			testing.expect_value(t, row_f64(row, 2), f64(1.25))
			testing.expect(t, !row_is_null(row, 4), "note present")
			testing.expect_value(t, len(row_blob(row, 5)), 2)
		} else {
			testing.expect_value(t, row_i64(row, 0), i64(2))
			testing.expect(t, row_is_null(row, 4), "note null")
		}
		testing.expect_value(t, item.id, i64(count + 1))
		free_owned_struct(Item_Row, &item, context.allocator)
		count += 1
	}
	testing.expect_value(t, count, 2)
	struct_plan_destroy(&plan)
	finalize(&st)
}

@(test)
test_sqlite_and_turso_cross_driver :: proc(t: ^testing.T) {
	{
		sqldb: sqlite.DB
		testing.expect_value(t, sqlite.db_open_memory_rw(&sqldb), sqlite.Error.None)
		c := Conn(&sqldb)
		run_cross_driver_suite(t, c)
		testing.expect_value(t, close(c), Error.None)
	}
	{
		sqldb: sqlite.DB
		testing.expect_value(t, sqlite.db_open_memory_rw(&sqldb), sqlite.Error.None)
		c := Conn(&sqldb)
		test_embedded_low_tier(t, c)
		testing.expect_value(t, close(c), Error.None)
	}
	{
		tconn: turso.Conn
		testing.expect_value(t, turso.open_memory_rw(&tconn), turso.Error.None)
		c := Conn(&tconn)
		run_cross_driver_suite(t, c)
		testing.expect_value(t, close(c), Error.None)
	}
	{
		tconn: turso.Conn
		testing.expect_value(t, turso.open_memory_rw(&tconn), turso.Error.None)
		c := Conn(&tconn)
		test_embedded_low_tier(t, c)
		testing.expect_value(t, close(c), Error.None)
	}
}

@(test)
test_postgres_mock_cross_driver :: proc(t: ^testing.T) {
	srv: Mock_PG_Server
	mock_pg_start(t, &srv)
	defer mock_pg_stop(&srv)
	conn: postgres.Conn
	if !mock_pg_connect(t, &srv, &conn) {
		return
	}
	c := Conn(&conn)
	defer {
		_ = close(c)
	}
	run_cross_driver_suite(t, c)
	log := string(srv.sql_log[:srv.sql_log_len])
	testing.expect(t, strings.contains(log, "SELECT '?' AS lit, $1 AS v /* ? */ -- ?"), "pg translated once")
	testing.expect(t, !strings.contains(log, "SELECT '?' AS lit, ? AS v"), "pg has no bare qmark")
	testing.expect(t, !strings.contains(log, "'; DROP TABLE items; --"), "pg injection stays out of SQL")
}

@(test)
test_mysql_mock_cross_driver :: proc(t: ^testing.T) {
	srv: Mock_MySQL_Server
	mock_mysql_start(t, &srv)
	defer mock_mysql_stop(&srv)
	conn, ok := mock_mysql_connect(t, &srv)
	if !ok {
		return
	}
	c := Conn(conn)
	defer {
		_ = close(c)
	}
	run_cross_driver_suite(t, c)
	log := string(srv.sql_log[:srv.sql_log_len])
	testing.expect(t, strings.contains(log, "SELECT '?' AS lit, ? AS v /* ? */ -- ?"), "mysql sql untouched")
	testing.expect(t, !strings.contains(log, "$1"), "mysql has no dollar rewrite")
	testing.expect(t, !strings.contains(log, "'; DROP TABLE items; --"), "mysql injection stays out of SQL")
}
