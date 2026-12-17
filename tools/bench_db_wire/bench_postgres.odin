package main

import "core:time"
import "core:unicode/utf8"
import pg "onaz:db/postgres"

// --- PostgreSQL wire builders and setup ---

pg_begin :: proc(b: ^[dynamic]u8, mtype: u8) -> int {
	start := len(b^)
	append(b, mtype)
	append(b, 0, 0, 0, 0)
	return start
}

pg_end :: proc(b: ^[dynamic]u8, start: int) {
	n := u32(len(b^) - start - 1)
	b^[start + 1] = u8(n >> 24)
	b^[start + 2] = u8(n >> 16)
	b^[start + 3] = u8(n >> 8)
	b^[start + 4] = u8(n)
}

pg_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

pg_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

pg_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	pg_u32(b, u32(v))
}

pg_cstr :: proc(b: ^[dynamic]u8, s: string) {
	append(b, ..transmute([]u8)s)
	append(b, 0)
}

pg_bytes :: proc(b: ^[dynamic]u8, data: []u8) {
	append(b, ..data)
}

pg_core_ready :: proc(c: ^pg.Core) -> bool {
	if pg.core_init(c) != .None {
		return false
	}
	send: [512]u8 = {}
	cfg := pg.Startup_Config{user = "bench", password = "pencil", database = "bench"}
	if _, err := pg.core_start_startup(c, send[:], cfg); err != .None {
		return false
	}
	script := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(script)
	start := pg_begin(&script, 'R')
	pg_i32(&script, 0)
	pg_end(&script, start)
	start = pg_begin(&script, 'S')
	pg_cstr(&script, "server_version")
	pg_cstr(&script, "18.0")
	pg_end(&script, start)
	start = pg_begin(&script, 'S')
	pg_cstr(&script, "server_version_num")
	pg_cstr(&script, "180000")
	pg_end(&script, start)
	key := [4]u8{1, 2, 3, 4}
	start = pg_begin(&script, 'K')
	pg_i32(&script, 1234)
	pg_bytes(&script, key[:])
	pg_end(&script, start)
	start = pg_begin(&script, 'Z')
	append(&script, 'I')
	pg_end(&script, start)
	pos := 0
	for pos < len(script) {
		consumed, _, _, err := pg.core_feed(c, script[pos:], send[:])
		if err != .None || consumed <= 0 {
			return false
		}
		pos += consumed
	}
	return c.state == .Ready
}

PG_Col :: struct {
	name:   string,
	oid:    u32,
	size:   i16,
	format: pg.Format_Code,
}

PG_Field_Data :: struct {
	data:    []u8,
	is_null: bool,
}

pg_row_desc :: proc(b: ^[dynamic]u8, cols: []PG_Col) {
	start := pg_begin(b, 'T')
	pg_u16(b, u16(len(cols)))
	for col in cols {
		pg_cstr(b, col.name)
		pg_u32(b, 1)
		pg_u16(b, 1)
		pg_u32(b, col.oid)
		pg_u16(b, u16(col.size))
		pg_i32(b, -1)
		pg_u16(b, u16(col.format))
	}
	pg_end(b, start)
}

pg_data_row :: proc(b: ^[dynamic]u8, fields: []PG_Field_Data) {
	start := pg_begin(b, 'D')
	pg_u16(b, u16(len(fields)))
	for f in fields {
		if f.is_null {
			pg_i32(b, -1)
		} else {
			pg_i32(b, i32(len(f.data)))
			pg_bytes(b, f.data)
		}
	}
	pg_end(b, start)
}

// --- PostgreSQL benchmarks ---

bench_pg_datarow :: proc(iters: int) -> Result {
	res := Result{name = "PG core_feed DataRow (3 fields)"}
	c: pg.Core
	defer pg.core_reset(&c)
	if !pg_core_ready(&c) {
		return res
	}
	send: [512]u8 = {}
	cols := [3]PG_Col{
		PG_Col{"id", pg.OID_INT8, 8, .Binary},
		PG_Col{"name", pg.OID_TEXT, -1, .Text},
		PG_Col{"active", pg.OID_BOOL, 1, .Binary},
	}
	script := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(script)
	pg_row_desc(&script, cols[:])
	desc_len := len(script)
	id_buf: [8]u8 = {}
	id_buf[7] = 42
	name_buf: [128]u8 = {}
	for i in 0 ..< len(name_buf) {
		name_buf[i] = u8('a' + i % 26)
	}
	active_buf: [1]u8 = {1}
	fields := [3]PG_Field_Data{
		PG_Field_Data{id_buf[:], false},
		PG_Field_Data{name_buf[:], false},
		PG_Field_Data{active_buf[:], false},
	}
	pg_data_row(&script, fields[:])
	wire := script[desc_len:]
	if consumed, _, _, err := pg.core_feed(&c, script[:desc_len], send[:]); err != .None || consumed != desc_len {
		return res
	}
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		consumed, _, ev, err := pg.core_feed(&c, wire, send[:])
		if err != .None || ev.kind != .Data_Row || consumed != len(wire) {
			break
		}
		g_sink += u64(consumed) + u64(len(ev.fields))
		completed += 1
	}
	res = finish_result("PG core_feed DataRow (3 fields)", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "binary int8 + text + bool")
	if completed != iters {
		res.note = "parse failed"
	}
	return res
}

bench_pg_pipeline :: proc(iters: int) -> Result {
	res := Result{name = "PG core_feed 100-query pipeline"}
	c: pg.Core
	defer pg.core_reset(&c)
	if !pg_core_ready(&c) {
		return res
	}
	send: [512]u8 = {}
	script := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(script)
	for _ in 0 ..< 100 {
		start := pg_begin(&script, 'C')
		pg_cstr(&script, "SELECT 1")
		pg_end(&script, start)
		start = pg_begin(&script, 'Z')
		append(&script, 'I')
		pg_end(&script, start)
	}
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		pos := 0
		ok := true
		for pos < len(script) {
			consumed, _, _, err := pg.core_feed(&c, script[pos:], send[:])
			if err != .None || consumed <= 0 {
				ok = false
				break
			}
			pos += consumed
		}
		if !ok {
			break
		}
		g_sink += u64(pos)
		completed += 1
	}
	res = finish_result("PG core_feed 100-query pipeline", completed, 100, cpu0, sw,
		current_peak_rss_kb(), "queries/s = rows/s")
	if completed != iters {
		res.note = "parse failed"
	}
	return res
}

bench_pg_pool :: proc(iters: int) -> Result {
	res := Result{name = "PG Pool checkout+return"}
	p: pg.Pool
	if pg.pool_init(&p, pg.DEFAULT_POOL_CONFIG) != .None {
		return res
	}
	conn := rawptr(uintptr(0x1000))
	first, ferr := pg.pool_acquire(&p, 1000)
	if ferr != .None || first.action != .Connect || pg.pool_attach(&p, first.handle, conn, 1000) != .None {
		_ = pg.pool_destroy(&p)
		return res
	}
	if evicted, rerr := pg.pool_release(&p, first.handle, 1000); rerr != .None || evicted != nil {
		_ = pg.pool_destroy(&p)
		return res
	}
	now := i64(2000)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		acq, aerr := pg.pool_acquire(&p, now)
		if aerr != .None || acq.action != .Acquired || acq.connection != conn {
			break
		}
		evicted, rerr := pg.pool_release(&p, acq.handle, now)
		if rerr != .None || evicted != nil {
			break
		}
		g_sink += u64(acq.handle)
		completed += 1
	}
	res = finish_result("PG Pool checkout+return", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "LIFO idle, max_size = 20")
	_ = pg.pool_destroy(&p)
	if completed != iters {
		res.note = "pool failed"
	}
	return res
}

PG_Row :: struct {
	id:      i64    `db:"id"`,
	name:    string `db:"name"`,
	score:   f64    `db:"score"`,
	active:  bool   `db:"active"`,
	payload: []u8   `db:"payload"`,
}

PG_Scan_Fixture :: struct {
	cols:        [5]pg.Column_Desc,
	fields:      [5]pg.Field_View,
	plan:        pg.Struct_Plan,
	id_buf:      [8]u8,
	score_buf:   [8]u8,
	name_buf:    [256]u8,
	active_buf:  [1]u8,
	payload_buf: [64]u8,
	row:         PG_Row,
}

pg_scan_fixture_init :: proc(f: ^PG_Scan_Fixture) -> bool {
	f.cols = [5]pg.Column_Desc{
		pg.Column_Desc{name = "id", type_oid = pg.OID_INT8, format = .Binary},
		pg.Column_Desc{name = "name", type_oid = pg.OID_TEXT, format = .Text},
		pg.Column_Desc{name = "score", type_oid = pg.OID_FLOAT8, format = .Binary},
		pg.Column_Desc{name = "active", type_oid = pg.OID_BOOL, format = .Binary},
		pg.Column_Desc{name = "payload", type_oid = pg.OID_BYTEA, format = .Binary},
	}
	iv := u64(123456789)
	for i in 0 ..< 8 {
		f.id_buf[7 - i] = u8(iv >> uint(i * 8))
	}
	fv := transmute(u64)f64(3.5)
	for i in 0 ..< 8 {
		f.score_buf[7 - i] = u8(fv >> uint(i * 8))
	}
	for i in 0 ..< len(f.name_buf) {
		f.name_buf[i] = u8('a' + i % 26)
	}
	f.active_buf[0] = 1
	for i in 0 ..< len(f.payload_buf) {
		f.payload_buf[i] = u8(i)
	}
	f.fields = [5]pg.Field_View{
		pg.Field_View{data = f.id_buf[:], format = .Binary},
		pg.Field_View{data = f.name_buf[:], format = .Text},
		pg.Field_View{data = f.score_buf[:], format = .Binary},
		pg.Field_View{data = f.active_buf[:], format = .Binary},
		pg.Field_View{data = f.payload_buf[:], format = .Binary},
	}
	plan, err := pg.struct_plan_build(PG_Row, f.cols[:],
		pg.Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
	if err != .None {
		return false
	}
	f.plan = plan
	return true
}

pg_manual_scan :: proc(fields: []pg.Field_View, dst: ^PG_Row) -> bool {
	if len(fields) != 5 {
		return false
	}
	if fields[0].is_null || fields[0].format != .Binary || len(fields[0].data) != 8 {
		return false
	}
	iv: u64
	for b in fields[0].data {
		iv = (iv << 8) | u64(b)
	}
	dst.id = cast(i64)iv
	if fields[1].is_null || fields[1].format != .Text {
		return false
	}
	s := string(fields[1].data)
	if !utf8.valid_string(s) {
		return false
	}
	dst.name = s
	if fields[2].is_null || fields[2].format != .Binary || len(fields[2].data) != 8 {
		return false
	}
	fv: u64
	for b in fields[2].data {
		fv = (fv << 8) | u64(b)
	}
	dst.score = transmute(f64)fv
	if fields[3].is_null || fields[3].format != .Binary || len(fields[3].data) != 1 || fields[3].data[0] > 1 {
		return false
	}
	dst.active = fields[3].data[0] == 1
	if fields[4].is_null || fields[4].format != .Binary {
		return false
	}
	dst.payload = fields[4].data
	return true
}

bench_pg_scan :: proc(iters: int) -> Result {
	res := Result{name = "PG scan_row_borrowed (strict)"}
	f: PG_Scan_Fixture
	if !pg_scan_fixture_init(&f) {
		return res
	}
	defer pg.struct_plan_destroy(&f.plan)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		if pg.scan_row_borrowed(&f.plan, f.fields[:], &f.row) != .None {
			break
		}
		g_sink += u64(f.row.id) ~ u64(len(f.row.name)) ~ u64(len(f.row.payload))
		completed += 1
	}
	res = finish_result("PG scan_row_borrowed (strict)", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "5 cols, validate_utf8")
	if completed != iters {
		res.note = "scan failed"
	}
	return res
}

bench_pg_manual :: proc(iters: int) -> Result {
	res := Result{name = "PG manual strict decode"}
	f: PG_Scan_Fixture
	if !pg_scan_fixture_init(&f) {
		return res
	}
	defer pg.struct_plan_destroy(&f.plan)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		if !pg_manual_scan(f.fields[:], &f.row) {
			break
		}
		g_sink += u64(f.row.id) ~ u64(len(f.row.name)) ~ u64(len(f.row.payload))
		completed += 1
	}
	res = finish_result("PG manual strict decode", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "same checks as scan")
	if completed != iters {
		res.note = "manual decode failed"
	}
	return res
}
