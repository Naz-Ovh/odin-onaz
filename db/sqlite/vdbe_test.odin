// Live differential query tests against SQLite 3.53.4.
package sqlite

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
VDBE_PY_QUERY :: `
import sqlite3, sys, struct
con = sqlite3.connect(sys.argv[1])
sql = sys.argv[2]
try:
    rows = con.execute(sql).fetchall()
except Exception as e:
    sys.stderr.write(str(e) + "\\n")
    sys.exit(3)
def enc(v):
    if v is None:
        return "N"
    if isinstance(v, int):
        return "I:%d" % v
    if isinstance(v, float):
        return "R:" + struct.pack(">d", v).hex()
    if isinstance(v, bytes):
        return "B:" + v.hex()
    if isinstance(v, str):
        return "T:" + v.encode("utf-8").hex()
    return "?:" + repr(v)
sys.stdout.write("\n".join("|".join(enc(v) for v in row) for row in rows))
`

@(private)
VDBE_PY_CREATE :: `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 4096")
con.executescript("""
CREATE TABLE departments(id INTEGER PRIMARY KEY, name TEXT);
INSERT INTO departments VALUES (1,'Engineering'),(2,'Sales'),(3,'Support'),(4,'Empty');
CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER, score REAL, dept_id INTEGER, note TEXT, payload BLOB);
INSERT INTO users VALUES
 (1,'alice',30,9.5,1,NULL,X'0102'),
 (2,'Bob',41,8.25,2,'vip',X''),
 (3,'carol',NULL,7.0,1,'hello',NULL),
 (4,'dave',25,6.5,NULL,NULL,X'ff'),
 (5,'Eve',41,8.25,3,'100%',X'00ff'),
 (6,NULL,35,3.25,2,'',NULL),
 (7,'30',50,NULL,1,'z',NULL);
CREATE TABLE items(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC, data BLOB);
INSERT INTO items VALUES (1,'alpha',10.5,X'4142'),(2,'beta',3,X'00'),(3,'gamma',-2,X''),(4,'delta',NULL,NULL);
CREATE TABLE codes(id INTEGER PRIMARY KEY, code TEXT);
INSERT INTO codes VALUES (1,'A'),(2,'B'),(3,'C');
""")
con.commit()
con.close()
`

@(private)
vdbe_run_python :: proc(t: ^testing.T, path, sql: string) -> string {
	args := []string{"python3", "-c", VDBE_PY_QUERY, path, sql}
	st, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = args}, context.allocator)
	defer delete(stderr, context.allocator)
	if perr != nil || st.exit_code != 0 {
		fmt.eprintln("python query failed:", sql, perr, st.exit_code, string(stderr))
		delete(stdout, context.allocator)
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

@(private)
vdbe_append_hex :: proc(b: ^strings.Builder, data: []u8) {
	digits := "0123456789abcdef"
	for x in data {
		strings.write_byte(b, digits[x >> 4])
		strings.write_byte(b, digits[x & 0x0f])
	}
}

@(private)
vdbe_encode_mem :: proc(b: ^strings.Builder, m: Mem) {
	switch m.kind {
	case .Null:
		strings.write_string(b, "N")
	case .Int:
		buf: [24]u8
		s := write_i64_bytes(buf[:], m.i)
		strings.write_string(b, "I:")
		strings.write_string(b, bytes_as_string(s))
	case .Real:
		bits := transmute(u64)m.r
		strings.write_string(b, "R:")
		for i in 0 ..< 8 {
			shift := uint((7 - i) * 8)
			byte_val := u8((bits >> shift) & 0xff)
			digits := "0123456789abcdef"
			strings.write_byte(b, digits[byte_val >> 4])
			strings.write_byte(b, digits[byte_val & 0x0f])
		}
	case .Text:
		strings.write_string(b, "T:")
		vdbe_append_hex(b, m.bytes)
	case .Blob:
		strings.write_string(b, "B:")
		vdbe_append_hex(b, m.bytes)
	}
}

@(private)
vdbe_run_our_query :: proc(path, sql: string) -> (out: string, err: Error) {
	db: DB
	if oerr := db_open_file(&db, path); oerr != .None {
		return "", oerr
	}
	defer _ = db_close(&db)
	st, perr := prepare(&db, sql)
	if perr != .None {
		return "", perr
	}
	defer stmt_finalize(&st)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	first_row := true
	for {
		res, serr := step(&st)
		if serr != .None {
			return "", serr
		}
		if res == .Done {
			break
		}
		if !first_row {
			strings.write_byte(&b, '\n')
		}
		first_row = false
		count := column_count(&st)
		for i in 0 ..< count {
			if i > 0 {
				strings.write_byte(&b, '|')
			}
			m := column_value(&st, i)
			vdbe_encode_mem(&b, m)
		}
	}
	cloned, cerr := strings.clone(strings.to_string(b), context.allocator)
	if cerr != nil {
		return "", .Out_Of_Memory
	}
	return cloned, .None
}

@(private)
vdbe_check_query :: proc(t: ^testing.T, path, sql: string) {
	want := vdbe_run_python(t, path, sql)
	defer delete(want, context.allocator)
	got, err := vdbe_run_our_query(path, sql)
	defer delete(got, context.allocator)
	if err != .None {
		testing.expectf(t, false, "query failed: %s err=%v", sql, err)
		return
	}
	if got != want {
		fmt.eprintln("query mismatch:", sql, "\nwant:", want, "\ngot:", got)
	}
	testing.expectf(t, got == want, "row parity for: %s", sql)
}

@(test)
test_vdbe_live_differential_queries :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_vdbe_queries.db"
	defer _ = os.remove(path)
	script_args := []string{"python3", "-c", VDBE_PY_CREATE, path}
	st, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = script_args}, context.allocator)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	if perr != nil || st.exit_code != 0 {
		fmt.eprintln("python create failed:", perr, st.exit_code, string(stderr))
	}
	testing.expect(t, perr == nil && st.exit_code == 0, "create sqlite fixture")
	queries := []string{
		"SELECT 1 + 2 * 3, -5, 10 / 4, 10 % 4, 'a' || 'b'",
		"SELECT abs(-7), abs(-2.5), length('hello'), length(123), upper('hi'), lower('ABC'), substr('abcdef',2,3), substr('abcdef',-2), substr('abcdef',2)",
		"SELECT coalesce(NULL,NULL,'x'), ifnull(NULL,5), nullif(1,1), nullif(1,2), typeof(NULL), typeof(1), typeof(1.5), typeof('a'), typeof(X'00')",
		"SELECT trim('  hi  '), ltrim('xxhixx','x'), rtrim('xxhixx','x'), replace('abcabc','b','X'), instr('abcabc','bc'), hex('abc'), hex(X'00ff'), quote('a''b'), quote(NULL), quote(3.5), quote(X'4142')",
		"SELECT round(1.2345,2), round(2.5), round(-2.5), min(3,1,2), max(3,1,2), min(1,NULL)",
		"SELECT id, name, age, score, dept_id, note, payload FROM users ORDER BY id",
		"SELECT * FROM users ORDER BY id DESC LIMIT 3",
		"SELECT id, name FROM users WHERE age >= 30 ORDER BY id",
		"SELECT id, name FROM users WHERE age IS NULL OR note IS NULL ORDER BY id",
		"SELECT name FROM users WHERE name LIKE 'a%' ORDER BY id",
		"SELECT id FROM users WHERE name LIKE '%\\%%' ESCAPE '\\' ORDER BY id",
		"SELECT id FROM users WHERE name GLOB '[A-Z]*' ORDER BY id",
		"SELECT id, age FROM users WHERE age IN (30, 41, NULL) ORDER BY id",
		"SELECT id FROM users WHERE age BETWEEN 25 AND 35 ORDER BY id",
		"SELECT id, CASE WHEN age IS NULL THEN 'unknown' WHEN age < 30 THEN 'young' WHEN age < 45 THEN 'mid' ELSE 'old' END AS bucket FROM users ORDER BY id",
		"SELECT id, CASE dept_id WHEN 1 THEN 'eng' WHEN 2 THEN 'sales' ELSE 'other' END FROM users ORDER BY id",
		"SELECT id, rowid, _rowid_, oid FROM users ORDER BY id",
		"SELECT u.name, d.name FROM users u INNER JOIN departments d ON u.dept_id = d.id ORDER BY u.id",
		"SELECT u.id, u.name, d.name FROM users u LEFT JOIN departments d ON u.dept_id = d.id ORDER BY u.id",
		"SELECT u.id, d.name FROM users u LEFT JOIN departments d ON u.dept_id = d.id WHERE d.id IS NULL ORDER BY u.id",
		"SELECT dept_id, COUNT(*) FROM users GROUP BY dept_id ORDER BY dept_id",
		"SELECT dept_id, COUNT(age), SUM(age), TOTAL(age), AVG(age), MIN(age), MAX(age) FROM users GROUP BY dept_id ORDER BY dept_id",
		"SELECT dept_id, COUNT(*) c FROM users GROUP BY dept_id HAVING COUNT(*) > 1 ORDER BY dept_id",
		"SELECT COUNT(*), SUM(age), AVG(score), MIN(name), MAX(name) FROM users WHERE age > 100",
		"SELECT COUNT(DISTINCT dept_id), SUM(DISTINCT age), AVG(DISTINCT score), MIN(DISTINCT name), MAX(DISTINCT name) FROM users",
		"SELECT dept_id, COUNT(DISTINCT age), SUM(DISTINCT age) FROM users GROUP BY dept_id ORDER BY dept_id",
		"SELECT DISTINCT dept_id FROM users ORDER BY dept_id",
		"SELECT name, age FROM users ORDER BY age DESC NULLS LAST, name ASC",
		"SELECT id FROM users ORDER BY id LIMIT 2 OFFSET 3",
		"SELECT id FROM users ORDER BY id LIMIT 4, 2",
		"SELECT age AS a, name FROM users ORDER BY a DESC, name ASC LIMIT 4",
		"SELECT CAST('123abc' AS INTEGER), CAST('4.5' AS REAL), CAST(12 AS TEXT), CAST(' 42 ' AS NUMERIC), CAST(3.9 AS INTEGER), CAST(1 AS BLOB), CAST('3.0' AS NUMERIC)",
		"SELECT id, score * 2, age / 2, age % 2, -age, age || '-' || name, NOT (age > 30), (age IS NULL OR id = 1), (age > 0 AND age < 100) FROM users ORDER BY id",
		"SELECT id, data FROM items ORDER BY id",
		"SELECT label, amount, amount * 2 FROM items ORDER BY id",
		"SELECT 42 WHERE 0",
		"SELECT 1 LIMIT 0",
		"SELECT 1 LIMIT 1 OFFSET 1",
		"SELECT '100%' LIKE '100\\%' ESCAPE '\\', '100x' LIKE '100\\%' ESCAPE '\\', 'abc' GLOB 'a*', 'ABC' GLOB 'a*', 'abc' GLOB 'a?c', 'abc' GLOB '[a-c]*'",
		"SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name",
		"SELECT id, name FROM users WHERE id = '1'",
		"SELECT id, name FROM users WHERE name = 30",
		"SELECT id, name FROM users WHERE age = '35'",
		"SELECT 1 IS NULL, NULL IS NULL, NULL IS NOT NULL, 1 IS 1, NULL IS 1, 1 IS NOT 1",
		"SELECT 1 IN (), NULL IN (), NULL IN (1,2), 1 IN (1,2), 3 BETWEEN 1 AND 2, 0 BETWEEN 1 AND NULL",
		"SELECT 9223372036854775807 + 1, 5.5 % 2, 1 / 0, 1 % 0, 5 / 2.0",
		"SELECT COUNT(*) FROM users u, departments d",
		"SELECT dept_id, COUNT(*) FROM users GROUP BY dept_id HAVING COUNT(*) >= 1 ORDER BY COUNT(*) DESC, dept_id ASC",
		"SELECT departments.id, departments.name, codes.code FROM departments JOIN codes USING(id) ORDER BY departments.id",
		"SELECT * FROM departments JOIN codes USING(id) ORDER BY id",
		"SELECT DISTINCT dept_id, age FROM users ORDER BY dept_id ASC, age DESC",
		"SELECT id FROM users ORDER BY age ASC, id DESC",
	}
	for sql in queries {
		vdbe_check_query(t, path, sql)
	}
}

@(test)
test_vdbe_bind_params_reset_and_high_tier :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_vdbe_api.db"
	defer _ = os.remove(path)
	script_args := []string{"python3", "-c", VDBE_PY_CREATE, path}
	st, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = script_args}, context.allocator)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	testing.expect(t, perr == nil && st.exit_code == 0, "create sqlite fixture")
	db: DB
	testing.expect_value(t, db_open_file(&db, path), Error.None)
	defer _ = db_close(&db)
	stm, err := prepare(&db, "SELECT id, name FROM users WHERE age >= ? AND name LIKE :pat ORDER BY id")
	testing.expect_value(t, err, Error.None)
	defer stmt_finalize(&stm)
	testing.expect_value(t, bind_parameter_index(&stm, ":pat"), 2)
	testing.expect_value(t, bind_parameter_index(&stm, "?"), 0)
	testing.expect_value(t, bind_i64(&stm, 1, 30), Error.None)
	testing.expect_value(t, bind_text(&stm, 2, "%a%"), Error.None)
	got_ids: [4]i64
	got_count := 0
	for {
		res, serr := step(&stm)
		testing.expect_value(t, serr, Error.None)
		if res == .Done { break }
		if got_count < len(got_ids) {
			got_ids[got_count] = column_i64(&stm, 0)
		}
		got_count += 1
	}
	testing.expect_value(t, got_count, 1)
	testing.expect_value(t, got_ids[0], i64(1))
	testing.expect_value(t, column_name(&stm, 0), "id")
	testing.expect_value(t, column_count(&stm), 2)
	// Reset and rebind reuse.
	stmt_reset(&stm)
	testing.expect_value(t, bind_i64(&stm, 1, 35), Error.None)
	testing.expect_value(t, bind_text(&stm, 2, "%"), Error.None)
	got_count = 0
	for {
		res, serr := step(&stm)
		testing.expect_value(t, serr, Error.None)
		if res == .Done { break }
		got_count += 1
	}
	testing.expect_value(t, got_count, 3)
	se, se_err := prepare(&db, "SELECT id FROM users WHERE dept_id = ? ORDER BY id")
	testing.expect_value(t, se_err, Error.None)
	defer stmt_finalize(&se)
	testing.expect_value(t, bind_i64(&se, 1, 1), Error.None)
	check_dept1 := [3]i64{1, 3, 7}
	idx := 0
	for {
		res, serr := step(&se)
		testing.expect_value(t, serr, Error.None)
		if res == .Done { break }
		testing.expect(t, idx < len(check_dept1) && column_i64(&se, 0) == check_dept1[idx], "dept=1 rows")
		idx += 1
	}
	testing.expect_value(t, idx, 3)
	stmt_reset(&se)
	testing.expect_value(t, bind_i64(&se, 1, 2), Error.None)
	check_dept2 := [2]i64{2, 6}
	idx = 0
	for {
		res, serr := step(&se)
		testing.expect_value(t, serr, Error.None)
		if res == .Done { break }
		testing.expect(t, idx < len(check_dept2) && column_i64(&se, 0) == check_dept2[idx], "dept=2 rows")
		idx += 1
	}
	testing.expect_value(t, idx, 2)
	stmt_reset(&se)
	stmt_clear_bindings(&se)
	done, derr := step(&se)
	testing.expect_value(t, derr, Error.None)
	testing.expect_value(t, done, Step_Result.Done)
	// High tier query_all owns every value.
	rows, qerr := query_all(&db, "SELECT name, age, payload FROM users WHERE id <= 3 ORDER BY id")
	testing.expect_value(t, qerr, Error.None)
	testing.expect_value(t, len(rows), 3)
	testing.expect_value(t, column_text_value(rows[0].values[0]), "alice")
	testing.expect_value(t, rows[0].values[1].kind, Mem_Kind.Int)
	testing.expect_value(t, rows[0].values[1].i, i64(30))
	testing.expect_value(t, column_text_value(rows[1].values[0]), "Bob")
	testing.expect_value(t, rows[2].values[1].kind, Mem_Kind.Null)
	testing.expect_value(t, rows[2].values[2].kind, Mem_Kind.Null)
	rows_destroy(rows)
}

@(private)
column_text_value :: proc(m: Mem) -> string {
	if m.kind != .Text {
		return ""
	}
	return bytes_as_string(m.bytes)
}

@(test)
test_vdbe_errors_and_limits :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_vdbe_errors.db"
	defer _ = os.remove(path)
	script_args := []string{"python3", "-c", VDBE_PY_CREATE, path}
	st, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = script_args}, context.allocator)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	testing.expect(t, perr == nil && st.exit_code == 0, "create sqlite fixture")
	db: DB
	testing.expect_value(t, db_open_file(&db, path), Error.None)
	defer _ = db_close(&db)
	_, e1 := prepare(&db, "SELECT * FROM missing_table")
	testing.expect_value(t, e1, Error.No_Such_Table)
	_, e2 := prepare(&db, "SELECT nope FROM users")
	testing.expect_value(t, e2, Error.No_Such_Column)
	_, e3 := prepare(&db, "INSERT INTO users(id) VALUES(9)")
	testing.expect_value(t, e3, Error.Read_Only)
	_, e4 := prepare(&db, "SELECT id FROM users UNION SELECT id FROM departments")
	testing.expect_value(t, e4, Error.Unsupported_Query)
	_, e5 := prepare(&db, "SELECT unknown_func(id) FROM users")
	testing.expect_value(t, e5, Error.Unsupported_Query)
	_, e6 := prepare(&db, "SELECT id FROM users WHERE count(*) > 1")
	testing.expect_value(t, e6, Error.Unsupported_Query)
	_, e7 := prepare(&db, "SELECT FROM WHERE")
	testing.expect(t, e7 != Error.None, "syntax error rejected")
	stm, p8 := prepare(&db, "SELECT id FROM users WHERE id = ?")
	testing.expect_value(t, p8, Error.None)
	defer stmt_finalize(&stm)
	testing.expect_value(t, bind_i64(&stm, 0, 1), Error.Parameter_Out_Of_Range)
	testing.expect_value(t, bind_i64(&stm, 2, 1), Error.Parameter_Out_Of_Range)
	lim, plerr := prepare(&db, "SELECT 1 LIMIT NULL")
	testing.expect_value(t, plerr, Error.None)
	defer stmt_finalize(&lim)
	res, lerr := step(&lim)
	testing.expect_value(t, res, Step_Result.Done)
	testing.expect_value(t, lerr, Error.Type_Mismatch)
	neg, nerr := prepare(&db, "SELECT 1 LIMIT -5")
	testing.expect_value(t, nerr, Error.None)
	defer stmt_finalize(&neg)
	rneg, sneg := step(&neg)
	testing.expect_value(t, sneg, Error.None)
	testing.expect_value(t, rneg, Step_Result.Row)
	testing.expect_value(t, column_i64(&neg, 0), i64(1))
	// Column accessors on row types.
	ct, cterr := prepare(&db, "SELECT id, score, name, payload, note FROM users WHERE id = 1")
	testing.expect_value(t, cterr, Error.None)
	defer stmt_finalize(&ct)
	r, sr := step(&ct)
	testing.expect_value(t, sr, Error.None)
	testing.expect_value(t, r, Step_Result.Row)
	testing.expect_value(t, column_type(&ct, 0), Column_Type.Integer)
	testing.expect_value(t, column_type(&ct, 1), Column_Type.Real)
	testing.expect_value(t, column_type(&ct, 2), Column_Type.Text)
	testing.expect_value(t, column_type(&ct, 3), Column_Type.Blob)
	testing.expect_value(t, column_type(&ct, 4), Column_Type.Null)
	testing.expect_value(t, column_is_null(&ct, 4), true)
	testing.expect_value(t, column_i64(&ct, 0), i64(1))
	testing.expect_value(t, column_f64(&ct, 1), f64(9.5))
	testing.expect_value(t, column_text(&ct, 2), "alice")
	testing.expect_value(t, len(column_blob(&ct, 3)), 2)
}
