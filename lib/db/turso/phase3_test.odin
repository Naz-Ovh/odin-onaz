// Phase 3 tests for nested savepoints and O(log N) rowid point lookup.
package turso

import "core:testing"

@(private)
_p3_count :: proc(t: ^testing.T, c: ^Conn, sql: string) -> i64 {
	rows, err := query_all(c, sql)
	if err != .None {
		testing.expectf(t, false, "%s: %v", sql, err)
		return -1
	}
	defer rows_destroy(rows, context.allocator)
	if len(rows) == 0 || len(rows[0].values) == 0 {
		return -1
	}
	return rows[0].values[0].i
}

@(test)
test_savepoints_sql_nested_and_rollback :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec(&c, "CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (1, 'a')"), Error.None)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (2, 'b')"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT s1"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (3, 'c')"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT s2"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (4, 'd')"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t WHERE id <= 4"), i64(4))
	testing.expect_value(t, exec(&c, "ROLLBACK TRANSACTION TO SAVEPOINT s1"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(2))
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (5, 'e')"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK TO s1"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(2))
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (6, 'f')"), Error.None)
	testing.expect_value(t, exec(&c, "RELEASE SAVEPOINT s1"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (7, 'g')"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(1))
	testing.expect_value(t, _p3_count(t, &c, "SELECT v FROM t WHERE id = 1"), i64(0))

	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT \"A\""), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (8, 'h')"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT b"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (9, 'i')"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK TO a"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t WHERE id IN (8, 9)"), i64(0))
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (10, 'j')"), Error.None)
	testing.expect_value(t, exec(&c, "RELEASE a"), Error.None)
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t WHERE id = 10"), i64(1))
}

@(test)
test_savepoints_implicit_txn_and_errors :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec(&c, "CREATE TABLE t(id INTEGER PRIMARY KEY)"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT sp"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (1)"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK TO sp"), Error.None)
	testing.expect_value(t, exec(&c, "RELEASE sp"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(0))
	testing.expect_value(t, exec(&c, "SAVEPOINT sp2"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (2)"), Error.None)
	testing.expect_value(t, exec(&c, "RELEASE sp2"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(1))

	testing.expect_value(t, exec(&c, "ROLLBACK TO missing"), Error.No_Such_Savepoint)
	testing.expect_value(t, exec(&c, "RELEASE missing"), Error.No_Such_Savepoint)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT x"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK TO nope"), Error.No_Such_Savepoint)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (3)"), Error.None)
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(2))
	testing.expect_value(t, exec(&c, "ROLLBACK"), Error.Tx_Not_Active)
}

@(test)
test_savepoints_ddl_catalog_rollback :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec(&c, "CREATE TABLE keep(id INTEGER PRIMARY KEY, v TEXT)"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO keep VALUES (1, 'one')"), Error.None)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO keep VALUES (2, 'two')"), Error.None)
	testing.expect_value(t, exec(&c, "SAVEPOINT s"), Error.None)
	testing.expect_value(t, exec(&c, "CREATE TABLE gone(id INTEGER PRIMARY KEY)"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO gone VALUES (7)"), Error.None)
	testing.expect_value(t, exec(&c, "DROP TABLE keep"), Error.None)
	testing.expect_value(t, exec(&c, "ROLLBACK TO s"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM keep"), i64(2))
	_, gone_exists := catalog_lookup(&c.catalog, "gone")
	testing.expect(t, !gone_exists, "created table must be gone after rollback")
	testing.expect_value(t, exec(&c, "CREATE TABLE after_rb(id INTEGER PRIMARY KEY)"), Error.None)
	testing.expect_value(t, exec(&c, "RELEASE s"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO after_rb VALUES (9)"), Error.None)
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)
	_, after_exists := catalog_lookup(&c.catalog, "after_rb")
	testing.expect(t, after_exists, "released table must survive")
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM after_rb"), i64(1))
	testing.expect_value(t, exec(&c, "DROP TABLE after_rb"), Error.None)
}

@(test)
test_savepoints_direct_helpers :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec(&c, "CREATE TABLE t(id INTEGER PRIMARY KEY, v INTEGER)"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (1, 10)"), Error.None)
	testing.expect_value(t, tx_begin(&c), Error.None)
	testing.expect_value(t, tx_savepoint(&c, "a"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (2, 20)"), Error.None)
	testing.expect_value(t, tx_savepoint(&c, "b"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (3, 30)"), Error.None)
	testing.expect_value(t, tx_rollback_to(&c, "missing"), Error.No_Such_Savepoint)
	testing.expect_value(t, tx_savepoint(&c, ""), Error.Invalid_Argument)
	testing.expect_value(t, tx_rollback_to(&c, "a"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(1))
	testing.expect_value(t, tx_release(&c, "a"), Error.None)
	testing.expect_value(t, tx_commit(&c), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(1))

	testing.expect_value(t, tx_savepoint(&c, "root"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (3, 30)"), Error.None)
	testing.expect_value(t, tx_release(&c, "root"), Error.None)
	testing.expect_value(t, _p3_count(t, &c, "SELECT COUNT(*) FROM t"), i64(2))
	testing.expect_value(t, tx_begin(&c), Error.None)
	testing.expect_value(t, tx_rollback(&c), Error.None)
}

@(test)
test_point_seek_and_prepared_reuse :: proc(t: ^testing.T) {
	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec(&c, "CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT, v INTEGER)"), Error.None)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	ins, perr := prepare(&c, "INSERT INTO items(id, name, v) VALUES (?, ?, ?)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		for i in 1 ..= 200 {
			testing.expect_value(t, bind_i64(&ins, 1, i64(i)), Error.None)
			testing.expect_value(t, bind_text(&ins, 2, "row"), Error.None)
			testing.expect_value(t, bind_i64(&ins, 3, i64(i * 10)), Error.None)
			res, serr := step(&ins)
			testing.expect(t, serr == .None && res == .Done, "insert step")
			stmt_reset(&ins)
		}
		stmt_finalize(&ins)
	}
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)

	sel, qerr := prepare(&c, "SELECT name, v FROM items WHERE id = ?")
	testing.expect_value(t, qerr, Error.None)
	if qerr == .None {
		ids := [2]i64{1, 150}
		for id in ids {
			testing.expect_value(t, bind_i64(&sel, 1, id), Error.None)
			res, serr := step(&sel)
			testing.expect(t, serr == .None && res == .Row, "point row")
			testing.expect_value(t, column_text(&sel, 0), "row")
			testing.expect_value(t, column_i64(&sel, 1), id * 10)
			res2, serr2 := step(&sel)
			testing.expect(t, serr2 == .None && res2 == .Done, "point done")
			stmt_reset(&sel)
		}
		testing.expect_value(t, bind_i64(&sel, 1, 999), Error.None)
		res, serr := step(&sel)
		testing.expect(t, serr == .None && res == .Done, "missing row")
		stmt_reset(&sel)
		testing.expect_value(t, bind_null(&sel, 1), Error.None)
		res, serr = step(&sel)
		testing.expect(t, serr == .None && res == .Done, "null row")
		stmt_reset(&sel)
		stmt_finalize(&sel)
	}

	rows, rerr := query_all(&c, "SELECT v FROM items WHERE rowid = 42")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(420))
	}
	rows_destroy(rows, context.allocator)
	rows, rerr = query_all(&c, "SELECT v FROM items WHERE id = 5 AND v > 0")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	rows_destroy(rows, context.allocator)
	rows, rerr = query_all(&c, "SELECT id FROM items WHERE id = 1 OR id = 2 ORDER BY id")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(rows), 2)
	rows_destroy(rows, context.allocator)
	rows, rerr = query_all(&c, "SELECT v FROM items AS it WHERE it.id = 7")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&c, "INSERT INTO items VALUES (-5, 'neg', 55)"), Error.None)
	rows, rerr = query_all(&c, "SELECT v FROM items WHERE id = -5")
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(55))
	}
	rows_destroy(rows, context.allocator)
}
