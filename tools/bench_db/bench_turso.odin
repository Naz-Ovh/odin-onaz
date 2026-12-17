package bench_db

import "onaz:db"
import turso "onaz:db/turso"

turso_seed :: proc(c: ^turso.Conn) -> bool {
	if turso.exec(c, CREATE_SQL) != .None {
		return false
	}
	st, perr := turso.prepare(c, INSERT_SQL)
	if perr != .None {
		return false
	}
	defer turso.stmt_finalize(&st)
	if turso.tx_begin(c) != .None {
		return false
	}
	for i in 1 ..= ROW_COUNT {
		if turso.bind_i64(&st, 1, i64(i)) != .None { return false }
		if turso.bind_text(&st, 2, BENCH_NAME) != .None { return false }
		if turso.bind_i64(&st, 3, i64(i) * 10) != .None { return false }
		if turso.bind_f64(&st, 4, f64(i) * 0.5) != .None { return false }
		res, serr := turso.step(&st)
		if serr != .None || res != .Done { return false }
		turso.stmt_reset(&st)
	}
	return turso.tx_commit(c) == .None
}

// --- turso SELECT * via batch query_all ---

turso_measure_select :: proc(c: ^turso.Conn, lc: db.Conn) -> (f64, f64, f64, bool) {
	direct_best := max(f64)
	db_best := max(f64)
	direct_count := 0
	db_count := 0
	for pass in 0 ..< PASSES {
		if pass % 2 == 0 {
			start := clock_now()
			rows_d, derr := turso.query_all(c, SELECT_ALL_SQL, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			turso.rows_destroy(rows_d, context.allocator)
			start = clock_now()
			rows_l, lerr := db.query_all(lc, SELECT_ALL_SQL, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = db.rows_count(rows_l)
			db.rows_destroy(rows_l, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			start := clock_now()
			rows_l, lerr := db.query_all(lc, SELECT_ALL_SQL, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = db.rows_count(rows_l)
			db.rows_destroy(rows_l, context.allocator)
			start = clock_now()
			rows_d, derr := turso.query_all(c, SELECT_ALL_SQL, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			turso.rows_destroy(rows_d, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		}
	}
	if direct_count != ROW_COUNT || db_count != ROW_COUNT {
		return 0, 0, 0, false
	}
	overhead := (db_best - direct_best) / direct_best * 100.0
	return direct_best, db_best, overhead, true
}

// --- turso Struct_Plan scan via batch query_all_struct ---

turso_measure_struct :: proc(c: ^turso.Conn, lc: db.Conn) -> (f64, f64, f64, bool) {
	opts_d := turso.Scan_Options{strict_columns = true}
	opts_l := db.Scan_Options{strict_columns = true}
	direct_best := max(f64)
	db_best := max(f64)
	direct_count := 0
	db_count := 0
	for pass in 0 ..< PASSES {
		if pass % 2 == 0 {
			start := clock_now()
			rows_d, derr := turso.query_all_struct(
				Bench_Row, c, SELECT_STRUCT_SQL, nil, opts_d, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			db.free_owned_structs(Bench_Row, rows_d, context.allocator)
			start = clock_now()
			rows_l, lerr := db.query_all_struct(
				Bench_Row, lc, SELECT_STRUCT_SQL, nil, opts_l, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = len(rows_l)
			db.free_owned_structs(Bench_Row, rows_l, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			start := clock_now()
			rows_l, lerr := db.query_all_struct(
				Bench_Row, lc, SELECT_STRUCT_SQL, nil, opts_l, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = len(rows_l)
			db.free_owned_structs(Bench_Row, rows_l, context.allocator)
			start = clock_now()
			rows_d, derr := turso.query_all_struct(
				Bench_Row, c, SELECT_STRUCT_SQL, nil, opts_d, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			db.free_owned_structs(Bench_Row, rows_d, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		}
	}
	if direct_count != ROW_COUNT || db_count != ROW_COUNT {
		return 0, 0, 0, false
	}
	overhead := (db_best - direct_best) / direct_best * 100.0
	return direct_best, db_best, overhead, true
}

// --- turso point lookups ---

turso_lookup_direct_pass :: proc(c: ^turso.Conn) -> (f64, i64, bool) {
	start := clock_now()
	sink: i64 = 0
	for i in 0 ..< TURSO_LOOKUPS {
		id := i64((i * 7919) % ROW_COUNT + 1)
		p := turso.Param(id)
		row, err := turso.query_one_struct(
			Point_Row, c, POINT_SQL, []turso.Param{p}, turso.Scan_Options{}, context.allocator)
		if err != .None { return 0, 0, false }
		sink += row.id + row.value
	}
	return clock_elapsed_ms(start), sink, true
}

turso_lookup_db_pass :: proc(c: db.Conn) -> (f64, i64, bool) {
	start := clock_now()
	sink: i64 = 0
	for i in 0 ..< TURSO_LOOKUPS {
		id := i64((i * 7919) % ROW_COUNT + 1)
		p := db.Param(id)
		row, err := db.query_one_struct(
			Point_Row, c, POINT_SQL, []db.Param{p}, db.Scan_Options{}, context.allocator)
		if err != .None { return 0, 0, false }
		sink += row.id + row.value
	}
	return clock_elapsed_ms(start), sink, true
}

turso_measure_lookup :: proc(c: ^turso.Conn, lc: db.Conn) -> (f64, f64, f64, bool) {
	direct_best := max(f64)
	db_best := max(f64)
	for pass in 0 ..< TURSO_LOOKUP_PASSES {
		if pass % 2 == 0 {
			d_ms, d_sink, d_ok := turso_lookup_direct_pass(c)
			l_ms, l_sink, l_ok := turso_lookup_db_pass(lc)
			if !d_ok || !l_ok || d_sink != l_sink { return 0, 0, 0, false }
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			l_ms, l_sink, l_ok := turso_lookup_db_pass(lc)
			d_ms, d_sink, d_ok := turso_lookup_direct_pass(c)
			if !d_ok || !l_ok || d_sink != l_sink { return 0, 0, 0, false }
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		}
	}
	overhead := (db_best - direct_best) / direct_best * 100.0
	return direct_best, db_best, overhead, true
}
