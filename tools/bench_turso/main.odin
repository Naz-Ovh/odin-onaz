// Phase 3 benchmark for db/turso: insert, scan, struct scan, seek, WAL checkpoint.
package bench_turso

import "core:fmt"
import "core:os"
import "core:time"
import "onaz:db/turso"

BENCH_ROWS :: 10_000
POINT_LOOKUPS :: 1_000
SCAN_RUNS :: 5
SCAN_PASSES :: 2
CHECKPOINT_CYCLES :: 8
CHECKPOINT_ROWS :: 500

Bench_Row :: struct {
	id:    i64,
	name:  string,
	value: i64,
	score: f64,
}

ns_per_row :: proc(ns: i64, rows: int) -> f64 {
	if rows <= 0 {
		return 0
	}
	return f64(ns) / f64(rows)
}

elapsed_ns :: proc(start: time.Tick) -> i64 {
	return time.duration_nanoseconds(time.tick_since(start))
}

read_peak_rss_kib :: proc() -> (kib: i64, ok: bool) {
	when ODIN_OS == .Linux {
		data, err := os.read_entire_file_from_path("/proc/self/status", context.allocator)
		if err != nil {
			return 0, false
		}
		defer delete(data, context.allocator)
		text := string(data)
		lines := 0
		for i in 0 ..< len(text) {
			if text[i] != '\n' {
				continue
			}
			line := text[lines:i]
			lines = i + 1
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

run_insert_bench :: proc(c: ^turso.Conn) -> (elapsed: i64, ok: bool) {
	if err := turso.exec(c, "CREATE TABLE bench(id INTEGER PRIMARY KEY, name TEXT, value INTEGER, score REAL)"); err != .None {
		fmt.eprintln("create table failed:", err)
		return 0, false
	}
	st, perr := turso.prepare(c, "INSERT INTO bench(id, name, value, score) VALUES (?, ?, ?, ?)")
	if perr != .None {
		fmt.eprintln("prepare insert failed:", perr)
		return 0, false
	}
	defer turso.stmt_finalize(&st)
	if err := turso.tx_begin(c); err != .None {
		fmt.eprintln("tx_begin failed:", err)
		return 0, false
	}
	start := time.tick_now()
	name := "benchmark-row-01"
	for i in 1 ..= BENCH_ROWS {
		if err := turso.bind_i64(&st, 1, i64(i)); err != .None { return 0, false }
		if err := turso.bind_text(&st, 2, name); err != .None { return 0, false }
		if err := turso.bind_i64(&st, 3, i64(i) * 10); err != .None { return 0, false }
		if err := turso.bind_f64(&st, 4, f64(i) * 0.5); err != .None { return 0, false }
		res, serr := turso.step(&st)
		if serr != .None || res != .Done {
			fmt.eprintln("insert step failed:", serr)
			return 0, false
		}
		turso.stmt_reset(&st)
	}
	if err := turso.tx_commit(c); err != .None {
		fmt.eprintln("tx_commit failed:", err)
		return 0, false
	}
	elapsed = elapsed_ns(start)
	return elapsed, true
}

run_scan_bench :: proc(c: ^turso.Conn) -> (elapsed: i64, ok: bool) {
	st, perr := turso.prepare(c, "SELECT id, name, value, score FROM bench")
	if perr != .None {
		fmt.eprintln("prepare scan failed:", perr)
		return 0, false
	}
	defer turso.stmt_finalize(&st)
	sink: i64 = 0
	best := max(i64)
	for run in 0 ..< SCAN_RUNS {
		start := time.tick_now()
		for _ in 0 ..< SCAN_PASSES {
			turso.stmt_reset(&st)
			for {
				res, serr := turso.step(&st)
				if serr != .None {
					fmt.eprintln("scan step failed:", serr)
					return 0, false
				}
				if res == .Done {
					break
				}
				sink += turso.column_i64(&st, 0)
				sink += i64(len(turso.column_text(&st, 1)))
				sink += turso.column_i64(&st, 2)
				sink += i64(turso.column_f64(&st, 3))
			}
		}
		dt := elapsed_ns(start)
		if dt < best {
			best = dt
		}
		_ = run
	}
	if sink == 0 {
		fmt.eprintln("scan sink invalid")
		return 0, false
	}
	return best / i64(SCAN_PASSES), true
}

run_struct_scan_bench :: proc(
	c: ^turso.Conn,
) -> (struct_ns: i64, manual_ns: i64, ok: bool, overhead_pct: f64) {
	st, perr := turso.prepare(c, "SELECT id, name, value, score FROM bench")
	if perr != .None {
		fmt.eprintln("prepare struct scan failed:", perr)
		return 0, 0, false, 0
	}
	defer turso.stmt_finalize(&st)
	plan, berr := turso.struct_plan_build(
		Bench_Row, &st, turso.Scan_Options{strict_columns = true}, context.allocator)
	if berr != .None {
		fmt.eprintln("struct plan failed:", berr)
		return 0, 0, false, 0
	}
	defer turso.struct_plan_destroy(&plan)
	sink: i64 = 0
	best_struct := max(i64)
	best_manual := max(i64)
	for run in 0 ..< SCAN_RUNS {
		start_struct := time.tick_now()
		for _ in 0 ..< SCAN_PASSES {
			turso.stmt_reset(&st)
			for {
				res, serr := turso.step(&st)
				if serr != .None {
					fmt.eprintln("struct scan step failed:", serr)
					return 0, 0, false, 0
				}
				if res == .Done {
					break
				}
				row: Bench_Row
				if err := turso.scan_stmt_borrowed(&plan, &st, &row); err != .None {
					fmt.eprintln("scan_stmt_borrowed failed:", err)
					return 0, 0, false, 0
				}
				sink += row.id + row.value + i64(len(row.name)) + i64(row.score)
			}
		}
		dt_struct := elapsed_ns(start_struct)
		if dt_struct < best_struct {
			best_struct = dt_struct
		}
		start_manual := time.tick_now()
		for _ in 0 ..< SCAN_PASSES {
			turso.stmt_reset(&st)
			for {
				res, serr := turso.step(&st)
				if serr != .None {
					fmt.eprintln("manual scan step failed:", serr)
					return 0, 0, false, 0
				}
				if res == .Done {
					break
				}
				m0 := turso.column_value(&st, 0)
				if m0.kind != .Int { return 0, 0, false, 0 }
				m1 := turso.column_value(&st, 1)
				if m1.kind != .Text { return 0, 0, false, 0 }
				m2 := turso.column_value(&st, 2)
				if m2.kind != .Int { return 0, 0, false, 0 }
				m3 := turso.column_value(&st, 3)
				if m3.kind != .Real { return 0, 0, false, 0 }
				sink += m0.i + m2.i + i64(len(m1.bytes)) + i64(m3.r)
			}
		}
		dt_manual := elapsed_ns(start_manual)
		if dt_manual < best_manual {
			best_manual = dt_manual
		}
		_ = run
	}
	best_struct /= i64(SCAN_PASSES)
	best_manual /= i64(SCAN_PASSES)
	if sink == 0 {
		return 0, 0, false, 0
	}
	if best_manual <= 0 {
		return 0, 0, false, 0
	}
	overhead_pct = (f64(best_struct) - f64(best_manual)) / f64(best_manual) * 100.0
	return best_struct, best_manual, true, overhead_pct
}

run_point_lookup_bench :: proc(c: ^turso.Conn) -> (elapsed: i64, ok: bool) {
	st, perr := turso.prepare(c, "SELECT id, name, value FROM bench WHERE id = ?")
	if perr != .None {
		fmt.eprintln("prepare lookup failed:", perr)
		return 0, false
	}
	defer turso.stmt_finalize(&st)
	sink: i64 = 0
	start := time.tick_now()
	for i in 0 ..< POINT_LOOKUPS {
		id := i64((i * 7919) % BENCH_ROWS + 1)
		if err := turso.bind_i64(&st, 1, id); err != .None { return 0, false }
		res, serr := turso.step(&st)
		if serr != .None || res != .Row {
			fmt.eprintln("lookup row failed:", serr)
			return 0, false
		}
		sink += turso.column_i64(&st, 0)
		sink += i64(len(turso.column_text(&st, 1)))
		sink += turso.column_i64(&st, 2)
		res2, serr2 := turso.step(&st)
		if serr2 != .None || res2 != .Done {
			fmt.eprintln("lookup done failed:", serr2)
			return 0, false
		}
		turso.stmt_reset(&st)
	}
	elapsed = elapsed_ns(start)
	if sink <= 0 {
		return 0, false
	}
	return elapsed, true
}

run_checkpoint_bench :: proc() -> (elapsed: i64, bytes: i64, frames_total: int, ok: bool) {
	c: turso.Conn
	if err := turso.open_memory_rw(&c, context.allocator); err != .None {
		fmt.eprintln("checkpoint open failed:", err)
		return 0, 0, 0, false
	}
	defer turso.close(&c)
	if err := turso.exec(&c, "CREATE TABLE cp(id INTEGER PRIMARY KEY, payload TEXT)"); err != .None {
		fmt.eprintln("checkpoint create failed:", err)
		return 0, 0, 0, false
	}
	st, perr := turso.prepare(&c, "INSERT INTO cp(id, payload) VALUES (?, ?)")
	if perr != .None {
		fmt.eprintln("checkpoint prepare failed:", perr)
		return 0, 0, 0, false
	}
	defer turso.stmt_finalize(&st)
	payload := "checkpoint-payload-0123456789abcdefghijklmnopqrstuvwxyz"
	page_size := int(turso.header(&c).page_size)
	total_ns: i64 = 0
	next_id: i64 = 1
	for cycle in 0 ..< CHECKPOINT_CYCLES {
		if err := turso.exec(&c, "BEGIN"); err != .None { return 0, 0, 0, false }
		for _ in 0 ..< CHECKPOINT_ROWS {
			if err := turso.bind_i64(&st, 1, next_id); err != .None { return 0, 0, 0, false }
			if err := turso.bind_text(&st, 2, payload); err != .None { return 0, 0, 0, false }
			res, serr := turso.step(&st)
			if serr != .None || res != .Done { return 0, 0, 0, false }
			next_id += 1
			turso.stmt_reset(&st)
		}
		if err := turso.exec(&c, "COMMIT"); err != .None { return 0, 0, 0, false }
		frames := turso.wal_frame_count(&c)
		if frames <= 0 {
			return 0, 0, 0, false
		}
		start := time.tick_now()
		if err := turso.wal_checkpoint(&c, context.allocator); err != .None {
			fmt.eprintln("checkpoint failed:", err)
			return 0, 0, 0, false
		}
		total_ns += elapsed_ns(start)
		frames_total += frames
		bytes += i64(frames) * i64(turso.WAL_FRAME_HEADER_SIZE + page_size)
		_ = cycle
	}
	return total_ns, bytes, frames_total, true
}

main :: proc() {
	fmt.println("db/turso Phase 3 benchmark")

	c: turso.Conn
	if err := turso.open_memory_rw(&c, context.allocator); err != .None {
		fmt.eprintln("open_memory_rw failed:", err)
		os.exit(1)
	}
	defer turso.close(&c)

	insert_ns, insert_ok := run_insert_bench(&c)
	if !insert_ok {
		os.exit(1)
	}
	fmt.printf(
		"insert_10k_txn: %.3f ms | %.1f ns/row | %.0f rows/s\n",
		f64(insert_ns) / 1.0e6,
		ns_per_row(insert_ns, BENCH_ROWS),
		f64(BENCH_ROWS) / (f64(insert_ns) / 1.0e9),
	)

	scan_ns, scan_ok := run_scan_bench(&c)
	if !scan_ok {
		os.exit(1)
	}
	fmt.printf(
		"scan_10k_step_columns: %.3f ms | %.1f ns/row (best of %d)\n",
		f64(scan_ns) / 1.0e6,
		ns_per_row(scan_ns, BENCH_ROWS),
		SCAN_RUNS,
	)

	struct_ns, manual_ns, s_ok, overhead := run_struct_scan_bench(&c)
	if !s_ok {
		os.exit(1)
	}
	fmt.printf(
		"struct_plan_borrowed: %.3f ms | %.1f ns/row\n",
		f64(struct_ns) / 1.0e6,
		ns_per_row(struct_ns, BENCH_ROWS),
	)
	fmt.printf(
		"manual_strict_column_scan: %.3f ms | %.1f ns/row\n",
		f64(manual_ns) / 1.0e6,
		ns_per_row(manual_ns, BENCH_ROWS),
	)
	status := "PASS" if overhead <= 1.0 else "FAIL"
	fmt.printf("struct_plan_overhead: %+.2f%% (limit <= 1.00%%) %s\n", overhead, status)

	lookup_ns, lookup_ok := run_point_lookup_bench(&c)
	if !lookup_ok {
		os.exit(1)
	}
	fmt.printf(
		"point_lookup_1k_pk: %.3f ms | %.1f ns/lookup\n",
		f64(lookup_ns) / 1.0e6,
		ns_per_row(lookup_ns, POINT_LOOKUPS),
	)

	cp_ns, cp_bytes, cp_frames, cp_ok := run_checkpoint_bench()
	if !cp_ok {
		os.exit(1)
	}
	cp_ms := f64(cp_ns) / 1.0e6
	fmt.printf(
		"wal_checkpoint: %d cycles | %d frames | %.3f ms total | %.1f MB/s\n",
		CHECKPOINT_CYCLES,
		cp_frames,
		cp_ms,
		f64(cp_bytes) / 1.0e6 / (f64(cp_ns) / 1.0e9),
	)

	if rss, rss_ok := read_peak_rss_kib(); rss_ok {
		fmt.printf("peak_rss: %d KiB (VmHWM)\n", rss)
	} else {
		fmt.println("peak_rss: skipped (Linux /proc/self/status unavailable)")
	}

	if overhead > 1.0 {
		os.exit(1)
	}
}
