// Tests for rowid/index query planning, index DDL/DML maintenance and reuse.
package sqlite

import "core:mem"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
opt_count_op :: proc(prog: ^Program, op: Opcode) -> int {
	count := 0
	for instr in prog.ops {
		if instr.op == op {
			count += 1
		}
	}
	return count
}

@(private)
opt_expect_seek_rowid :: proc(t: ^testing.T, st: ^Prepared_Stmt, label: string) {
	testing.expect(t, opt_count_op(&st.program, .Seek_Rowid) >= 1, label)
	testing.expect_value(t, opt_count_op(&st.program, .Rewind), 0)
}

@(private)
opt_check_range_opcodes :: proc(t: ^testing.T, db: ^DB) {
	range_st, rperr := prepare(db, "SELECT id FROM users WHERE id BETWEEN ? AND ?")
	testing.expect_value(t, rperr, Error.None)
	if rperr == .None {
		testing.expect(t, opt_count_op(&range_st.program, .Seek_Rowid) >= 1, "between seek")
		testing.expect_value(t, opt_count_op(&range_st.program, .Rewind), 0)
		stmt_finalize(&range_st)
	}
	gt_st, gperr := prepare(db, "SELECT id FROM users WHERE id > ? AND id < ?")
	testing.expect_value(t, gperr, Error.None)
	if gperr == .None {
		opt_expect_seek_rowid(t, &gt_st, "range seek")
		testing.expect_value(t, bind_i64(&gt_st, 1, 1), Error.None)
		testing.expect_value(t, bind_i64(&gt_st, 2, 5), Error.None)
		got: [8]i64
		n := 0
		for {
			r, e := step(&gt_st)
			testing.expect_value(t, e, Error.None)
			if r == .Done {
				break
			}
			if n < len(got) {
				got[n] = column_i64(&gt_st, 0)
			}
			n += 1
		}
		testing.expect_value(t, n, 3)
		testing.expect_value(t, got[0], i64(2))
		testing.expect_value(t, got[2], i64(4))
		stmt_finalize(&gt_st)
	}
	lt_st, lperr := prepare(db, "SELECT id FROM users WHERE id < ?")
	testing.expect_value(t, lperr, Error.None)
	if lperr == .None {
		opt_expect_seek_rowid(t, &lt_st, "upper only seek")
		testing.expect_value(t, bind_i64(&lt_st, 1, 4), Error.None)
		n := 0
		for {
			r, e := step(&lt_st)
			testing.expect_value(t, e, Error.None)
			if r == .Done {
				break
			}
			n += 1
		}
		testing.expect_value(t, n, 3)
		stmt_finalize(&lt_st)
	}
}

@(test)
test_opt_seek_rowid_opcodes :: proc(t: ^testing.T) {
	db: DB
	if err := db_open_memory_rw(&db); err != .None {
		testing.expect(t, false, "open memory rw")
		return
	}
	defer _ = db_close(&db)
	testing.expect_value(
		t, exec(&db, "CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER)"), Error.None)
	testing.expect_value(
		t, exec(&db, "INSERT INTO users VALUES (1,'a',30),(2,'b',40),(3,'c',25),(4,'d',50),(5,'e',35)"),
		Error.None)
	stm, perr := prepare(&db, "SELECT id, name FROM users WHERE id = ?")
	testing.expect_value(t, perr, Error.None)
	defer stmt_finalize(&stm)
	testing.expect(t, opt_count_op(&stm.program, .Seek_Rowid) >= 1, "exact seek rowid emitted")
	testing.expect_value(t, opt_count_op(&stm.program, .Rewind), 0)
	testing.expect_value(t, opt_count_op(&stm.program, .Next), 0)
	testing.expect_value(t, bind_i64(&stm, 1, 3), Error.None)
	res, serr := step(&stm)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, res, Step_Result.Row)
	testing.expect_value(t, column_i64(&stm, 0), i64(3))
	testing.expect_value(t, column_text(&stm, 1), "c")
	stmt_reset(&stm)
	testing.expect_value(t, bind_i64(&stm, 1, 99), Error.None)
	res, serr = step(&stm)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, res, Step_Result.Done)
	opt_check_range_opcodes(t, &db)
	in_st, iperr := prepare(&db, "SELECT id FROM users WHERE id IN (?, ?, ?)")
	testing.expect_value(t, iperr, Error.None)
	if iperr == .None {
		testing.expect(t, opt_count_op(&in_st.program, .Seek_Rowid) >= 3, "in seek")
		testing.expect_value(t, opt_count_op(&in_st.program, .Rewind), 0)
		testing.expect_value(t, bind_i64(&in_st, 1, 4), Error.None)
		testing.expect_value(t, bind_i64(&in_st, 2, 1), Error.None)
		testing.expect_value(t, bind_i64(&in_st, 3, 4), Error.None)
		seen := 0
		for {
			r, e := step(&in_st)
			testing.expect_value(t, e, Error.None)
			if r == .Done {
				break
			}
			v := column_i64(&in_st, 0)
			testing.expect(t, v == 1 || v == 4, "in row value")
			seen += 1
		}
		testing.expect_value(t, seen, 2)
		stmt_finalize(&in_st)
	}
}

@(private)
opt_make_long_name :: proc(buf: []u8, i: int) -> string {
	for j in 0 ..< 120 {
		buf[j] = u8('a' + ((i + j) % 26))
	}
	suffix := fmt.bprintf(buf[120:], "_%d", i)
	return string(buf[:120 + len(suffix)])
}

@(private)
opt_index_check_queries :: proc(t: ^testing.T, db: ^DB) {
	qk, qkp := prepare(db, "SELECT id, k, name FROM t WHERE k = ?")
	testing.expect_value(t, qkp, Error.None)
	if qkp == .None {
		testing.expect(t, opt_count_op(&qk.program, .Seek_Index) >= 1, "index seek emitted")
		testing.expect_value(t, bind_i64(&qk, 1, 137), Error.None)
		r, e := step(&qk)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, r, Step_Result.Row)
		testing.expect_value(t, column_i64(&qk, 0), i64(2))
		stmt_reset(&qk)
		testing.expect_value(t, bind_i64(&qk, 1, 700), Error.None)
		r, e = step(&qk)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, r, Step_Result.Done)
		stmt_finalize(&qk)
	}
	qn, qnp := prepare(db, "SELECT id FROM t WHERE name = ?")
	testing.expect_value(t, qnp, Error.None)
	if qnp == .None {
		testing.expect(t, opt_count_op(&qn.program, .Seek_Index) >= 1, "unique index seek")
		name_buf: [160]u8
		name := opt_make_long_name(name_buf[:], 274)
		testing.expect_value(t, bind_text(&qn, 1, name), Error.None)
		r, e := step(&qn)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, r, Step_Result.Row)
		stmt_finalize(&qn)
	}
}

@(private)
opt_index_check_mutations :: proc(t: ^testing.T, db: ^DB) {
	testing.expect_value(
		t, exec(db, "INSERT INTO t(id, k, name) VALUES (900, 10, 'dup_name')"), Error.None)
	dup_name_st, dnp := prepare(db, "INSERT INTO t(id, k, name) VALUES (901, 11, ?)")
	testing.expect_value(t, dnp, Error.None)
	if dnp == .None {
		testing.expect_value(t, bind_text(&dup_name_st, 1, "dup_name"), Error.None)
		_, de := step(&dup_name_st)
		testing.expect_value(t, de, Error.Constraint_Violation)
		stmt_finalize(&dup_name_st)
	}
	name_buf2: [160]u8
	newname := opt_make_long_name(name_buf2[:], 999)
	ust, uperr := prepare(db, "UPDATE t SET k = ?, name = ? WHERE id = ?")
	testing.expect_value(t, uperr, Error.None)
	if uperr == .None {
		testing.expect_value(t, bind_i64(&ust, 1, 999), Error.None)
		testing.expect_value(t, bind_text(&ust, 2, newname), Error.None)
		testing.expect_value(t, bind_i64(&ust, 3, 1), Error.None)
		_, ue := step(&ust)
		testing.expect_value(t, ue, Error.None)
		stmt_finalize(&ust)
	}
	rows, qerr := query_all(db, "SELECT id FROM t WHERE k = 999")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 1)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(1))
	}
	rows_destroy(rows, context.allocator)
	testing.expect_value(t, exec(db, "DELETE FROM t WHERE id = 1"), Error.None)
	rows, qerr = query_all(db, "SELECT id FROM t WHERE k = 999")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 0)
	rows_destroy(rows, context.allocator)
}

@(private)
opt_index_check_drops :: proc(t: ^testing.T, db: ^DB) {
	testing.expect_value(t, exec(db, "DROP INDEX idx_name"), Error.None)
	testing.expect_value(t, exec(db, "DROP INDEX IF EXISTS idx_missing"), Error.None)
	testing.expect_value(
		t, exec(db, "INSERT INTO t(id, k, name) VALUES (902, 12, 'dup_name')"), Error.None)
	cre := exec(db, "CREATE UNIQUE INDEX idx_name2 ON t(name)")
	testing.expect_value(t, cre, Error.Constraint_Violation)
	testing.expect_value(t, exec(db, "CREATE TABLE side(id INTEGER PRIMARY KEY, v TEXT)"), Error.None)
	testing.expect_value(t, exec(db, "INSERT INTO side VALUES (1,'a'),(2,'b')"), Error.None)
	testing.expect_value(t, exec(db, "CREATE INDEX idx_side_v ON side(v)"), Error.None)
	testing.expect_value(t, exec(db, "DROP TABLE side"), Error.None)
	testing.expect_value(t, exec(db, "CREATE INDEX idx_kname ON t(k, name)"), Error.None)
	testing.expect_value(t, exec(db, "DROP INDEX idx_kname"), Error.None)
}

@(test)
test_opt_index_ddl_integrity_and_scan :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_opt_index.db"
	jpath := "/tmp/onaz_sqlite_opt_index.db-journal"
	_ = os.remove(path)
	_ = os.remove(jpath)
	defer _ = os.remove(path)
	defer _ = os.remove(jpath)
	db: DB
	if err := db_open_file_rw(&db, path); err != .None {
		testing.expectf(t, false, "open rw file: %v", err)
		return
	}
	testing.expect_value(
		t, exec(&db, "CREATE TABLE t(id INTEGER PRIMARY KEY, k INTEGER, name TEXT)"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	ist, iperr := prepare(&db, "INSERT INTO t(id, k, name) VALUES (?, ?, ?)")
	testing.expect_value(t, iperr, Error.None)
	if iperr == .None {
		name_buf: [160]u8
		for i in 0 ..< 700 {
			k := (i * 137) % 700
			name := opt_make_long_name(name_buf[:], k)
			testing.expect_value(t, bind_i64(&ist, 1, i64(i + 1)), Error.None)
			testing.expect_value(t, bind_i64(&ist, 2, i64(k)), Error.None)
			testing.expect_value(t, bind_text(&ist, 3, name), Error.None)
			if _, e := step(&ist); e != .None {
				testing.expectf(t, false, "insert %d failed: %v", i, e)
				break
			}
			stmt_reset(&ist)
		}
		stmt_finalize(&ist)
	}
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	testing.expect_value(t, exec(&db, "CREATE INDEX idx_k ON t(k)"), Error.None)
	testing.expect_value(t, exec(&db, "CREATE UNIQUE INDEX idx_name ON t(name)"), Error.None)
	testing.expect_value(t, exec(&db, "CREATE INDEX IF NOT EXISTS idx_k ON t(k)"), Error.None)
	opt_index_check_queries(t, &db)
	opt_index_check_mutations(t, &db)
	opt_index_check_drops(t, &db)
	testing.expect_value(t, db_close(&db), Error.None)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
ic = con.execute("PRAGMA integrity_check").fetchall()
assert ic == [("ok",)], ic
assert con.execute("SELECT COUNT(*) FROM t").fetchone()[0] == 701
assert con.execute("SELECT COUNT(*) FROM t WHERE k = 10").fetchone()[0] == 2
idx = con.execute("SELECT name FROM sqlite_schema WHERE type='index'").fetchall()
assert ("idx_k",) in idx, idx
assert ("idx_side_v",) not in idx, idx
assert ("idx_name",) not in idx, idx
print("OK")
`
	out := write_python(t, script, []string{path})
	defer delete(out, context.allocator)
	testing.expect_value(t, strings.trim_space(out), "OK")
}

@(test)
test_opt_prepared_insert_reuse :: proc(t: ^testing.T) {
	ta: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ta, context.allocator)
	defer mem.tracking_allocator_destroy(&ta)
	db: DB
	if err := db_open_memory_rw(&db, mem.tracking_allocator(&ta)); err != .None {
		testing.expect(t, false, "open memory rw")
		return
	}
	defer _ = db_close(&db)
	testing.expect_value(
		t, exec(&db, "CREATE TABLE batch(id INTEGER PRIMARY KEY, v TEXT, n INTEGER)"), Error.None)
	testing.expect_value(t, exec(&db, "BEGIN"), Error.None)
	st, perr := prepare(&db, "INSERT INTO batch(id, v, n) VALUES (?, ?, ?)")
	testing.expect_value(t, perr, Error.None)
	if perr != .None {
		return
	}
	ops_before := len(st.program.ops)
	ops_ptr := raw_data(st.program.ops)
	allocs_before := ta.total_allocation_count
	for i in 1 ..= 10000 {
		testing.expect_value(t, bind_i64(&st, 1, i64(i)), Error.None)
		testing.expect_value(t, bind_text(&st, 2, "reused-text-value"), Error.None)
		testing.expect_value(t, bind_i64(&st, 3, i64(i % 97)), Error.None)
		if _, se := step(&st); se != .None {
			testing.expectf(t, false, "insert %d failed: %v", i, se)
			break
		}
		stmt_reset(&st)
	}
	testing.expect_value(t, len(st.program.ops), ops_before)
	testing.expect(t, raw_data(st.program.ops) == ops_ptr, "program not reparsed")
	alloc_delta := ta.total_allocation_count - allocs_before
	testing.expectf(t, alloc_delta < 1200, "per-row allocations: %d", alloc_delta)
	stmt_finalize(&st)
	testing.expect_value(t, exec(&db, "COMMIT"), Error.None)
	rows, qerr := query_all(&db, "SELECT COUNT(*), MIN(id), MAX(id) FROM batch")
	testing.expect_value(t, qerr, Error.None)
	if len(rows) == 1 {
		testing.expect_value(t, rows[0].values[0].i, i64(10000))
		testing.expect_value(t, rows[0].values[1].i, i64(1))
		testing.expect_value(t, rows[0].values[2].i, i64(10000))
	}
	rows_destroy(rows, context.allocator)
}
