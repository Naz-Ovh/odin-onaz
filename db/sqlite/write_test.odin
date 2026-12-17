// Tests for the Phase 4 write path: VFS writes, pager journal, B-tree writes,
// SQL DDL/DML execution and two-way SQLite 3.53.4 file interop.
package sqlite

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
write_text_val :: proc(m: Mem) -> string {
	if m.kind == .Text || m.kind == .Blob {
		return bytes_as_string(m.bytes)
	}
	return ""
}

@(private)
write_expect_text :: proc(t: ^testing.T, m: Mem, want: string) {
	testing.expect_value(t, m.kind, Mem_Kind.Text)
	testing.expect_value(t, write_text_val(m), want)
}

@(private)
write_python :: proc(t: ^testing.T, script: string, args: []string) -> string {
	all_args := make([]string, len(args) + 3, context.allocator)
	defer delete(all_args, context.allocator)
	all_args[0] = "python3"
	all_args[1] = "-c"
	all_args[2] = script
	for i in 0 ..< len(args) {
		all_args[3 + i] = args[i]
	}
	st, stdout, stderr, perr := os.process_exec(
		os.Process_Desc{command = all_args}, context.allocator)
	defer delete(stderr, context.allocator)
	if perr != nil || st.exit_code != 0 {
		fmt.eprintln("python failed:", perr, st.exit_code, string(stderr))
		delete(stdout, context.allocator)
		testing.expect(t, false, "python helper succeeded")
		return ""
	}
	out, cerr := strings.clone(string(stdout), context.allocator)
	delete(stdout, context.allocator)
	if cerr != nil {
		testing.expect(t, false, "clone python output")
		return ""
	}
	return out
}

@(test)
test_write_memory_basic :: proc(t: ^testing.T) {
	db: DB
	if err := db_open_memory_rw(&db); err != .None {
		testing.expectf(t, false, "open rw memory: %v", err)
		return
	}
	defer _ = db_close(&db)
	err := exec(&db, "CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER, score REAL, data BLOB)")
	testing.expect_value(t, err, Error.None)
	err = exec(&db, "INSERT INTO users VALUES (1,'alice',30,9.5,X'0102'), (2,'bob',NULL,NULL,NULL)")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, changes(&db), i64(2))
	testing.expect_value(t, last_insert_rowid(&db), i64(2))
	st, perr := prepare(&db, "INSERT INTO users(id, name, age) VALUES (?, ?, ?)")
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, bind_i64(&st, 1, 3), Error.None)
	testing.expect_value(t, bind_text(&st, 2, "carol"), Error.None)
	testing.expect_value(t, bind_i64(&st, 3, 41), Error.None)
	res, serr := step(&st)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, res, Step_Result.Done)
	stmt_finalize(&st)
	err = exec(&db, "INSERT INTO users(name, age) VALUES ('dave', 25)")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, last_insert_rowid(&db), i64(4))
	rows, qerr := query_all(&db, "SELECT id, name, age, score, data FROM users ORDER BY id")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 4)
	if len(rows) == 4 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
		write_expect_text(t, rows[0].values[1], "alice")
		testing.expect_value(t, rows[0].values[2].i, i64(30))
		testing.expect_value(t, rows[0].values[3].r, f64(9.5))
		testing.expect_value(t, rows[0].values[4].kind, Mem_Kind.Blob)
		testing.expect_value(t, len(rows[0].values[4].bytes), 2)
		testing.expect_value(t, rows[1].values[2].kind, Mem_Kind.Null)
		testing.expect_value(t, rows[2].values[1].kind, Mem_Kind.Text)
		testing.expect_value(t, rows[3].values[0].i, i64(4))
	}
	rows_destroy(rows, context.allocator)
	err = exec(&db, "UPDATE users SET age = age + 1 WHERE name = 'alice'")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, changes(&db), i64(1))
	rows, qerr = query_all(&db, "SELECT age FROM users WHERE id = 1")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(31))
	}
	rows_destroy(rows, context.allocator)
	err = exec(&db, "DELETE FROM users WHERE id = 2")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, changes(&db), i64(1))
	err = exec(&db, "BEGIN")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO users(id, name) VALUES (99, 'temp')"), Error.None)
	testing.expect_value(t, exec(&db, "ROLLBACK"), Error.None)
	rows, qerr = query_all(&db, "SELECT COUNT(*) FROM users WHERE id = 99")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(0))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO users(id, name) VALUES (100, 'kept')"), Error.None)
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	rows, qerr = query_all(&db, "SELECT COUNT(*) FROM users WHERE id = 100")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
	}
	rows_destroy(rows, context.allocator)
}

@(test)
test_write_file_basic_python_interop :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_basic.db"
	jpath := "/tmp/onaz_sqlite_p4_basic.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open file rw: %v", err)
		return
	}
	testing.expect_value(t, exec(&db, "CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT, v REAL)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO t VALUES (1, 'a', 1.5), (2, NULL, NULL)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO t(name, v) VALUES ('auto', 3.25)"), Error.None)
	testing.expect_value(t, db_close(&db), Error.None)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
assert con.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
rows = con.execute("SELECT id, name, v FROM t ORDER BY id").fetchall()
assert rows == [(1, "a", 1.5), (2, None, None), (3, "auto", 3.25)], rows
print("OK")
`
	out := write_python(t, script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}

@(test)
test_write_memory_params_conflict_and_overflow :: proc(t: ^testing.T) {
	db: DB
	if err := db_open_memory_rw(&db); err != .None {
		testing.expectf(t, false, "open rw memory: %v", err)
		return
	}
	defer _ = db_close(&db)
	testing.expect_value(
		t, exec(&db, "CREATE TABLE kv(id INTEGER PRIMARY KEY, k TEXT, v TEXT, b BLOB)"), Error.None)
	st, perr := prepare(&db, "INSERT INTO kv(k, v, id) VALUES (:k, :v, :id)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		idx := bind_parameter_index(&st, ":k")
		testing.expect(t, idx >= 1, "named parameter slot")
		testing.expect_value(t, bind_text(&st, idx, "alpha"), Error.None)
		idx = bind_parameter_index(&st, ":v")
		testing.expect_value(t, bind_text(&st, idx, "one"), Error.None)
		idx = bind_parameter_index(&st, ":id")
		testing.expect_value(t, bind_i64(&st, idx, 1), Error.None)
		_, serr := step(&st)
		testing.expect_value(t, serr, Error.None)
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec(&db, "INSERT OR IGNORE INTO kv(id, k) VALUES (1, 'dup')"), Error.None)
	testing.expect_value(t, changes(&db), i64(0))
	rows, qerr := query_all(&db, "SELECT k FROM kv WHERE id = 1")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		write_expect_text(t, rows[0].values[0], "alpha")
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "INSERT OR REPLACE INTO kv(id, k, v) VALUES (1, 'beta', 'two')"), Error.None)
	testing.expect_value(t, changes(&db), i64(1))
	rows, qerr = query_all(&db, "SELECT k, v FROM kv WHERE id = 1")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		write_expect_text(t, rows[0].values[0], "beta")
		write_expect_text(t, rows[0].values[1], "two")
	}
	rows_destroy(rows, context.allocator)

	txt_buf := make([]u8, 13000, context.allocator)
	defer delete(txt_buf, context.allocator)
	blob_buf := make([]u8, 13007, context.allocator)
	defer delete(blob_buf, context.allocator)
	for i in 0 ..< len(txt_buf) {
		txt_buf[i] = u8('a' + (i % 26))
	}
	for i in 0 ..< len(blob_buf) {
		blob_buf[i] = u8((i * 7) % 251)
	}
	st2, p2 := prepare(&db, "INSERT INTO kv(id, k, v, b) VALUES (?, ?, ?, ?)")
	testing.expect_value(t, p2, Error.None)
	if p2 == .None {
		testing.expect_value(t, bind_i64(&st2, 1, 2), Error.None)
		testing.expect_value(t, bind_text(&st2, 2, "big"), Error.None)
		testing.expect_value(t, bind_text(&st2, 3, bytes_as_string(txt_buf)), Error.None)
		testing.expect_value(t, bind_blob(&st2, 4, blob_buf), Error.None)
		_, serr2 := step(&st2)
		testing.expect_value(t, serr2, Error.None)
		stmt_finalize(&st2)
	}
	rows, qerr = query_all(&db, "SELECT length(v), length(b), v, b FROM kv WHERE id = 2")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(13000))
		testing.expect_value(t, rows[0].values[1].i, i64(13007))
		testing.expect(t, write_text_val(rows[0].values[2]) == bytes_as_string(txt_buf))
		testing.expect(t, len(rows[0].values[3].bytes) == len(blob_buf))
		if len(rows[0].values[3].bytes) == len(blob_buf) {
			same := true
			for i in 0 ..< len(blob_buf) {
				if rows[0].values[3].bytes[i] != blob_buf[i] {
					same = false
					break
				}
			}
			testing.expect(t, same, "overflow blob bytes match")
		}
	}
	rows_destroy(rows, context.allocator)
}

@(private)
write_tx_fail_cb :: proc(db: ^DB, user_data: rawptr) -> Error {
	_ = user_data
	if err := exec(db, "INSERT INTO tx(id, name) VALUES (2, 'rolled back')"); err != .None {
		return err
	}
	return .Constraint_Violation
}

@(private)
write_tx_ok_cb :: proc(db: ^DB, user_data: rawptr) -> Error {
	_ = user_data
	return exec(db, "INSERT INTO tx(id, name) VALUES (3, 'committed')")
}

@(test)
test_write_with_transaction_and_drop :: proc(t: ^testing.T) {
	db: DB
	if err := db_open_memory_rw(&db); err != .None {
		testing.expect(t, false, "open memory rw")
		return
	}
	testing.expect_value(t, exec(&db, "CREATE TABLE tx(id INTEGER PRIMARY KEY, name TEXT)"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO tx(id, name) VALUES (1, 'base')"), Error.None)
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	dummy := 0
	err := with_transaction(&db, &dummy, write_tx_fail_cb)
	testing.expect_value(t, err, Error.Constraint_Violation)
	rows, qerr := query_all(&db, "SELECT COUNT(*) FROM tx")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
	}
	rows_destroy(rows, context.allocator)
	err = with_transaction(&db, &dummy, write_tx_ok_cb)
	testing.expect_value(t, err, Error.None)
	rows, qerr = query_all(&db, "SELECT COUNT(*) FROM tx WHERE id = 3")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "CREATE TABLE gone(x)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO gone VALUES (1), (2), (3)"), Error.None)
	testing.expect_value(t, exec(&db, "DROP TABLE gone"), Error.None)
	_, qerr = query_all(&db, "SELECT * FROM gone")
	testing.expect_value(t, qerr, Error.No_Such_Table)
	testing.expect_value(t, exec(&db, "DROP TABLE IF EXISTS gone"), Error.None)
	testing.expect_value(t, db_close(&db), Error.None)
}


@(test)
test_write_large_btree_and_overflow_file_interop :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_large.db"
	jpath := "/tmp/onaz_sqlite_p4_large.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open file rw: %v", err)
		return
	}
	testing.expect_value(
		t, exec(&db, "CREATE TABLE big(id INTEGER PRIMARY KEY, payload TEXT)"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	st, perr := prepare(&db, "INSERT INTO big(id, payload) VALUES (?, ?)")
	testing.expect_value(t, perr, Error.None)
	big_buf := make([]u8, 2200, context.allocator)
	defer delete(big_buf, context.allocator)
	for i in 0 ..< len(big_buf) {
		big_buf[i] = u8('A' + (i % 26))
	}
	big_text := bytes_as_string(big_buf)
	if perr == .None {
		for i in 1 ..= 1500 {
			testing.expect_value(t, bind_i64(&st, 1, i64(i)), Error.None)
			testing.expect_value(t, bind_text(&st, 2, big_text), Error.None)
			_, serr := step(&st)
			if serr != .None {
				testing.expectf(t, false, "insert %d failed: %v", i, serr)
				break
			}
			stmt_reset(&st)
		}
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	rows, qerr := query_all(&db, "SELECT COUNT(*) FROM big")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1500))
	}
	rows_destroy(rows, context.allocator)
	rows, qerr = query_all(&db, "SELECT payload FROM big WHERE id = 750")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, len(rows[0].values[0].bytes), 2200)
	}
	rows_destroy(rows, context.allocator)

	testing.expect_value(
		t, exec(&db, "CREATE TABLE ov(id INTEGER PRIMARY KEY, txt TEXT, blob BLOB)"), Error.None)
	txt_buf := make([]u8, 13000, context.allocator)
	defer delete(txt_buf, context.allocator)
	blob_buf := make([]u8, 13007, context.allocator)
	defer delete(blob_buf, context.allocator)
	for i in 0 ..< len(txt_buf) {
		txt_buf[i] = u8('a' + (i % 26))
	}
	for i in 0 ..< len(blob_buf) {
		blob_buf[i] = u8((i * 11 + 3) % 251)
	}
	ov_st, ov_perr := prepare(&db, "INSERT INTO ov VALUES (?, ?, ?)")
	testing.expect_value(t, ov_perr, Error.None)
	if ov_perr == .None {
		testing.expect_value(t, bind_i64(&ov_st, 1, 1), Error.None)
		testing.expect_value(t, bind_text(&ov_st, 2, bytes_as_string(txt_buf)), Error.None)
		testing.expect_value(t, bind_blob(&ov_st, 3, blob_buf), Error.None)
		_, serr := step(&ov_st)
		testing.expect_value(t, serr, Error.None)
		stmt_finalize(&ov_st)
	}
	testing.expect_value(t, exec(&db, "UPDATE ov SET txt = 'short' WHERE id = 1"), Error.None)
	testing.expect_value(t, exec(&db, "DELETE FROM ov WHERE id = 1"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO ov VALUES (2, 'after', NULL)"), Error.None)
	testing.expect_value(t, db_close(&db), Error.None)

	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute("PRAGMA integrity_check").fetchall()
assert ic == [("ok",)], ic
assert con.execute("SELECT COUNT(*) FROM big").fetchone()[0] == 1500
assert con.execute("SELECT id, length(payload) FROM big WHERE id IN (1, 750, 1500) ORDER BY id").fetchall() == [(1, 2200), (750, 2200), (1500, 2200)]
assert con.execute("SELECT id, txt, blob FROM ov ORDER BY id").fetchall() == [(2, "after", None)]
print("OK")
`
	out := write_python(t, script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}

@(test)
test_write_rollback_file_and_existing_sqlite_interop :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_existing.db"
	jpath := "/tmp/onaz_sqlite_p4_existing.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	create_script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 1024")
con.executescript("""
CREATE TABLE people(id INTEGER PRIMARY KEY, name TEXT, age INTEGER);
INSERT INTO people VALUES (1, 'alice', 30), (2, 'bob', 41), (3, 'carol', 25), (4, 'dave', 50);
""")
con.commit()
con.close()
print("OK")
`
	out := write_python(t, create_script, []string{path})
	delete(out, context.allocator)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open existing rw: %v", err)
		return
	}
	testing.expect_value(t, exec(&db, "INSERT INTO people(id, name, age) VALUES (5, 'erin', 35)"), Error.None)
	testing.expect_value(t, exec(&db, "UPDATE people SET name = 'BOB' WHERE id = 2"), Error.None)
	testing.expect_value(t, exec(&db, "UPDATE people SET age = age + 1 WHERE age >= 40"), Error.None)
	testing.expect_value(t, changes(&db), i64(2))
	testing.expect_value(t, exec(&db, "DELETE FROM people WHERE id = 3"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&db, "DELETE FROM people WHERE id = 1"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO people(id, name, age) VALUES (99, 'temp', 1)"), Error.None)
	testing.expect_value(t, exec(&db, "UPDATE people SET name = 'changed' WHERE id = 4"), Error.None)
	testing.expect_value(t, exec(&db, "ROLLBACK"), Error.None)
	rows, qerr := query_all(&db, "SELECT id, name, age FROM people ORDER BY id")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 4 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
		write_expect_text(t, rows[0].values[1], "alice")
		testing.expect_value(t, rows[1].values[0].i, i64(2))
		write_expect_text(t, rows[1].values[1], "BOB")
		testing.expect_value(t, rows[2].values[0].i, i64(4))
		write_expect_text(t, rows[2].values[1], "dave")
		testing.expect_value(t, rows[3].values[0].i, i64(5))
		write_expect_text(t, rows[3].values[1], "erin")
	} else {
		testing.expectf(t, false, "expected 4 rows after rollback, got %d", len(rows))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, db_close(&db), Error.None)
	verify_script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute("PRAGMA integrity_check").fetchall()
assert ic == [("ok",)], ic
rows = con.execute("SELECT id, name, age FROM people ORDER BY id").fetchall()
want = [(1, "alice", 30), (2, "BOB", 42), (4, "dave", 51), (5, "erin", 35)]
assert rows == want, rows
print("OK")
`
	out = write_python(t, verify_script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}


@(test)
test_write_delete_multilevel_and_freelist :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_delete.db"
	jpath := "/tmp/onaz_sqlite_p4_delete.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open file rw: %v", err)
		return
	}
	testing.expect_value(t, exec(&db, "CREATE TABLE t(id INTEGER PRIMARY KEY, p TEXT)"), Error.None)
	test_buf := make([]u8, 2200, context.allocator)
	defer delete(test_buf, context.allocator)
	for i in 0 ..< len(test_buf) {
		test_buf[i] = u8('a' + (i % 26))
	}
	text := bytes_as_string(test_buf)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	st, perr := prepare(&db, "INSERT INTO t VALUES (?, ?)")
	testing.expect_value(t, perr, Error.None)
	if perr == .None {
		for i in 1 ..= 1200 {
			testing.expect_value(t, bind_i64(&st, 1, i64(i)), Error.None)
			testing.expect_value(t, bind_text(&st, 2, text), Error.None)
			if _, serr := step(&st); serr != .None {
				testing.expectf(t, false, "insert %d failed: %v", i, serr)
				break
			}
			stmt_reset(&st)
		}
		stmt_finalize(&st)
	}
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	testing.expect_value(t, exec(&db, "DELETE FROM t WHERE id <= 900"), Error.None)
	testing.expect_value(t, changes(&db), i64(900))
	rows, qerr := query_all(&db, "SELECT COUNT(*), MIN(id), MAX(id) FROM t")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(300))
		testing.expect_value(t, rows[0].values[1].i, i64(901))
		testing.expect_value(t, rows[0].values[2].i, i64(1200))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "DELETE FROM t"), Error.None)
	testing.expect_value(t, changes(&db), i64(300))
	rows, qerr = query_all(&db, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(0))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "INSERT INTO t VALUES (7, 'reused')"), Error.None)
	testing.expect(t, !os.exists(jpath), "journal removed after commit")
	testing.expect_value(t, exec(&db, "CREATE TABLE dropme(id INTEGER PRIMARY KEY, x TEXT)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO dropme VALUES (1, 'a'), (2, 'b')"), Error.None)
	testing.expect_value(t, exec(&db, "DROP TABLE dropme"), Error.None)
	testing.expect_value(t, db_close(&db), Error.None)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute("PRAGMA integrity_check").fetchall()
assert ic == [("ok",)], ic
assert con.execute("SELECT id, p FROM t ORDER BY id").fetchall() == [(7, "reused")]
names = [r[0] for r in con.execute("SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name").fetchall()]
assert names == ["t"], names
print("OK")
`
	out := write_python(t, script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}


@(test)
test_write_codec_roundtrip :: proc(t: ^testing.T) {
	values := []u64{
		0, 1, 0x7f, 0x80, 0x3fff, 0x4000, 0xffff, 0x1fffff,
		(u64(1) << 21) - 1, u64(1) << 21, (u64(1) << 56) - 1,
		u64(1) << 56, max(u64),
	}
	buf: [9]u8
	for v in values {
		n := encode_varint(v, buf[:])
		testing.expect_value(t, n, varint_size(v))
		got, size, err := decode_varint(buf[:n])
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, size, n)
		testing.expect_value(t, got, v)
	}
	h := header_default_new(4096)
	h.change_counter = 9
	h.db_size_pages = 7
	h.schema_cookie = 3
	h.first_freelist_page = 5
	h.freelist_count = 2
	h.version_valid_for = 9
	hdr: [HEADER_SIZE]u8
	testing.expect_value(t, header_encode(h, hdr[:]), Error.None)
	parsed, perr := parse_header(hdr[:])
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, parsed.page_size, u32(4096))
	testing.expect_value(t, parsed.text_encoding, u32(1))
	testing.expect_value(t, parsed.schema_format, u32(4))
	testing.expect_value(t, parsed.change_counter, u32(9))
	testing.expect_value(t, parsed.db_size_pages, u32(7))
	testing.expect_value(t, parsed.schema_cookie, u32(3))
	testing.expect_value(t, parsed.first_freelist_page, u32(5))
	testing.expect_value(t, parsed.freelist_count, u32(2))
	testing.expect_value(t, parsed.version_valid_for, u32(9))
	fields: [8]Value
	fields[0] = nil
	fields[1] = i64(0)
	fields[2] = i64(1)
	fields[3] = i64(-1)
	fields[4] = i64(300000)
	fields[5] = f64(2.5)
	fields[6] = "hello"
	fields[7] = []u8{1, 2, 3}
	payload, rerr := record_encode(fields[:], context.allocator)
	testing.expect_value(t, rerr, Error.None)
	defer delete(payload, context.allocator)
	cols: [8]Value
	count, d_err := record_parse(payload, cols[:])
	testing.expect_value(t, d_err, Error.None)
	testing.expect_value(t, count, 8)
	testing.expect(t, cols[0] == nil)
	testing.expect_value(t, cols[1].(i64), i64(0))
	testing.expect_value(t, cols[2].(i64), i64(1))
	testing.expect_value(t, cols[3].(i64), i64(-1))
	testing.expect_value(t, cols[4].(i64), i64(300000))
	testing.expect_value(t, cols[5].(f64), f64(2.5))
	testing.expect_value(t, cols[6].(string), "hello")
	blob_val := cols[7].([]u8)
	testing.expect_value(t, len(blob_val), 3)
}

@(test)
test_write_prepared_update_delete_and_rollback_ddl :: proc(t: ^testing.T) {
	db: DB
	if err := db_open_memory_rw(&db); err != .None {
		testing.expect(t, false, "open memory rw")
		return
	}
	defer _ = db_close(&db)
	testing.expect_value(t, exec(&db, "CREATE TABLE t(id INTEGER PRIMARY KEY, a INTEGER, b TEXT)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO t VALUES (1, 10, 'x'), (2, 20, 'y'), (3, 30, 'z')"), Error.None)
	ust, uperr := prepare(&db, "UPDATE t SET a = ?, b = ? WHERE id = ?")
	testing.expect_value(t, uperr, Error.None)
	if uperr == .None {
		testing.expect_value(t, bind_i64(&ust, 1, 15), Error.None)
		testing.expect_value(t, bind_text(&ust, 2, "xx"), Error.None)
		testing.expect_value(t, bind_i64(&ust, 3, 1), Error.None)
		res, serr := step(&ust)
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, res, Step_Result.Done)
		stmt_finalize(&ust)
	}
	rows, qerr := query_all(&db, "SELECT a, b FROM t WHERE id = 1")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(15))
		write_expect_text(t, rows[0].values[1], "xx")
	}
	rows_destroy(rows, context.allocator)
	dst, dperr := prepare(&db, "DELETE FROM t WHERE id = ?")
	testing.expect_value(t, dperr, Error.None)
	if dperr == .None {
		testing.expect_value(t, bind_i64(&dst, 1, 2), Error.None)
		_, serr := step(&dst)
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, changes(&db), i64(1))
		stmt_finalize(&dst)
	}
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	testing.expect_value(t, exec(&db, "CREATE TABLE tempt(x INTEGER)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO tempt VALUES (1)"), Error.None)
	testing.expect_value(t, exec(&db, "DROP TABLE t"), Error.None)
	testing.expect_value(t, exec(&db, "ROLLBACK"), Error.None)
	_, terr := query_all(&db, "SELECT * FROM tempt")
	testing.expect_value(t, terr, Error.No_Such_Table)
	rows, qerr = query_all(&db, "SELECT COUNT(*) FROM t")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(2))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(&db, "CREATE TABLE tempt(x INTEGER)"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO tempt VALUES (9)"), Error.None)
}

@(test)
test_write_hot_journal_recovery :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_hot.db"
	jpath := "/tmp/onaz_sqlite_p4_hot.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	create_script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 1024")
con.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, name TEXT)")
con.execute("INSERT INTO t VALUES (1, 'ok')")
con.commit()
con.close()
print("OK")
`
	out := write_python(t, create_script, []string{path})
	delete(out, context.allocator)
	orig, rerr := os.read_entire_file(path, context.allocator)
	defer delete(orig, context.allocator)
	testing.expect_value(t, rerr, os.Error(nil))
	if rerr != nil || len(orig) < 2 * 1024 {
		testing.expect(t, false, "fixture has two pages")
		return
	}
	ps := 1024
	corrupt, _ := make([]u8, len(orig), context.allocator)
	defer delete(corrupt, context.allocator)
	copy(corrupt, orig)
	for i in ps ..< 2 * ps {
		corrupt[i] = 0xff
	}
	testing.expect_value(t, os.write_entire_file_from_bytes(path, corrupt), os.Error(nil))
	jbuf, _ := make([]u8, 512 + 4 + ps, context.allocator)
	defer delete(jbuf, context.allocator)
	for i in 0 ..< len(jbuf) {
		jbuf[i] = 0
	}
	magic := JOURNAL_MAGIC
	copy(jbuf[:8], magic[:])
	store_be32(jbuf[:], 8, 1)
	store_be32(jbuf[:], 16, u32(len(orig) / ps))
	store_be32(jbuf[:], 20, 512)
	store_be32(jbuf[:], 24, u32(ps))
	store_be32(jbuf[:], 512, 2)
	copy(jbuf[516:516 + ps], orig[ps:2 * ps])
	testing.expect_value(t, os.write_entire_file_from_bytes(jpath, jbuf), os.Error(nil))
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open recovered db: %v", err)
		return
	}
	rows, qerr := query_all(&db, "SELECT id, name FROM t")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
		write_expect_text(t, rows[0].values[1], "ok")
	}
	rows_destroy(rows, context.allocator)
	testing.expect(t, !os.exists(jpath), "recovered journal removed")
	testing.expect_value(t, db_close(&db), Error.None)
	verify_script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
assert con.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
assert con.execute("SELECT id, name FROM t").fetchall() == [(1, "ok")]
print("OK")
`
	out = write_python(t, verify_script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}


@(test)
test_write_schema_page1_split_and_drop :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_p4_schema.db"
	jpath := "/tmp/onaz_sqlite_p4_schema.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expect(t, false, "open schema file")
		return
	}
	for i in 0 ..< 70 {
		sql := fmt.aprintf(
			"CREATE TABLE schema_extra_%03d (id INTEGER PRIMARY KEY, name TEXT, note TEXT)", i)
		err := exec(&db, sql)
		delete(sql, context.allocator)
		testing.expect_value(t, err, Error.None)
		if err != .None {
			break
		}
	}
	testing.expect_value(t, exec(&db, "INSERT INTO schema_extra_000 VALUES (1, 'first', 'x')"), Error.None)
	testing.expect_value(t, exec(&db, "INSERT INTO schema_extra_069 VALUES (2, 'last', 'y')"), Error.None)
	testing.expect_value(t, exec(&db, "DROP TABLE schema_extra_010"), Error.None)
	testing.expect_value(t, exec(&db, "DROP TABLE schema_extra_050"), Error.None)
	rows, qerr := query_all(&db, "SELECT COUNT(*) FROM schema_extra_000")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, db_close(&db), Error.None)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute("PRAGMA integrity_check").fetchall()
assert ic == [("ok",)], ic
assert con.execute("SELECT COUNT(*) FROM sqlite_schema WHERE type='table'").fetchone()[0] == 68
assert con.execute("SELECT id, name FROM schema_extra_000").fetchall() == [(1, "first")]
assert con.execute("SELECT id, name FROM schema_extra_069").fetchall() == [(2, "last")]
assert con.execute("SELECT COUNT(*) FROM sqlite_schema WHERE name='schema_extra_050'").fetchone()[0] == 0
print("OK")
`
	out := write_python(t, script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}

