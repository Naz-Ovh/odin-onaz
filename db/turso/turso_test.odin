package turso

import "core:testing"

_test_put_u32_be :: proc(dst: []u8, v: u32) {
	dst[0] = u8(v >> 24)
	dst[1] = u8(v >> 16)
	dst[2] = u8(v >> 8)
	dst[3] = u8(v)
}

_test_make_wal_header :: proc(buf: []u8, magic, page_size, salt1, salt2: u32) -> (h: WAL_Header, c0, c1: u32) {
	for i in 0 ..< WAL_HEADER_SIZE {
		buf[i] = 0
	}
	_test_put_u32_be(buf[0:4], magic)
	_test_put_u32_be(buf[4:8], WAL_FORMAT_VERSION)
	_test_put_u32_be(buf[8:12], page_size)
	_test_put_u32_be(buf[12:16], 0)
	_test_put_u32_be(buf[16:20], salt1)
	_test_put_u32_be(buf[20:24], salt2)
	c0, c1 = wal_checksum(buf[:24], 0, 0, magic)
	_test_put_u32_be(buf[24:28], c0)
	_test_put_u32_be(buf[28:32], c1)
	h = WAL_Header{
		magic          = magic,
		format_version = WAL_FORMAT_VERSION,
		page_size      = page_size,
		salt1          = salt1,
		salt2          = salt2,
		checksum1      = c0,
		checksum2      = c1,
	}
	return
}

_test_append_wal_frame :: proc(
	buf: []u8,
	off: int,
	h: WAL_Header,
	page_no, db_size: u32,
	fill: u8,
	prev0, prev1: u32,
) -> (u32, u32) {
	page_size := int(h.page_size)
	_test_put_u32_be(buf[off:off + 4], page_no)
	_test_put_u32_be(buf[off + 4:off + 8], db_size)
	_test_put_u32_be(buf[off + 8:off + 12], h.salt1)
	_test_put_u32_be(buf[off + 12:off + 16], h.salt2)
	for i in 0 ..< page_size {
		buf[off + WAL_FRAME_HEADER_SIZE + i] = fill
	}
	c0, c1 := wal_checksum(buf[off:off + 8], prev0, prev1, h.magic)
	c0, c1 = wal_checksum(buf[off + WAL_FRAME_HEADER_SIZE:off + WAL_FRAME_HEADER_SIZE + page_size], c0, c1, h.magic)
	_test_put_u32_be(buf[off + 16:off + 20], c0)
	_test_put_u32_be(buf[off + 20:off + 24], c1)
	return c0, c1
}

@(test)
test_completion_immediate_and_deferred :: proc(t: ^testing.T) {
	main := []u8{0, 1, 2, 3, 4, 5, 6, 7, 8, 9}
	wal := []u8{10, 11, 12, 13}
	m: Memory_IO
	testing.expect_value(t, memory_io_init(&m, main, wal, false), Error.None)
	io := IO(&m)
	buf: [4]u8
	c := Completion{op = .Read, file_id = FILE_MAIN, offset = 2, buf = buf[:]}
	testing.expect_value(t, io_submit(io, &c), Error.None)
	testing.expect_value(t, c.state, Completion_State.Done)
	testing.expect_value(t, c.bytes_done, 4)
	testing.expect_value(t, buf[0], u8(2))
	testing.expect_value(t, buf[3], u8(5))

	src := []u8{9, 8, 7}
	c = Completion{op = .Write, file_id = FILE_WAL, offset = 1, buf = src}
	testing.expect_value(t, io_submit(io, &c), Error.None)
	testing.expect_value(t, wal[1], u8(9))
	testing.expect_value(t, wal[3], u8(7))

	c = Completion{op = .Sync, file_id = FILE_MAIN}
	testing.expect_value(t, io_submit(io, &c), Error.None)
	testing.expect_value(t, c.state, Completion_State.Done)

	c = Completion{op = .Read, file_id = FILE_MAIN, offset = 8, buf = buf[:]}
	testing.expect_value(t, io_submit(io, &c), Error.IO_Error)
	testing.expect_value(t, c.state, Completion_State.Failed)

	completed, step_err := io_step(io)
	testing.expect_value(t, completed, 0)
	testing.expect_value(t, step_err, Error.None)

	m2: Memory_IO
	testing.expect_value(t, memory_io_init(&m2, main, wal, true), Error.None)
	io2 := IO(&m2)
	b1: [4]u8
	b2: [4]u8
	c1 := Completion{op = .Read, file_id = FILE_MAIN, offset = 0, buf = b1[:]}
	c2 := Completion{op = .Read, file_id = FILE_MAIN, offset = 4, buf = b2[:]}
	testing.expect_value(t, io_submit(io2, &c1), Error.None)
	testing.expect_value(t, io_submit(io2, &c2), Error.None)
	testing.expect_value(t, c1.state, Completion_State.Pending)
	testing.expect_value(t, c2.state, Completion_State.Pending)
	completed, step_err = io_step(io2)
	testing.expect_value(t, completed, 1)
	testing.expect_value(t, step_err, Error.None)
	testing.expect_value(t, c1.state, Completion_State.Done)
	testing.expect_value(t, c2.state, Completion_State.Pending)
	testing.expect_value(t, c1.bytes_done, 4)
	completed, step_err = io_step(io2)
	testing.expect_value(t, completed, 1)
	testing.expect_value(t, step_err, Error.None)
	testing.expect_value(t, c2.state, Completion_State.Done)
	testing.expect_value(t, b2[0], u8(4))
	completed, step_err = io_step(io2)
	testing.expect_value(t, completed, 0)
	testing.expect_value(t, step_err, Error.None)
}

@(test)
test_header_varint_and_record :: proc(t: ^testing.T) {
	hdr: [HEADER_SIZE]u8
	magic := "SQLite format 3\x00"
	for i in 0 ..< 16 {
		hdr[i] = magic[i]
	}
	hdr[16] = 0x02
	hdr[17] = 0x00
	hdr[18] = 1
	hdr[19] = 1
	hdr[21] = 64
	hdr[22] = 32
	hdr[23] = 32
	hdr[47] = 4
	h, herr := parse_header(hdr[:])
	testing.expect_value(t, herr, Error.None)
	testing.expect_value(t, h.page_size, u32(512))
	hdr[16] = 0
	hdr[17] = 1
	h2, h2err := parse_header(hdr[:])
	testing.expect_value(t, h2err, Error.None)
	testing.expect_value(t, h2.page_size, u32(65536))
	hdr[0] = 'X'
	_, hbad := parse_header(hdr[:])
	testing.expect_value(t, hbad, Error.Invalid_Header)

	v, n, everr := parse_varint([]u8{0x7f})
	testing.expect_value(t, everr, Error.None)
	testing.expect_value(t, v, u64(127))
	testing.expect_value(t, n, 1)
	v, n, everr = parse_varint([]u8{0x81, 0x00})
	testing.expect_value(t, everr, Error.None)
	testing.expect_value(t, v, u64(128))
	testing.expect_value(t, n, 2)
	v, n, everr = parse_varint([]u8{0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff})
	testing.expect_value(t, everr, Error.None)
	testing.expect_value(t, v, max(u64))
	testing.expect_value(t, n, 9)
	_, _, everr = parse_varint([]u8{0x80})
	testing.expect_value(t, everr, Error.Corrupt_Record)

	rec := [24]u8{
		9, 0, 1, 4, 7, 8, 9, 14, 15,
		0xfb, 0xff, 0xff, 0xff, 0xfe,
		0x3f, 0xf8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
		0xaa, 'Z',
	}
	values, rerr := parse_record(rec[:], context.allocator)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, len(values), 8)
	switch x in values[0] {
	case nil:
	case i64, f64, []u8, string:
		testing.expect(t, false, "expected null")
	}
	switch x in values[1] {
	case i64:
		testing.expect_value(t, x, i64(-5))
	case nil, f64, []u8, string:
		testing.expect(t, false, "expected i64")
	}
	switch x in values[2] {
	case i64:
		testing.expect_value(t, x, i64(-2))
	case nil, f64, []u8, string:
		testing.expect(t, false, "expected i64")
	}
	switch x in values[3] {
	case f64:
		testing.expect(t, x == 1.5, "expected 1.5")
	case nil, i64, []u8, string:
		testing.expect(t, false, "expected f64")
	}
	switch x in values[6] {
	case []u8:
		testing.expect_value(t, len(x), 1)
		testing.expect_value(t, x[0], u8(0xaa))
	case nil, i64, f64, string:
		testing.expect(t, false, "expected blob")
	}
	switch x in values[7] {
	case string:
		testing.expect_value(t, x, "Z")
	case nil, i64, f64, []u8:
		testing.expect(t, false, "expected text")
	}
	delete(values, context.allocator)
	_, rerr = parse_record([]u8{20, 0}, context.allocator)
	testing.expect_value(t, rerr, Error.Corrupt_Record)
	_, rerr = parse_record([]u8{2, 10}, context.allocator)
	testing.expect_value(t, rerr, Error.Corrupt_Record)
}

@(test)
test_wal_checksum_and_scan :: proc(t: ^testing.T) {
	vec := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	c0, c1 := wal_checksum(vec[:], 0, 0, WAL_MAGIC_LE)
	testing.expect_value(t, c0, u32(0x04030201))
	testing.expect_value(t, c1, u32(0x0c0a0806))
	c0, c1 = wal_checksum(vec[:], 0, 0, WAL_MAGIC_BE)
	testing.expect_value(t, c0, u32(0x01020304))
	testing.expect_value(t, c1, u32(0x06080a0c))

	buf: [4096]u8
	h, p0, p1 := _test_make_wal_header(buf[:], WAL_MAGIC_LE, 512, 0x11111111, 0x22222222)
	frame_size := WAL_FRAME_HEADER_SIZE + int(h.page_size)
	off1 := WAL_HEADER_SIZE
	p0, p1 = _test_append_wal_frame(buf[:], off1, h, 1, 0, 1, p0, p1)
	off2 := off1 + frame_size
	p0, p1 = _test_append_wal_frame(buf[:], off2, h, 2, 2, 2, p0, p1)
	off3 := off2 + frame_size
	p0, p1 = _test_append_wal_frame(buf[:], off3, h, 3, 0, 3, p0, p1)
	idx, err := wal_scan(buf[:off3 + frame_size], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.has_header && idx.frame_count == 2 && idx.db_size == 2, "wal index counts")
	testing.expect_value(t, len(idx.entries), 2)
	e1, ok1 := wal_index_lookup(&idx, 1)
	testing.expect(t, ok1 && e1.frame_offset == i64(off1), "page 1 entry")
	e2, ok2 := wal_index_lookup(&idx, 2)
	testing.expect(t, ok2 && e2.frame_offset == i64(off2), "page 2 entry")
	_, ok3 := wal_index_lookup(&idx, 3)
	testing.expect(t, !ok3, "uncommitted page must be absent")
	wal_index_destroy(&idx)

	idx, err = wal_scan(buf[:off2 + frame_size + 100], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.frame_count == 2 && idx.db_size == 2 && len(idx.entries) == 2, "truncated tail")
	wal_index_destroy(&idx)

	idx, err = wal_scan(buf[:off2], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.frame_count == 0 && idx.db_size == 0 && len(idx.entries) == 0, "no commit")
	wal_index_destroy(&idx)

	off4 := off3 + frame_size
	_test_put_u32_be(buf[off4:off4 + 4], 1)
	_test_put_u32_be(buf[off4 + 4:off4 + 8], 9)
	_test_put_u32_be(buf[off4 + 8:off4 + 12], h.salt1 + 1)
	_test_put_u32_be(buf[off4 + 12:off4 + 16], h.salt2)
	for i in 0 ..< int(h.page_size) {
		buf[off4 + WAL_FRAME_HEADER_SIZE + i] = 0
	}
	idx, err = wal_scan(buf[:off4 + frame_size], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.frame_count == 2 && idx.db_size == 2 && len(idx.entries) == 2, "stale salt tail")
	e1, ok1 = wal_index_lookup(&idx, 1)
	testing.expect(t, ok1 && e1.frame_offset == i64(off1), "stale frame ignored")
	wal_index_destroy(&idx)

	buf2: [2048]u8
	h2, q0, q1 := _test_make_wal_header(buf2[:], WAL_MAGIC_LE, 512, 5, 6)
	fs2 := WAL_FRAME_HEADER_SIZE + int(h2.page_size)
	q0, q1 = _test_append_wal_frame(buf2[:], 32, h2, 1, 1, 1, q0, q1)
	q0, q1 = _test_append_wal_frame(buf2[:], 32 + fs2, h2, 2, 2, 2, q0, q1)
	buf2[32 + fs2 + WAL_FRAME_HEADER_SIZE + 3] ~= 0xff
	idx, err = wal_scan(buf2[:32 + 2 * fs2], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.frame_count == 1 && idx.db_size == 1 && len(idx.entries) == 1, "corrupt frame tail")
	_, bad_found := wal_index_lookup(&idx, 2)
	testing.expect(t, !bad_found, "corrupt frame excluded")
	wal_index_destroy(&idx)

	buf3: [1024]u8
	hb, r0, r1 := _test_make_wal_header(buf3[:], WAL_MAGIC_BE, 512, 7, 8)
	r0, r1 = _test_append_wal_frame(buf3[:], 32, hb, 1, 1, 9, r0, r1)
	idx, err = wal_scan(buf3[:32 + fs2], context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, idx.frame_count == 1 && idx.db_size == 1 && len(idx.entries) == 1, "be wal scan")
	wal_index_destroy(&idx)

	_, herr := wal_parse_header(buf3[:10])
	testing.expect_value(t, herr, Error.Invalid_WAL)
	buf3[0] ~= 0xff
	_, herr = wal_parse_header(buf3[:32])
	testing.expect_value(t, herr, Error.Invalid_WAL)
}

@(test)
test_pager_deferred_step :: proc(t: ^testing.T) {
	db: [512]u8
	magic := "SQLite format 3\x00"
	for i in 0 ..< 16 {
		db[i] = magic[i]
	}
	db[16] = 0x02
	db[17] = 0x00
	db[18] = 1
	db[19] = 1
	db[21] = 64
	db[22] = 32
	db[23] = 32
	db[31] = 1
	db[47] = 4
	db[100] = BTREE_PAGE_TABLE_LEAF
	c1, err1 := open_memory(db[:], nil, true, context.allocator)
	testing.expect_value(t, err1, Error.None)
	if c1 != nil {
		page, perr := pager_read_page(&c1.pager, 1)
		testing.expect(t, perr == .IO_Pending && page == nil, "expected pending page read")
		completed, step_err := io_step(c1.io)
		testing.expect(t, completed == 1 && step_err == .None, "expected one completion")
		page, perr = pager_read_page(&c1.pager, 1)
		testing.expect_value(t, perr, Error.None)
		if len(page) == 512 {
			testing.expect_value(t, page[100], BTREE_PAGE_TABLE_LEAF)
		} else {
			testing.expect(t, false, "unexpected page length")
		}
		close(c1)
	}
	c2, err2 := open_memory(db[:], nil, true, context.allocator)
	testing.expect_value(t, err2, Error.None)
	if c2 != nil {
		rows, serr := read_schema(c2, context.allocator)
		testing.expect(t, serr == .None && len(rows) == 0, "deferred schema read")
		schema_rows_destroy(rows, context.allocator)
		close(c2)
	}
}

@(test)
test_overflow_cycle_guard :: proc(t: ^testing.T) {
	db: [1024]u8
	magic := "SQLite format 3\x00"
	for i in 0 ..< 16 {
		db[i] = magic[i]
	}
	db[16] = 0x02
	db[17] = 0x00
	db[18] = 1
	db[19] = 1
	db[21] = 64
	db[22] = 32
	db[23] = 32
	db[31] = 2
	db[47] = 4
	db[100] = BTREE_PAGE_TABLE_LEAF
	db[104] = 1
	db[108] = 0x01
	db[109] = 0x90
	db[400] = 0x83
	db[401] = 0x74
	db[402] = 0x01
	for i in 0 ..< 39 {
		db[403 + i] = u8(i)
	}
	db[445] = 2
	db[512 + 3] = 2
	c, err := open_memory(db[:], nil, false, context.allocator)
	testing.expect_value(t, err, Error.None)
	if c == nil {
		return
	}
	defer close(c)
	cursor: BTree_Cursor
	testing.expect_value(t, table_cursor(c, &cursor, 1), Error.None)
	testing.expect_value(t, cursor_first(&cursor), Error.None)
	size, serr := cursor_payload_size(&cursor)
	testing.expect(t, serr == .None && size == 500, "overflow payload size")
	out: [500]u8
	_, perr := cursor_payload(&cursor, out[:])
	testing.expect_value(t, perr, Error.Overflow_Cycle)
}
