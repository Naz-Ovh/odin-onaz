// Tests for sanitization, bound params, Struct_Plan scanning and savepoints.
package sqlite

import "core:testing"

@(private)
scan_test_row_count :: proc(t: ^testing.T, db: ^DB, sql: string) -> i64 {
	st, perr := prepare(db, sql, db.allocator)
	testing.expect_value(t, perr, Error.None)
	defer stmt_finalize(&st)
	res, serr := step(&st)
	testing.expect_value(t, serr, Error.None)
	if res != .Row {
		return -1
	}
	return column_i64(&st, 0)
}

@(test)
test_sanitize_quote_ident_literal :: proc(t: ^testing.T) {
	buf: [64]u8
	n, err := quote_ident_into(buf[:], "a\"b")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "\"a\"\"b\"")
	_, err = quote_ident_into(buf[:], "")
	testing.expect_value(t, err, Error.Invalid_Identifier)
	_, err = quote_ident_into(buf[:], "a\x00b")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	_, err = quote_ident_into(buf[:2], "abc")
	testing.expect(t, err != Error.None, "small ident buffer rejects")
	n, err = quote_literal_into(buf[:], "it's")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "'it''s'")
	n, err = quote_literal_into(buf[:], "")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, string(buf[:n]), "''")
	_, err = quote_literal_into(buf[:], "a\x00b")
	testing.expect_value(t, err, Error.Null_Byte_In_SQL)
	qi, qerr := quote_ident("x\"y", context.allocator)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, qi, "\"x\"\"y\"")
	delete(qi, context.allocator)
	ql, lerr := quote_literal("a'b", context.allocator)
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, ql, "'a''b'")
	delete(ql, context.allocator)
}

@(test)
test_params_and_struct_scan_basic :: proc(t: ^testing.T) {
	db: DB
	testing.expect_value(t, db_open_memory_rw(&db), Error.None)
	defer _ = db_close(&db)
	testing.expect_value(t, exec(&db, "CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT, qty INTEGER, price REAL, ok INTEGER, raw BLOB)"), Error.None)
	bad := "x'); DROP TABLE items;--"
	blob := [3]u8{1, 2, 3}
	testing.expect_value(t, exec_params(&db, "INSERT INTO items VALUES (?, ?, ?, ?, ?, ?)",
		i64(1), bad, i64(7), f64(2.5), i64(1), blob[:]), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO items VALUES (?, ?, ?, ?, ?, ?)",
		i64(2), "bob", nil, f64(3.5), i64(0), nil), Error.None)
	testing.expect_value(t, scan_test_row_count(t, &db, "SELECT COUNT(*) FROM items"), 2)
	params := []Param{i64(1)}
	rows, err := query_all_struct(Item_Row, &db,
		"SELECT id, name, qty, price, ok, raw FROM items WHERE id = ? ORDER BY id",
		params, Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].id, i64(1))
		testing.expect_value(t, rows[0].name, bad)
		testing.expect_value(t, rows[0].qty, Maybe(i64)(7))
		testing.expect_value(t, rows[0].price, 2.5)
		testing.expect_value(t, rows[0].ok, true)
		testing.expect_value(t, len(rows[0].raw), 3)
	}
	scan_test_free_items(rows)
	one, oerr := query_one_struct(Item_Row, &db,
		"SELECT id, name, qty, price, ok, raw FROM items WHERE id = ?", params,
		Scan_Options{strict_columns = true}, context.allocator)
	testing.expect_value(t, oerr, Error.None)
	testing.expect_value(t, one.name, bad)
	scan_test_free_item(&one)
	_, oerr = query_one_struct(Item_Row, &db,
		"SELECT id, name, qty, price, ok, raw FROM items WHERE id = ?", []Param{i64(99)},
		Scan_Options{}, context.allocator)
	testing.expect_value(t, oerr, Error.No_Rows)
	_, oerr = query_one_struct(Id_Row, &db, "SELECT id FROM items", nil,
		Scan_Options{}, context.allocator)
	testing.expect_value(t, oerr, Error.Too_Many_Rows)
}

Id_Row :: struct {
	id: i64,
}

Item_Row :: struct {
	id:    i64,
	name:  string,
	qty:   Maybe(i64),
	price: f64,
	ok:    bool,
	raw:   []u8,
}

@(private)
scan_test_free_item :: proc(item: ^Item_Row) {
	delete(transmute([]u8)item.name)
	delete(item.raw)
	item^ = {}
}

@(private)
scan_test_free_items :: proc(items: []Item_Row) {
	for &item in items {
		scan_test_free_item(&item)
	}
	delete(items)
}

@(test)
test_struct_scan_validation_and_borrowed :: proc(t: ^testing.T) {
	db: DB
	testing.expect_value(t, db_open_memory_rw(&db), Error.None)
	defer _ = db_close(&db)
	testing.expect_value(t, exec(&db, "CREATE TABLE v(x INTEGER, s TEXT, b BLOB, z INTEGER)"), Error.None)
	narrow: Integer_Row
	st, perr := prepare(&db, "SELECT 300 AS x", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr := struct_plan_build(Integer_Row, &st, Scan_Options{}, context.allocator)
	testing.expect_value(t, berr, Error.None)
	res, serr := step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, res, Step_Result.Row)
	testing.expect_value(t, scan_stmt_borrowed(&plan, &st, &narrow), Error.Integer_Overflow)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	null_row: Integer_Row
	st, perr = prepare(&db, "SELECT NULL AS x", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Integer_Row, &st, Scan_Options{}, context.allocator)
	testing.expect_value(t, berr, Error.None)
	res, serr = step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, scan_stmt_borrowed(&plan, &st, &null_row), Error.Null_Into_Non_Null)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	st, perr = prepare(&db, "SELECT 'abc' AS x", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Integer_Row, &st, Scan_Options{}, context.allocator)
	testing.expect_value(t, berr, Error.None)
	res, serr = step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, scan_stmt_borrowed(&plan, &st, &narrow), Error.Type_Mismatch)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	bad_utf8 := []u8{0xff, 0xfe}
	blob2 := []u8{9, 8}
	testing.expect_value(t, exec_params(&db, "INSERT INTO v(x, s, b) VALUES (1, ?, ?)",
		bytes_as_string(bad_utf8), blob2), Error.None)
	st, perr = prepare(&db, "SELECT x, s, b FROM v", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Text_Blob_Row, &st, Scan_Options{validate_utf8 = true}, context.allocator)
	testing.expect_value(t, berr, Error.None)
	res, serr = step(&st)
	testing.expect_value(t, serr, Error.None)
	row: Text_Blob_Row
	testing.expect_value(t, scan_stmt_borrowed(&plan, &st, &row), Error.Invalid_UTF8)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	testing.expect_value(t, exec_params(&db, "INSERT INTO v(x, s, b) VALUES (2, 'hello', ?)", []u8{4, 5}), Error.None)
	st, perr = prepare(&db, "SELECT x, s, b FROM v ORDER BY x DESC", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Text_Blob_Row, &st, Scan_Options{validate_utf8 = true}, context.allocator)
	testing.expect_value(t, berr, Error.None)
	res, serr = step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, scan_stmt_borrowed(&plan, &st, &row), Error.None)
	testing.expect_value(t, row.s, "hello")
	testing.expect_value(t, len(row.b), 2)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	st, perr = prepare(&db, "SELECT x FROM v", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Text_Blob_Row, &st, Scan_Options{strict_columns = true}, context.allocator)
	testing.expect_value(t, berr, Error.Missing_Column)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
	st, perr = prepare(&db, "SELECT x, s, b, z FROM v", db.allocator)
	testing.expect_value(t, perr, Error.None)
	plan, berr = struct_plan_build(Text_Blob_Row, &st, Scan_Options{strict_columns = true}, context.allocator)
	testing.expect_value(t, berr, Error.Unknown_Column)
	struct_plan_destroy(&plan)
	stmt_finalize(&st)
}

Integer_Row :: struct {
	x: i8,
}

Text_Blob_Row :: struct {
	x: i64,
	s: string,
	b: []u8,
}

@(test)
test_savepoints_sql_and_helpers :: proc(t: ^testing.T) {
	db: DB
	testing.expect_value(t, db_open_memory_rw(&db), Error.None)
	defer _ = db_close(&db)
	testing.expect_value(t, exec(&db, "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)"), Error.None)
	testing.expect_value(t, tx_begin(&db), Error.None)
	testing.expect_value(t, tx_begin(&db), Error.Tx_Already_Active)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (1, 'a')"), Error.None)
	testing.expect_value(t, tx_savepoint(&db, "s1"), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (2, 'b')"), Error.None)
	testing.expect_value(t, tx_savepoint(&db, "s2"), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (3, 'c')"), Error.None)
	testing.expect_value(t, tx_rollback_to(&db, "s1"), Error.None)
	testing.expect_value(t, scan_test_row_count(t, &db, "SELECT COUNT(*) FROM t"), 1)
	testing.expect_value(t, tx_release(&db, "s2"), Error.Unknown_Savepoint)
	testing.expect_value(t, tx_release(&db, "s1"), Error.None)
	testing.expect_value(t, tx_commit(&db), Error.None)
	testing.expect_value(t, scan_test_row_count(t, &db, "SELECT COUNT(*) FROM t"), 1)
	testing.expect_value(t, tx_commit(&db), Error.Tx_Not_Active)
	testing.expect_value(t, tx_rollback(&db), Error.Tx_Not_Active)
	testing.expect_value(t, exec(&db, "SAVEPOINT outer_sp"), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (10, 'x')"), Error.None)
	testing.expect_value(t, exec(&db, "SAVEPOINT inner_sp"), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (11, 'y')"), Error.None)
	testing.expect_value(t, exec(&db, "ROLLBACK TO SAVEPOINT inner_sp"), Error.None)
	testing.expect_value(t, exec_params(&db, "INSERT INTO t VALUES (12, 'z')"), Error.None)
	testing.expect_value(t, exec(&db, "RELEASE SAVEPOINT inner_sp"), Error.None)
	testing.expect_value(t, exec(&db, "RELEASE outer_sp"), Error.None)
	testing.expect_value(t, scan_test_row_count(t, &db, "SELECT COUNT(*) FROM t"), 3)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec_db_nested_savepoint(&db), Error.None)
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	testing.expect_value(t, scan_test_row_count(t, &db, "SELECT COUNT(*) FROM t WHERE id = 20"), 1)
	testing.expect_value(t, exec(&db, "ROLLBACK TO SAVEPOINT nope"), Error.Tx_Not_Active)
}

@(private, require_results)
exec_db_nested_savepoint :: proc(db: ^DB) -> Error {
	if err := exec(db, "SAVEPOINT sp"); err != .None {
		return err
	}
	if err := exec_params(db, "INSERT INTO t VALUES (20, 'keep')"); err != .None {
		return err
	}
	if err := exec(db, "SAVEPOINT sp2"); err != .None {
		return err
	}
	if err := exec_params(db, "INSERT INTO t VALUES (21, 'drop')"); err != .None {
		return err
	}
	if err := exec(db, "ROLLBACK TO SAVEPOINT sp2"); err != .None {
		return err
	}
	return exec(db, "RELEASE SAVEPOINT sp2")
}

@(test)
test_savepoint_catalog_rollback :: proc(t: ^testing.T) {
	db: DB
	testing.expect_value(t, db_open_memory_rw(&db), Error.None)
	defer _ = db_close(&db)
	testing.expect_value(t, exec(&db, "CREATE TABLE base(id INTEGER PRIMARY KEY)"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&db, "SAVEPOINT ddl_sp"), Error.None)
	testing.expect_value(t, exec(&db, "CREATE TABLE temp_tbl(id INTEGER)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO temp_tbl VALUES (1)"), Error.None)
	testing.expect_value(t, exec(&db, "ROLLBACK TO ddl_sp"), Error.None)
	st, perr := prepare(&db, "SELECT * FROM temp_tbl", db.allocator)
	if perr == .None {
		stmt_finalize(&st)
		testing.expect(t, false, "rolled-back table must not exist")
	}
	testing.expect_value(t, exec(&db, "RELEASE ddl_sp"), Error.None)
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
}
