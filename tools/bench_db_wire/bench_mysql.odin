package main

import "core:time"
import "core:unicode/utf8"
import my "onaz:db/mysql"
import zstd "onaz:compress/zstd"

MY_CAPS_SERVER :: my.CLIENT_LONG_PASSWORD | my.CLIENT_LONG_FLAG | my.CLIENT_PROTOCOL_41 |
	my.CLIENT_TRANSACTIONS | my.CLIENT_SECURE_CONNECTION | my.CLIENT_MULTI_STATEMENTS |
	my.CLIENT_MULTI_RESULTS | my.CLIENT_PLUGIN_AUTH | my.CLIENT_PLUGIN_AUTH_LENENC_CLIENT_DATA

// --- MySQL wire builders and setup ---

MY_Col :: struct {
	name:  string,
	typ:   my.Column_Type,
	flags: u16,
}

my_packet_len :: proc(dst: []u8, payload: []u8, seq: u8) -> int {
	w, _, err := my.packet_write(dst, payload, seq)
	if err != .None {
		return -1
	}
	return w
}

my_ok_payload :: proc(dst: []u8, affected, last: u64, status, warnings: u16) -> []u8 {
	p := 0
	dst[p] = 0
	p += 1
	n, _ := my.write_lenenc_int(dst[p:], affected)
	p += n
	n, _ = my.write_lenenc_int(dst[p:], last)
	p += n
	_ = my.write_u16_le(dst[p:p + 2], status)
	p += 2
	_ = my.write_u16_le(dst[p:p + 2], warnings)
	p += 2
	return dst[:p]
}

my_greeting_payload :: proc(dst: []u8, caps: u32, plugin: string) -> []u8 {
	p := 0
	dst[p] = 10
	p += 1
	ver := "8.0.36-test"
	copy(dst[p:], ver)
	p += len(ver)
	dst[p] = 0
	p += 1
	_ = my.write_u32_le(dst[p:p + 4], 1234)
	p += 4
	scramble: [20]u8
	for i in 0 ..< len(scramble) {
		scramble[i] = u8(i + 1)
	}
	copy(dst[p:p + 8], scramble[:8])
	p += 8
	dst[p] = 0
	p += 1
	_ = my.write_u16_le(dst[p:p + 2], u16(caps & 0xffff))
	p += 2
	dst[p] = 45
	p += 1
	_ = my.write_u16_le(dst[p:p + 2], my.SERVER_STATUS_AUTOCOMMIT)
	p += 2
	_ = my.write_u16_le(dst[p:p + 2], u16(caps >> 16))
	p += 2
	dst[p] = 21
	p += 1
	for _ in 0 ..< 10 {
		dst[p] = 0
		p += 1
	}
	for _ in 0 ..< 13 {
		dst[p] = 0
		p += 1
	}
	copy(dst[p - 13:], scramble[8:])
	copy(dst[p:], transmute([]u8)plugin)
	p += len(plugin)
	dst[p] = 0
	p += 1
	return dst[:p]
}

my_core_ready :: proc(c: ^my.Core) -> bool {
	cfg := my.Client_Config{user = "bench", password = "p", multi_results = true, multi_statements = true}
	if my.core_init(c, cfg) != .None {
		return false
	}
	send: [4096]u8 = {}
	payload: [256]u8 = {}
	g := my_greeting_payload(payload[:], MY_CAPS_SERVER, "mysql_native_password")
	wire_buf := make([]u8, 512, context.allocator)
	defer delete(wire_buf)
	wl := my_packet_len(wire_buf, g, 0)
	if wl < 0 {
		return false
	}
	_, _, ev, err := my.core_feed(c, wire_buf[:wl], send[:])
	if err != .None || ev.kind != .Need_Flush {
		return false
	}
	ok_pl: [32]u8 = {}
	ok := my_ok_payload(ok_pl[:], 0, 0, my.SERVER_STATUS_AUTOCOMMIT, 0)
	ok_buf := make([]u8, 64, context.allocator)
	defer delete(ok_buf)
	owl := my_packet_len(ok_buf, ok, 2)
	if owl < 0 {
		return false
	}
	_, _, ev2, err2 := my.core_feed(c, ok_buf[:owl], send[:])
	return err2 == .None && ev2.kind == .Ready
}

my_build_coldef :: proc(dst: []u8, name: string, typ: my.Column_Type, flags: u16) -> []u8 {
	p := 0
	fields := [6]string{"def", "", "t", "t", name, name}
	for field in fields {
		n, _ := my.write_lenenc_str(dst[p:], transmute([]u8)field)
		p += n
	}
	dst[p] = 0x0c
	p += 1
	_ = my.write_u16_le(dst[p:p + 2], 45)
	p += 2
	_ = my.write_u32_le(dst[p:p + 4], 1024)
	p += 4
	dst[p] = u8(typ)
	p += 1
	_ = my.write_u16_le(dst[p:p + 2], flags)
	p += 2
	dst[p] = 0
	p += 1
	dst[p] = 0
	dst[p + 1] = 0
	p += 2
	return dst[:p]
}

my_prepare_result :: proc(c: ^my.Core, cols: []MY_Col, send: []u8) -> (u8, bool) {
	pkt := make([]u8, 512, context.allocator)
	defer delete(pkt)
	pl: [256]u8 = {}
	pl[0] = u8(len(cols))
	wl := my_packet_len(pkt, pl[:1], 1)
	if wl < 0 {
		return 0, false
	}
	consumed1, _, _, err1 := my.core_feed(c, pkt[:wl], send)
	if err1 != .None || consumed1 != wl {
		return 0, false
	}
	seq := u8(2)
	for col in cols {
		cp := my_build_coldef(pl[:], col.name, col.typ, col.flags)
		wl = my_packet_len(pkt, cp, seq)
		if wl < 0 {
			return 0, false
		}
		consumed2, _, _, err2 := my.core_feed(c, pkt[:wl], send)
		if err2 != .None || consumed2 != wl {
			return 0, false
		}
		seq = u8(int(seq) + 1)
	}
	pl[0] = 0xfe
	pl[1] = 0
	pl[2] = 0
	pl[3] = 2
	pl[4] = 0
	wl = my_packet_len(pkt, pl[:5], seq)
	if wl < 0 {
		return 0, false
	}
	consumed3, _, ev3, err3 := my.core_feed(c, pkt[:wl], send)
	if err3 != .None || ev3.kind != .EOF || consumed3 != wl {
		return 0, false
	}
	return u8(int(seq) + 1), true
}

// --- MySQL benchmarks ---

bench_my_text_row :: proc(iters: int) -> Result {
	res := Result{name = "MySQL core_feed text row (5 cols)"}
	c: my.Core
	defer my.core_destroy(&c)
	if !my_core_ready(&c) {
		return res
	}
	send: [4096]u8 = {}
	if _, err := my.write_query(&c, send[:], "SELECT 1"); err != .None {
		return res
	}
	cols := [5]MY_Col{
		MY_Col{"id", .Longlong, 0},
		MY_Col{"name", .Varchar, 0},
		MY_Col{"score", .Double, 0},
		MY_Col{"active", .Tiny, 0},
		MY_Col{"payload", .Blob, 0},
	}
	row_seq, ok := my_prepare_result(&c, cols[:], send[:])
	if !ok {
		return res
	}
	payload_str := "binary-payload-0123456789abcdef"
	pl: [512]u8 = {}
	p := 0
	for s in ([5]string{"42", "abcdefghijklmnopqrstuvwxyz0123456789", "3.5", "1", payload_str}) {
		n, sok := my.write_lenenc_str(pl[p:], transmute([]u8)s)
		if !sok {
			return res
		}
		p += n
	}
	wire_buf := make([]u8, 512, context.allocator)
	defer delete(wire_buf)
	wl := my_packet_len(wire_buf, pl[:p], row_seq)
	if wl < 0 {
		return res
	}
	wire := wire_buf[:wl]
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	cur_seq := row_seq
	for _ in 0 ..< iters {
		wire_buf[3] = cur_seq
		consumed, _, ev, err := my.core_feed(&c, wire, send[:])
		if err != .None || ev.kind != .Text_Row || consumed != len(wire) {
			break
		}
		cur_seq = u8((int(cur_seq) + 1) & 0xff)
		g_sink += u64(consumed) + u64(len(ev.values))
		completed += 1
	}
	res = finish_result("MySQL core_feed text row (5 cols)", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "header + lenenc row decode")
	if completed != iters {
		res.note = "parse failed"
	}
	return res
}

my_build_binary_row_payload :: proc(dst: []u8) -> []u8 {
	name := "abcdefghijklmnopqrstuvwxyz0123456789"
	payload_str := "binary-payload-0123456789abcdef"
	p := 0
	dst[p] = 0x00
	p += 1
	dst[p] = 0x00
	p += 1
	_ = my.write_u64_le(dst[p:p + 8], 42)
	p += 8
	n, _ := my.write_lenenc_str(dst[p:], transmute([]u8)name)
	p += n
	_ = my.write_u64_le(dst[p:p + 8], transmute(u64)f64(3.5))
	p += 8
	dst[p] = 1
	p += 1
	n, _ = my.write_lenenc_str(dst[p:], transmute([]u8)payload_str)
	p += n
	return dst[:p]
}

bench_my_binary_row :: proc(iters: int) -> Result {
	res := Result{name = "MySQL core_feed binary row (5 cols)"}
	c: my.Core
	defer my.core_destroy(&c)
	if !my_core_ready(&c) {
		return res
	}
	send: [4096]u8 = {}
	if _, err := my.write_stmt_execute(&c, send[:], 7, nil, true); err != .None {
		return res
	}
	cols := [5]MY_Col{
		MY_Col{"id", .Longlong, 0},
		MY_Col{"name", .Varchar, 0},
		MY_Col{"score", .Double, 0},
		MY_Col{"active", .Tiny, 0},
		MY_Col{"payload", .Blob, 0},
	}
	row_seq, ok := my_prepare_result(&c, cols[:], send[:])
	if !ok {
		return res
	}
	pl: [512]u8 = {}
	body := my_build_binary_row_payload(pl[:])
	wire_buf := make([]u8, 512, context.allocator)
	defer delete(wire_buf)
	wl := my_packet_len(wire_buf, body, row_seq)
	if wl < 0 {
		return res
	}
	wire := wire_buf[:wl]
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	cur_seq := row_seq
	for _ in 0 ..< iters {
		wire_buf[3] = cur_seq
		consumed, _, ev, err := my.core_feed(&c, wire, send[:])
		if err != .None || ev.kind != .Binary_Row || consumed != len(wire) {
			break
		}
		cur_seq = u8((int(cur_seq) + 1) & 0xff)
		g_sink += u64(consumed) + u64(len(ev.values))
		completed += 1
	}
	res = finish_result("MySQL core_feed binary row (5 cols)", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "header + binary row decode")
	if completed != iters {
		res.note = "parse failed"
	}
	return res
}

bench_my_zstd :: proc(iters: int) -> Result {
	res := Result{name = "MySQL zstd frame round-trip"}
	enc := new(zstd.Encoder)
	if enc == nil {
		return res
	}
	if zstd.encoder_init(enc, zstd.Encoder_Config{level = 3}, context.allocator) != .None {
		free(enc)
		return res
	}
	defer free(enc)
	defer zstd.encoder_destroy(enc)
	dec := new(zstd.Decoder)
	if dec == nil {
		return res
	}
	zstd.decoder_init(dec, zstd.Decoder_Config{max_window_size = my.ZSTD_MAX_WINDOW_SIZE}, context.allocator)
	defer free(dec)
	defer zstd.decoder_destroy(dec)
	payload := make([]u8, 1024, context.allocator)
	defer delete(payload)
	pattern := "mysql zstd compression packet payload "
	for i in 0 ..< len(payload) {
		payload[i] = pattern[i % len(pattern)]
	}
	bound := my.compressed_frame_bound(len(payload), .Zstd)
	if bound <= 0 {
		return res
	}
	frame := make([]u8, bound, context.allocator)
	defer delete(frame)
	out := make([dynamic]u8, 0, 0, context.allocator)
	scratch := make([dynamic]u8, 0, 0, context.allocator)
	defer delete(out)
	defer delete(scratch)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		clear(&out)
		fw, ferr := my.compressed_frame_write(frame, payload, 0, .Zstd, nil, enc)
		if ferr != .None {
			break
		}
		consumed, _, rerr := my.compressed_frame_read(frame[:fw], &out, &scratch, .Zstd, dec)
		if rerr != .None || consumed != fw || len(out) != len(payload) {
			break
		}
		g_sink += u64(consumed)
		completed += 1
	}
	res = finish_result("MySQL zstd frame round-trip", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "1 KiB payload, level 3")
	if completed != iters {
		res.note = "round-trip failed"
	}
	return res
}

bench_my_pool :: proc(iters: int) -> Result {
	res := Result{name = "MySQL Pool checkout+return"}
	p: my.Pool
	if my.pool_init(&p) != .None {
		return res
	}
	first, ferr := my.pool_checkout(&p, 1000)
	if ferr != .None || first.action != .Connect {
		return res
	}
	if my.pool_return(&p, first.handle, 1000) != .None {
		return res
	}
	now := i64(2000)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		ck, cerr := my.pool_checkout(&p, now)
		if cerr != .None || (ck.action != .Reset && ck.action != .Use) {
			break
		}
		if my.pool_return(&p, ck.handle, now) != .None {
			break
		}
		g_sink += u64(ck.handle.index)
		completed += 1
	}
	res = finish_result("MySQL Pool checkout+return", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "LIFO idle, max_size = 20")
	if completed != iters {
		res.note = "pool failed"
	}
	return res
}

MY_Row :: struct {
	id:      i64  `db:"id"`,
	name:    string `db:"name"`,
	score:   f64  `db:"score"`,
	active:  bool `db:"active"`,
	payload: []u8 `db:"payload"`,
}

MY_Scan_Fixture :: struct {
	cols:        [5]my.Column_Def,
	vals:        [5]my.Value,
	plan:        my.Struct_Plan,
	row_payload: [256]u8,
	row:         MY_Row,
}

my_scan_fixture_init :: proc(f: ^MY_Scan_Fixture) -> bool {
	f.cols = [5]my.Column_Def{
		my.Column_Def{name = "id", type = .Longlong},
		my.Column_Def{name = "name", type = .Varchar},
		my.Column_Def{name = "score", type = .Double},
		my.Column_Def{name = "active", type = .Tiny},
		my.Column_Def{name = "payload", type = .Blob},
	}
	p := 0
	f.row_payload[p] = 0
	p += 1
	f.row_payload[p] = 0
	p += 1
	_ = my.write_u64_le(f.row_payload[p:p + 8], 42)
	p += 8
	name := "abcdefghijklmnopqrstuvwxyz0123456789"
	n, _ := my.write_lenenc_str(f.row_payload[p:], transmute([]u8)name)
	p += n
	_ = my.write_u64_le(f.row_payload[p:p + 8], transmute(u64)f64(3.5))
	p += 8
	f.row_payload[p] = 1
	p += 1
	payload_str := "binary-payload-0123456789abcdef"
	n, _ = my.write_lenenc_str(f.row_payload[p:], transmute([]u8)payload_str)
	p += n
	got, derr := my.decode_binary_row(f.row_payload[:p], f.cols[:], f.vals[:])
	if derr != .None || got != 5 {
		return false
	}
	plan, perr := my.struct_plan_build(MY_Row, f.cols[:],
		my.Scan_Options{strict_columns = true, validate_utf8 = true}, context.allocator)
	if perr != .None {
		return false
	}
	f.plan = plan
	return true
}

my_manual_scan :: proc(vals: []my.Value, dst: ^MY_Row) -> bool {
	if len(vals) != 5 {
		return false
	}
	if vals[0].kind != .Int {
		return false
	}
	dst.id = vals[0].i
	if vals[1].kind != .Bytes {
		return false
	}
	s := string(vals[1].bytes)
	if !utf8.valid_string(s) {
		return false
	}
	dst.name = s
	if vals[2].kind != .Double {
		return false
	}
	dst.score = vals[2].f
	if vals[3].kind != .Int || (vals[3].i != 0 && vals[3].i != 1) {
		return false
	}
	dst.active = vals[3].i == 1
	if vals[4].kind != .Bytes {
		return false
	}
	dst.payload = vals[4].bytes
	return true
}

bench_my_scan :: proc(iters: int) -> Result {
	res := Result{name = "MySQL scan_binary_row_borrowed (strict)"}
	f: MY_Scan_Fixture
	if !my_scan_fixture_init(&f) {
		return res
	}
	defer my.struct_plan_destroy(&f.plan)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		if my.scan_binary_row_borrowed(&f.plan, f.vals[:], &f.row) != .None {
			break
		}
		g_sink += u64(f.row.id) ~ u64(len(f.row.name)) ~ u64(len(f.row.payload))
		completed += 1
	}
	res = finish_result("MySQL scan_binary_row_borrowed (strict)", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "5 cols, validate_utf8")
	if completed != iters {
		res.note = "scan failed"
	}
	return res
}

bench_my_manual :: proc(iters: int) -> Result {
	res := Result{name = "MySQL manual strict decode"}
	f: MY_Scan_Fixture
	if !my_scan_fixture_init(&f) {
		return res
	}
	defer my.struct_plan_destroy(&f.plan)
	reset_peak_rss()
	cpu0 := self_cpu_seconds()
	sw := time.tick_now()
	completed := 0
	for _ in 0 ..< iters {
		if !my_manual_scan(f.vals[:], &f.row) {
			break
		}
		g_sink += u64(f.row.id) ~ u64(len(f.row.name)) ~ u64(len(f.row.payload))
		completed += 1
	}
	res = finish_result("MySQL manual strict decode", completed, 1, cpu0, sw,
		current_peak_rss_kb(), "same checks as scan")
	if completed != iters {
		res.note = "manual decode failed"
	}
	return res
}
