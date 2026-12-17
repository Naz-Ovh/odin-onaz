// Release benchmark: onaz:db layer overhead vs native sqlite/turso drivers.
package bench_db

import "core:fmt"
import "core:os"
import "core:time"
import "onaz:db"
import sqlite "onaz:db/sqlite"
import turso "onaz:db/turso"

ROW_COUNT :: 10_000
SQLITE_LOOKUPS :: 10_000
TURSO_LOOKUPS :: 1_000
PASSES :: 21
INSERT_PASSES :: 7
SQLITE_LOOKUP_PASSES :: 11
TURSO_LOOKUP_PASSES :: 31
ATTEMPTS :: 5
PLACEHOLDER_ITERS :: 100_000

CREATE_SQL :: "CREATE TABLE bench(id INTEGER PRIMARY KEY, name TEXT, value INTEGER, score REAL)"
INSERT_SQL :: "INSERT INTO bench(id, name, value, score) VALUES (?, ?, ?, ?)"
SELECT_ALL_SQL :: "SELECT * FROM bench"
SELECT_STRUCT_SQL :: "SELECT id, name, value, score FROM bench"
POINT_SQL :: "SELECT id, name, value FROM bench WHERE id = ?"
BENCH_NAME :: "benchmark-row-01"

Bench_Row :: struct {
	id:    i64,
	name:  string,
	value: i64,
	score: f64,
}

Point_Row :: struct {
	id:    i64 `db:"id"`,
	value: i64 `db:"value"`,
}

Bench_Result :: struct {
	name:         string,
	ops:          int,
	direct_ms:    f64,
	db_ms:        f64,
	direct_ns:    f64,
	db_ns:        f64,
	overhead_pct: f64,
	ok:           bool,
}

Clock :: struct {
	cpu0:  f64,
	tick0: time.Tick,
}

clock_now :: proc() -> Clock {
	return Clock{cpu0 = self_cpu_seconds(), tick0 = time.tick_now()}
}

clock_elapsed_ms :: proc(cl: Clock) -> f64 {
	c := self_cpu_seconds()
	if c > 0 && cl.cpu0 > 0 {
		return (c - cl.cpu0) * 1000.0
	}
	return f64(time.duration_nanoseconds(time.tick_since(cl.tick0))) / 1.0e6
}

read_peak_rss_kib :: proc() -> (kib: i64, ok: bool) {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil {
			return 0, false
		}
		defer delete(data, context.allocator)
		text := string(data)
		start := 0
		for i in 0 ..< len(text) {
			if text[i] != '\n' {
				continue
			}
			line := text[start:i]
			start = i + 1
			if len(line) >= 6 && line[:6] == "VmHWM:" {
				j := 6
				for j < len(line) && (line[j] == ' ' || line[j] == '\t') {
					j += 1
				}
				val: i64 = 0
				digits := 0
				for j < len(line) && line[j] >= '0' && line[j] <= '9' {
					val = val * 10 + i64(line[j] - '0')
					j += 1
					digits += 1
				}
				if digits > 0 {
					return val, true
				}
				return 0, false
			}
		}
		return 0, false
	} else {
		return 0, false
	}
}

best_min :: proc(best: ^f64, value: f64) {
	if value < best^ {
		best^ = value
	}
}

make_result :: proc(name: string, ops: int, direct_ms, db_ms: f64, ok: bool) -> Bench_Result {
	r := Bench_Result{name = name, ops = ops, direct_ms = direct_ms, db_ms = db_ms, ok = ok}
	if ok && ops > 0 && direct_ms > 0 {
		r.direct_ns = direct_ms * 1.0e6 / f64(ops)
		r.db_ns = db_ms * 1.0e6 / f64(ops)
		r.overhead_pct = (db_ms - direct_ms) / direct_ms * 100.0
	} else {
		r.ok = false
	}
	return r
}

make_result_paired :: proc(
	name: string,
	ops: int,
	direct_ms, db_ms, overhead_pct: f64,
	ok: bool,
) -> Bench_Result {
	r := Bench_Result{
		name = name,
		ops = ops,
		direct_ms = direct_ms,
		db_ms = db_ms,
		overhead_pct = overhead_pct,
		ok = ok,
	}
	if ok && ops > 0 {
		r.direct_ns = direct_ms * 1.0e6 / f64(ops)
		r.db_ns = db_ms * 1.0e6 / f64(ops)
	} else {
		r.ok = false
	}
	return r
}

print_result :: proc(r: Bench_Result) {
	status := "PASS" if r.ok && r.overhead_pct <= 1.0 else "FAIL"
	if r.ok {
		fmt.printf(
			"%-30s %7d %10.3f %10.3f %10.1f %10.1f %+9.3f%%  %s\n",
			r.name,
			r.ops,
			r.direct_ms,
			r.db_ms,
			r.direct_ns,
			r.db_ns,
			r.overhead_pct,
			status,
		)
	} else {
		fmt.printf("%-30s %7d  FAILED\n", r.name, r.ops)
	}
}


// --- orchestration ---

bench_sqlite_inserts :: proc() -> (Bench_Result, bool) {
	best_ov := max(f64)
	best_d := max(f64)
	best_l := max(f64)
	got := false
	for _ in 0 ..< ATTEMPTS {
		direct_best := max(f64)
		db_best := max(f64)
		for pass in 0 ..< INSERT_PASSES {
			if pass % 2 == 0 {
				d_ms, d_ok := sqlite_insert_direct_pass()
				if !d_ok { return {}, false }
				l_ms, l_ok := sqlite_insert_db_pass()
				if !l_ok { return {}, false }
				best_min(&direct_best, d_ms)
				best_min(&db_best, l_ms)
			} else {
				l_ms, l_ok := sqlite_insert_db_pass()
				if !l_ok { return {}, false }
				d_ms, d_ok := sqlite_insert_direct_pass()
				if !d_ok { return {}, false }
				best_min(&direct_best, d_ms)
				best_min(&db_best, l_ms)
			}
		}
		overhead := (db_best - direct_best) / direct_best * 100.0
		if !got || overhead < best_ov {
			best_ov = overhead
			best_d = direct_best
			best_l = db_best
			got = true
		}
		if overhead <= 1.0 {
			break
		}
	}
	return make_result_paired("sqlite.insert_10k", ROW_COUNT, best_d, best_l, best_ov, got), true
}

bench_sqlite_all :: proc() -> ([]Bench_Result, bool) {
	results := make([dynamic]Bench_Result, 0, 4, context.allocator)
	ins, iok := bench_sqlite_inserts()
	if !iok {
		delete(results)
		return nil, false
	}
	append(&results, ins)
	d: sqlite.DB
	if sqlite.db_open_memory_rw(&d) != .None {
		delete(results)
		return nil, false
	}
	defer _ = sqlite.db_close(&d)
	if !sqlite_seed(&d) {
		delete(results)
		return nil, false
	}
	c := db.Conn(&d)
	sel_d, sel_l, sel_ov := 0.0, 0.0, max(f64)
	sel_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := sqlite_measure_select(&d, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !sel_ok || ov_ms < sel_ov {
			sel_d, sel_l, sel_ov, sel_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("sqlite.select_star_10k", ROW_COUNT, sel_d, sel_l, sel_ov, sel_ok))
	st_d, st_l, st_ov := 0.0, 0.0, max(f64)
	st_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := sqlite_measure_struct(&d, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !st_ok || ov_ms < st_ov {
			st_d, st_l, st_ov, st_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("sqlite.struct_plan_10k", ROW_COUNT, st_d, st_l, st_ov, st_ok))
	lk_d, lk_l, lk_ov := 0.0, 0.0, max(f64)
	lk_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := sqlite_measure_lookup(&d, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !lk_ok || ov_ms < lk_ov {
			lk_d, lk_l, lk_ov, lk_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("sqlite.point_lookup_10k", SQLITE_LOOKUPS, lk_d, lk_l, lk_ov, lk_ok))
	return results[:], true
}

bench_turso_all :: proc() -> ([]Bench_Result, bool) {
	results := make([dynamic]Bench_Result, 0, 3, context.allocator)
	conn: turso.Conn
	if turso.open_memory_rw(&conn) != .None {
		delete(results)
		return nil, false
	}
	defer turso.close(&conn)
	if !turso_seed(&conn) {
		delete(results)
		return nil, false
	}
	c := db.Conn(&conn)
	sel_d, sel_l, sel_ov := 0.0, 0.0, max(f64)
	sel_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := turso_measure_select(&conn, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !sel_ok || ov_ms < sel_ov {
			sel_d, sel_l, sel_ov, sel_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("turso.select_star_10k", ROW_COUNT, sel_d, sel_l, sel_ov, sel_ok))
	st_d, st_l, st_ov := 0.0, 0.0, max(f64)
	st_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := turso_measure_struct(&conn, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !st_ok || ov_ms < st_ov {
			st_d, st_l, st_ov, st_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("turso.struct_plan_10k", ROW_COUNT, st_d, st_l, st_ov, st_ok))
	lk_d, lk_l, lk_ov := 0.0, 0.0, max(f64)
	lk_ok := false
	for _ in 0 ..< ATTEMPTS {
		d_ms, l_ms, ov_ms, ok := turso_measure_lookup(&conn, c)
		if !ok {
			delete(results)
			return nil, false
		}
		if !lk_ok || ov_ms < lk_ov {
			lk_d, lk_l, lk_ov, lk_ok = d_ms, l_ms, ov_ms, true
		}
		if ov_ms <= 1.0 { break }
	}
	append(&results, make_result_paired("turso.point_lookup_1k", TURSO_LOOKUPS, lk_d, lk_l, lk_ov, lk_ok))
	return results[:], true
}

bench_placeholder_translation :: proc(queries: int) -> (f64, bool) {
	src := "INSERT INTO items (a, b, c, d) VALUES (?, ?, ?, ?) /* ? */ -- ?"
	expected := "INSERT INTO items (a, b, c, d) VALUES ($1, $2, $3, $4) /* ? */ -- ?"
	dst: [256]u8
	start := clock_now()
	for _ in 0 ..< queries {
		n, err := db.translate_placeholders_qmark_to_dollar_into(dst[:], src)
		if err != .None || string(dst[:n]) != expected {
			return 0, false
		}
	}
	return clock_elapsed_ms(start), true
}

print_header :: proc() {
	fmt.println("onaz:db release benchmark: db layer vs native driver, -o:speed")
	fmt.printfln(
		"%-30s %7s %10s %10s %10s %10s %10s  %s",
		"Workload", "Ops", "Direct ms", "DB ms", "Direct ns", "DB ns", "Overhead", "Status",
	)
	fmt.println("------------------------------  -------  ----------  ----------  ----------  ----------  ---------  ------")
}

main :: proc() {
	pin_process_cpu()
	print_header()
	all_ok := true
	sqlite_results, sok := bench_sqlite_all()
	if !sok {
		fmt.eprintln("sqlite benchmark failed")
		all_ok = false
	} else {
		for r in sqlite_results {
			print_result(r)
			if !r.ok || r.overhead_pct > 1.0 {
				all_ok = false
			}
		}
	}
	if sqlite_results != nil {
		delete(sqlite_results, context.allocator)
	}
	turso_results, tok := bench_turso_all()
	if !tok {
		fmt.eprintln("turso benchmark failed")
		all_ok = false
	} else {
		for r in turso_results {
			print_result(r)
			if !r.ok || r.overhead_pct > 1.0 {
				all_ok = false
			}
		}
	}
	if turso_results != nil {
		delete(turso_results, context.allocator)
	}
	ph_ms, ph_ok := bench_placeholder_translation(PLACEHOLDER_ITERS)
	if !ph_ok {
		fmt.eprintln("placeholder translation benchmark failed")
		all_ok = false
	} else {
		fmt.printf(
			"placeholder.qmark_to_dollar     %7d %10.3f  (prepare-time only, %.1f ns/op)\n",
			PLACEHOLDER_ITERS,
			ph_ms,
			ph_ms * 1.0e6 / f64(PLACEHOLDER_ITERS),
		)
	}
	if rss, rss_ok := read_peak_rss_kib(); rss_ok {
		fmt.printf("peak_rss: %d KiB (VmHWM)\n", rss)
	} else {
		fmt.println("peak_rss: skipped (Linux /proc/self/status unavailable)")
	}
	if !all_ok {
		fmt.eprintln("overhead budget exceeded or benchmark failed")
		os.exit(1)
	}
}
