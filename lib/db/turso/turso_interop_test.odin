package turso

import "core:fmt"
import "core:os"
import "core:testing"

_test_cleanup_files :: proc(path: string) {
	_ = os.remove(path)
	buf: [512]u8
	n := len(path)
	if n + 10 > len(buf) {
		return
	}
	for i in 0 ..< n {
		buf[i] = path[i]
	}
	suffixes := [3]string{"-wal", "-shm", "-journal"}
	for suffix in suffixes {
		for i in 0 ..< len(suffix) {
			buf[n + i] = suffix[i]
		}
		_ = os.remove(string(buf[:n + len(suffix)]))
	}
}

_test_run_python :: proc(t: ^testing.T, script: string, path: string) {
	state, stdout, stderr, err := os.process_exec(
		os.Process_Desc{command = []string{"python3", "-c", script, path}},
		context.allocator,
	)
	if err != nil {
		delete(stdout)
		delete(stderr)
		testing.fail_now(t, "python3 execution failed")
	}
	if !state.success {
		testing.expect(t, false, string(stderr))
	}
	delete(stdout)
	delete(stderr)
}

@(test)
test_live_sqlite_standard_interop :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-std-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/std.db", dir)
	defer delete(path, context.allocator)
	_test_cleanup_files(path)
	defer _test_cleanup_files(path)
	script := `
import sqlite3, os, sys
p = sys.argv[1]
for s in ('', '-wal', '-shm', '-journal'):
    try: os.remove(p + s)
    except FileNotFoundError: pass
con = sqlite3.connect(p)
con.execute('PRAGMA page_size=512')
con.execute('PRAGMA journal_mode=DELETE')
con.execute('CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT, payload BLOB)')
for i in range(1, 501):
    blob = bytes([i % 251]) * (700 if i % 7 == 0 else 12)
    con.execute('INSERT INTO items VALUES(?,?,?)', (i, 'row-%d' % i, sqlite3.Binary(blob)))
con.execute('CREATE INDEX idx_items_name ON items(name)')
con.execute('CREATE TABLE big(k INTEGER PRIMARY KEY, body TEXT)')
con.execute('INSERT INTO big VALUES(1, ?)', ('A' * 5000,))
con.execute('INSERT INTO big VALUES(2, ?)', ('B' * 9000,))
con.commit()
con.close()
`
	_test_run_python(t, script, path)
	c, err := open_file(path)
	testing.expect_value(t, err, Error.None)
	if c == nil {
		return
	}
	defer close(c)
	h := header(c)
	testing.expect_value(t, h.page_size, u32(512))
	testing.expect_value(t, wal_frame_count(c), 0)
	testing.expect_value(t, exec(c, "SELECT 1"), Error.None)
	rows, serr := read_schema(c, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_rows_destroy(rows, context.allocator)
	items_root, items_ok := _test_find_root(rows, "items")
	big_root, big_ok := _test_find_root(rows, "big")
	idx_root, idx_ok := _test_find_root(rows, "idx_items_name")
	testing.expect(t, items_ok && big_ok && idx_ok, "schema roots")

	scratch_buf, aerr := make([]u8, 16384, context.allocator)
	testing.expect_value(t, aerr, nil)
	defer delete(scratch_buf, context.allocator)
	scratch := scratch_buf[:]
	_test_check_standard_schema(t, c, items_root, big_root, idx_root, scratch)
}

_test_check_standard_schema :: proc(
	t: ^testing.T,
	c: ^Conn,
	items_root, big_root, idx_root: u32,
	scratch: []u8,
) {
	cursor: BTree_Cursor
	testing.expect_value(t, table_cursor(c, &cursor, items_root), Error.None)
	cerr := cursor_first(&cursor)
	count := 0
	for cerr == .None {
		count += 1
		rid, rerr := cursor_rowid(&cursor)
		testing.expect(t, rerr == .None && rid == i64(count), "rowid order")
		payload, perr := cursor_payload(&cursor, scratch)
		testing.expect_value(t, perr, Error.None)
		values, verr := parse_record(payload, context.allocator)
		testing.expect_value(t, verr, Error.None)
		if count == 1 || count == 7 || count == 500 {
			_test_check_item(t, values, i64(count))
		}
		delete(values, context.allocator)
		cerr = cursor_next(&cursor)
	}
	testing.expect(t, cerr == .Not_Found && count == 500, "items count")
	testing.expect_value(t, cursor_seek_rowid(&cursor, 250), Error.None)
	rid, _ := cursor_rowid(&cursor)
	testing.expect_value(t, rid, i64(250))
	testing.expect_value(t, cursor_next(&cursor), Error.None)
	rid, _ = cursor_rowid(&cursor)
	testing.expect_value(t, rid, i64(251))
	testing.expect_value(t, cursor_seek_rowid(&cursor, 99999), Error.Not_Found)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 1), Error.None)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 500), Error.None)
	testing.expect_value(t, cursor_next(&cursor), Error.Not_Found)
	big: BTree_Cursor
	testing.expect_value(t, table_cursor(c, &big, big_root), Error.None)
	berr := cursor_first(&big)
	big_expected := []int{5000, 9000}
	big_idx := 0
	for berr == .None && big_idx < len(big_expected) {
		payload, perr := cursor_payload(&big, scratch)
		testing.expect_value(t, perr, Error.None)
		values, verr := parse_record(payload, context.allocator)
		testing.expect_value(t, verr, Error.None)
		_test_check_big_body(t, values, big_expected[big_idx])
		delete(values, context.allocator)
		big_idx += 1
		berr = cursor_next(&big)
	}
	testing.expect(t, big_idx == 2 && berr == .Not_Found, "big rows")
	idx_cur: BTree_Cursor
	testing.expect_value(t, index_cursor(c, &idx_cur, idx_root), Error.None)
	ierr := cursor_first(&idx_cur)
	index_count := 0
	for ierr == .None {
		index_count += 1
		payload, perr := cursor_payload(&idx_cur, scratch)
		testing.expect_value(t, perr, Error.None)
		values, verr := parse_record(payload, context.allocator)
		testing.expect_value(t, verr, Error.None)
		testing.expect(t, len(values) == 2, "index record width")
		delete(values, context.allocator)
		ierr = cursor_next(&idx_cur)
	}
	testing.expectf(t, ierr == .Not_Found && index_count == 500, "index count=%d err=%v", index_count, ierr)
}

_test_find_root :: proc(rows: []Schema_Row, name: string) -> (u32, bool) {
	for r in rows {
		if r.name == name {
			return r.root_page, true
		}
	}
	return 0, false
}

_test_check_item :: proc(t: ^testing.T, values: []Value, id: i64) {
	if len(values) != 3 {
		testing.expect(t, false, "items record width")
		return
	}
	switch x in values[0] {
	case nil:
	case i64, f64, []u8, string:
		testing.expect(t, false, "item rowid alias should be null")
	}
	if int(id) % 7 == 0 {
		switch x in values[2] {
		case []u8:
			testing.expect_value(t, len(x), 700)
			testing.expect_value(t, x[0], u8(int(id) % 251))
			testing.expect_value(t, x[699], u8(int(id) % 251))
		case nil, i64, f64, string:
			testing.expect(t, false, "item blob type")
		}
	}
}

_test_check_big_body :: proc(t: ^testing.T, values: []Value, want_len: int) {
	if len(values) != 2 {
		testing.expect(t, false, "big record width")
		return
	}
	switch x in values[1] {
	case string:
		testing.expect_value(t, len(x), want_len)
		if len(x) > 0 {
			testing.expect(t, x[0] == 'A' || x[0] == 'B', "big body char")
			testing.expect_value(t, x[0], x[len(x) - 1])
		}
	case nil, i64, f64, []u8:
		testing.expect(t, false, "big body type")
	}
}

@(test)
test_live_sqlite_wal_interop :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-wal-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/wal.db", dir)
	defer delete(path, context.allocator)
	_test_cleanup_files(path)
	defer _test_cleanup_files(path)
	script := `
import sqlite3, os, sys
p = sys.argv[1]
for s in ('', '-wal', '-shm', '-journal'):
    try: os.remove(p + s)
    except FileNotFoundError: pass
con = sqlite3.connect(p)
con.execute('PRAGMA page_size=1024')
con.execute('PRAGMA journal_mode=WAL')
con.execute('PRAGMA wal_autocheckpoint=0')
con.execute('CREATE TABLE kv(k INTEGER PRIMARY KEY, v TEXT, b BLOB)')
for i in range(1, 51):
    con.execute('INSERT INTO kv VALUES(?,?,?)', (i, 'v-%d' % i, sqlite3.Binary(bytes([i]) * 40)))
con.commit()
for i in range(1, 51):
    con.execute('UPDATE kv SET v=? WHERE k=?', ('updated-%d' % i, i))
con.commit()
con.execute('CREATE TABLE huge(k INTEGER PRIMARY KEY, body TEXT)')
con.execute('INSERT INTO huge VALUES(1, ?)', ('Z' * 7000,))
con.commit()
con.execute('PRAGMA cache_size=2')
con.execute('BEGIN')
for i in range(1000, 1200):
    con.execute('INSERT INTO kv VALUES(?,?,?)', (i, 'uncommitted', sqlite3.Binary(b'U' * 300)))
sys.stdout.flush()
os._exit(0)
`
	_test_run_python(t, script, path)
	c, err := open_file(path)
	testing.expect_value(t, err, Error.None)
	if c == nil {
		return
	}
	testing.expect(t, wal_frame_count(c) > 0, "live wal frames")
	_test_check_wal_db(t, c, 50, true)
	close(c)

	main_bytes, merr := os.read_entire_file_from_path(path, context.allocator)
	wal_path_buf: [128]u8
	for i in 0 ..< len(path) {
		wal_path_buf[i] = path[i]
	}
	wal_suffix := "-wal"
	for i in 0 ..< 4 {
		wal_path_buf[len(path) + i] = wal_suffix[i]
	}
	wal_path := string(wal_path_buf[:len(path) + 4])
	wal_bytes, werr := os.read_entire_file_from_path(wal_path, context.allocator)
	testing.expect(t, merr == nil && werr == nil, "read live files")
	if merr != nil || werr != nil {
		if main_bytes != nil {
			delete(main_bytes, context.allocator)
		}
		if wal_bytes != nil {
			delete(wal_bytes, context.allocator)
		}
		return
	}
	defer delete(main_bytes, context.allocator)
	defer delete(wal_bytes, context.allocator)
	mc, mc_err := open_memory(main_bytes, wal_bytes, false, context.allocator)
	testing.expect_value(t, mc_err, Error.None)
	if mc != nil {
		rows2, r2err := read_schema(mc, context.allocator)
		testing.expect_value(t, r2err, Error.None)
		kv_root, kv_ok := _test_find_root(rows2, "kv")
		schema_rows_destroy(rows2, context.allocator)
		testing.expect(t, kv_ok, "kv root")
		_test_memory_appended_frames(t, main_bytes, wal_bytes, kv_root)
		close(mc)
	}
}

_test_check_wal_db :: proc(t: ^testing.T, c: ^Conn, want_kv_rows: int, expect_updated: bool) {
	h := header(c)
	testing.expect_value(t, h.page_size, u32(1024))
	rows, serr := read_schema(c, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_rows_destroy(rows, context.allocator)
	kv_root, kv_ok := _test_find_root(rows, "kv")
	huge_root, huge_ok := _test_find_root(rows, "huge")
	testing.expect(t, kv_ok && huge_ok, "wal schema roots")
	buf, aerr := make([]u8, 16384, context.allocator)
	testing.expect_value(t, aerr, nil)
	defer delete(buf, context.allocator)
	cursor: BTree_Cursor
	testing.expect_value(t, table_cursor(c, &cursor, kv_root), Error.None)
	cerr := cursor_first(&cursor)
	count := 0
	for cerr == .None {
		count += 1
		payload, perr := cursor_payload(&cursor, buf[:])
		testing.expect_value(t, perr, Error.None)
		values, verr := parse_record(payload, context.allocator)
		testing.expect_value(t, verr, Error.None)
		if expect_updated && count == 25 {
			switch x in values[1] {
			case string:
				testing.expect_value(t, x, "updated-25")
			case nil, i64, f64, []u8:
				testing.expect(t, false, "updated value type")
			}
		}
		delete(values, context.allocator)
		cerr = cursor_next(&cursor)
	}
	testing.expect(t, cerr == .Not_Found && count == want_kv_rows, "wal kv row count")
	testing.expect_value(t, cursor_seek_rowid(&cursor, 25), Error.None)
	payload, perr := cursor_payload(&cursor, buf[:])
	testing.expect_value(t, perr, Error.None)
	values, verr := parse_record(payload, context.allocator)
	testing.expect_value(t, verr, Error.None)
	if len(values) == 3 {
		switch x in values[1] {
		case string:
			testing.expect_value(t, x, "updated-25")
		case nil, i64, f64, []u8:
			testing.expect(t, false, "seek value type")
		}
	}
	delete(values, context.allocator)
	huge: BTree_Cursor
	testing.expect_value(t, table_cursor(c, &huge, huge_root), Error.None)
	testing.expect_value(t, cursor_first(&huge), Error.None)
	payload, perr = cursor_payload(&huge, buf[:])
	testing.expect_value(t, perr, Error.None)
	values, verr = parse_record(payload, context.allocator)
	testing.expect_value(t, verr, Error.None)
	_test_check_huge_body(t, values, 7000)
	delete(values, context.allocator)
}

_test_check_huge_body :: proc(t: ^testing.T, values: []Value, want_len: int) {
	if len(values) != 2 {
		testing.expect(t, false, "huge record width")
		return
	}
	switch x in values[1] {
	case string:
		testing.expect_value(t, len(x), want_len)
		if len(x) > 0 {
			testing.expect_value(t, x[0], 'Z')
			testing.expect_value(t, x[len(x) - 1], 'Z')
		}
	case nil, i64, f64, []u8:
		testing.expect(t, false, "huge body type")
	}
}

_test_last_wal_state :: proc(data: []u8) -> (off: int, c0, c1: u32, hdr: WAL_Header, ok: bool) {
	if len(data) < WAL_HEADER_SIZE {
		return 0, 0, 0, {}, false
	}
	h, herr := wal_parse_header(data)
	if herr != .None {
		return 0, 0, 0, {}, false
	}
	frame_size := WAL_FRAME_HEADER_SIZE + int(h.page_size)
	p0 := h.checksum1
	p1 := h.checksum2
	pos := WAL_HEADER_SIZE
	for frame_size <= len(data) - pos {
		fh, ferr := wal_parse_frame_header(data[pos:pos + WAL_FRAME_HEADER_SIZE])
		if ferr != .None || fh.salt1 != h.salt1 || fh.salt2 != h.salt2 || fh.page_number == 0 {
			break
		}
		x0, x1 := wal_checksum(data[pos:pos + 8], p0, p1, h.magic)
		x0, x1 = wal_checksum(data[pos + WAL_FRAME_HEADER_SIZE:pos + frame_size], x0, x1, h.magic)
		if x0 != fh.checksum1 || x1 != fh.checksum2 {
			break
		}
		p0 = x0
		p1 = x1
		pos += frame_size
	}
	return pos, p0, p1, h, true
}

_test_make_appended_wal :: proc(
	wal_bytes: []u8,
	page_no: u32,
	db_size: u32,
	valid_checksum: bool,
	allocator := context.allocator,
) -> (buf: []u8, err: Error) {
	st := WAL_HEADER_SIZE
	c0 := u32(0)
	c1 := u32(0)
	hdr: WAL_Header
	ok := false
	st, c0, c1, hdr, ok = _test_last_wal_state(wal_bytes)
	if !ok {
		return nil, .Invalid_WAL
	}
	frame_size := WAL_FRAME_HEADER_SIZE + int(hdr.page_size)
	out, aerr := make([]u8, st + frame_size, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(out[:st], wal_bytes[:st])
	_test_put_u32_be(out[st:st + 4], page_no)
	_test_put_u32_be(out[st + 4:st + 8], db_size)
	_test_put_u32_be(out[st + 8:st + 12], hdr.salt1)
	_test_put_u32_be(out[st + 12:st + 16], hdr.salt2)
	for i in 0 ..< int(hdr.page_size) {
		out[st + WAL_FRAME_HEADER_SIZE + i] = 0
	}
	x0, x1 := wal_checksum(out[st:st + 8], c0, c1, hdr.magic)
	x0, x1 = wal_checksum(out[st + WAL_FRAME_HEADER_SIZE:st + frame_size], x0, x1, hdr.magic)
	if !valid_checksum {
		x0 = 0xdeadbeef
	}
	_test_put_u32_be(out[st + 16:st + 20], x0)
	_test_put_u32_be(out[st + 20:st + 24], x1)
	return out, .None
}

_test_memory_appended_frames :: proc(t: ^testing.T, main_bytes, wal_bytes: []u8, kv_root: u32) {
	uncommitted, uerr := _test_make_appended_wal(wal_bytes, kv_root, 0, true, context.allocator)
	testing.expect_value(t, uerr, Error.None)
	if uncommitted != nil {
		c, err := open_memory(main_bytes, uncommitted, false, context.allocator)
		testing.expect_value(t, err, Error.None)
		if c != nil {
			_test_check_wal_db(t, c, 50, true)
			close(c)
		}
		delete(uncommitted, context.allocator)
	}
	corrupt, cerr := _test_make_appended_wal(wal_bytes, kv_root, 99, false, context.allocator)
	testing.expect_value(t, cerr, Error.None)
	if corrupt != nil {
		c, err := open_memory(main_bytes, corrupt, false, context.allocator)
		testing.expect_value(t, err, Error.None)
		if c != nil {
			_test_check_wal_db(t, c, 50, true)
			close(c)
		}
		delete(corrupt, context.allocator)
	}
}

@(test)
test_corrupt_db_and_wal_fuzz :: proc(t: ^testing.T) {
	dir, derr := os.make_directory_temp("", "onaz-turso-fuzz-*", context.allocator)
	testing.expectf(t, derr == nil, "make_directory_temp: %v", derr)
	if derr != nil {
		return
	}
	defer delete(dir, context.allocator)
	defer os.remove_all(dir)
	path := fmt.aprintf("%s/fuzz.db", dir)
	defer delete(path, context.allocator)
	_test_cleanup_files(path)
	defer _test_cleanup_files(path)
	script := `
import sqlite3, os, sys
p = sys.argv[1]
for s in ('', '-wal', '-shm', '-journal'):
    try: os.remove(p + s)
    except FileNotFoundError: pass
con = sqlite3.connect(p)
con.execute('PRAGMA page_size=512')
con.execute('PRAGMA journal_mode=WAL')
con.execute('PRAGMA wal_autocheckpoint=0')
con.execute('CREATE TABLE f(k INTEGER PRIMARY KEY, v TEXT)')
for i in range(1, 40):
    con.execute('INSERT INTO f VALUES(?,?)', (i, 'x' * 20))
con.commit()
con.execute('UPDATE f SET v=? WHERE k=1', ('y' * 300,))
con.commit()
sys.stdout.flush()
os._exit(0)
`
	_test_run_python(t, script, path)
	main_bytes, merr := os.read_entire_file_from_path(path, context.allocator)
	wal_path_buf: [128]u8
	for i in 0 ..< len(path) {
		wal_path_buf[i] = path[i]
	}
	wal_suffix := "-wal"
	for i in 0 ..< 4 {
		wal_path_buf[len(path) + i] = wal_suffix[i]
	}
	wal_bytes, werr := os.read_entire_file_from_path(string(wal_path_buf[:len(path) + 4]), context.allocator)
	testing.expect(t, merr == nil && werr == nil, "fuzz inputs")
	if merr != nil || werr != nil {
		if main_bytes != nil {
			delete(main_bytes, context.allocator)
		}
		if wal_bytes != nil {
			delete(wal_bytes, context.allocator)
		}
		return
	}
	defer delete(main_bytes, context.allocator)
	defer delete(wal_bytes, context.allocator)
	_test_fuzz_bytes(t, main_bytes, wal_bytes)
}

_test_fuzz_bytes :: proc(t: ^testing.T, main_bytes, wal_bytes: []u8) {
	db_mut, aerr := make([]u8, len(main_bytes), context.allocator)
	testing.expect_value(t, aerr, nil)
	defer delete(db_mut, context.allocator)
	fwd, werr := make([]u8, len(wal_bytes), context.allocator)
	testing.expect_value(t, werr, nil)
	defer delete(fwd, context.allocator)
	db_step := max(1, len(main_bytes) / 120)
	for pos := 0; pos < len(main_bytes); pos += db_step {
		copy(db_mut, main_bytes)
		db_mut[pos] ~= 0xff
		_, herr := parse_header(db_mut)
		_ = herr
		c, err := open_memory(db_mut, nil, false, context.allocator)
		if err == .None && c != nil {
			rows, rerr := read_schema(c, context.allocator)
			if rerr == .None {
				schema_rows_destroy(rows, context.allocator)
			}
			close(c)
		}
	}
	wal_step := max(1, len(wal_bytes) / 120)
	for pos := 0; pos < len(wal_bytes); pos += wal_step {
		copy(fwd, wal_bytes)
		fwd[pos] ~= 0xff
		idx, ierr := wal_scan(fwd, context.allocator)
		if ierr == .None {
			wal_index_destroy(&idx)
		}
		c, err := open_memory(main_bytes, fwd, false, context.allocator)
		if err == .None && c != nil {
			rows, rerr := read_schema(c, context.allocator)
			if rerr == .None {
				schema_rows_destroy(rows, context.allocator)
			}
			close(c)
		}
	}
	truncated := []int{0, 1, 31, 32, 33, len(wal_bytes) / 2}
	for n in truncated {
		if n <= len(wal_bytes) {
			idx, ierr := wal_scan(wal_bytes[:n], context.allocator)
			if ierr == .None {
				wal_index_destroy(&idx)
			}
		}
	}
}
