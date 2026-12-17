package bench_db

import "onaz:db"
import sqlite "onaz:db/sqlite"

// --- sqlite insert passes (fresh in-memory database per pass) ---

sqlite_insert_direct_pass :: proc() -> (f64, bool) {
	d: sqlite.DB
	if sqlite.db_open_memory_rw(&d) != .None {
		return 0, false
	}
	defer _ = sqlite.db_close(&d)
	if sqlite.exec(&d, CREATE_SQL) != .None {
		return 0, false
	}
	start := clock_now()
	if sqlite.tx_begin(&d) != .None {
		return 0, false
	}
	for i in 1 ..= ROW_COUNT {
		e := sqlite.exec_params(
			&d,
			INSERT_SQL,
			sqlite.Param(i64(i)),
			sqlite.Param(BENCH_NAME),
			sqlite.Param(i64(i) * 10),
			sqlite.Param(f64(i) * 0.5),
		)
		if e != .None { return 0, false }
	}
	if sqlite.tx_commit(&d) != .None {
		return 0, false
	}
	return clock_elapsed_ms(start), true
}

sqlite_insert_db_pass :: proc() -> (f64, bool) {
	d: sqlite.DB
	if sqlite.db_open_memory_rw(&d) != .None {
		return 0, false
	}
	defer _ = sqlite.db_close(&d)
	c := db.Conn(&d)
	if db.exec(c, CREATE_SQL) != .None {
		return 0, false
	}
	tx, berr := db.tx_begin(c)
	if berr != .None {
		return 0, false
	}
	start := clock_now()
	for i in 1 ..= ROW_COUNT {
		_, e := db.exec_params(
			c,
			INSERT_SQL,
			db.Param(i64(i)),
			db.Param(BENCH_NAME),
			db.Param(i64(i) * 10),
			db.Param(f64(i) * 0.5),
		)
		if e != .None { return 0, false }
	}
	if db.tx_commit(&tx) != .None { return 0, false }
	return clock_elapsed_ms(start), true
}

sqlite_seed :: proc(d: ^sqlite.DB) -> bool {
	if sqlite.exec(d, CREATE_SQL) != .None {
		return false
	}
	st, perr := sqlite.prepare(d, INSERT_SQL)
	if perr != .None {
		return false
	}
	defer sqlite.stmt_finalize(&st)
	if sqlite.tx_begin(d) != .None {
		return false
	}
	for i in 1 ..= ROW_COUNT {
		if sqlite.bind_i64(&st, 1, i64(i)) != .None { return false }
		if sqlite.bind_text(&st, 2, BENCH_NAME) != .None { return false }
		if sqlite.bind_i64(&st, 3, i64(i) * 10) != .None { return false }
		if sqlite.bind_f64(&st, 4, f64(i) * 0.5) != .None { return false }
		res, serr := sqlite.step(&st)
		if serr != .None || res != .Done { return false }
		sqlite.stmt_reset(&st)
	}
	return sqlite.tx_commit(d) == .None
}

// --- sqlite SELECT * via batch query_all ---

sqlite_measure_select :: proc(d: ^sqlite.DB, c: db.Conn) -> (f64, f64, f64, bool) {
	direct_best := max(f64)
	db_best := max(f64)
	direct_count := 0
	db_count := 0
	for pass in 0 ..< PASSES {
		if pass % 2 == 0 {
			start := clock_now()
			rows_d, derr := sqlite.query_all(d, SELECT_ALL_SQL, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			sqlite.rows_destroy(rows_d, context.allocator)
			start = clock_now()
			rows_l, lerr := db.query_all(c, SELECT_ALL_SQL, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = db.rows_count(rows_l)
			db.rows_destroy(rows_l, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			start := clock_now()
			rows_l, lerr := db.query_all(c, SELECT_ALL_SQL, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = db.rows_count(rows_l)
			db.rows_destroy(rows_l, context.allocator)
			start = clock_now()
			rows_d, derr := sqlite.query_all(d, SELECT_ALL_SQL, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			sqlite.rows_destroy(rows_d, context.allocator)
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

// --- sqlite Struct_Plan scan via batch query_all_struct ---

sqlite_measure_struct :: proc(d: ^sqlite.DB, c: db.Conn) -> (f64, f64, f64, bool) {
	opts_d := sqlite.Scan_Options{strict_columns = true}
	opts_l := db.Scan_Options{strict_columns = true}
	direct_best := max(f64)
	db_best := max(f64)
	direct_count := 0
	db_count := 0
	for pass in 0 ..< PASSES {
		if pass % 2 == 0 {
			start := clock_now()
			rows_d, derr := sqlite.query_all_struct(
				Bench_Row, d, SELECT_STRUCT_SQL, nil, opts_d, context.allocator)
			d_ms := clock_elapsed_ms(start)
			if derr != .None { return 0, 0, 0, false }
			direct_count = len(rows_d)
			db.free_owned_structs(Bench_Row, rows_d, context.allocator)
			start = clock_now()
			rows_l, lerr := db.query_all_struct(
				Bench_Row, c, SELECT_STRUCT_SQL, nil, opts_l, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = len(rows_l)
			db.free_owned_structs(Bench_Row, rows_l, context.allocator)
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			start := clock_now()
			rows_l, lerr := db.query_all_struct(
				Bench_Row, c, SELECT_STRUCT_SQL, nil, opts_l, context.allocator)
			l_ms := clock_elapsed_ms(start)
			if lerr != .None { return 0, 0, 0, false }
			db_count = len(rows_l)
			db.free_owned_structs(Bench_Row, rows_l, context.allocator)
			start = clock_now()
			rows_d, derr := sqlite.query_all_struct(
				Bench_Row, d, SELECT_STRUCT_SQL, nil, opts_d, context.allocator)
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

// --- sqlite point lookups ---

sqlite_lookup_direct_pass :: proc(d: ^sqlite.DB) -> (f64, i64, bool) {
	start := clock_now()
	sink: i64 = 0
	for i in 0 ..< SQLITE_LOOKUPS {
		id := i64((i * 7919) % ROW_COUNT + 1)
		p := sqlite.Param(id)
		row, err := sqlite.query_one_struct(
			Point_Row, d, POINT_SQL, []sqlite.Param{p}, sqlite.Scan_Options{}, context.allocator)
		if err != .None { return 0, 0, false }
		sink += row.id + row.value
	}
	return clock_elapsed_ms(start), sink, true
}

sqlite_lookup_db_pass :: proc(c: db.Conn) -> (f64, i64, bool) {
	start := clock_now()
	sink: i64 = 0
	for i in 0 ..< SQLITE_LOOKUPS {
		id := i64((i * 7919) % ROW_COUNT + 1)
		p := db.Param(id)
		row, err := db.query_one_struct(
			Point_Row, c, POINT_SQL, []db.Param{p}, db.Scan_Options{}, context.allocator)
		if err != .None { return 0, 0, false }
		sink += row.id + row.value
	}
	return clock_elapsed_ms(start), sink, true
}

sqlite_measure_lookup :: proc(d: ^sqlite.DB, c: db.Conn) -> (f64, f64, f64, bool) {
	direct_best := max(f64)
	db_best := max(f64)
	for pass in 0 ..< SQLITE_LOOKUP_PASSES {
		if pass % 2 == 0 {
			d_ms, d_sink, d_ok := sqlite_lookup_direct_pass(d)
			l_ms, l_sink, l_ok := sqlite_lookup_db_pass(c)
			if !d_ok || !l_ok || d_sink != l_sink { return 0, 0, 0, false }
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		} else {
			l_ms, l_sink, l_ok := sqlite_lookup_db_pass(c)
			d_ms, d_sink, d_ok := sqlite_lookup_direct_pass(d)
			if !d_ok || !l_ok || d_sink != l_sink { return 0, 0, 0, false }
			best_min(&direct_best, d_ms)
			best_min(&db_best, l_ms)
		}
	}
	overhead := (db_best - direct_best) / direct_best * 100.0
	return direct_best, db_best, overhead, true
}
