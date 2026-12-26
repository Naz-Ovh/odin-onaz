// Tests for Phase 2 SQL execution, WAL writer, transactions and struct scanning.
package turso

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
sqlw_text :: proc(m: Mem) -> string {
	if m.kind == .Text || m.kind == .Blob {
		return string(m.bytes)
	}
	return ""
}

@(private)
sqlw_cleanup :: proc(path: string) {
	_ = os.remove(path)
	buf: [512]u8
	suffixes := [4]string{"-wal", "-shm", "-journal", "-lock"}
	for suf in suffixes {
		if len(path) + len(suf) >= len(buf) {
			continue
		}
		copy(buf[:len(path)], path)
		copy(buf[len(path):], suf)
		_ = os.remove(string(buf[:len(path) + len(suf)]))
	}
}

@(private)
sqlw_python :: proc(t: ^testing.T, script: string, path: string) -> string {
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = []string{"python3", "-c", script, path}},
		context.allocator,
	)
	defer delete(stderr, context.allocator)
	if err != nil || !state.success {
		testing.expectf(t, false, "python failed: %v %s", err, string(stderr))
	}
	out, cerr := strings.clone(string(stdout), context.allocator)
	delete(stdout, context.allocator)
	if cerr != nil {
		return ""
	}
	return out
}

@(test)
test_sql_memory_crud_and_queries :: proc(t: ^testing.T) {
	c: Conn
	if err := open_memory_rw(&c); err != .None {
		testing.expectf(t, false, "open memory rw: %v", err)
		return
	}
	defer close(&c)
	testing.expect_value(
		t,
		exec(&c, "CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER, score REAL, data BLOB)"),
		Error.None,
	)
	testing.expect_value(
		t,
		exec(&c, "INSERT INTO users VALUES (1,'alice',30,9.5,X'0102'), (2,'bob',NULL,NULL,NULL)"),
		Error.None,
	)
	st, perr := prepare(&c, "INSERT INTO users(id, name, age) VALUES (?, ?, ?)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		testing.expect_value(t, bind_i64(&st, 1, 3), Error.None)
		testing.expect_value(t, bind_text(&st, 2, "carol"), Error.None)
		testing.expect_value(t, bind_i64(&st, 3, 41), Error.None)
		res, serr := step(&st)
		testing.expect(t, serr == .None && res == .Done, "insert step")
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec(&c, "INSERT INTO users(name, age) VALUES ('dave', 25)"), Error.None)
	st2, p2 := prepare(&c, "SELECT id, name, age, score, data FROM users WHERE age IS NOT NULL ORDER BY age DESC LIMIT 3 OFFSET 1")
	testing.expect_value(t, p2, Error.None)
	if p2 == .None {
		testing.expect_value(t, column_count(&st2), 5)
		testing.expect_value(t, column_name(&st2, 1), "name")
		count := 0
		for {
			res, serr := step(&st2)
			testing.expect_value(t, serr, Error.None)
			if res == .Done { break }
			count += 1
			if count == 1 {
				testing.expect_value(t, column_i64(&st2, 0), i64(1))
				testing.expect_value(t, column_text(&st2, 1), "alice")
			}
		}
		testing.expect_value(t, count, 2)
		stmt_reset(&st2)
		stmt_finalize(&st2)
	}
	testing.expect_value(t, exec(&c, "UPDATE users SET age = age + 1 WHERE id = 2"), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM users WHERE id = 1"), Error.None)
	rows, qerr := query_all(&c, "SELECT id, name, age FROM users ORDER BY id")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 3)
	if len(rows) == 3 {
		testing.expect_value(t, rows[0].values[0].i, i64(2))
		testing.expect_value(t, sqlw_text(rows[0].values[1]), "bob")
		testing.expect_value(t, rows[0].values[2].kind, Mem_Kind.Null)
	}
	rows_destroy(rows, context.allocator)
	_sqlw_test_orders_agg_tx(t, &c)

}

@(test)
test_sql_file_wal_interop_and_checkpoint :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-basic-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/basic.db", dir)
	defer delete(path, context.allocator)
	sqlw_cleanup(path)
	defer sqlw_cleanup(path)
	c: Conn
	if err := open_file_rw(&c, path); err != .None {
		testing.expectf(t, false, "open file rw: %v", err)
		return
	}
	testing.expect_value(t, exec(&c, "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT, v REAL)"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO t VALUES (1, 'a', 1.5), (2, NULL, NULL)"), Error.None)
	testing.expect_value(t, exec_params(&c, "INSERT INTO t(name, v) VALUES (?, ?)", "auto", 3.25), Error.None)
	testing.expect(t, wal_frame_count(&c) > 0, "wal frames written")
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute('PRAGMA integrity_check').fetchall()
assert ic == [('ok',)], ic
rows = con.execute('SELECT id, name, v FROM t ORDER BY id').fetchall()
assert rows == [(1, 'a', 1.5), (2, None, None), (3, 'auto', 3.25)], rows
print('OK')
`
	out := sqlw_python(t, script, path)
	testing.expect_value(t, strings.trim_space(out), "OK")
	delete(out, context.allocator)
	testing.expect_value(t, wal_checkpoint(&c), Error.None)
	testing.expect_value(t, wal_frame_count(&c), 0)
	out = sqlw_python(t, script, path)
	testing.expect_value(t, strings.trim_space(out), "OK")
	delete(out, context.allocator)
	close(&c)
}

@(test)
test_sql_large_btree_overflow_and_mutation_interop :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-large-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/large.db", dir)
	defer delete(path, context.allocator)
	sqlw_cleanup(path)
	defer sqlw_cleanup(path)
	c: Conn
	if err := open_file_rw(&c, path); err != .None {
		testing.expectf(t, false, "open large: %v", err)
		return
	}
	testing.expect_value(t, exec(&c, "CREATE TABLE big(id INTEGER PRIMARY KEY, payload TEXT)"), Error.None)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	st, perr := prepare(&c, "INSERT INTO big(id, payload) VALUES (?, ?)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		buf := make([]u8, 2200, context.allocator)
		defer delete(buf, context.allocator)
		for i in 0 ..< len(buf) { buf[i] = u8('A' + (i % 26)) }
		text := string(buf)
		for i in 1 ..= 520 {
			testing.expect_value(t, bind_i64(&st, 1, i64(i)), Error.None)
			testing.expect_value(t, bind_text(&st, 2, text), Error.None)
			_, serr := step(&st)
			if serr != .None {
				testing.expectf(t, false, "insert %d: %v", i, serr)
				break
			}
			stmt_reset(&st)
		}
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)
	rows, qerr := query_all(&c, "SELECT COUNT(*), MIN(id), MAX(id) FROM big")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(520))
		testing.expect_value(t, rows[0].values[1].i, i64(1))
		testing.expect_value(t, rows[0].values[2].i, i64(520))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&c, "CREATE TABLE ov(id INTEGER PRIMARY KEY, txt TEXT, b BLOB)"), Error.None)
	txt := make([]u8, 13000, context.allocator)
	defer delete(txt, context.allocator)
	blob := make([]u8, 13007, context.allocator)
	defer delete(blob, context.allocator)
	for i in 0 ..< len(txt) { txt[i] = u8('a' + (i % 26)) }
	for i in 0 ..< len(blob) { blob[i] = u8((i * 11 + 3) % 251) }
	testing.expect_value(t, exec_params(&c, "INSERT INTO ov VALUES (?, ?, ?)", i64(1), string(txt), blob), Error.None)
	testing.expect_value(t, exec(&c, "UPDATE ov SET txt = 'short' WHERE id = 1"), Error.None)
	testing.expect_value(t, exec(&c, "UPDATE big SET payload = 'updated' WHERE id = 250"), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM big WHERE id <= 20"), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM ov WHERE id = 1"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO ov VALUES (2, 'after', NULL)"), Error.None)
	testing.expect_value(t, exec(&c, "CREATE TABLE dropme(id INTEGER PRIMARY KEY, v TEXT)"), Error.None)
	testing.expect_value(t, exec(&c, "BEGIN"), Error.None)
	for i in 1 ..= 80 {
		if err := exec_params(&c, "INSERT INTO dropme VALUES (?, ?)", i64(i), "drop"); err != .None {
			testing.expect_value(t, err, Error.None)
			break
		}
	}
	testing.expect_value(t, exec(&c, "COMMIT"), Error.None)
	testing.expect_value(t, exec(&c, "DROP TABLE dropme"), Error.None)
	testing.expect_value(t, wal_checkpoint(&c), Error.None)
	close(&c)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute('PRAGMA integrity_check').fetchall()
assert ic == [('ok',)], ic
assert con.execute('SELECT COUNT(*), MIN(id), MAX(id) FROM big').fetchone() == (500, 21, 520)
assert con.execute('SELECT payload FROM big WHERE id = 250').fetchone() == ('updated',)
assert con.execute('SELECT id, txt, b FROM ov ORDER BY id').fetchall() == [(2, 'after', None)]
print('OK')
`
	out := sqlw_python(t, script, path)
	testing.expect_value(t, strings.trim_space(out), "OK")
	delete(out, context.allocator)
}

@(test)
test_sql_existing_sqlite_file_and_params_struct_scan :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-existing-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/existing.db", dir)
	defer delete(path, context.allocator)
	sqlw_cleanup(path)
	defer sqlw_cleanup(path)
	create := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute('PRAGMA page_size = 1024')
con.executescript("""
CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
INSERT INTO people VALUES (1, 'alice', 30), (2, 'bob', 41), (3, 'carol', 25), (4, 'dave', 50);
""")
con.commit()
con.close()
print('OK')
`
	out := sqlw_python(t, create, path)
	delete(out, context.allocator)
	c: Conn
	if err := open_file_rw(&c, path); err != .None {
		testing.expectf(t, false, "open existing rw: %v", err)
		return
	}
	bad := "x'); DROP TABLE people;--"
	testing.expect_value(t, exec_params(&c, "INSERT INTO people(id, name, age) VALUES (?, ?, ?)",
		i64(5), bad, i64(35)), Error.None)
	testing.expect_value(t, exec(&c, "UPDATE people SET age = age + 1 WHERE age >= 40"), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM people WHERE id = 3"), Error.None)
	sel, perr := prepare(&c, "SELECT id, name, age FROM people WHERE id = ?")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		plan, berr := struct_plan_build(People_Row, &sel, Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		testing.expect_value(t, bind_i64(&sel, 1, 5), Error.None)
		res, serr := step(&sel)
		testing.expect(t, serr == .None && res == .Row, "struct row step")
		row: People_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &sel, &row), Error.None)
		testing.expect_value(t, row.id, i64(5))
		testing.expect_value(t, row.name, bad)
		testing.expect_value(t, row.age, i64(35))
		stmt_reset(&sel)
		struct_plan_destroy(&plan)
		stmt_finalize(&sel)
	}
	rows, qerr := query_all_struct(People_Row, &c,
		"SELECT id, name, age FROM people ORDER BY id",
		nil, Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 4)
	if len(rows) == 4 {
		testing.expect_value(t, rows[0].id, i64(1))
		testing.expect_value(t, rows[0].name, "alice")
		testing.expect_value(t, rows[2].id, i64(4))
		testing.expect_value(t, rows[3].id, i64(5))
		testing.expect_value(t, rows[3].name, bad)
	}
	for &r in rows {
		delete(transmute([]u8)r.name, context.allocator)
	}
	delete(rows, context.allocator)
	one, oerr := query_one_struct(People_Row, &c,
		"SELECT id, name, age FROM people WHERE id = ?", []Param{i64(99)},
		Scan_Options{}, context.allocator)
	testing.expect_value(t, oerr, Error.No_Rows)
	_ = one
	_, oerr = query_one_struct(People_Row, &c, "SELECT id, name, age FROM people",
		nil, Scan_Options{}, context.allocator)
	testing.expect_value(t, oerr, Error.Too_Many_Rows)
	testing.expect_value(t, wal_checkpoint(&c), Error.None)
	close(&c)
	verify := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute('PRAGMA integrity_check').fetchall()
assert ic == [('ok',)], ic
rows = con.execute('SELECT id, name, age FROM people ORDER BY id').fetchall()
assert rows == [(1, 'alice', 30), (2, 'bob', 42), (4, 'dave', 51), (5, "x'); DROP TABLE people;--", 35)], rows
print('OK')
`
	out = sqlw_python(t, verify, path)
	testing.expect_value(t, strings.trim_space(out), "OK")
	delete(out, context.allocator)
}

People_Row :: struct {
	id:   i64,
	name: string,
	age:  i64,
}
@(test)
test_sql_sanitize_named_params_and_struct_validation :: proc(t: ^testing.T) {
	buf: [64]u8
	n, qerr := quote_ident_into(buf[:], "a\"b")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, string(buf[:n]), "\"a\"\"b\"")
	_, qerr = quote_ident_into(buf[:], "")
	testing.expect_value(t, qerr, Error.Invalid_Identifier)
	_, qerr = quote_ident_into(buf[:], "a\x00b")
	testing.expect_value(t, qerr, Error.Null_Byte_In_SQL)
	n, qerr = quote_literal_into(buf[:], "it's")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, string(buf[:n]), "'it''s'")
	_, qerr = quote_literal_into(buf[:], "a\x00b")
	testing.expect_value(t, qerr, Error.Null_Byte_In_SQL)
	qi, qi_err := quote_ident("x\"y", context.allocator)
	testing.expect_value(t, qi_err, Error.None)
	defer delete(qi, context.allocator)
	ql, ql_err := quote_literal("a'b", context.allocator)
	testing.expect_value(t, ql_err, Error.None)
	defer delete(ql, context.allocator)

	c: Conn
	testing.expect_value(t, open_memory_rw(&c), Error.None)
	defer close(&c)
	testing.expect_value(t, exec_params(&c, "CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT, qty INTEGER, raw BLOB)"), Error.None)
	bad := "x'); DROP TABLE items;--"
	blob := [3]u8{1, 2, 3}
	st, perr := prepare(&c, "INSERT INTO items(id, name, qty, raw) VALUES (:id, :name, :qty, :raw)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		id_idx := bind_parameter_index(&st, ":id")
		name_idx := bind_parameter_index(&st, "name")
		qty_idx := bind_parameter_index(&st, ":qty")
		raw_idx := bind_parameter_index(&st, ":raw")
		testing.expect(t, id_idx == 1 && name_idx == 2 && qty_idx == 3 && raw_idx == 4, "named slots")
		testing.expect_value(t, bind_i64(&st, id_idx, 1), Error.None)
		testing.expect_value(t, bind_text(&st, name_idx, bad), Error.None)
		testing.expect_value(t, bind_i64(&st, qty_idx, 7), Error.None)
		testing.expect_value(t, bind_blob(&st, raw_idx, blob[:]), Error.None)
		_, serr := step(&st)
		testing.expect_value(t, serr, Error.None)
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec_params(&c, "INSERT INTO items VALUES (2, 'bob', NULL, NULL)"), Error.None)

	_sqlw_test_scan_validation(t, &c, bad)


	// Multi-statement exec script and No_Such_Column error.
	testing.expect_value(t, exec(&c, "BEGIN; INSERT INTO items VALUES (3, 'multi', 1, NULL); COMMIT;"), Error.None)
	rows, err := query_all(&c, "SELECT COUNT(*) FROM items")
	testing.expect_value(t, err, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(3))
	}
	rows_destroy(rows, context.allocator)
	_, err = query_all(&c, "SELECT missing FROM items")
	testing.expect_value(t, err, Error.No_Such_Column)
}

Scan_Small_Row :: struct {
	x: i8,
}

Scan_Maybe_Row :: struct {
	name: string,
	raw:  []u8,
}

@(test)
test_sql_live_c_wal_mutation_and_file_rollback :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-livewal-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/livewal.db", dir)
	defer delete(path, context.allocator)
	sqlw_cleanup(path)
	defer sqlw_cleanup(path)
	create := `
import sqlite3, os, sys
p = sys.argv[1]
con = sqlite3.connect(p)
con.execute('PRAGMA page_size=1024')
con.execute('PRAGMA journal_mode=WAL')
con.execute('PRAGMA wal_autocheckpoint=0')
con.execute('CREATE TABLE kv(k INTEGER PRIMARY KEY, v TEXT)')
for i in range(1, 31):
    con.execute('INSERT INTO kv VALUES(?,?)', (i, 'v-%d' % i))
con.execute('UPDATE kv SET v=? WHERE k=5', ('updated',))
con.commit()
sys.stdout.flush()
os._exit(0)
`
	out := sqlw_python(t, create, path)
	delete(out, context.allocator)
	c: Conn
	if err := open_file_rw(&c, path); err != .None {
		testing.expectf(t, false, "open live wal rw: %v", err)
		return
	}
	rows, qerr := query_all(&c, "SELECT COUNT(*) FROM kv")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(30))
	}
	rows_destroy(rows, context.allocator)
	// Roll back file mutations.
	testing.expect_value(t, tx_begin(&c), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM kv WHERE k <= 10"), Error.None)
	testing.expect_value(t, exec(&c, "INSERT INTO kv VALUES (99, 'tmp')"), Error.None)
	testing.expect_value(t, tx_rollback(&c), Error.None)
	rows, qerr = query_all(&c, "SELECT COUNT(*) FROM kv")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(30))
	}
	rows_destroy(rows, context.allocator)
	// Commit mutations and read them from a read-only connection.
	testing.expect_value(t, tx_begin(&c), Error.None)
	testing.expect_value(t, exec(&c, "UPDATE kv SET v = 'z' WHERE k = 6"), Error.None)
	testing.expect_value(t, exec(&c, "DELETE FROM kv WHERE k = 30"), Error.None)
	testing.expect_value(t, tx_commit(&c), Error.None)
	ro, rerr := open_file(path)
	testing.expect_value(t, rerr, Error.None)
	if ro != nil {
		rrows, rq := query_all(ro, "SELECT COUNT(*) FROM kv WHERE v = 'z'")
		testing.expect_value(t, rq, Error.None)
		if len(rrows) == 1 {
			testing.expect_value(t, rrows[0].values[0].i, i64(1))
		}
		rows_destroy(rrows, context.allocator)
		close(ro)
	}
	var_done := 0
	testing.expect_value(t, with_transaction(&c, &var_done, sqlw_tx_fail_cb), Error.Type_Mismatch)
	rows, qerr = query_all(&c, "SELECT COUNT(*) FROM kv WHERE k = 98")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(0))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, wal_checkpoint(&c), Error.None)
	close(&c)
	verify := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute('PRAGMA integrity_check').fetchall()
assert ic == [("ok",)], ic
assert con.execute('SELECT COUNT(*) FROM kv').fetchone()[0] == 29
assert con.execute('SELECT k, v FROM kv WHERE k IN (5, 6) ORDER BY k').fetchall() == [(5, 'updated'), (6, 'z')]
print('OK')
`
	out = sqlw_python(t, verify, path)
	testing.expect_value(t, strings.trim_space(out), "OK")
	delete(out, context.allocator)
}

@(private)
sqlw_tx_fail_cb :: proc(c: ^Conn, user_data: rawptr) -> Error {
	_ = user_data
	if err := exec(c, "INSERT INTO kv VALUES (98, 'rolled back')"); err != .None {
		return err
	}
	return .Type_Mismatch
}


Scan_Maybe_Num_Row :: struct {
	qty: Maybe(i64),
}

@(private)
_sqlw_test_orders_agg_tx :: proc(t: ^testing.T, c: ^Conn) {
	rows: []Row_Owned
	qerr: Error
	testing.expect_value(t, exec(c, "CREATE TABLE orders(oid INTEGER PRIMARY KEY, uid INTEGER, total REAL)"), Error.None)
	testing.expect_value(t, exec(c, "INSERT INTO orders VALUES (1,2,10.5),(2,2,4.5),(3,3,7.0)"), Error.None)
	rows, qerr = query_all(c, "SELECT uid, COUNT(*), SUM(total), AVG(total) FROM orders GROUP BY uid ORDER BY uid")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 2 {
		testing.expect_value(t, rows[0].values[0].i, i64(2))
		testing.expect_value(t, rows[0].values[1].i, i64(2))
		testing.expect_value(t, rows[0].values[2].r, 15.0)
		testing.expect_value(t, rows[1].values[0].i, i64(3))
	}
	rows_destroy(rows, context.allocator)
	rows, qerr = query_all(c, "SELECT DISTINCT uid FROM orders ORDER BY uid DESC")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 2)
	rows_destroy(rows, context.allocator)
	rows, qerr = query_all(c,
		"SELECT u.name, o.total FROM users u INNER JOIN orders o ON u.id = o.uid ORDER BY o.oid")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 3 {
		testing.expect_value(t, sqlw_text(rows[0].values[0]), "bob")
		testing.expect_value(t, rows[0].values[1].r, 10.5)
	}
	rows_destroy(rows, context.allocator)
	rows, qerr = query_all(c, "SELECT COUNT(*) FROM orders WHERE uid = 2")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(2))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, tx_begin(c), Error.None)
	testing.expect_value(t, exec(c, "INSERT INTO users(id, name) VALUES (99, 'tmp')"), Error.None)
	testing.expect_value(t, exec(c, "UPDATE users SET name = 'changed' WHERE id = 2"), Error.None)
	testing.expect_value(t, tx_rollback(c), Error.None)
	rows, qerr = query_all(c, "SELECT COUNT(*) FROM users WHERE id = 99 OR name = 'changed'")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(0))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(c, "BEGIN"), Error.None)
	testing.expect_value(t, exec(c, "INSERT INTO users(id, name) VALUES (100, 'kept')"), Error.None)
	testing.expect_value(t, exec(c, "COMMIT"), Error.None)
	testing.expect_value(t, exec(c, "CREATE TABLE gone(x)"), Error.None)
	testing.expect_value(t, exec(c, "DROP TABLE gone"), Error.None)
	_, qerr = query_all(c, "SELECT * FROM gone")
	testing.expect_value(t, qerr, Error.No_Such_Table)
}

@(private)
_sqlw_test_scan_validation :: proc(t: ^testing.T, c: ^Conn, bad: string) {
	// Strict scan validation: overflow, null into non-null, type mismatch, UTF-8.
	st2, p2 := prepare(c, "SELECT qty AS x FROM items WHERE id = 1")
	testing.expect_value(t, p2, Error.None)
	if p2 == .None {
		plan, berr := struct_plan_build(Scan_Small_Row, &st2, Scan_Options{}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, serr := step(&st2)
		testing.expect_value(t, serr, Error.None)
		row: Scan_Small_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &st2, &row), Error.None)
		testing.expect_value(t, row.x, i8(7))
		struct_plan_destroy(&plan)
		stmt_finalize(&st2)
	}
	st3, p3 := prepare(c, "SELECT 300 AS x")
	testing.expect_value(t, p3, Error.None)
	if p3 == .None {
		plan, berr := struct_plan_build(Scan_Small_Row, []string{"x"}, Scan_Options{}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, serr := step(&st3)
		testing.expect_value(t, serr, Error.None)
		row: Scan_Small_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &st3, &row), Error.Integer_Overflow)
		struct_plan_destroy(&plan)
		stmt_finalize(&st3)
	}
	st4, p4 := prepare(c, "SELECT NULL AS x")
	testing.expect_value(t, p4, Error.None)
	if p4 == .None {
		plan, berr := struct_plan_build(Scan_Small_Row, &st4, Scan_Options{}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, _ = step(&st4)
		row: Scan_Small_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &st4, &row), Error.Null_Into_Non_Null)
		struct_plan_destroy(&plan)
		stmt_finalize(&st4)
	}
	st5, p5 := prepare(c, "SELECT name, raw FROM items WHERE id = 1")
	testing.expect_value(t, p5, Error.None)
	if p5 == .None {
		plan, berr := struct_plan_build(Scan_Maybe_Row, &st5, Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, _ = step(&st5)
		row: Scan_Maybe_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &st5, &row), Error.None)
		testing.expect_value(t, row.name, bad)
		struct_plan_destroy(&plan)
		stmt_finalize(&st5)
	}
	stm, pm := prepare(c, "SELECT qty AS qty FROM items WHERE id = 1")
	testing.expect_value(t, pm, Error.None)
	if pm == .None {
		plan, berr := struct_plan_build(Scan_Maybe_Num_Row, &stm, Scan_Options{strict_columns = true}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, _ = step(&stm)
		mrow: Scan_Maybe_Num_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &stm, &mrow), Error.None)
		v, ok := mrow.qty.(i64)
		testing.expect(t, ok && v == 7, "maybe value")
		struct_plan_destroy(&plan)
		stmt_finalize(&stm)
	}
	stn, pn := prepare(c, "SELECT NULL AS qty")
	testing.expect_value(t, pn, Error.None)
	if pn == .None {
		plan, berr := struct_plan_build(Scan_Maybe_Num_Row, &stn, Scan_Options{}, context.allocator)
		testing.expect_value(t, berr, Error.None)
		_, _ = step(&stn)
		nrow: Scan_Maybe_Num_Row
		testing.expect_value(t, scan_stmt_borrowed(&plan, &stn, &nrow), Error.None)
		testing.expect(t, nrow.qty == nil, "maybe nil")
		struct_plan_destroy(&plan)
		stmt_finalize(&stn)
	}
	_, missing := struct_plan_build(Scan_Maybe_Row, []string{"name"}, Scan_Options{strict_columns = true}, context.allocator)
	testing.expect_value(t, missing, Error.Missing_Column)
	_, unknown := struct_plan_build(Scan_Small_Row, []string{"x", "other"}, Scan_Options{strict_columns = true}, context.allocator)
	testing.expect_value(t, unknown, Error.Unknown_Column)
}
