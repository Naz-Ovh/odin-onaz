// Release benchmark for db/sqlite against in-memory and /tmp file-journal databases.
package bench_sqlite

import "core:fmt"
import "core:os"
import sqlite "onaz:db/sqlite"

ROW_COUNT :: 10_000
SAVEPOINT_CYCLES :: 1_000
BENCH_DB_PATH :: "/tmp/onaz_bench_sqlite.db"
BENCH_JOURNAL_PATH :: "/tmp/onaz_bench_sqlite.db-journal"

CREATE_TABLE_SQL :: "CREATE TABLE bench(id INTEGER PRIMARY KEY, email TEXT, name TEXT, age INTEGER, score REAL)"
INSERT_SQL :: "INSERT INTO bench(id, email, name, age, score) VALUES (?, ?, ?, ?, ?)"
SELECT_ALL_SQL :: "SELECT * FROM bench"
SELECT_COLS_SQL :: "SELECT id, email, name, age, score FROM bench"
SELECT_ID_SQL :: "SELECT id, email, name, age, score FROM bench WHERE id = ?"
SELECT_EMAIL_SQL :: "SELECT id, email, name, age, score FROM bench WHERE email = ?"

g_peak_max: int

Result :: struct {
	mode:     string,
	name:     string,
	ops:      int,
	wall_ms:  f64,
	cpu_ms:   f64,
	ns_op:    f64,
	rows_s:   f64,
	peak_kib: int,
	ok:       bool,
}

// current_peak_rss_kb reads VmHWM from /proc/self/status on Linux.
current_peak_rss_kb :: proc() -> int {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file("/proc/self/status", context.allocator)
		if err != nil || len(data) == 0 {
			return 0
		}
		defer delete(data)
		for i := 0; i + 6 <= len(data); i += 1 {
			if data[i] == 'V' && data[i + 1] == 'm' && data[i + 2] == 'H' &&
			   data[i + 3] == 'W' && data[i + 4] == 'M' && data[i + 5] == ':' {
				k := i + 6
				for k < len(data) && (data[k] == ' ' || data[k] == '\t') {
					k += 1
				}
				v := 0
				for k < len(data) && data[k] >= '0' && data[k] <= '9' {
					v = v * 10 + int(data[k] - '0')
					k += 1
				}
				return v
			}
		}
		return 0
	} else {
		return 0
	}
}

// reset_peak_rss resets the per-workload peak RSS high-water mark on Linux.
reset_peak_rss :: proc() {
	when ODIN_OS == .Linux {
		_ = os.write_entire_file("/proc/self/clear_refs", []u8{'5', '\n'})
	}
}

@(private, require_results)
finish_times :: proc(
	mode, name: string,
	ops: int,
	wall_s, cpu_s: f64,
	peak_kib: int,
	ok: bool,
) -> Result {
	r := Result{mode = mode, name = name, ops = ops, peak_kib = peak_kib, ok = ok}
	wall_seconds := wall_s
	cpu_seconds := cpu_s
	if wall_seconds <= 0 {
		wall_seconds = 1.0e-12
	}
	if cpu_seconds <= 0 {
		cpu_seconds = wall_seconds
	}
	r.wall_ms = wall_seconds * 1000.0
	r.cpu_ms = cpu_seconds * 1000.0
	if peak_kib > g_peak_max {
		g_peak_max = peak_kib
	}
	if ops > 0 {
		r.ns_op = cpu_seconds * 1.0e9 / f64(ops)
		r.rows_s = f64(ops) / wall_seconds
	} else {
		r.ok = false
	}
	return r
}

@(private, require_results)
failed_result :: proc(mode, name: string) -> Result {
	return Result{mode = mode, name = name}
}

@(private)
print_header :: proc() {
	fmt.println("sqlite release benchmark: odin -o:speed, 10,000 rows (in-memory and /tmp file journal)")
	fmt.printfln(
		"%-4s  %-32s  %7s  %9s  %8s  %9s  %11s  %9s",
		"Mode", "Workload", "Ops", "Wall ms", "CPU ms", "ns/op", "Rows/s", "VmHWM KiB",
	)
	fmt.println("----  --------------------------------  -------  ---------  --------  ---------  -----------  ---------")
}

@(private)
print_result :: proc(r: Result) {
	fmt.printfln(
		"%-4s  %-32s  %7d  %9.3f  %8.3f  %9.3f  %11.0f  %9d",
		r.mode, r.name, r.ops, r.wall_ms, r.cpu_ms, r.ns_op, r.rows_s, r.peak_kib,
	)
}

@(private)
print_struct_overhead :: proc(struct_r, manual_r: Result) {
	if !struct_r.ok || !manual_r.ok || manual_r.ns_op <= 0 {
		fmt.printfln("%s struct borrowed scan: n/a, manual strict scan: n/a, overhead: n/a", struct_r.mode)
		return
	}
	overhead := (struct_r.ns_op - manual_r.ns_op) / manual_r.ns_op * 100.0
	fmt.printfln(
		"%s struct borrowed scan: %.3f ns/row, manual strict scan: %.3f ns/row, overhead: %+.2f%%",
		struct_r.mode, struct_r.ns_op, manual_r.ns_op, overhead,
	)
}

@(private)
run_backend :: proc(mode: string, rows: []Row_Data) -> bool {
	db: sqlite.DB
	if mode == "mem" {
		if err := sqlite.db_open_memory_rw(&db); err != .None {
			fmt.eprintfln("mem: db_open_memory_rw failed: %v", err)
			return false
		}
	} else {
		_ = os.remove(BENCH_DB_PATH)
		_ = os.remove(BENCH_JOURNAL_PATH)
		defer _ = os.remove(BENCH_DB_PATH)
		defer _ = os.remove(BENCH_JOURNAL_PATH)
		if err := sqlite.db_open_file_rw(&db, BENCH_DB_PATH); err != .None {
			fmt.eprintfln("file: db_open_file_rw failed: %v", err)
			return false
		}
	}
	defer _ = sqlite.db_close(&db)
	if err := sqlite.exec(&db, CREATE_TABLE_SQL); err != .None {
		fmt.eprintfln("%s: create table failed: %v", mode, err)
		return false
	}
	ok := true
	r_insert := bench_insert(&db, rows, mode)
	print_result(r_insert)
	ok = ok && r_insert.ok
	r_scan := bench_select_all(&db, rows, mode)
	print_result(r_scan)
	ok = ok && r_scan.ok
	r_struct := bench_struct_scan(&db, rows, mode)
	print_result(r_struct)
	ok = ok && r_struct.ok
	r_manual := bench_manual_scan(&db, rows, mode)
	print_result(r_manual)
	ok = ok && r_manual.ok
	print_struct_overhead(r_struct, r_manual)
	r_rowid := bench_rowid_lookup(&db, rows, mode)
	print_result(r_rowid)
	ok = ok && r_rowid.ok
	r_index := bench_index_lookup(&db, rows, mode)
	print_result(r_index)
	ok = ok && r_index.ok
	r_sp := bench_savepoints(&db, rows, mode)
	print_result(r_sp)
	ok = ok && r_sp.ok
	return ok
}

main :: proc() {
	rows := make([]Row_Data, ROW_COUNT)
	defer delete(rows)
	fill_dataset(rows)
	print_header()
	all_ok := true
	if !run_backend("mem", rows) {
		all_ok = false
	}
	fmt.println("")
	if !run_backend("file", rows) {
		all_ok = false
	}
	peak := max(current_peak_rss_kb(), g_peak_max)
	fmt.println("")
	fmt.printfln("checksum: %d", g_sink)
	fmt.printfln("Overall peak RSS (VmHWM): %d KiB (%.2f MiB)", peak, f64(peak) / 1024.0)
	if !all_ok {
		fmt.eprintln("one or more sqlite benchmark workloads failed")
		os.exit(1)
	}
}
