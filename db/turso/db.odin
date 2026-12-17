// Public connection handle and high-tier schema reader for db/turso.
package turso

import "base:runtime"
import "core:os"
import "core:strings"

Conn_Kind :: enum {
	Memory,
	File,
}

// Public database connection; close releases it and all owned storage.
Conn :: struct {
	allocator:     runtime.Allocator,
	kind:          Conn_Kind,
	pager:         Pager,
	mem_io:        Memory_IO,
	file_io:       File_IO,
	io:            IO,
	wal_index:     WAL_Index,
	is_open:       bool,
	owns_conn:     bool,
	writable:      bool,
	explicit_txn:  bool,
	savepoints:    [dynamic]Conn_Savepoint,
	catalog:       Catalog,
	wal_writer:    WAL_Writer,
	last_rowid:    i64,
	last_changes:  i64,
	completion:    Completion,
}

// Opens an in-memory connection over borrowed database and optional WAL bytes.
@(require_results)
open_memory :: proc(
	main_data: []u8,
	wal_data: []u8 = nil,
	deferred := false,
	allocator := context.allocator,
) -> (conn: ^Conn, err: Error) {
	h, herr := parse_header(main_data)
	if herr != .None {
		return nil, herr
	}
	c, aerr := new(Conn, allocator)
	if aerr != nil {
		return nil, .Out_Of_Memory
	}
	c^ = Conn{
		allocator = allocator,
		kind      = .Memory,
		owns_conn = true,
	}
	if merr := memory_io_init(&c.mem_io, main_data, wal_data, deferred); merr != .None {
		free(c, allocator)
		return nil, merr
	}
	c.io = &c.mem_io
	if len(wal_data) > 0 {
		idx, werr := wal_scan(wal_data, allocator)
		if werr != .None {
			free(c, allocator)
			return nil, werr
		}
		if idx.has_header && idx.header.page_size != h.page_size {
			wal_index_destroy(&idx)
			free(c, allocator)
			return nil, .Invalid_WAL
		}
		c.wal_index = idx
	}
	if perr := pager_init(&c.pager, c.io, h, &c.wal_index, i64(len(main_data)), allocator); perr != .None {
		wal_index_destroy(&c.wal_index)
		free(c, allocator)
		return nil, perr
	}
	c.pager.owner = c
	c.is_open = true
	return c, .None
}

// Opens a file connection and its live -wal file when present.
@(require_results)
open_file :: proc(path: string, allocator := context.allocator) -> (conn: ^Conn, err: Error) {
	if len(path) == 0 {
		return nil, .Invalid_Argument
	}
	main_file, main_open_err := os.open(path, {.Read}, os.Permissions_Default_File)
	if main_open_err != nil {
		return nil, .IO_Error
	}
	main_size, size_err := os.file_size(main_file)
	if size_err != nil {
		_ = os.close(main_file)
		return nil, .IO_Error
	}
	if main_size < HEADER_SIZE {
		_ = os.close(main_file)
		return nil, .Invalid_Header
	}
	hdr_buf: [HEADER_SIZE]u8
	n, read_err := os.read_at(main_file, hdr_buf[:], 0)
	if read_err != nil {
		_ = os.close(main_file)
		return nil, .IO_Error
	}
	if n != HEADER_SIZE {
		_ = os.close(main_file)
		return nil, .Invalid_Header
	}
	h, header_err := parse_header(hdr_buf[:])
	if header_err != .None {
		_ = os.close(main_file)
		return nil, header_err
	}
	c, aerr := new(Conn, allocator)
	if aerr != nil {
		_ = os.close(main_file)
		return nil, .Out_Of_Memory
	}
	c^ = Conn{
		allocator = allocator,
		kind      = .File,
		owns_conn = true,
	}
	wal_file, wal_index, wal_err := _open_wal_file(path, allocator)
	if wal_err != .None {
		_ = os.close(main_file)
		free(c, allocator)
		return nil, wal_err
	}
	if wal_index.has_header && wal_index.header.page_size != h.page_size {
		wal_index_destroy(&wal_index)
		if wal_file != nil {
			_ = os.close(wal_file)
		}
		_ = os.close(main_file)
		free(c, allocator)
		return nil, .Invalid_WAL
	}
	if ferr := file_io_init(&c.file_io, main_file, wal_file); ferr != .None {
		wal_index_destroy(&wal_index)
		if wal_file != nil {
			_ = os.close(wal_file)
		}
		_ = os.close(main_file)
		free(c, allocator)
		return nil, ferr
	}
	c.wal_index = wal_index
	c.io = &c.file_io
	if perr := pager_init(&c.pager, c.io, h, &c.wal_index, main_size, allocator); perr != .None {
		wal_index_destroy(&c.wal_index)
		file_io_close(&c.file_io)
		free(c, allocator)
		return nil, perr
	}
	c.pager.owner = c
	c.is_open = true
	return c, .None
}

@(private = "package")
_open_wal_file :: proc(path: string, allocator: runtime.Allocator) -> (wal_file: ^os.File, idx: WAL_Index, err: Error) {
	wal_path, path_err := strings.concatenate({path, "-wal"}, allocator)
	if path_err != nil {
		return nil, {}, .Out_Of_Memory
	}
	defer delete(wal_path, allocator)
	if !os.exists(wal_path) {
		return nil, {}, .None
	}
	opened, open_err := os.open(wal_path, {.Read}, os.Permissions_Default_File)
	if open_err != nil {
		return nil, {}, .IO_Error
	}
	wal_bytes, read_err := os.read_entire_file_from_path(wal_path, allocator)
	if read_err != nil {
		_ = os.close(opened)
		return nil, {}, .IO_Error
	}
	scanned, scan_err := wal_scan(wal_bytes, allocator)
	delete(wal_bytes, allocator)
	if scan_err != .None {
		_ = os.close(opened)
		return nil, {}, scan_err
	}
	return opened, scanned, .None
}

// Releases the connection, its pager, WAL index, file handles and memory.
close :: proc(c: ^Conn) {
	if c == nil {
		return
	}
	if c.is_open {
		_conn_savepoints_clear(c)
		catalog_destroy(&c.catalog)
		wal_writer_destroy(&c.wal_writer)
		pager_destroy(&c.pager)
		wal_index_destroy(&c.wal_index)
		if c.kind == .Memory {
			memory_io_destroy(&c.mem_io)
		}
		if c.kind == .File {
			file_io_close(&c.file_io)
		}
		c.is_open = false
	}
	owns := c.owns_conn
	alloc := c.allocator
	if owns {
		free(c, alloc)
	} else {
		c^ = {}
	}
}

// Returns the parsed main database header, or a zero header for nil.
header :: proc(c: ^Conn) -> Header {
	if c == nil {
		return {}
	}
	return c.pager.header
}

// Returns the number of committed WAL frames visible to the connection.
wal_frame_count :: proc(c: ^Conn) -> int {
	if c == nil {
		return 0
	}
	return c.wal_index.frame_count
}

// Initializes cursor as a table cursor at root_page.
@(require_results)
table_cursor :: proc(c: ^Conn, cursor: ^BTree_Cursor, root_page: u32 = 1) -> Error {
	if c == nil || cursor == nil || !c.is_open {
		return .Invalid_Argument
	}
	return cursor_init(cursor, &c.pager, root_page, .Table)
}

// Initializes cursor as an index cursor at root_page.
@(require_results)
index_cursor :: proc(c: ^Conn, cursor: ^BTree_Cursor, root_page: u32) -> Error {
	if c == nil || cursor == nil || !c.is_open {
		return .Invalid_Argument
	}
	return cursor_init(cursor, &c.pager, root_page, .Index)
}

Schema_Row :: struct {
	object_type: string,
	name:        string,
	table_name:  string,
	root_page:   u32,
	sql:         string,
}

@(private = "package")
_clone_value_string :: proc(v: Value, allow_nil: bool, allocator: runtime.Allocator) -> (string, Error) {
	switch x in v {
	case string:
		cloned, cerr := strings.clone(x, allocator)
		if cerr != nil {
			return "", .Out_Of_Memory
		}
		return cloned, .None
	case nil:
		if allow_nil {
			return "", .None
		}
		return "", .Corrupt_Record
	case i64, f64, []u8:
		return "", .Corrupt_Record
	}
	return "", .Corrupt_Record
}

@(private = "package")
_schema_row_free :: proc(r: Schema_Row, allocator: runtime.Allocator) {
	if len(r.object_type) > 0 {
		delete(r.object_type, allocator)
	}
	if len(r.name) > 0 {
		delete(r.name, allocator)
	}
	if len(r.table_name) > 0 {
		delete(r.table_name, allocator)
	}
	if len(r.sql) > 0 {
		delete(r.sql, allocator)
	}
}

@(private = "package")
_schema_row_from_values :: proc(values: []Value, allocator: runtime.Allocator) -> (row: Schema_Row, err: Error) {
	if len(values) < 5 {
		return {}, .Corrupt_Record
	}
	object_type, e1 := _clone_value_string(values[0], false, allocator)
	if e1 != .None {
		return {}, e1
	}
	name, e2 := _clone_value_string(values[1], false, allocator)
	if e2 != .None {
		delete(object_type, allocator)
		return {}, e2
	}
	table_name, e3 := _clone_value_string(values[2], false, allocator)
	if e3 != .None {
		delete(object_type, allocator)
		delete(name, allocator)
		return {}, e3
	}
	root_val := i64(0)
	switch x in values[3] {
	case i64:
		root_val = x
	case f64, []u8, string, nil:
		delete(object_type, allocator)
		delete(name, allocator)
		delete(table_name, allocator)
		return {}, .Corrupt_Record
	}
	if root_val < 0 || root_val > i64(0xffffffff) {
		delete(object_type, allocator)
		delete(name, allocator)
		delete(table_name, allocator)
		return {}, .Corrupt_Record
	}
	sql, e4 := _clone_value_string(values[4], true, allocator)
	if e4 != .None {
		delete(object_type, allocator)
		delete(name, allocator)
		delete(table_name, allocator)
		return {}, e4
	}
	return Schema_Row{
		object_type = object_type,
		name        = name,
		table_name  = table_name,
		root_page   = u32(root_val),
		sql         = sql,
	}, .None
}

@(private = "package")
_free_schema_rows :: proc(rows: ^[dynamic]Schema_Row, allocator: runtime.Allocator) {
	for i in 0 ..< len(rows) {
		_schema_row_free(rows[i], allocator)
	}
	delete(rows[:], allocator)
	rows^ = {}
}

// Reads sqlite_schema rows; strings are cloned with allocator for the caller.
@(require_results)
read_schema :: proc(c: ^Conn, allocator := context.allocator) -> (rows: []Schema_Row, err: Error) {
	if c == nil || !c.is_open {
		return nil, .Invalid_Argument
	}
	cursor: BTree_Cursor
	if terr := table_cursor(c, &cursor, 1); terr != .None {
		return nil, terr
	}
	out: [dynamic]Schema_Row
	out.allocator = allocator
	scratch: []u8
	first_err := cursor_first(&cursor)
	if first_err == .Not_Found {
		return nil, .None
	}
	if first_err != .None {
		return nil, first_err
	}
	for {
		psize, serr := cursor_payload_size(&cursor)
		if serr != .None || psize > u64(max(int)) {
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			if serr != .None {
				return nil, serr
			}
			return nil, .Corrupt_Record
		}
		need := int(psize)
		if need > len(scratch) {
			if scratch != nil {
				delete(scratch, allocator)
			}
			fresh, aerr := make([]u8, need, allocator)
			if aerr != nil {
				_free_schema_rows(&out, allocator)
				return nil, .Out_Of_Memory
			}
			scratch = fresh
		}
		payload, perr := cursor_payload(&cursor, scratch)
		if perr != .None {
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			return nil, perr
		}
		values, rerr := parse_record(payload, allocator)
		if rerr != .None {
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			return nil, rerr
		}
		row, row_err := _schema_row_from_values(values, allocator)
		delete(values, allocator)
		if row_err != .None {
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			return nil, row_err
		}
		if _, aerr := append(&out, row); aerr != nil {
			_schema_row_free(row, allocator)
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			return nil, .Out_Of_Memory
		}
		nerr := cursor_next(&cursor)
		if nerr == .Not_Found {
			break
		}
		if nerr != .None {
			delete(scratch, allocator)
			_free_schema_rows(&out, allocator)
			return nil, nerr
		}
	}
	delete(scratch, allocator)
	return out[:], .None
}

// Frees rows returned by read_schema, including all cloned strings.
schema_rows_destroy :: proc(rows: []Schema_Row, allocator := context.allocator) {
	for r in rows {
		_schema_row_free(r, allocator)
	}
	if rows != nil {
		delete(rows, allocator)
	}
}
