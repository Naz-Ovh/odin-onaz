// WAL-first writer: checksummed frame appends, atomic commit index updates
// and checkpoint flushing committed WAL frames back into the main database.
package turso

import "base:runtime"
import "core:os"

// WAL_Writer tracks the append position, checksum chain and pending commit.
WAL_Writer :: struct {
	header:      WAL_Header,
	has_header:  bool,
	next_offset: i64,
	prev0:       u32,
	prev1:       u32,
	ready:       bool,
	txn_active:  bool,
	txn_start:   i64,
	txn_prev0:   u32,
	txn_prev1:   u32,
	txn_frames:  [dynamic]WAL_Frame_Entry,
	allocator:   runtime.Allocator,
}

// wal_writer_init prepares an empty writer state for a connection.
@(require_results)
wal_writer_init :: proc(w: ^WAL_Writer, allocator := context.allocator) -> Error {
	if w == nil {
		return .Invalid_Argument
	}
	w^ = {}
	w.allocator = allocator
	return .None
}

// wal_writer_destroy frees pending frame tracking.
wal_writer_destroy :: proc(w: ^WAL_Writer) {
	if w == nil {
		return
	}
	if w.txn_frames != nil {
		delete(w.txn_frames)
	}
	w^ = {}
}

@(private = "package", require_results)
_wal_io_complete :: proc(c: ^Conn, comp: ^Completion) -> Error {
	switch io in c.io {
	case ^Memory_IO:
		if io == nil { return .Invalid_Argument }
		return _memory_complete(io, comp)
	case ^File_IO:
		if io == nil { return .Invalid_Argument }
		return _file_complete(io, comp)
	case nil:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

@(private = "package", require_results)
_wal_io_read :: proc(c: ^Conn, file_id: u32, offset: i64, buf: []u8) -> Error {
	comp := Completion{op = .Read, file_id = file_id, offset = offset, buf = buf}
	err := _wal_io_complete(c, &comp)
	if err != .None {
		return err
	}
	if comp.state != .Done || comp.bytes_done != len(buf) {
		if comp.err != .None {
			return comp.err
		}
		return .IO_Error
	}
	return .None
}

@(private = "package", require_results)
_wal_io_write :: proc(c: ^Conn, file_id: u32, offset: i64, buf: []u8) -> Error {
	comp := Completion{op = .Write, file_id = file_id, offset = offset, buf = buf}
	err := _wal_io_complete(c, &comp)
	if err != .None {
		return err
	}
	if comp.state != .Done || comp.bytes_done != len(buf) {
		if comp.err != .None {
			return comp.err
		}
		return .IO_Error
	}
	return .None
}

@(private = "package", require_results)
_wal_io_sync :: proc(c: ^Conn, file_id: u32) -> Error {
	comp := Completion{op = .Sync, file_id = file_id}
	err := _wal_io_complete(c, &comp)
	if err != .None {
		return err
	}
	if comp.state != .Done {
		if comp.err != .None {
			return comp.err
		}
		return .IO_Error
	}
	return .None
}

@(private = "package", require_results)
_wal_io_size :: proc(c: ^Conn, file_id: u32) -> (size: i64, err: Error) {
	switch io in c.io {
	case ^Memory_IO:
		if io == nil {
			return 0, .Invalid_Argument
		}
		switch file_id {
		case FILE_MAIN:
			return i64(len(io.main_data)), .None
		case FILE_WAL:
			return i64(len(io.wal_data)), .None
		case:
			return 0, .Invalid_Argument
		}
	case ^File_IO:
		if io == nil {
			return 0, .Invalid_Argument
		}
		switch file_id {
		case FILE_MAIN:
			return io.main_size, .None
		case FILE_WAL:
			return io.wal_size, .None
		case:
			return 0, .Invalid_Argument
		}
	case nil:
		return 0, .Invalid_Argument
	}
	return 0, .Invalid_Argument
}

@(private = "package", require_results)
_wal_io_truncate :: proc(c: ^Conn, file_id: u32, size: i64) -> Error {
	if size < 0 {
		return .Invalid_Argument
	}
	switch io in c.io {
	case ^Memory_IO:
		if io == nil {
			return .Invalid_Argument
		}
		switch file_id {
		case FILE_MAIN:
			if size > i64(len(io.main_data)) {
				return .Invalid_Argument
			}
			io.main_data = io.main_data[:int(size)]
			return .None
		case FILE_WAL:
			if size > i64(len(io.wal_data)) {
				return .Invalid_Argument
			}
			io.wal_data = io.wal_data[:int(size)]
			return .None
		case:
			return .Invalid_Argument
		}
	case ^File_IO:
		if io == nil {
			return .Invalid_Argument
		}
		file: ^os.File
		size_ptr: ^i64
		switch file_id {
		case FILE_MAIN:
			file = io.main_file
			size_ptr = &io.main_size
		case FILE_WAL:
			file = io.wal_file
			size_ptr = &io.wal_size
		case:
			return .Invalid_Argument
		}
		if file == nil {
			return .IO_Error
		}
		if oserr := os.truncate(file, size); oserr != nil {
			return .IO_Error
		}
		size_ptr^ = size
		return .None
	case nil:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

@(private = "package", require_results)
_wal_read_all :: proc(c: ^Conn, file_id: u32, allocator: runtime.Allocator) -> ([]u8, Error) {
	size, serr := _wal_io_size(c, file_id)
	if serr != .None {
		return nil, serr
	}
	if size <= 0 {
		return nil, .None
	}
	if size > i64(max(int)) {
		return nil, .Out_Of_Memory
	}
	buf, aerr := make([]u8, int(size), allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	if rerr := _wal_io_read(c, file_id, 0, buf); rerr != .None {
		delete(buf, allocator)
		return nil, rerr
	}
	return buf, .None
}

@(private = "package")
_wal_put_u32_be :: proc(dst: []u8, v: u32) {
	dst[0] = u8(v >> 24)
	dst[1] = u8(v >> 16)
	dst[2] = u8(v >> 8)
	dst[3] = u8(v)
}

@(private = "package", require_results)
_wal_build_header :: proc(page_size: u32, salt1, salt2: u32) -> (hdr_bytes: [WAL_HEADER_SIZE]u8, hdr: WAL_Header, err: Error) {
	if page_size < MIN_PAGE_SIZE || page_size > MAX_PAGE_SIZE ||
		(page_size & (page_size - 1)) != 0 {
		return hdr_bytes, {}, .Invalid_WAL
	}
	_wal_put_u32_be(hdr_bytes[0:4], WAL_MAGIC_LE)
	_wal_put_u32_be(hdr_bytes[4:8], WAL_FORMAT_VERSION)
	_wal_put_u32_be(hdr_bytes[8:12], page_size)
	_wal_put_u32_be(hdr_bytes[12:16], 0)
	_wal_put_u32_be(hdr_bytes[16:20], salt1)
	_wal_put_u32_be(hdr_bytes[20:24], salt2)
	c0, c1 := wal_checksum(hdr_bytes[:24], 0, 0, WAL_MAGIC_LE)
	_wal_put_u32_be(hdr_bytes[24:28], c0)
	_wal_put_u32_be(hdr_bytes[28:32], c1)
	hdr = WAL_Header{
		magic = WAL_MAGIC_LE,
		format_version = WAL_FORMAT_VERSION,
		page_size = page_size,
		checkpoint_seq = 0,
		salt1 = salt1,
		salt2 = salt2,
		checksum1 = c0,
		checksum2 = c1,
	}
	return hdr_bytes, hdr, .None
}

@(private = "package", require_results)
_wal_last_commit_state :: proc(
	data: []u8,
	hdr: WAL_Header,
) -> (end_offset: i64, c0: u32, c1: u32, ok: bool) {
	end_offset = WAL_HEADER_SIZE
	c0 = hdr.checksum1
	c1 = hdr.checksum2
	ok = true
	frame_size := WAL_FRAME_HEADER_SIZE + int(hdr.page_size)
	prev0 := c0
	prev1 := c1
	off := WAL_HEADER_SIZE
	for frame_size <= len(data) - off {
		fh, ferr := wal_parse_frame_header(data[off:off + WAL_FRAME_HEADER_SIZE])
		if ferr != .None {
			break
		}
		if fh.salt1 != hdr.salt1 || fh.salt2 != hdr.salt2 || fh.page_number == 0 {
			break
		}
		x0, x1 := wal_checksum(data[off:off + 8], prev0, prev1, hdr.magic)
		x0, x1 = wal_checksum(data[off + WAL_FRAME_HEADER_SIZE:off + frame_size], x0, x1, hdr.magic)
		if x0 != fh.checksum1 || x1 != fh.checksum2 {
			break
		}
		prev0 = x0
		prev1 = x1
		off += frame_size
		if fh.db_size_after_commit > 0 {
			end_offset = i64(off)
			c0 = x0
			c1 = x1
		}
	}
	return end_offset, c0, c1, ok
}

@(private = "package", require_results)
_wal_writer_prepare :: proc(c: ^Conn) -> Error {
	w := &c.wal_writer
	if w.ready {
		return .None
	}
	if w.allocator.procedure == nil {
		w.allocator = c.allocator
	}
	if w.txn_frames.allocator.procedure == nil {
		w.txn_frames.allocator = w.allocator
	}
	page_size := c.pager.page_size
	data, rerr := _wal_read_all(c, FILE_WAL, c.allocator)
	if rerr != .None {
		return rerr
	}
	defer if data != nil {
		delete(data, c.allocator)
	}
	if len(data) >= WAL_HEADER_SIZE {
		hdr, herr := wal_parse_header(data)
		if herr == .None && hdr.page_size == page_size {
			start, c0, c1, _ := _wal_last_commit_state(data, hdr)
			if start < WAL_HEADER_SIZE {
				start = WAL_HEADER_SIZE
				c0 = hdr.checksum1
				c1 = hdr.checksum2
			}
			if i64(len(data)) != start {
				if terr := _wal_io_truncate(c, FILE_WAL, start); terr != .None {
					return terr
				}
			}
			w.header = hdr
			w.has_header = true
			w.next_offset = start
			w.prev0 = c0
			w.prev1 = c1
			w.ready = true
			return .None
		}
	}
	if terr := _wal_io_truncate(c, FILE_WAL, 0); terr != .None {
		return terr
	}
	salt1: u32 = 0x6a09e667
	salt2: u32 = 0xbb67ae85
	if c.wal_index.has_header {
		salt1 = c.wal_index.header.salt1
		salt2 = c.wal_index.header.salt2
	}
	hdr_bytes, hdr, herr := _wal_build_header(page_size, salt1, salt2)
	if herr != .None {
		return herr
	}
	if werr := _wal_io_write(c, FILE_WAL, 0, hdr_bytes[:]); werr != .None {
		return werr
	}
	w.header = hdr
	w.has_header = true
	w.next_offset = WAL_HEADER_SIZE
	w.prev0 = hdr.checksum1
	w.prev1 = hdr.checksum2
	w.ready = true
	return .None
}

@(private = "package", require_results)
_wal_index_apply_commit :: proc(c: ^Conn, frames: []WAL_Frame_Entry, db_size: u32) -> Error {
	idx := &c.wal_index
	allocator := idx.allocator
	if allocator.procedure == nil {
		allocator = c.allocator
		idx.allocator = allocator
	}
	out, aerr := make([dynamic]WAL_Frame_Entry, 0, len(idx.entries) + len(frames), allocator)
	if aerr != nil {
		return .Out_Of_Memory
	}
	defer delete(out)
	for e in idx.entries {
		if _, aerr2 := append(&out, e); aerr2 != nil {
			return .Out_Of_Memory
		}
	}
	for f in frames {
		found := false
		for i in 0 ..< len(out) {
			if out[i].page_number == f.page_number {
				out[i] = f
				found = true
				break
			}
		}
		if !found {
			if _, aerr2 := append(&out, f); aerr2 != nil {
				return .Out_Of_Memory
			}
		}
	}
	for i := 1; i < len(out); i += 1 {
		j := i
		for j > 0 && out[j].page_number < out[j - 1].page_number {
			out[j], out[j - 1] = out[j - 1], out[j]
			j -= 1
		}
	}
	entries, serr := make([]WAL_Frame_Entry, len(out), allocator)
	if serr != nil {
		return .Out_Of_Memory
	}
	copy(entries, out[:])
	if idx.entries != nil {
		delete(idx.entries, allocator)
	}
	idx.entries = entries
	idx.header = c.wal_writer.header
	idx.has_header = true
	idx.db_size = db_size
	idx.frame_count += len(frames)
	return .None
}

// wal_append_frame appends one checksummed page frame; commit publishes it.
@(require_results)
wal_append_frame :: proc(c: ^Conn, page_no: u32, page: []u8, commit: bool) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	page_size := int(c.pager.page_size)
	if page_no == 0 || len(page) != page_size {
		return .Invalid_Argument
	}
	if perr := _wal_writer_prepare(c); perr != .None {
		return perr
	}
	w := &c.wal_writer
	if len(w.txn_frames) == 0 {
		w.txn_active = true
		w.txn_start = w.next_offset
		w.txn_prev0 = w.prev0
		w.txn_prev1 = w.prev1
	}
	db_after: u32 = 0
	if commit {
		db_after = c.pager.total_pages
		if db_after == 0 {
			db_after = c.pager.page_count
		}
	}
	frame_hdr: [WAL_FRAME_HEADER_SIZE]u8
	_wal_put_u32_be(frame_hdr[0:4], page_no)
	_wal_put_u32_be(frame_hdr[4:8], db_after)
	_wal_put_u32_be(frame_hdr[8:12], w.header.salt1)
	_wal_put_u32_be(frame_hdr[12:16], w.header.salt2)
	c0, c1 := wal_checksum(frame_hdr[0:8], w.prev0, w.prev1, w.header.magic)
	c0, c1 = wal_checksum(page, c0, c1, w.header.magic)
	_wal_put_u32_be(frame_hdr[16:20], c0)
	_wal_put_u32_be(frame_hdr[20:24], c1)
	off := w.next_offset
	if werr := _wal_io_write(c, FILE_WAL, off, frame_hdr[:]); werr != .None {
		_wal_abort(c)
		return werr
	}
	if werr := _wal_io_write(c, FILE_WAL, off + i64(WAL_FRAME_HEADER_SIZE), page); werr != .None {
		_wal_abort(c)
		return werr
	}
	if _, aerr := append(&w.txn_frames, WAL_Frame_Entry{page_number = page_no, frame_offset = off}); aerr != nil {
		_wal_abort(c)
		return .Out_Of_Memory
	}
	w.prev0 = c0
	w.prev1 = c1
	w.next_offset = off + i64(WAL_FRAME_HEADER_SIZE) + i64(page_size)
	if !commit {
		return .None
	}
	if serr := _wal_io_sync(c, FILE_WAL); serr != .None {
		_wal_abort(c)
		return serr
	}
	if ierr := _wal_index_apply_commit(c, w.txn_frames[:], db_after); ierr != .None {
		_wal_abort(c)
		return ierr
	}
	clear(&w.txn_frames)
	w.txn_active = false
	return .None
}

@(private = "package")
_wal_abort :: proc(c: ^Conn) {
	w := &c.wal_writer
	if !w.ready || !w.txn_active {
		clear(&w.txn_frames)
		w.txn_active = false
		return
	}
	_ = _wal_io_truncate(c, FILE_WAL, w.txn_start)
	w.next_offset = w.txn_start
	w.prev0 = w.txn_prev0
	w.prev1 = w.txn_prev1
	clear(&w.txn_frames)
	w.txn_active = false
}

// wal_rollback_txn discards any uncommitted writer frames.
wal_rollback_txn :: proc(c: ^Conn) {
	_wal_abort(c)
}

// wal_checkpoint copies committed WAL pages into main storage and resets WAL.
@(require_results)
wal_checkpoint :: proc(c: ^Conn, allocator := context.allocator) -> Error {
	if c == nil || !c.is_open {
		return .Invalid_Argument
	}
	_ = allocator
	if c.wal_index.has_header && len(c.wal_index.entries) > 0 {
		page_size := int(c.pager.page_size)
		buf, aerr := make([]u8, page_size, c.allocator)
		if aerr != nil {
			return .Out_Of_Memory
		}
		defer delete(buf, c.allocator)
		for e in c.wal_index.entries {
			if e.page_number == 0 {
				return .Corrupt_Database
			}
			off := e.frame_offset + i64(WAL_FRAME_HEADER_SIZE)
			if rerr := _wal_io_read(c, FILE_WAL, off, buf); rerr != .None {
				return rerr
			}
			target := (i64(e.page_number) - 1) * i64(page_size)
			if werr := _wal_io_write(c, FILE_MAIN, target, buf); werr != .None {
				return werr
			}
		}
		if serr := _wal_io_sync(c, FILE_MAIN); serr != .None {
			return serr
		}
		main_size := i64(c.wal_index.db_size) * i64(page_size)
		if terr := _wal_io_truncate(c, FILE_MAIN, main_size); terr != .None {
			return terr
		}
	}
	if terr := _wal_io_truncate(c, FILE_WAL, 0); terr != .None {
		return terr
	}
	if serr := _wal_io_sync(c, FILE_WAL); serr != .None {
		return serr
	}
	old_alloc := c.wal_index.allocator
	db_size := c.wal_index.db_size
	wal_index_destroy(&c.wal_index)
	c.wal_index.allocator = old_alloc if old_alloc.procedure != nil else c.allocator
	if db_size > 0 {
		c.pager.page_count = db_size
		c.pager.total_pages = db_size
		c.pager.main_page_count = db_size
	}
	pager_invalidate_cache(&c.pager)
	if c.wal_writer.ready {
		clear(&c.wal_writer.txn_frames)
		c.wal_writer.ready = false
		c.wal_writer.has_header = false
		c.wal_writer.txn_active = false
	}
	return .None
}
