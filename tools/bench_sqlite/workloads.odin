// Workload implementations for the db/sqlite release benchmark.
package bench_sqlite

import "core:fmt"
import "core:time"
import sqlite "onaz:db/sqlite"

EMAIL_BUF_LEN :: 32
NAME_BUF_LEN :: 32

Row_Data :: struct {
	email_buf: [EMAIL_BUF_LEN]u8,
	email_len: int,
	name_buf:  [NAME_BUF_LEN]u8,
	name_len:  int,
	age:       i64,
	score:     f64,
}

Bench_Row :: struct {
	id:    i64,
	email: string,
	name:  string,
	age:   i64,
	score: f64,
}

g_sink: u64

@(private)
fill_dataset :: proc(rows: []Row_Data) {
	for i in 0 ..< len(rows) {
		row := &rows[i]
		email := fmt.bprintf(row.email_buf[:], "user%05d@example.com", i + 1)
		row.email_len = len(email)
		name := fmt.bprintf(row.name_buf[:], "user_%05d", i + 1)
		row.name_len = len(name)
		row.age = i64((i * 37) % 80 + 18)
		row.score = f64(i % 1000) * 0.25
	}
}

@(private)
row_email :: proc(row: ^Row_Data) -> string {
	return string(row.email_buf[:row.email_len])
}

@(private)
row_name :: proc(row: ^Row_Data) -> string {
	return string(row.name_buf[:row.name_len])
}

@(private)
fold_u64 :: proc(v: u64) {
	g_sink = ((g_sink << 5) | (g_sink >> 59)) ~ v
}

@(private)
fold_i64 :: proc(v: i64) {
	fold_u64(u64(v))
}

@(private)
fold_f64 :: proc(v: f64) {
	// f64 and u64 are both 8 bytes with no padding; bit folding is well-defined.
	fold_u64(transmute(u64)v)
}

@(private)
fold_text :: proc(s: string) {
	fold_u64(u64(len(s)))
	if len(s) > 0 {
		fold_u64(u64(s[0]))
		fold_u64(u64(s[len(s) - 1]))
	}
}

@(private, require_results)
bind_row :: proc(st: ^sqlite.Prepared_Stmt, row: ^Row_Data, id: i64) -> sqlite.Error {
	if err := sqlite.bind_i64(st, 1, id); err != .None {
		return err
	}
	if err := sqlite.bind_text(st, 2, row_email(row)); err != .None {
		return err
	}
	if err := sqlite.bind_text(st, 3, row_name(row)); err != .None {
		return err
	}
	if err := sqlite.bind_i64(st, 4, row.age); err != .None {
		return err
	}
	return sqlite.bind_f64(st, 5, row.score)
}

@(private, require_results)
write_done :: proc(st: ^sqlite.Prepared_Stmt) -> sqlite.Error {
	res, err := sqlite.step(st)
	if err != .None {
		return err
	}
	if res != .Done {
		return .Invalid_Argument
	}
	sqlite.stmt_reset(st)
	return .None
}

@(private, require_results)
count_rows :: proc(db: ^sqlite.DB) -> (n: i64, err: sqlite.Error) {
	st, perr := sqlite.prepare(db, "SELECT COUNT(*) FROM bench")
	if perr != .None {
		return 0, perr
	}
	defer sqlite.stmt_finalize(&st)
	res, serr := sqlite.step(&st)
	if serr != .None {
		return 0, serr
	}
	if res != .Row {
		return 0, .Invalid_Argument
	}
	return sqlite.column_i64(&st, 0), .None
}

@(private)
bench_insert :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "insert 10k rows txn"
	st, perr := sqlite.prepare(db, INSERT_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	ok := true
	if err := sqlite.exec(db, "BEGIN"); err != .None {
		fmt.eprintfln("%s %s: begin failed: %v", mode, name, err)
		ok = false
	} else {
		for i in 0 ..< len(rows) {
			if berr := bind_row(&st, &rows[i], i64(i + 1)); berr != .None {
				fmt.eprintfln("%s %s: bind row %d failed: %v", mode, name, i, berr)
				ok = false
				break
			}
			res, serr := sqlite.step(&st)
			if serr != .None || res != .Done {
				fmt.eprintfln("%s %s: insert row %d failed: %v", mode, name, i, serr)
				ok = false
				break
			}
			sqlite.stmt_reset(&st)
		}
		if ok {
			if cerr := sqlite.exec(db, "COMMIT"); cerr != .None {
				fmt.eprintfln("%s %s: commit failed: %v", mode, name, cerr)
				ok = false
			}
		}
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok {
		n, err := count_rows(db)
		if err != .None || n != i64(len(rows)) {
			fmt.eprintfln("%s %s: row count %d != %d (%v)", mode, name, n, len(rows), err)
			ok = false
		}
	}
	return finish_times(mode, name, len(rows), wall_s, cpu_s, peak, ok)
}

@(private)
bench_select_all :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "select * full scan 10k"
	st, perr := sqlite.prepare(db, SELECT_ALL_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	for {
		res, serr := sqlite.step(&st)
		if serr != .None {
			fmt.eprintfln("%s %s: step failed: %v", mode, name, serr)
			ok = false
			break
		}
		if res == .Done {
			break
		}
		if res != .Row {
			fmt.eprintfln("%s %s: unexpected step result", mode, name)
			ok = false
			break
		}
		fold_i64(sqlite.column_i64(&st, 0))
		fold_text(sqlite.column_text(&st, 1))
		fold_text(sqlite.column_text(&st, 2))
		fold_i64(sqlite.column_i64(&st, 3))
		fold_f64(sqlite.column_f64(&st, 4))
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok && count != len(rows) {
		fmt.eprintfln("%s %s: row count %d != %d", mode, name, count, len(rows))
		ok = false
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}

@(private)
bench_struct_scan :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "struct plan borrowed scan"
	st, perr := sqlite.prepare(db, SELECT_COLS_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	plan, berr := sqlite.struct_plan_build(Bench_Row, &st, sqlite.Scan_Options{strict_columns = true})
	if berr != .None {
		fmt.eprintfln("%s %s: plan build failed: %v", mode, name, berr)
		return failed_result(mode, name)
	}
	defer sqlite.struct_plan_destroy(&plan)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	row: Bench_Row
	for {
		res, serr := sqlite.step(&st)
		if serr != .None {
			fmt.eprintfln("%s %s: step failed: %v", mode, name, serr)
			ok = false
			break
		}
		if res == .Done {
			break
		}
		if res != .Row {
			fmt.eprintfln("%s %s: unexpected step result", mode, name)
			ok = false
			break
		}
		if scan_err := sqlite.scan_stmt_borrowed(&plan, &st, &row); scan_err != .None {
			fmt.eprintfln("%s %s: scan failed: %v", mode, name, scan_err)
			ok = false
			break
		}
		fold_i64(row.id)
		fold_text(row.email)
		fold_text(row.name)
		fold_i64(row.age)
		fold_f64(row.score)
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok && count != len(rows) {
		fmt.eprintfln("%s %s: row count %d != %d", mode, name, count, len(rows))
		ok = false
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}

@(private)
bench_manual_scan :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "manual strict column scan"
	st, perr := sqlite.prepare(db, SELECT_COLS_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	for {
		res, serr := sqlite.step(&st)
		if serr != .None {
			fmt.eprintfln("%s %s: step failed: %v", mode, name, serr)
			ok = false
			break
		}
		if res == .Done {
			break
		}
		if res != .Row {
			fmt.eprintfln("%s %s: unexpected step result", mode, name)
			ok = false
			break
		}
		if sqlite.column_is_null(&st, 0) || sqlite.column_type(&st, 0) != .Integer ||
		   sqlite.column_is_null(&st, 1) || sqlite.column_type(&st, 1) != .Text ||
		   sqlite.column_is_null(&st, 2) || sqlite.column_type(&st, 2) != .Text ||
		   sqlite.column_is_null(&st, 3) || sqlite.column_type(&st, 3) != .Integer ||
		   sqlite.column_is_null(&st, 4) || sqlite.column_type(&st, 4) != .Real {
			fmt.eprintfln("%s %s: strict column check failed", mode, name)
			ok = false
			break
		}
		fold_i64(sqlite.column_i64(&st, 0))
		fold_text(sqlite.column_text(&st, 1))
		fold_text(sqlite.column_text(&st, 2))
		fold_i64(sqlite.column_i64(&st, 3))
		fold_f64(sqlite.column_f64(&st, 4))
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok && count != len(rows) {
		fmt.eprintfln("%s %s: row count %d != %d", mode, name, count, len(rows))
		ok = false
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}

@(private)
bench_rowid_lookup :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "rowid point lookup 10k"
	st, perr := sqlite.prepare(db, SELECT_ID_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	for i in 0 ..< len(rows) {
		if err := sqlite.bind_i64(&st, 1, i64(i + 1)); err != .None {
			fmt.eprintfln("%s %s: bind failed: %v", mode, name, err)
			ok = false
			break
		}
		res, serr := sqlite.step(&st)
		if serr != .None || res != .Row {
			fmt.eprintfln("%s %s: lookup %d failed: %v", mode, name, i, serr)
			ok = false
			break
		}
		id := sqlite.column_i64(&st, 0)
		if id != i64(i + 1) {
			fmt.eprintfln("%s %s: lookup %d got id %d", mode, name, i, id)
			ok = false
			break
		}
		fold_i64(id)
		fold_text(sqlite.column_text(&st, 1))
		fold_text(sqlite.column_text(&st, 2))
		fold_i64(sqlite.column_i64(&st, 3))
		fold_f64(sqlite.column_f64(&st, 4))
		sqlite.stmt_reset(&st)
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok && count != len(rows) {
		fmt.eprintfln("%s %s: count %d != %d", mode, name, count, len(rows))
		ok = false
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}

@(private)
bench_index_lookup :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "index email lookup 10k"
	if err := sqlite.exec(db, "CREATE INDEX idx_bench_email ON bench(email)"); err != .None {
		fmt.eprintfln("%s %s: create index failed: %v", mode, name, err)
		return failed_result(mode, name)
	}
	st, perr := sqlite.prepare(db, SELECT_EMAIL_SQL)
	if perr != .None {
		fmt.eprintfln("%s %s: prepare failed: %v", mode, name, perr)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&st)
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	for i in 0 ..< len(rows) {
		if err := sqlite.bind_text(&st, 1, row_email(&rows[i])); err != .None {
			fmt.eprintfln("%s %s: bind failed: %v", mode, name, err)
			ok = false
			break
		}
		res, serr := sqlite.step(&st)
		if serr != .None || res != .Row {
			fmt.eprintfln("%s %s: lookup %d failed: %v", mode, name, i, serr)
			ok = false
			break
		}
		id := sqlite.column_i64(&st, 0)
		if id != i64(i + 1) {
			fmt.eprintfln("%s %s: lookup %d got id %d", mode, name, i, id)
			ok = false
			break
		}
		fold_i64(id)
		fold_text(sqlite.column_text(&st, 1))
		fold_text(sqlite.column_text(&st, 2))
		fold_i64(sqlite.column_i64(&st, 3))
		fold_f64(sqlite.column_f64(&st, 4))
		sqlite.stmt_reset(&st)
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	peak := current_peak_rss_kb()
	if ok && count != len(rows) {
		fmt.eprintfln("%s %s: count %d != %d", mode, name, count, len(rows))
		ok = false
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}

@(private)
bench_savepoints :: proc(db: ^sqlite.DB, rows: []Row_Data, mode: string) -> Result {
	name := "savepoint rollback 1k"
	sp_st, sp_err := sqlite.prepare(db, "SAVEPOINT sp")
	if sp_err != .None {
		fmt.eprintfln("%s %s: prepare savepoint failed: %v", mode, name, sp_err)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&sp_st)
	ins_st, ins_err := sqlite.prepare(db, INSERT_SQL)
	if ins_err != .None {
		fmt.eprintfln("%s %s: prepare insert failed: %v", mode, name, ins_err)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&ins_st)
	rb_st, rb_err := sqlite.prepare(db, "ROLLBACK TO sp")
	if rb_err != .None {
		fmt.eprintfln("%s %s: prepare rollback failed: %v", mode, name, rb_err)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&rb_st)
	rel_st, rel_err := sqlite.prepare(db, "RELEASE sp")
	if rel_err != .None {
		fmt.eprintfln("%s %s: prepare release failed: %v", mode, name, rel_err)
		return failed_result(mode, name)
	}
	defer sqlite.stmt_finalize(&rel_st)
	if err := sqlite.exec(db, "BEGIN"); err != .None {
		fmt.eprintfln("%s %s: begin failed: %v", mode, name, err)
		return failed_result(mode, name)
	}
	reset_peak_rss()
	cpu_start := self_cpu_seconds()
	wall_start := time.tick_now()
	count := 0
	ok := true
	for i in 0 ..< SAVEPOINT_CYCLES {
		if err := write_done(&sp_st); err != .None {
			fmt.eprintfln("%s %s: savepoint %d failed: %v", mode, name, i, err)
			ok = false
			break
		}
		if err := bind_row(&ins_st, &rows[0], 1_000_000 + i64(i)); err != .None {
			fmt.eprintfln("%s %s: bind %d failed: %v", mode, name, i, err)
			ok = false
			break
		}
		if err := write_done(&ins_st); err != .None {
			fmt.eprintfln("%s %s: insert %d failed: %v", mode, name, i, err)
			ok = false
			break
		}
		if err := write_done(&rb_st); err != .None {
			fmt.eprintfln("%s %s: rollback %d failed: %v", mode, name, i, err)
			ok = false
			break
		}
		if err := write_done(&rel_st); err != .None {
			fmt.eprintfln("%s %s: release %d failed: %v", mode, name, i, err)
			ok = false
			break
		}
		count += 1
	}
	wall_s := time.duration_seconds(time.tick_diff(wall_start, time.tick_now()))
	cpu_s := self_cpu_seconds() - cpu_start
	if ok {
		if cerr := sqlite.exec(db, "COMMIT"); cerr != .None {
			fmt.eprintfln("%s %s: commit failed: %v", mode, name, cerr)
			ok = false
		}
	} else {
		_ = sqlite.exec(db, "ROLLBACK")
	}
	peak := current_peak_rss_kb()
	if ok {
		n, err := count_rows(db)
		if err != .None || n != i64(len(rows)) {
			fmt.eprintfln("%s %s: row count %d != %d (%v)", mode, name, n, len(rows), err)
			ok = false
		}
	}
	return finish_times(mode, name, count, wall_s, cpu_s, peak, ok)
}
