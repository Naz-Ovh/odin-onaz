// Unit and live SQLite 3 interop tests for the read-only storage foundation.
package sqlite
import "core:fmt"
import "core:os"
import "core:testing"
@(private)
Test_Buf :: struct {
	data: [512]u8,
	len:  int,
}
@(private)
tb_put_byte :: proc(b: ^Test_Buf, v: u8) {
	b.data[b.len] = v
	b.len += 1
}
@(private)
tb_put_bytes :: proc(b: ^Test_Buf, v: []u8) {
	for x in v {
		tb_put_byte(b, x)
	}
}
@(private)
tb_put_be :: proc(b: ^Test_Buf, v: u64, width: int) {
	for i in 0 ..< width {
		shift := uint((width - 1 - i) * 8)
		tb_put_byte(b, u8(v >> shift))
	}
}
@(private)
tb_put_i64 :: proc(b: ^Test_Buf, value: i64, width: int) {
	raw: u64
	if value < 0 {
		raw = ~u64(-value - 1)
	} else {
		raw = u64(value)
	}
	tb_put_be(b, raw, width)
}
@(private)
tb_put_varint :: proc(b: ^Test_Buf, value: u64) {
	v := value
	if v <= 0x7f {
		tb_put_byte(b, u8(v))
		return
	}
	tmp: [9]u8
	n := 0
	for v > 0x7f && n < 8 {
		tmp[8 - n] = u8(v & 0x7f) | 0x80
		v >>= 7
		n += 1
	}
	if n == 8 {
		tmp[0] = u8(v & 0xff)
		tb_put_bytes(b, tmp[:])
		return
	}
	tmp[8 - n] = u8(v)
	tb_put_bytes(b, tmp[8 - n:])
}
@(private)
put_be16_at :: proc(dst: []u8, offset: int, v: u16) {
	dst[offset] = u8(v >> 8)
	dst[offset + 1] = u8(v)
}
@(private)
put_be32_at :: proc(dst: []u8, offset: int, v: u32) {
	dst[offset] = u8(v >> 24)
	dst[offset + 1] = u8(v >> 16)
	dst[offset + 2] = u8(v >> 8)
	dst[offset + 3] = u8(v)
}
@(private)
expect_varint :: proc(t: ^testing.T, bytes: []u8, want: u64, want_size: int) {
	got, size, err := decode_varint(bytes)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, got, want)
	testing.expect_value(t, size, want_size)
}
@(private)
test_header_bytes :: proc() -> [HEADER_SIZE]u8 {
	h: [HEADER_SIZE]u8
	magic := SQLITE_MAGIC
	for i in 0 ..< len(magic) {
		h[i] = magic[i]
	}
	put_be16_at(h[:], 16, 4096)
	h[18] = 1
	h[19] = 1
	h[20] = 0
	h[21] = 64
	h[22] = 32
	h[23] = 32
	put_be32_at(h[:], 24, 7)
	put_be32_at(h[:], 28, 5)
	put_be32_at(h[:], 32, 2)
	put_be32_at(h[:], 36, 1)
	put_be32_at(h[:], 40, 3)
	put_be32_at(h[:], 44, 4)
	put_be32_at(h[:], 48, 10)
	put_be32_at(h[:], 52, 1)
	put_be32_at(h[:], 56, 1)
	put_be32_at(h[:], 60, 123)
	put_be32_at(h[:], 64, 2)
	put_be32_at(h[:], 68, 456)
	put_be32_at(h[:], 92, 7)
	put_be32_at(h[:], 96, 3045000)
	return h
}
@(test)
test_varint_codec :: proc(t: ^testing.T) {
	expect_varint(t, []u8{0x00}, 0, 1)
	expect_varint(t, []u8{0x7f}, 0x7f, 1)
	expect_varint(t, []u8{0x81, 0x00}, 0x80, 2)
	expect_varint(t, []u8{0xff, 0x7f}, 0x3fff, 2)
	expect_varint(t, []u8{0x81, 0x80, 0x00}, 0x4000, 3)
	expect_varint(t, []u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff}, max(u64), 9)
	expect_varint(t, []u8{0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x01}, 1, 9)
	expect_varint(t, []u8{0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x00}, 0, 9)
	_, size, err := decode_varint([]u8{0x80})
	testing.expect_value(t, err, Error.Corrupt_Record)
	testing.expect_value(t, size, 0)
	_, _, empty_err := decode_varint(nil)
	testing.expect_value(t, empty_err, Error.Corrupt_Record)
}
@(test)
test_header_parse :: proc(t: ^testing.T) {
	h := test_header_bytes()
	parsed, err := parse_header(h[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, parsed.page_size, u32(4096))
	testing.expect_value(t, parsed.write_version, u8(1))
	testing.expect_value(t, parsed.read_version, u8(1))
	testing.expect_value(t, parsed.reserved_space, u8(0))
	testing.expect_value(t, parsed.change_counter, u32(7))
	testing.expect_value(t, parsed.db_size_pages, u32(5))
	testing.expect_value(t, parsed.first_freelist_page, u32(2))
	testing.expect_value(t, parsed.freelist_count, u32(1))
	testing.expect_value(t, parsed.schema_cookie, u32(3))
	testing.expect_value(t, parsed.schema_format, u32(4))
	testing.expect_value(t, parsed.default_cache_size, i32(10))
	testing.expect_value(t, parsed.largest_root_page, u32(1))
	testing.expect_value(t, parsed.text_encoding, u32(1))
	testing.expect_value(t, parsed.user_version, u32(123))
	testing.expect_value(t, parsed.incremental_vacuum, u32(2))
	testing.expect_value(t, parsed.application_id, u32(456))
	testing.expect_value(t, parsed.version_valid_for, u32(7))
	testing.expect_value(t, parsed.sqlite_version, u32(3045000))
	testing.expect_value(t, header_usable_size(parsed), u32(4096))
	bad := test_header_bytes()
	put_be16_at(bad[:], 16, 1)
	big, big_err := parse_header(bad[:])
	testing.expect_value(t, big_err, Error.None)
	testing.expect_value(t, big.page_size, u32(65536))
	mutations := []struct{offset: int, width: int, value: u32, want: Error}{
		{0, 1, u32('X'), .Invalid_Header},
		{16, 2, 1023, .Invalid_Header},
		{18, 1, 9, .Unsupported_Format},
		{21, 1, 63, .Invalid_Header},
		{44, 4, 5, .Unsupported_Format},
		{44, 4, 0, .Invalid_Header},
		{56, 4, 4, .Unsupported_Format},
	}
	for m in mutations {
		bad = test_header_bytes()
		switch m.width {
		case 1:
			bad[m.offset] = u8(m.value)
		case 2:
			put_be16_at(bad[:], m.offset, u16(m.value))
		case 4:
			put_be32_at(bad[:], m.offset, m.value)
		}
		_, merr := parse_header(bad[:])
		testing.expect_value(t, merr, m.want)
	}
	bad = test_header_bytes()
	put_be16_at(bad[:], 16, 512)
	bad[20] = 255
	_, e5 := parse_header(bad[:])
	testing.expect_value(t, e5, Error.Invalid_Header)
	_, e9 := parse_header(h[:99])
	testing.expect_value(t, e9, Error.Invalid_Header)
}
@(test)
test_record_serial_types :: proc(t: ^testing.T) {
	serials := []u64{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 18, 19}
	ser: Test_Buf
	for s in serials {
		tb_put_varint(&ser, s)
	}
	header_size := 1 + ser.len
	payload: Test_Buf
	tb_put_varint(&payload, u64(header_size))
	tb_put_bytes(&payload, ser.data[:ser.len])
	tb_put_be(&payload, u64(u8(0xfb)), 1)
	tb_put_i64(&payload, -300, 2)
	tb_put_i64(&payload, -70000, 3)
	tb_put_i64(&payload, -1000000, 4)
	tb_put_i64(&payload, -10000000000, 6)
	tb_put_i64(&payload, -1000000000000, 8)
	tb_put_be(&payload, transmute(u64)f64(1.5), 8)
	tb_put_bytes(&payload, []u8{0xde, 0xad, 0xbe})
	tb_put_bytes(&payload, []u8{'a', 'b', 'c'})
	cols: [12]Value
	count, err := record_parse(payload.data[:payload.len], cols[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, count, 12)
	testing.expect(t, cols[0] == nil, "serial 0 is NULL")
	expect_i64(t, cols[1], -5)
	expect_i64(t, cols[2], -300)
	expect_i64(t, cols[3], -70000)
	expect_i64(t, cols[4], -1000000)
	expect_i64(t, cols[5], -10000000000)
	expect_i64(t, cols[6], -1000000000000)
	got_float, fok := cols[7].(f64)
	testing.expect(t, fok && got_float == 1.5, "serial 7 float")
	expect_i64(t, cols[8], 0)
	expect_i64(t, cols[9], 1)
	blob, bok := cols[10].([]u8)
	testing.expect(t, bok && len(blob) == 3 && blob[0] == 0xde && blob[2] == 0xbe, "blob")
	text, tok := cols[11].(string)
	testing.expect(t, tok && text == "abc", "text")
	bad_payload: Test_Buf
	tb_put_varint(&bad_payload, 2)
	tb_put_varint(&bad_payload, 10)
	_, bad_err := record_parse(bad_payload.data[:bad_payload.len], cols[:])
	testing.expect_value(t, bad_err, Error.Corrupt_Record)
	_, short_err := record_parse(payload.data[:payload.len - 1], cols[:])
	testing.expect_value(t, short_err, Error.Corrupt_Record)
	_, empty_err := record_parse(nil, cols[:])
	testing.expect_value(t, empty_err, Error.Corrupt_Record)
}
@(private)
expect_i64 :: proc(t: ^testing.T, v: Value, want: i64) {
	got, ok := v.(i64)
	testing.expect(t, ok && got == want, "expected i64 value")
}
@(private)
run_python_sqlite :: proc(t: ^testing.T, path: string, script: string, extra := "") {
	_ = os.remove(path)
	args := []string{"python3", "-c", script, path}
	if len(extra) > 0 {
		args = []string{"python3", "-c", script, path, extra}
	}
	st, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = args}, context.allocator)
	defer delete(stdout, context.allocator)
	defer delete(stderr, context.allocator)
	if perr != nil || st.exit_code != 0 {
		fmt.eprintln("python sqlite3 script failed:", perr, st.exit_code, string(stderr))
	}
	testing.expect(t, perr == nil && st.exit_code == 0, "python sqlite3 script")
}
@(private)
find_entry :: proc(entries: []Schema_Entry, name: string) -> (Schema_Entry, bool) {
	for entry in entries {
		if entry.name == name {
			return entry, true
		}
	}
	return {}, false
}
@(test)
test_interop_basic_schema_and_index :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_basic.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 4096")
con.execute("CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, age INTEGER)")
con.executemany("INSERT INTO users VALUES (?, ?, ?)", [(1, "alice", 30), (2, None, 41), (3, "carol", None)])
con.execute("CREATE INDEX idx_users_name ON users(name)")
con.execute("CREATE TABLE items(id INTEGER PRIMARY KEY, data BLOB)")
con.executemany("INSERT INTO items VALUES (?, ?)", [(10, b"\x00\xff"), (20, b"")])
con.commit()
con.close()
`
	run_python_sqlite(t, path, script)
	r: Reader
	oerr := reader_open_file(&r, path)
	testing.expect_value(t, oerr, Error.None)
	defer _ = reader_close(&r)
	header := reader_header(&r)
	testing.expect_value(t, header.page_size, u32(4096))
	testing.expect_value(t, header.schema_format, u32(4))
	testing.expect_value(t, header.text_encoding, u32(1))
	entries, serr := read_schema(&r, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_entries_destroy(entries, context.allocator)
	testing.expect_value(t, len(entries), 3)
	users_entry, uok := find_entry(entries, "users")
	testing.expect(t, uok && users_entry.kind == "table" && users_entry.root_page > 0, "users schema")
	index_entry, iok := find_entry(entries, "idx_users_name")
	testing.expect(t, iok && index_entry.kind == "index" && index_entry.tbl_name == "users" && index_entry.root_page > 0, "index schema")
	items_entry, iok2 := find_entry(entries, "items")
	testing.expect(t, iok2 && items_entry.kind == "table" && items_entry.root_page > 0, "items schema")
	testing.expect(t, len(users_entry.sql) > 0, "schema SQL text")
	cursor, cerr := reader_table_cursor(&r, users_entry.root_page)
	testing.expect_value(t, cerr, Error.None)
	defer cursor_destroy(&cursor)
	cols: [3]Value
	step := cursor_first(&cursor)
	for row_index in 0 ..< 3 {
		testing.expect_value(t, step, Error.None)
		rowid, rerr := cursor_rowid(&cursor)
		testing.expect(t, rerr == Error.None && rowid == i64(row_index + 1), "user rowid")
		payload, perr := cursor_payload(&cursor)
		testing.expect_value(t, perr, Error.None)
		count, prec := record_parse(payload, cols[:])
		testing.expect(t, prec == Error.None && count == 3, "user record")
		testing.expect(t, cols[0] == nil, "INTEGER PRIMARY KEY stored as NULL")
		switch row_index {
		case 0:
			name, nok := cols[1].(string)
			testing.expect(t, nok && name == "alice", "first user name")
			expect_i64(t, cols[2], 30)
		case 1:
			testing.expect(t, cols[1] == nil, "second user NULL name")
			expect_i64(t, cols[2], 41)
		case 2:
			name, nok := cols[1].(string)
			testing.expect(t, nok && name == "carol", "third user name")
			testing.expect(t, cols[2] == nil, "third user NULL age")
		}
		step = cursor_next(&cursor)
	}
	testing.expect_value(t, step, Error.Not_Found)
	testing.expect(t, !cursor_valid(&cursor), "cursor invalid at end")
	seek_err := cursor_seek_rowid(&cursor, 2)
	testing.expect_value(t, seek_err, Error.None)
	rowid, _ := cursor_rowid(&cursor)
	testing.expect_value(t, rowid, i64(2))
	testing.expect_value(t, cursor_seek_rowid(&cursor, 4), Error.Not_Found)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 0), Error.None)
	rowid, _ = cursor_rowid(&cursor)
	testing.expect_value(t, rowid, i64(1))
	idx_cursor: BTree_Cursor
	testing.expect_value(t, cursor_init(&idx_cursor, &r.pager, index_entry.root_page, context.allocator), Error.None)
	defer cursor_destroy(&idx_cursor)
	idx_cols: [2]Value
	istep := cursor_first(&idx_cursor)
	names := [3]string{"", "alice", "carol"}
	ids := [3]i64{2, 1, 3}
	for i in 0 ..< 3 {
		testing.expect_value(t, istep, Error.None)
		ipayload, iperr := cursor_payload(&idx_cursor)
		testing.expect_value(t, iperr, Error.None)
		icount, irec := record_parse(ipayload, idx_cols[:])
		testing.expect_value(t, irec, Error.None)
		testing.expect_value(t, icount, 2)
		if i == 0 {
			testing.expect(t, idx_cols[0] == nil, "index NULL key first")
		} else {
			iname, iok3 := idx_cols[0].(string)
			testing.expect(t, iok3 && iname == names[i], "index key order")
		}
		expect_i64(t, idx_cols[1], ids[i])
		istep = cursor_next(&idx_cursor)
	}
	testing.expect_value(t, istep, Error.Not_Found)
	testing.expect_value(t, cursor_seek_rowid(&idx_cursor, 1), Error.Invalid_Argument)
	data, derr := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, derr, nil)
	defer delete(data, context.allocator)
	mem: Reader
	testing.expect_value(t, reader_open_memory(&mem, data), Error.None)
	defer _ = reader_close(&mem)
	mem_entries, mserr := read_schema(&mem, context.allocator)
	testing.expect_value(t, mserr, Error.None)
	defer schema_entries_destroy(mem_entries, context.allocator)
	testing.expect_value(t, len(mem_entries), len(entries))
	mem_users, mok := find_entry(mem_entries, "users")
	testing.expect(t, mok, "memory schema users")
	mem_cur, mcerr := reader_table_cursor(&mem, mem_users.root_page)
	testing.expect_value(t, mcerr, Error.None)
	defer cursor_destroy(&mem_cur)
	testing.expect_value(t, cursor_first(&mem_cur), Error.None)
	out_page, pore := pager_get_page(&mem.pager, 99999)
	testing.expect(t, pore == Error.Page_Out_Of_Range && len(out_page) == 0, "page out of range")
}
@(test)
test_interop_page_sizes :: proc(t: ^testing.T) {
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute(f"PRAGMA page_size = {sys.argv[2]}")
con.execute("CREATE TABLE t(id INTEGER PRIMARY KEY, v TEXT)")
con.executemany("INSERT INTO t VALUES (?, ?)", [(i, "v" + str(i)) for i in range(1, 51)])
con.commit()
con.close()
`
	page_sizes := [3]int{1024, 4096, 65536}
	for page_size in page_sizes {
		path := fmt.tprintf("/tmp/onaz_sqlite_ps_%d.db", page_size)
		defer _ = os.remove(path)
		run_python_sqlite(t, path, script, fmt.tprintf("%d", page_size))
		r: Reader
		testing.expect_value(t, reader_open_file(&r, path), Error.None)
		h := reader_header(&r)
		testing.expect_value(t, h.page_size, u32(page_size))
		entries, serr := read_schema(&r, context.allocator)
		testing.expect_value(t, serr, Error.None)
		entry, ok := find_entry(entries, "t")
		testing.expect(t, ok, "table t in schema")
		cursor, cerr := reader_table_cursor(&r, entry.root_page)
		testing.expect_value(t, cerr, Error.None)
		cols: [2]Value
		step := cursor_first(&cursor)
		rows := 0
		for step == Error.None {
			rows += 1
			rowid, _ := cursor_rowid(&cursor)
			testing.expect_value(t, rowid, i64(rows))
			payload, _ := cursor_payload(&cursor)
			count, prec := record_parse(payload, cols[:])
			testing.expect(t, prec == Error.None && count == 2, "page-size row record")
			if rows == 1 || rows == 50 {
				want := fmt.tprintf("v%d", rows)
				got, gok := cols[1].(string)
				testing.expect(t, gok && got == want, "page-size row text")
			}
			step = cursor_next(&cursor)
		}
		testing.expect_value(t, step, Error.Not_Found)
		testing.expect_value(t, rows, 50)
		cursor_destroy(&cursor)
		schema_entries_destroy(entries, context.allocator)
		testing.expect_value(t, reader_close(&r), Error.None)
	}
}
@(test)
test_interop_large_btree :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_large.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 1024")
con.execute("CREATE TABLE big(id INTEGER PRIMARY KEY, v TEXT)")
con.executemany("INSERT INTO big VALUES (?, ?)", [(i, f"row-{i:05d}-" + "x" * 32) for i in range(1, 3001)])
con.execute("CREATE INDEX idx_big_v ON big(v)")
con.commit()
con.close()
`
	run_python_sqlite(t, path, script)
	r: Reader
	testing.expect_value(t, reader_open_file(&r, path), Error.None)
	defer _ = reader_close(&r)
	entries, serr := read_schema(&r, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_entries_destroy(entries, context.allocator)
	entry, ok := find_entry(entries, "big")
	testing.expect(t, ok && entry.root_page > 1, "large table root")
	root_page, perr := pager_get_page(&r.pager, entry.root_page)
	testing.expect_value(t, perr, Error.None)
	testing.expect_value(t, root_page[0], PAGE_TYPE_TABLE_INTERIOR)
	cursor, cerr := reader_table_cursor(&r, entry.root_page)
	testing.expect_value(t, cerr, Error.None)
	defer cursor_destroy(&cursor)
	step := cursor_first(&cursor)
	count := 0
	cols: [2]Value
	for step == Error.None {
		count += 1
		rowid, rerr := cursor_rowid(&cursor)
		testing.expect(t, rerr == Error.None && rowid == i64(count), "large rowid order")
		if count == 1 || count == 3000 {
			payload, _ := cursor_payload(&cursor)
			rec_count, prec := record_parse(payload, cols[:])
			testing.expect(t, prec == Error.None && rec_count == 2, "large record parse")
			got, gok := cols[1].(string)
			want := fmt.tprintf("row-%05d-%s", count, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx")
			testing.expect(t, gok && got == want, "large row text")
		}
		step = cursor_next(&cursor)
	}
	testing.expect_value(t, step, Error.Not_Found)
	testing.expect_value(t, count, 3000)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 1500), Error.None)
	rowid, _ := cursor_rowid(&cursor)
	testing.expect_value(t, rowid, i64(1500))
	testing.expect_value(t, cursor_seek_rowid(&cursor, 3001), Error.Not_Found)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 2999), Error.None)
	rowid, _ = cursor_rowid(&cursor)
	testing.expect_value(t, rowid, i64(2999))
	testing.expect_value(t, cursor_next(&cursor), Error.None)
	rowid, _ = cursor_rowid(&cursor)
	testing.expect_value(t, rowid, i64(3000))
	index_entry, iok := find_entry(entries, "idx_big_v")
	testing.expect(t, iok && index_entry.root_page > 1, "large index root")
	idx_root, idx_pgerr := pager_get_page(&r.pager, index_entry.root_page)
	testing.expect_value(t, idx_pgerr, Error.None)
	testing.expect_value(t, idx_root[0], PAGE_TYPE_INDEX_INTERIOR)
	idx_cursor: BTree_Cursor
	testing.expect_value(t, cursor_init(&idx_cursor, &r.pager, index_entry.root_page, context.allocator), Error.None)
	defer cursor_destroy(&idx_cursor)
	idx_cols: [2]Value
	istep := cursor_first(&idx_cursor)
	idx_count := 0
	for istep == Error.None {
		idx_count += 1
		ipayload, iperr := cursor_payload(&idx_cursor)
		icount, irec := record_parse(ipayload, idx_cols[:])
		testing.expect(t, iperr == Error.None && irec == Error.None && icount == 2, "large index record")
		expect_i64(t, idx_cols[1], i64(idx_count))
		istep = cursor_next(&idx_cursor)
	}
	testing.expect(t, istep == Error.Not_Found && idx_count == 3000, "large index traversal")
}
@(private)
first_overflow_pgno :: proc(data: []u8, root_page: u32, page_size: u32, usable: u32) -> u32 {
	start := int(root_page - 1) * int(page_size)
	page := data[start:start + int(page_size)]
	info, _ := parse_btree_page(page, usable, root_page)
	offset, _ := cell_offset(page, info, 0, int(usable))
	payload_len, psize, _ := decode_varint_at(page[:usable], offset)
	pos := offset + psize
	_, rsize, _ := decode_varint_at(page[:usable], pos)
	pos += rsize
	local, _, _ := local_payload_size(payload_len, usable, true)
	return be32(page[pos + int(local):pos + int(local) + 4])
}
@(test)
test_interop_overflow_and_cycle :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_overflow.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 1024")
con.execute("CREATE TABLE ov(id INTEGER PRIMARY KEY, txt TEXT, blob BLOB)")
txt = "x" * 15000 + "END"
blob = bytes((i * 37 + 11) & 0xff for i in range(20000))
con.execute("INSERT INTO ov VALUES (1, ?, ?)", (txt, blob))
con.execute("INSERT INTO ov VALUES (2, 'small', ?)", (b"ok",))
con.commit()
con.close()
`
	run_python_sqlite(t, path, script)
	data, derr := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, derr, nil)
	defer delete(data, context.allocator)
	r: Reader
	testing.expect_value(t, reader_open_file(&r, path), Error.None)
	defer _ = reader_close(&r)
	entries, serr := read_schema(&r, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_entries_destroy(entries, context.allocator)
	entry, ok := find_entry(entries, "ov")
	testing.expect(t, ok, "overflow table")
	cursor, cerr := reader_table_cursor(&r, entry.root_page)
	testing.expect_value(t, cerr, Error.None)
	defer cursor_destroy(&cursor)
	cols: [3]Value
	testing.expect_value(t, cursor_first(&cursor), Error.None)
	payload, perr := cursor_payload(&cursor)
	testing.expect_value(t, perr, Error.None)
	count, prec := record_parse(payload, cols[:])
	testing.expect(t, prec == Error.None && count == 3, "overflow record")
	txt, tok := cols[1].(string)
	testing.expect(t, tok && len(txt) == 15003 && txt[15000:15003] == "END", "overflow text length")
	if tok && len(txt) == 15003 {
		for i in 0 ..< 15000 {
			if txt[i] != 'x' {
				testing.expect(t, false, "overflow text body")
				break
			}
		}
	}
	blob, bok := cols[2].([]u8)
	testing.expect(t, bok && len(blob) == 20000, "overflow blob length")
	if bok && len(blob) == 20000 {
		for i in 0 ..< 20000 {
			if blob[i] != u8((i * 37 + 11) & 0xff) {
				testing.expect(t, false, "overflow blob body")
				break
			}
		}
	}
	testing.expect_value(t, cursor_next(&cursor), Error.None)
	testing.expect_value(t, cursor_next(&cursor), Error.Not_Found)
	ps := r.pager.page_size
	usable := r.pager.usable_size
	ov_pgno := first_overflow_pgno(data, entry.root_page, ps, usable)
	testing.expect(t, ov_pgno > 0 && ov_pgno <= r.pager.total_pages, "found overflow page")
	corrupt, merr := make([]u8, len(data), context.allocator)
	testing.expect_value(t, merr, nil)
	defer delete(corrupt, context.allocator)
	copy(corrupt, data)
	put_be32_at(corrupt, int(ov_pgno - 1) * int(ps), ov_pgno)
	cr: Reader
	testing.expect_value(t, reader_open_memory(&cr, corrupt, 4, context.allocator), Error.None)
	ccur, ccerr := reader_table_cursor(&cr, entry.root_page)
	testing.expect_value(t, ccerr, Error.None)
	cyc_err := cursor_first(&ccur)
	testing.expect_value(t, cyc_err, Error.Overflow_Cycle)
	cursor_destroy(&ccur)
	testing.expect_value(t, reader_close(&cr), Error.None)
	copy(corrupt, data)
	put_be32_at(corrupt, int(ov_pgno - 1) * int(ps), 0)
	tr: Reader
	testing.expect_value(t, reader_open_memory(&tr, corrupt, 4, context.allocator), Error.None)
	tcur, tcerr := reader_table_cursor(&tr, entry.root_page)
	testing.expect_value(t, tcerr, Error.None)
	trunc_err := cursor_first(&tcur)
	testing.expect(t, trunc_err != Error.None, "truncated overflow chain error")
	cursor_destroy(&tcur)
	testing.expect_value(t, reader_close(&tr), Error.None)
}
@(test)
test_interop_all_serial_types :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_types.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 4096")
con.execute("CREATE TABLE t(v)")
rows = [None, 0, 1, 42, -42, 300, -300, 70000, -70000,
        100000000, -100000000, 10000000000, -10000000000,
        1000000000000000, -1000000000000000, 1.5, -2.25,
        b"\x00\xff\x10", "h\u00e9llo"]
con.executemany("INSERT INTO t VALUES (?)", [(r,) for r in rows])
con.commit()
con.close()
`
	run_python_sqlite(t, path, script)
	r: Reader
	testing.expect_value(t, reader_open_file(&r, path), Error.None)
	defer _ = reader_close(&r)
	entries, serr := read_schema(&r, context.allocator)
	testing.expect_value(t, serr, Error.None)
	defer schema_entries_destroy(entries, context.allocator)
	entry, ok := find_entry(entries, "t")
	testing.expect(t, ok, "types table")
	cursor, cerr := reader_table_cursor(&r, entry.root_page)
	testing.expect_value(t, cerr, Error.None)
	defer cursor_destroy(&cursor)
	expected_serials := []u64{0, 8, 9, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 18, 25}
	expected_ints := []i64{0, 1, 42, -42, 300, -300, 70000, -70000, 100000000, -100000000, 10000000000, -10000000000, 1000000000000000, -1000000000000000}
	step := cursor_first(&cursor)
	cols: [1]Value
	for index in 0 ..< len(expected_serials) {
		testing.expect_value(t, step, Error.None)
		payload, perr := cursor_payload(&cursor)
		testing.expect_value(t, perr, Error.None)
		header_len, hsize, herr := decode_varint(payload)
		testing.expect(t, herr == Error.None && header_len > u64(hsize), "record header")
		serial, _, rserr := decode_varint_at(payload[:int(header_len)], hsize)
		testing.expect_value(t, rserr, Error.None)
		testing.expect_value(t, serial, expected_serials[index])
		count, rec_err := record_parse(payload, cols[:])
		testing.expect(t, rec_err == Error.None && count == 1, "serial row parse")
		check_serial_value(t, cols[0], index, expected_ints)
		step = cursor_next(&cursor)
	}
	testing.expect_value(t, step, Error.Not_Found)
	testing.expect_value(t, cursor_seek_rowid(&cursor, 18), Error.None)
}
@(private)
check_serial_value :: proc(t: ^testing.T, v: Value, index: int, expected_ints: []i64) {
	switch index {
	case 0:
		testing.expect(t, v == nil, "NULL row")
	case 1 ..= 14:
		expect_i64(t, v, expected_ints[index - 1])
	case 15, 16:
		got, ok := v.(f64)
		want := index == 15 ? 1.5 : -2.25
		testing.expect(t, ok && got == want, "float serial type")
	case 17:
		got, ok := v.([]u8)
		testing.expect(t, ok && len(got) == 3 && got[0] == 0 && got[1] == 0xff && got[2] == 0x10, "blob value")
	case 18:
		got, ok := v.(string)
		testing.expect(t, ok && got == "h\u00e9llo", "utf8 text value")
	}
}
@(private)
exercise_reader :: proc(r: ^Reader) {
	entries, serr := read_schema(r, context.allocator)
	if serr != Error.None {
		return
	}
	defer schema_entries_destroy(entries, context.allocator)
	for entry in entries {
		if entry.kind != "table" || entry.root_page == 0 {
			continue
		}
		cursor, cerr := reader_table_cursor(r, entry.root_page)
		if cerr != Error.None {
			continue
		}
		step := cursor_first(&cursor)
		rows := 0
		for step == Error.None && cursor_valid(&cursor) && rows < 64 {
			if payload, perr := cursor_payload(&cursor); perr == Error.None {
				cols: [8]Value
				_, _ = record_parse(payload, cols[:])
			}
			rows += 1
			step = cursor_next(&cursor)
		}
		cursor_destroy(&cursor)
	}
}
@(test)
test_corrupt_robustness_fuzz :: proc(t: ^testing.T) {
	path := "/tmp/onaz_sqlite_fuzz.db"
	defer _ = os.remove(path)
	script := `
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("PRAGMA page_size = 4096")
con.execute("CREATE TABLE f(id INTEGER PRIMARY KEY, v TEXT)")
con.executemany("INSERT INTO f VALUES (?, ?)", [(i, f"value-{i}-" + "y" * 20) for i in range(1, 21)])
con.execute("CREATE INDEX idx_f_v ON f(v)")
con.commit()
con.close()
`
	run_python_sqlite(t, path, script)
	data, derr := os.read_entire_file(path, context.allocator)
	testing.expect_value(t, derr, nil)
	defer delete(data, context.allocator)
	short_lengths := []int{0, 10, 99, 100, 511, 512, len(data) - 1}
	for length in short_lengths {
		r: Reader
		open_err := reader_open_memory(&r, data[:length])
		testing.expect(t, open_err != Error.None, "truncated database rejected")
		if open_err == Error.None {
			_ = reader_close(&r)
		}
	}
	bad, berr := make([]u8, len(data), context.allocator)
	testing.expect_value(t, berr, nil)
	defer delete(bad, context.allocator)
	copy(bad, data)
	bad[0] = 'X'
	r: Reader
	_, e_magic := parse_header(bad[:HEADER_SIZE])
	testing.expect_value(t, e_magic, Error.Invalid_Header)
	copy(bad, data)
	bad[18] = 9
	testing.expect_value(t, reader_open_memory(&r, bad), Error.Unsupported_Format)
	copy(bad, data)
	put_be16_at(bad, 16, 0x03ff)
	_, e_size := parse_header(bad[:HEADER_SIZE])
	testing.expect_value(t, e_size, Error.Invalid_Header)
	valid: Reader
	testing.expect_value(t, reader_open_memory(&valid, data), Error.None)
	entries, serr := read_schema(&valid, context.allocator)
	testing.expect_value(t, serr, Error.None)
	table_entry, tok := find_entry(entries, "f")
	testing.expect(t, tok, "fuzz table schema")
	ps := valid.header.page_size
	root_offset := int(table_entry.root_page - 1) * int(ps)
	testing.expect_value(t, reader_close(&valid), Error.None)
	copy(bad, data)
	bad[root_offset] = 0x7f
	corrupt_page: Reader
	testing.expect_value(t, reader_open_memory(&corrupt_page, bad), Error.None)
	_, cperr := reader_table_cursor(&corrupt_page, table_entry.root_page)
	testing.expect_value(t, cperr, Error.Corrupt_Page)
	testing.expect_value(t, reader_close(&corrupt_page), Error.None)
	schema_entries_destroy(entries, context.allocator)
	seed: u32 = 0x13579bdf
	for iteration in 0 ..< 64 {
		copy(bad, data)
		mutations := 1 + (iteration % 6)
		for _ in 0 ..< mutations {
			seed = seed * 1664525 + 1013904223
			pos := int(seed % u32(len(bad)))
			seed = seed * 1664525 + 1013904223
			bad[pos] = bad[pos] ~ u8((seed >> 24) & 0xff)
		}
		fuzz: Reader
		if reader_open_memory(&fuzz, bad, 4, context.allocator) == Error.None {
			exercise_reader(&fuzz)
			_ = reader_close(&fuzz)
		}
	}
	for _ in 0 ..< 32 {
		seed = seed * 1664525 + 1013904223
		length := 100 + int(seed % 3000)
		noise, nerr := make([]u8, length, context.allocator)
		testing.expect_value(t, nerr, nil)
		for i in 0 ..< length {
			seed = seed * 1664525 + 1013904223
			noise[i] = u8(seed >> 24)
		}
		fuzz: Reader
		open_err := reader_open_memory(&fuzz, noise, 2, context.allocator)
		if open_err == Error.None {
			exercise_reader(&fuzz)
			_ = reader_close(&fuzz)
		}
		delete(noise, context.allocator)
	}
}
